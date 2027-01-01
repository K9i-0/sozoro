import {
  mkdirSync,
  mkdtempSync,
  readFileSync,
  realpathSync,
  rmSync,
  utimesSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, expect, it, vi } from "vitest";
import { prependWorkerPolicy } from "./workers/worker-policy.js";
import {
  AcpTransport,
  AntigravityProcess,
  ANTIGRAVITY_API_KEY_PROFILE,
  buildAntigravitySpawnSpec,
  buildUnifiedDiff,
  cleanCommandOutput,
  describeAcpTool,
  elicitationContentFromAnswer,
  elicitationFieldsFromSchema,
  extractAntigravityCommandGrantKey,
  extractAutoReviewMetadata,
  extractGeneratedImagePaths,
  fileChangesFromContent,
  resolveAntigravityConfig,
  type AntigravityConfig,
} from "./antigravity-process.js";
import type { ServerMessage } from "./parser.js";

type Json = Record<string, unknown>;
interface TraceEntry {
  dir: "in" | "out";
  msg: Json;
}

/** Recorded `agy acp` sessions, see docs/antigravity-acp-integration.md. */
function loadTrace(name: string): TraceEntry[] {
  return readFileSync(
    new URL(`../../../docs/antigravity-acp/${name}.ndjson`, import.meta.url),
    "utf8",
  )
    .split("\n")
    .filter((line) => line.trim().length > 0)
    .map((line) => JSON.parse(line) as TraceEntry)
    .filter((entry) => entry.dir === "in" || entry.dir === "out");
}

/**
 * Replays a recorded session: every message the process writes must match the
 * next recorded outgoing message, and the agent messages recorded after it are
 * delivered back.
 */
class ReplayTransport extends AcpTransport {
  readonly written: Json[] = [];
  private cursor = 0;
  private readonly idMap = new Map<unknown, unknown>();

  constructor(private readonly entries: TraceEntry[]) {
    super();
  }

  start(): void {}
  stop(): void {}

  write(message: Json): void {
    this.written.push(message);
    const expected = this.entries[this.cursor];
    if (!expected || expected.dir !== "out") {
      throw new Error(`unexpected write: ${JSON.stringify(message)}`);
    }
    if (expected.msg.method !== message.method) {
      throw new Error(
        `expected ${String(expected.msg.method)} but got ${String(message.method)}`,
      );
    }
    if (message.method !== undefined && message.id !== undefined) {
      this.idMap.set(expected.msg.id, message.id);
    }
    this.cursor++;
    const batch: Json[] = [];
    while (this.entries[this.cursor]?.dir === "in") {
      const incoming = { ...this.entries[this.cursor++].msg };
      if (incoming.method === undefined && this.idMap.has(incoming.id)) {
        incoming.id = this.idMap.get(incoming.id);
      }
      batch.push(incoming);
    }
    setImmediate(() => {
      for (const incoming of batch) this.emit("message", incoming);
    });
  }

  get done(): boolean {
    return this.cursor >= this.entries.length;
  }
}

/** Answers requests from a table; used where no trace exists. */
class ScriptedTransport extends AcpTransport {
  readonly written: Json[] = [];
  started = false;

  constructor(private readonly results: Record<string, Json>) {
    super();
  }

  start(): void {
    this.started = true;
  }
  stop(): void {}

  write(message: Json): void {
    this.written.push(message);
    const result = this.results[String(message.method)];
    if (message.id === undefined || !result) return;
    setImmediate(() =>
      this.emit("message", { jsonrpc: "2.0", id: message.id, ...result }),
    );
  }
}

const LOGIN: AntigravityConfig = { bin: "agy", requireApiKey: false };
const API_KEY: AntigravityConfig = {
  bin: "agy",
  apiKey: "test-key",
  requireApiKey: true,
};

function createProcess(
  transport: AcpTransport,
  config = LOGIN,
  isImageFile?: (path: string) => boolean,
  appDataDir?: string,
) {
  const messages: ServerMessage[] = [];
  const proc = new AntigravityProcess({
    config,
    createTransport: () => transport,
    ...(isImageFile ? { isImageFile } : {}),
    ...(appDataDir ? { appDataDir } : {}),
  });
  proc.on("message", (message) => messages.push(message));
  return { proc, messages };
}

async function until(
  condition: () => boolean,
  label: string,
): Promise<void> {
  for (let i = 0; i < 500; i++) {
    if (condition()) return;
    await new Promise((resolve) => setImmediate(resolve));
  }
  throw new Error(`timed out waiting for ${label}`);
}

const ofType = <T extends ServerMessage["type"]>(
  messages: ServerMessage[],
  type: T,
): Array<Extract<ServerMessage, { type: T }>> =>
  messages.filter(
    (message): message is Extract<ServerMessage, { type: T }> =>
      message.type === type,
  );

const results = (messages: ServerMessage[]) => ofType(messages, "result");

describe("AntigravityProcess with recorded sessions", () => {
  it("runs turns, approvals and a denial from the recorded login session", async () => {
    const transport = new ReplayTransport(loadTrace("trace-turns"));
    const { proc, messages } = createProcess(transport);
    // The recording was made in default mode; a start without a mode would
    // switch this account to auto.
    proc.start("/workspace", { permissionMode: "default" });
    await until(() => proc.status === "idle", "session ready");

    const init = ofType(messages, "system").find((m) => m.subtype === "init");
    expect(init).toMatchObject({
      provider: "antigravity",
      sessionId: "00000000-0000-4000-8000-000000000001",
      model: "gemini-3.8-flash-high",
      permissionMode: "default",
    });
    expect(init?.antigravity?.authMode).toBe("login");
    expect(init?.antigravity?.permissionModes).toEqual([
      "default",
      "acceptEdits",
      "auto",
      "plan",
      "bypassPermissions",
    ]);
    // The login profile must never be switched to another auth method.
    expect(transport.written.map((m) => m.method)).toEqual([
      "initialize",
      "session/new",
    ]);

    // Turn 1: plain answer.
    proc.sendInput("こんにちは、今のモデル名を教えて");
    await until(() => results(messages).length === 1, "turn 1");
    expect(ofType(messages, "stream_delta").length).toBeGreaterThan(0);
    const firstAnswer = ofType(messages, "assistant")[0];
    expect(firstAnswer.message.content.map((c) => c.type)).toEqual([
      "thinking",
      "text",
    ]);
    expect(results(messages)[0]).toMatchObject({
      subtype: "success",
      stopReason: "end_turn",
      inputTokens: 10723,
      outputTokens: 186,
    });
    expect(proc.status).toBe("idle");

    // Turn 2: file edit, approved.
    proc.sendInput("hello.txt を作って中に hi と書いて");
    await until(() => proc.status === "waiting_approval", "edit approval");
    const editRequest = ofType(messages, "permission_request")[0];
    expect(editRequest.toolName).toBe("FileChange");
    // "Always allow" is the Bridge's own offer; agy lists once / deny only.
    expect(editRequest.input.availableDecisions).toEqual([
      "accept",
      "acceptForSession",
      "decline",
    ]);
    expect(editRequest.input.changes).toEqual([
      {
        path: "/workspace/hello.txt",
        kind: "add",
        diff: "--- /dev/null\n+++ b/hello.txt\n@@ -0,0 +1,1 @@\n+hi",
      },
    ]);
    expect(proc.getPendingPermissions()).toHaveLength(1);
    expect(proc.approve(editRequest.toolUseId)).toBe(true);
    await until(() => results(messages).length === 2, "turn 2");
    const editResults = ofType(messages, "tool_result").filter(
      (m) => m.toolUseId === editRequest.toolUseId,
    );
    expect(editResults.map((m) => m.permissionOutcome)).toEqual([
      "approved",
      undefined,
    ]);
    expect(editResults[1]).toMatchObject({ toolName: "FileChange" });
    expect(editResults[1].content).toContain("+hi");

    // Turn 3: file edit, denied. Antigravity ends the turn without a word.
    proc.sendInput("konnitiwa.txt を作って中に hi と書いて");
    await until(() => proc.status === "waiting_approval", "second approval");
    const denied = ofType(messages, "permission_request")[1];
    expect(proc.reject(denied.toolUseId)).toBe(true);
    await until(() => results(messages).length === 3, "turn 3");
    const deniedResults = ofType(messages, "tool_result").filter(
      (m) => m.toolUseId === denied.toolUseId,
    );
    expect(deniedResults).toHaveLength(1);
    expect(deniedResults[0]).toMatchObject({
      content: "Rejected",
      permissionOutcome: "rejected",
    });
    expect(results(messages)[2].subtype).toBe("success");

    // Turn 4: command.
    proc.sendInput("ls -la");
    await until(() => proc.status === "waiting_approval", "command approval");
    const command = ofType(messages, "permission_request")[2];
    expect(command).toMatchObject({
      toolName: "Bash",
      input: { command: "ls -la", availableDecisions: ["accept", "acceptForSession", "decline"] },
    });
    proc.approve(command.toolUseId);
    await until(() => results(messages).length === 4, "turn 4");
    const output = ofType(messages, "tool_result").filter(
      (m) => m.toolUseId === command.toolUseId,
    )[1];
    expect(output.toolName).toBe("Bash");
    expect(output.content.startsWith("total 8\n")).toBe(true);
    expect(output.content).not.toContain("\r");
    expect(output.content).not.toContain("Created At");

    proc.sendInput("1から200まで1行ずつ数えて");
    await until(() => results(messages).length === 5, "turn 5");
    expect(transport.done).toBe(true);
    expect(proc.getPendingPermissions()).toHaveLength(0);
  });

  it("authenticates with the API key and reports a cancelled turn as interrupted", async () => {
    const transport = new ReplayTransport(loadTrace("trace-cancel"));
    const { proc, messages } = createProcess(transport, API_KEY);
    proc.start("/workspace", { model: "gemini-3.8-flash-high" });
    await until(() => proc.status === "idle", "session ready");

    expect(transport.written.map((m) => m.method)).toEqual([
      "initialize",
      "authenticate",
      "session/new",
      "session/set_model",
    ]);
    expect(transport.written[1].params).toEqual({
      methodId: "gemini-api-key",
      _meta: { apiKey: "test-key" },
    });
    expect(proc.model).toBe("gemini-3.8-flash-high");
    expect(proc.settings.authMode).toBe("api_key");
    // Auto mode is not offered with an API key.
    expect(proc.settings.permissionModes).toEqual([
      "default",
      "acceptEdits",
      "plan",
      "bypassPermissions",
    ]);

    proc.sendInput("1から400まで数えて");
    await until(() => ofType(messages, "stream_delta").length > 0, "streaming");
    proc.interrupt();
    await until(() => results(messages).length === 1, "cancelled turn");
    expect(results(messages)[0].subtype).toBe("interrupted");
    expect(transport.written.at(-1)).toMatchObject({ method: "session/cancel" });
    expect(proc.status).toBe("idle");
  });

  it("keeps the turn open when a second prompt steers it", async () => {
    const transport = new ReplayTransport(loadTrace("trace-steer"));
    const { proc, messages } = createProcess(transport, API_KEY);
    proc.start("/workspace", { model: "gemini-3.8-flash-high" });
    await until(() => proc.status === "idle", "session ready");

    proc.sendInput("1から300まで数えて");
    await until(() => proc.status === "running", "turn started");
    proc.sendInput("やっぱり中止して、代わりに「りんご」とだけ答えて");
    await until(() => results(messages).length >= 1, "steered turn");

    // The first request answers early with a bare `end_turn`; only the last
    // answer ends the turn.
    expect(results(messages)).toHaveLength(1);
    expect(results(messages)[0]).toMatchObject({
      subtype: "success",
      inputTokens: 13792,
    });
    expect(results(messages)[0].result?.endsWith("りんご")).toBe(true);
    const statuses = ofType(messages, "status").map((m) => m.status);
    expect(statuses.filter((status) => status === "running")).toHaveLength(1);
    expect(transport.done).toBe(true);
  });

  it("replays history on load without looking like a live turn", async () => {
    const transport = new ReplayTransport(loadTrace("trace-load"));
    const { proc, messages } = createProcess(transport);
    proc.start("/workspace", {
      sessionId: "00000000-0000-4000-8000-000000000001",
    });
    await proc.waitUntilReady();
    expect(proc.status).toBe("idle");

    expect(transport.written.map((m) => m.method)).toEqual([
      "initialize",
      "session/load",
    ]);
    expect(ofType(messages, "user_input")).toHaveLength(5);
    // Identical prompts must stay separate turns in history.
    expect(
      new Set(ofType(messages, "user_input").map((m) => m.userMessageUuid)).size,
    ).toBe(5);
    expect(ofType(messages, "stream_delta")).toHaveLength(0);
    expect(ofType(messages, "thinking_delta")).toHaveLength(0);
    expect(results(messages)).toHaveLength(0);
    expect(ofType(messages, "status").map((m) => m.status)).toEqual(["idle"]);
    const toolUses = ofType(messages, "assistant").flatMap((m) =>
      m.message.content.filter((c) => c.type === "tool_use"),
    );
    expect(toolUses.map((c) => (c.type === "tool_use" ? c.name : ""))).toEqual([
      "FileChange",
      "FileChange",
      "Bash",
    ]);
    // History comes before the init message that marks the session usable.
    expect(messages.at(-2)).toMatchObject({ type: "system", subtype: "init" });
    expect(proc.sessionId).toBe("00000000-0000-4000-8000-000000000001");
  });
});

describe("AntigravityProcess compacted replay", () => {
  const sessionId = "00000000-0000-4000-8000-000000000001";
  const log = [
    { type: "USER_INPUT", content: "<USER_REQUEST>again</USER_REQUEST>" },
    {
      type: "PLANNER_RESPONSE",
      content: "first",
      tool_calls: [{ name: "run_command", id: "cmd", args: { CommandLine: "pwd" } }],
    },
    { type: "GENERIC", content: "/workspace" },
    { type: "USER_INPUT", content: "again" },
    { type: "PLANNER_RESPONSE", content: "second" },
    { type: "CHECKPOINT", content: "summary" },
    { type: "PLANNER_RESPONSE", content: "stale tail" },
  ].map((row, step_index) => ({ ...row, step_index }));
  const user = { sessionUpdate: "user_message_chunk", content: { type: "text", text: "again" } };
  const reply = (messageId: string, text: string) => ({
    sessionUpdate: "agent_message_chunk", messageId, content: { type: "text", text },
  });
  const updates = [
    user, reply("a", "fir"), reply("a", "st"), user,
    reply("b", "second"), reply("c", "third"), reply("d", "fourth"),
  ];

  async function replay(entries: unknown[], chunks: Json[], setup?: (brain: string) => void) {
    const dir = mkdtempSync(join(tmpdir(), "agy-replay-"));
    try {
      const logs = join(dir, "brain", sessionId, ".system_generated", "logs");
      mkdirSync(logs, { recursive: true });
      setup?.(join(dir, "brain", sessionId));
      writeFileSync(join(logs, "transcript_full.jsonl"), entries.map((e) => JSON.stringify(e)).join("\n"));
      const trace = loadTrace("trace-load").filter((e) => e.msg.method !== "session/update");
      trace.splice(-1, 0, ...chunks.map((update): TraceEntry => ({
        dir: "in", msg: { method: "session/update", params: { sessionId, update } },
      })));
      const { proc, messages } = createProcess(new ReplayTransport(trace), LOGIN, undefined, dir);
      proc.start("/workspace", {
        sessionId,
        compactions: [{
          id: "checkpoint", afterUserTurns: 2, preTokens: 10_000, timestamp: "2026-05-01T00:00:00Z",
        }],
      });
      // Replay reads a file before the first ACP event. A fixed number of
      // event-loop ticks can elapse before the filesystem worker runs.
      await proc.waitUntilReady();
      expect(proc.status).toBe("idle");
      return messages.filter((m) => m.type !== "system" && m.type !== "status");
    } finally {
      rmSync(dir, { force: true, recursive: true });
    }
  }

  // As agy 1.6.6 does: nothing at all is replayed for a message without a text.
  const wrapped = (text: string) => `<USER_REQUEST>\n${text}\n</USER_REQUEST>\n<ADDITIONAL_METADATA>\n</ADDITIONAL_METADATA>`;
  const png = { mime_type: "image/png", uri: "/brain/.user_uploaded/a.png" };
  const pdf = { mime_type: "application/pdf", uri: "/brain/.user_uploaded/plan.pdf" };
  const steps = (rows: object[]) => rows.map((row, step_index) => ({ ...row, step_index }));
  const toolChunk = (toolCallId: string) => ({
    sessionUpdate: "tool_call", toolCallId, name: "run_command", kind: "execute", title: "ls",
    status: "completed", rawInput: { CommandLine: "ls" }, content: [],
  });
  const outline = (messages: any[]) => messages.flatMap((m) =>
    m.type === "user_input" ? [`user: ${m.text}`]
      : m.type === "context_compaction" ? ["compaction"]
      : m.type === "assistant" ? m.message.content.map((c: any) => c.type === "text" ? c.text : c.type)
      : []);

  it("puts messages without a text back in their places", async () => {
    const call = { name: "run_command", args: { CommandLine: "ls" } };
    const messages = await replay(steps([
      { type: "USER_INPUT", content: wrapped("again") }, // 0
      { type: "PLANNER_RESPONSE", tool_calls: [call] }, // 1
      { type: "GENERIC", content: "" }, // 2
      { type: "PLANNER_RESPONSE", content: "first" }, // 3
      { type: "USER_INPUT", content: wrapped(""), media: [png] }, // 4
      { type: "PLANNER_RESPONSE", tool_calls: [call] }, // 5
      { type: "GENERIC", content: "" }, // 6
      { type: "PLANNER_RESPONSE", content: "second" }, // 7
      { type: "USER_INPUT", content: wrapped(""), media: [png, png] }, // 8
      { type: "PLANNER_RESPONSE", content: "third" }, // 9
      { type: "USER_INPUT", content: wrapped(""), media: [pdf] }, // 10, no reply
      { type: "USER_INPUT", content: wrapped("again"), media: [png] }, // 11
      { type: "PLANNER_RESPONSE", content: "fourth" }, // 12
      { type: "USER_INPUT", content: wrapped(""), media: [png] }, // 13, no reply
    ]), [
      user, toolChunk("t1"), reply("step-3", "first"),
      toolChunk("t2"), reply("step-7", "second"), reply("step-9", "\n\nthird"),
      user, reply("step-12", "fourth"),
    ]);
    // The stored compaction comes after the second message, also when that has no text.
    expect(outline(messages)).toEqual([
      "user: again", "tool_use", "first",
      "user: [Image attached]", "tool_use", "second", "compaction",
      "user: [Image attached x2]", "third",
      "user: [Attached: plan.pdf]",
      "user: again", "fourth",
      "user: [Image attached]",
    ]);
    const ids = messages.filter((m) => m.type === "user_input").map((m: any) => m.userMessageUuid);
    expect(ids).toEqual([1, 2, 3, 4, 5, 6].map((n) => `antigravity:replay:${n}`));
  });

  it("adds nothing when the replay ends early or the log is damaged", async () => {
    const image = { type: "USER_INPUT", content: wrapped(""), media: [png] };
    const chunks = [user, reply("step-1", "first")];
    const early = steps([
      { type: "USER_INPUT", content: wrapped("again") },
      { type: "PLANNER_RESPONSE", content: "first" },
      { type: "USER_INPUT", content: wrapped("later") },
      { type: "PLANNER_RESPONSE", content: "second" },
      image,
    ]);
    const damaged = [{ type: "PLANNER_RESPONSE", content: "first", step_index: 1 }, { ...image, step_index: 2 }];
    for (const log of [early, damaged]) {
      expect(outline(await replay(log, chunks)).filter((row) => row !== "compaction"))
        .toEqual(["user: again", "first"]);
    }
  });

  it("restores a message without a text from before a checkpoint", async () => {
    const messages = await replay(steps([
      { type: "USER_INPUT", content: wrapped("again") },
      { type: "PLANNER_RESPONSE", content: "first", tool_calls: [{ name: "run_command", id: "cmd", args: { CommandLine: "pwd" } }] },
      { type: "GENERIC", content: "/workspace" },
      { type: "USER_INPUT", content: wrapped(""), media: [png] },
      { type: "PLANNER_RESPONSE", content: "second" },
      { type: "CHECKPOINT", content: "summary" },
      { type: "PLANNER_RESPONSE", content: "third" },
    ]), [user, reply("step-1", "first"), reply("step-4", "second"), reply("step-6", "third")]);
    expect(outline(messages)).toEqual([
      "user: again", "first", "tool_use", "user: [Image attached]", "second", "compaction", "third",
    ]);
  });

  it("names an image that was sent with only the worker policy", async () => {
    const policy = prependWorkerPolicy("Prefer small steps.", "");
    const messages = await replay(steps([
      { type: "USER_INPUT", content: wrapped(policy), media: [png] },
      { type: "PLANNER_RESPONSE", content: "first" },
    ]), [{ ...user, content: { type: "text", text: policy } }, reply("step-1", "first")]);
    expect(outline(messages)).toEqual(["user: [Image attached]", "first"]);
  });

  it.each([
    { checkpoint: true, role: "illustrator", repeated: false, matched: true },
    { checkpoint: false, role: "illustrator", repeated: false, matched: true },
    { checkpoint: true, role: "other", repeated: false, matched: false },
    { checkpoint: true, role: "illustrator", repeated: true, matched: false },
  ])("matches image reports on replay with checkpoint=$checkpoint, role=$role, repeated=$repeated",
    async ({ checkpoint, role, repeated, matched }) => {
      const input = { TypeName: "image-generator", Prompt: "Use\n/workspace/reference.png", Role: "illustrator" };
      const launch = {
        type: "PLANNER_RESPONSE", tool_calls: [{ name: "invoke_subagent", args: input }],
      };
      const entries = [
        log[0],
        ...(checkpoint ? [{ type: "CHECKPOINT", content: "summary" }] : []),
        { type: "PLANNER_RESPONSE", content: "start" },
        launch,
        { type: "GENERIC", content: 'Created the following subagent: {"conversationId":"worker-1234"}' },
        ...(repeated ? [launch] : []),
      ].map((row, step_index) => ({ ...row, step_index }));
      let output = "";
      const link = reply("end", "");
      const messages = await replay(entries, [
        user, reply("start", "start"),
        {
          sessionUpdate: "tool_call", toolCallId: "img1", name: "invoke_subagent",
          rawInput: input, status: "completed", kind: "other",
        },
        link,
      ], (brain) => {
        const dir = join(brain, ".system_generated");
        mkdirSync(join(dir, "messages"));
        mkdirSync(join(dir, "subagents"));
        output = join(brain, "output.png");
        link.content.text = `![preview](${output})`;
        writeFileSync(output, "generated");
        writeFileSync(join(dir, "subagents", "worker-1234.json"), JSON.stringify({
          conversationId: "worker-1234", subagentDescriptor: { typeName: "image-generator", role },
        }));
        writeFileSync(join(dir, "messages", "message-1234.json"), JSON.stringify({
          sender: "worker-1234", recipient: sessionId, content: `![result](${output})`,
        }));
      });
      const results = ofType(messages, "tool_result");
      expect(results).toMatchObject([{ toolUseId: "img1", toolName: "ImageGeneration", skipGallery: true }]);
      expect(results[0].replayImagePaths).toEqual(matched ? [output] : undefined);
      expect(ofType(messages, "assistant").at(-1)?.omitAssistantImagePaths)
        .toEqual(matched ? [output] : undefined);
      expect(results[0].content).toBe("status: completed\nrevisedPrompt: Use /workspace/reference.png" +
        (matched ? "\nsavedPath: " + output : ""));
      expect(ofType(messages, "context_compaction")).toHaveLength(checkpoint ? 1 : 0);
    });

  it("matches the stored checkpoint and ACP replay after removing only the leading policy", async () => {
    const prefixed = "[sozoro worker policy]\npreferences\n[/sozoro worker policy]\n\nagain";
    const messages = await replay(
      [{ ...log[0], content: `<USER_REQUEST>\n${prefixed}\n</USER_REQUEST>` }, ...log.slice(1)],
      [...updates.slice(0, 3), { ...user, content: { type: "text", text: prefixed } }, ...updates.slice(4)],
    );
    expect(ofType(messages, "user_input").map((m) => m.text)).toEqual(["again", "again"]);
    expect(ofType(messages, "tool_result")).toHaveLength(1);
  });

  it.each([
    ["plain", "plain"],
    ["[sozoro worker policy]\nunfinished", "[sozoro worker policy]\nunfinished"],
    ["quoted [sozoro worker policy]\nx\n[/sozoro worker policy]\n\nbody", "quoted [sozoro worker policy]\nx\n[/sozoro worker policy]\n\nbody"],
    ["[sozoro worker policy]\nx\n[/sozoro worker policy]\n\n  body\n", "  body\n"],
  ])("preserves user content on direct replay: %s", async (text, expected) => {
    const messages = await replay([], [{ ...user, content: { type: "text", text } }]);
    expect(ofType(messages, "user_input").map((m) => m.text)).toEqual([expected]);
  });

  it("restores the exact checkpoint within a turn and leaves the ACP tail intact", async () => {
    const messages = await replay(log, updates);
    expect(messages).toMatchObject([
      { type: "user_input", text: "again", userMessageUuid: "antigravity:replay:1" },
      { type: "assistant", message: { content: [
        { type: "text", text: "first" }, { type: "tool_use", id: "cmd", name: "Bash" },
      ] } },
      { type: "tool_result", toolUseId: "cmd", content: "/workspace", skipGallery: true },
      { type: "user_input", text: "again", userMessageUuid: "antigravity:replay:2" },
      { type: "assistant", message: { content: [{ type: "text", text: "second" }] } },
      { type: "context_compaction", id: "checkpoint", preTokens: 10_000, summary: "summary" },
      { type: "assistant", message: { content: [{ type: "text", text: "third" }] } },
      { type: "assistant", message: { content: [{ type: "text", text: "fourth" }] } },
    ]);
  });

  it.each([
    { name: "missing step", entries: log.filter((e) => e.step_index !== 2) },
    { name: "different text", entries: log.map((e) => e.step_index === 4 ? { ...e, content: "old" } : e) },
    { name: "absent file contents", entries: [] },
  ])("keeps ACP messages and the recorded marker for $name", async ({ entries }) => {
    const messages = await replay(entries, updates);
    expect(ofType(messages, "assistant").map((m) => m.message.content)).toEqual(
      ["first", "second", "third", "fourth"].map((text) => [{ type: "text", text }]),
    );
    expect(ofType(messages, "tool_result")).toHaveLength(0);
    expect(ofType(messages, "context_compaction")).toMatchObject([{ id: "checkpoint" }]);
  });

  it("releases every held ACP row even if the replay finishes early", async () => {
    const messages = await replay(log, updates.slice(0, 3));
    expect(messages).toMatchObject([
      { type: "user_input", text: "again" },
      { type: "assistant", message: { content: [{ type: "text", text: "first" }] } },
    ]);
  });

  it("does not duplicate tools when ACP includes a complete replay", async () => {
    const entries = [log[0], log[1], log[2], { ...log[5], step_index: 3 }];
    const messages = await replay(entries, [
      user, reply("step-1", "first"),
      {
        sessionUpdate: "tool_call", toolCallId: "from-acp", kind: "execute",
        status: "completed", rawInput: { CommandLine: "pwd" },
        content: [{ type: "content", content: { type: "text", text: "/workspace" } }],
      },
    ]);
    expect(ofType(messages, "assistant").flatMap((m) =>
      m.message.content.filter((block) => block.type === "tool_use"),
    )).toMatchObject([{ id: "from-acp" }]);
    expect(ofType(messages, "tool_result")).toMatchObject([{ toolUseId: "from-acp" }]);
  });

  it("checks known step ids even when the words are identical", async () => {
    const messages = await replay(log, [user, reply("step-9", "first"), ...updates.slice(3)]);
    expect(ofType(messages, "tool_result")).toEqual([]);
    expect(ofType(messages, "assistant")).toHaveLength(4);
  });

  it.each([true, false])("recognizes a tool immediately after a checkpoint (stored id: %s)", async (withId) => {
    const entries = [
      log[0], log[1], log[2], { ...log[5], step_index: 3 },
      {
        step_index: 4,
        type: "PLANNER_RESPONSE",
        tool_calls: [
          { name: "run_command", ...(withId ? { id: "next" } : {}), args: { CommandLine: "ls" } },
        ],
      },
    ];
    const messages = await replay(entries, [
      user, reply("step-1", "first"),
      {
        sessionUpdate: "tool_call", toolCallId: "next", kind: "execute",
        status: "completed", rawInput: { CommandLine: "ls" },
        content: [{ type: "content", content: { type: "text", text: "from ACP" } }],
      },
    ]);
    expect(messages).toMatchObject([
      { type: "user_input" },
      { type: "assistant" },
      { type: "tool_result", toolUseId: "cmd" },
      { type: "context_compaction" },
      { type: "assistant", message: { content: [{ type: "tool_use", id: "next" }] } },
      { type: "tool_result", toolUseId: "next", content: "from ACP" },
    ]);
  });

  it("keeps a checkpoint at the very end when there is no later turn", async () => {
    const messages = await replay(log, updates.slice(0, 5));
    expect(messages.at(-1)).toMatchObject({ type: "context_compaction", id: "checkpoint" });
    expect(ofType(messages, "context_compaction")).toHaveLength(1);
    expect(ofType(messages, "tool_result")).toHaveLength(1);
  });
});

describe("AntigravityProcess API-key guard", () => {
  const session = (models: string[]): Json => ({
    result: {
      sessionId: "s1",
      models: {
        currentModelId: models[0],
        availableModels: models.map((modelId) => ({ modelId, name: modelId })),
      },
      modes: { currentModeId: "default", availableModes: [{ id: "default" }] },
    },
  });

  it("refuses to start the login profile when an API key is required", async () => {
    let created = false;
    const messages: ServerMessage[] = [];
    const proc = new AntigravityProcess({
      config: { bin: "agy", requireApiKey: true },
      createTransport: () => {
        created = true;
        return new ScriptedTransport({});
      },
    });
    proc.on("message", (message) => messages.push(message));
    let exited = false;
    proc.on("exit", () => (exited = true));
    proc.start("/workspace");
    await until(() => exited, "exit");

    expect(created).toBe(false);
    expect(ofType(messages, "error")[0]).toMatchObject({
      errorCode: "antigravity_api_key_required",
    });
    expect(proc.sendInput("hi")).toBe(false);
  });

  it("sends no prompt when the model list shows the Google login is active", async () => {
    const transport = new ScriptedTransport({
      initialize: { result: {} },
      authenticate: { result: {} },
      "session/new": session(["gemini-3.8-flash-high", "claude-sonnet-4-6"]),
    });
    const { proc, messages } = createProcess(transport, API_KEY);
    proc.sendInput("queued before ready");
    proc.start("/workspace");
    proc.sendInput("queued while starting");
    await until(() => ofType(messages, "error").length > 0, "guard error");

    expect(ofType(messages, "error")[0].message).toContain("No prompt was sent");
    expect(transport.written.map((m) => m.method)).not.toContain(
      "session/prompt",
    );
    expect(ofType(messages, "system")).toHaveLength(0);
  });

  it("explains how to sign in when Antigravity is not authenticated", async () => {
    const transport = new ScriptedTransport({
      initialize: { result: {} },
      "session/new": {
        error: { code: -32000, message: "Authentication required" },
      },
    });
    const { proc, messages } = createProcess(transport);
    proc.start("/workspace");
    await until(() => ofType(messages, "error").length > 0, "auth error");
    expect(ofType(messages, "error")[0]).toMatchObject({
      errorCode: "antigravity_auth_required",
    });
  });

  it("reports a rejected mode change and keeps the current mode", async () => {
    const transport = new ScriptedTransport({
      initialize: { result: {} },
      "session/new": session(["gemini-3.8-flash-high"]),
      "session/set_mode": {
        error: { code: -32602, message: "Auto mode is not available" },
      },
    });
    const { proc } = createProcess(transport);
    proc.start("/workspace");
    await until(() => proc.status === "idle", "session ready");
    await expect(proc.setPermissionMode("auto")).rejects.toThrow(
      "Auto mode is not available",
    );
    expect(proc.permissionMode).toBe("default");
  });
});

describe("AntigravityProcess failure handling", () => {
  it("says the project folder is missing instead of blaming the CLI", async () => {
    const transport = new ScriptedTransport({});
    const { proc, messages } = createProcess(transport);
    proc.start("/no/such/ccpocket-folder");
    // Node reports a missing working directory as ENOENT, like a missing binary.
    transport.emit("error", Object.assign(new Error("spawn agy ENOENT"), { code: "ENOENT" }));
    expect(ofType(messages, "error")[0].message).toBe(
      "Project folder not found: /no/such/ccpocket-folder",
    );
    expect(ofType(messages, "error")[0].errorCode).toBeUndefined();
  });

  it("reports an exit during startup instead of leaving callers waiting", async () => {
    const transport = new ScriptedTransport({});
    const { proc, messages } = createProcess(transport);
    proc.start("/workspace");
    proc.sendInput("queued while starting");
    transport.emit("exit", 1);

    await expect(proc.waitUntilReady()).rejects.toThrow(
      "exited before the session was ready",
    );
    expect(ofType(messages, "error")).toHaveLength(1);
    expect(transport.written.map((m) => m.method)).toEqual(["initialize"]);
    expect(proc.sendInput("after exit")).toBe(false);
  });

  it("hands the real start failure and its code to resume callers", async () => {
    const transport = new ScriptedTransport({
      initialize: { result: {} },
      "session/load": {
        error: { code: -32000, message: "Authentication required" },
      },
    });
    const { proc } = createProcess(transport);
    proc.start("/workspace", { sessionId: "s1" });
    await expect(proc.waitUntilReady()).rejects.toMatchObject({
      errorCode: "antigravity_auth_required",
    });
  });

  it("never shows the API key in a start error", async () => {
    const transport = new ScriptedTransport({
      initialize: { result: {} },
      authenticate: { error: { code: -32602, message: "bad key test-key" } },
    });
    const { proc, messages } = createProcess(transport, API_KEY);
    proc.start("/workspace");
    await until(() => ofType(messages, "error").length > 0, "error");
    expect(ofType(messages, "error")[0].message).toBe("bad key <redacted>");
  });

  it("drops pending approvals when the process dies mid-turn", async () => {
    const transport = new ReplayTransport(loadTrace("trace-turns").slice(0, 26));
    const { proc, messages } = createProcess(transport);
    proc.start("/workspace");
    await until(() => proc.status === "idle", "session ready");
    proc.sendInput("first");
    await until(() => results(messages).length === 1, "turn 1");
    proc.sendInput("edit");
    await until(() => proc.status === "waiting_approval", "approval");
    transport.emit("exit", 1);

    expect(proc.getPendingPermissions()).toHaveLength(0);
    expect(results(messages).at(-1)).toMatchObject({ subtype: "error" });
    expect(proc.status).toBe("idle");
  });

  it("lets a prompt sent after a cancel finish normally", async () => {
    const answers: Json[] = [];
    const transport = new (class extends AcpTransport {
      start(): void {}
      stop(): void {}
      write(message: Json): void {
        answers.push(message);
        if (message.method === "initialize" || message.method === "session/new") {
          const result =
            message.method === "initialize"
              ? {}
              : {
                  sessionId: "s1",
                  models: { currentModelId: "gemini-x", availableModels: [] },
                  modes: { currentModeId: "default", availableModes: [] },
                };
          setImmediate(() =>
            this.emit("message", { jsonrpc: "2.0", id: message.id, result }),
          );
        }
      }
    })();
    const { proc, messages } = createProcess(transport);
    proc.start("/workspace");
    await until(() => proc.status === "idle", "session ready");

    proc.sendInput("first");
    proc.interrupt();
    proc.sendInput("second");
    const [first, second] = answers.filter((m) => m.method === "session/prompt");
    transport.emit("message", { id: first.id, result: { stopReason: "cancelled" } });
    await new Promise((resolve) => setImmediate(resolve));
    expect(results(messages)).toHaveLength(0);
    transport.emit("message", { id: second.id, result: { stopReason: "end_turn" } });
    await until(() => results(messages).length === 1, "second prompt");
    expect(results(messages)[0].subtype).toBe("success");
  });
});

describe("Antigravity helpers", () => {
  it("captures the key once and removes it from the Bridge environment", async () => {
    const { getAntigravityConfig } = await import("./antigravity-process.js");
    const previous = process.env.CCPOCKET_ANTIGRAVITY_API_KEY;
    process.env.CCPOCKET_ANTIGRAVITY_API_KEY = "captured-key";
    try {
      expect(getAntigravityConfig().apiKey).toBe("captured-key");
      expect(process.env.CCPOCKET_ANTIGRAVITY_API_KEY).toBeUndefined();
      expect(getAntigravityConfig().apiKey).toBe("captured-key");
    } finally {
      if (previous !== undefined) process.env.CCPOCKET_ANTIGRAVITY_API_KEY = previous;
    }
  });

  it("keeps API keys out of the agent environment and picks the profile", () => {
    const env = { PATH: "/bin", GEMINI_API_KEY: "g", CCPOCKET_ANTIGRAVITY_API_KEY: "k" };
    const login = buildAntigravitySpawnSpec("/p", LOGIN, env);
    expect(login.args).toEqual(["acp"]);
    expect(login.env).toEqual({ PATH: "/bin" });
    const keyed = buildAntigravitySpawnSpec("/p", API_KEY, env);
    expect(keyed.args).toEqual(["acp", "--app-data-dir", ANTIGRAVITY_API_KEY_PROFILE]);
    expect(keyed.env).toEqual({ PATH: "/bin" });
  });

  it("scrubs the keys from a session environment and keeps a configured CLI path", () => {
    const sessionEnv = { PATH: "/project/bin", GEMINI_API_KEY: "from-rc" };
    const spec = buildAntigravitySpawnSpec(
      "/p",
      { ...LOGIN, bin: "/opt/agy/bin/agy" },
      sessionEnv,
    );
    expect(spec.command).toBe("/opt/agy/bin/agy");
    expect(spec.env).toEqual({ PATH: "/project/bin" });
    // Without a session environment the command is left for spawn to look up.
    expect(buildAntigravitySpawnSpec("/p", LOGIN).command).toBe("agy");
  });

  it("reads the configuration from the environment", () => {
    expect(resolveAntigravityConfig({})).toEqual({ bin: "agy", requireApiKey: false });
    expect(
      resolveAntigravityConfig({
        CCPOCKET_ANTIGRAVITY_API_KEY: " k ",
        CCPOCKET_ANTIGRAVITY_REQUIRE_API_KEY: "1",
        CCPOCKET_ANTIGRAVITY_BIN: "/opt/agy",
        // A globally exported key must not switch a login session to billing.
        GEMINI_API_KEY: "ignored",
      }),
    ).toEqual({ bin: "/opt/agy", apiKey: "k", requireApiKey: true });
  });

  it("strips the timing header from command output", () => {
    expect(
      cleanCommandOutput(
        "Created At: x\nCompleted At: y\nCommand exited with code 0.\n\nCommand output:\na\r\nb\r\n",
      ),
    ).toBe("a\nb");
    expect(cleanCommandOutput("plain\n")).toBe("plain");
  });

  it("builds a unified diff with context", () => {
    const before = ["a", "b", "c", "d", "e", "f", "g", "h"].join("\n") + "\n";
    const after = ["a", "b", "c", "d", "X", "f", "g", "h", "i"].join("\n") + "\n";
    expect(buildUnifiedDiff("f.txt", before, after)).toBe(
      [
        "--- a/f.txt",
        "+++ b/f.txt",
        "@@ -2,7 +2,8 @@",
        " b",
        " c",
        " d",
        "-e",
        "+X",
        " f",
        " g",
        " h",
        "+i",
      ].join("\n"),
    );
    expect(buildUnifiedDiff("n.txt", null, "x\ny\n")).toBe(
      "--- /dev/null\n+++ b/n.txt\n@@ -0,0 +1,2 @@\n+x\n+y",
    );
  });

  it("produces compact hunks for localized edits in large files (>2,000 lines)", () => {
    const lines = Array.from({ length: 3000 }, (_, i) => `line ${i + 1}`);
    const before = lines.join("\n") + "\n";

    // Edit near middle
    const midLines = [...lines];
    midLines[1500] = "line 1501 MODIFIED";
    const midDiff = buildUnifiedDiff("big.ts", before, midLines.join("\n") + "\n");
    expect(midDiff).toContain("-line 1501");
    expect(midDiff).toContain("+line 1501 MODIFIED");
    expect(midDiff.split("\n").length).toBeLessThan(20);

    // Edit near start
    const startLines = [...lines];
    startLines[0] = "line 1 CHANGED";
    const startDiff = buildUnifiedDiff("big.ts", before, startLines.join("\n") + "\n");
    expect(startDiff).toContain("-line 1");
    expect(startDiff).toContain("+line 1 CHANGED");
    expect(startDiff.split("\n").length).toBeLessThan(20);

    // Edit near end
    const endLines = [...lines];
    endLines[2999] = "line 3000 CHANGED";
    const endDiff = buildUnifiedDiff("big.ts", before, endLines.join("\n") + "\n");
    expect(endDiff).toContain("-line 3000");
    expect(endDiff).toContain("+line 3000 CHANGED");
    expect(endDiff.split("\n").length).toBeLessThan(20);
  });
});

/** A session as `agy` 1.5.12 reports it with an API key. */
const SESSION: Json = {
  result: {
    sessionId: "s1",
    models: {
      currentModelId: "gemini-3.1-pro-low",
      availableModels: [
        "gemini-3.8-flash-high",
        "gemini-3.8-flash-medium",
        "gemini-3.8-flash-low",
        "gemini-3.1-pro-high",
        "gemini-3.1-pro-low",
      ].map((modelId) => ({ modelId, name: modelId })),
    },
    modes: {
      currentModeId: "default",
      availableModes: [{ id: "default" }, { id: "accept-edits" }, { id: "plan" }],
    },
    configOptions: [
      {
        id: "model",
        currentValue: "gemini-3.1-pro",
        options: [
          { value: "gemini-3.8-flash", name: "Gemini 3.8 Flash" },
          { value: "gemini-3.1-pro", name: "Gemini 3.1 Pro" },
        ],
      },
      {
        id: "thought_level",
        currentValue: "low",
        options: [{ value: "low" }, { value: "high" }],
      },
    ],
    _meta: { antigravity: { tier: { id: "g1-ultra", name: "Google AI Ultra" } } },
  },
};

const configOptions = (model: string, level: string, levels: string[]): Json[] => [
  {
    id: "model",
    currentValue: model,
    options: [{ value: "gemini-3.8-flash" }, { value: "gemini-3.1-pro" }],
  },
  {
    id: "thought_level",
    currentValue: level,
    options: levels.map((value) => ({ value })),
  },
];

async function startSession(
  extra: Record<string, Json> = {},
  options = {},
  isImageFile?: (path: string) => boolean,
  appDataDir?: string,
) {
  const transport = new ScriptedTransport({
    initialize: {
      result: {
        agentInfo: { version: "1.5.12" },
        agentCapabilities: { sessionCapabilities: { additionalDirectories: {} } },
      },
    },
    "session/new": SESSION,
    "session/set_mode": { result: {} },
    ...extra,
  });
  const created = createProcess(transport, LOGIN, isImageFile, appDataDir);
  created.proc.start("/workspace", options);
  // Resuming a session can read history before the first ACP event.
  // A fixed number of event-loop ticks can finish before that I/O does.
  await created.proc.waitUntilReady();
  expect(created.proc.status).toBe("idle");
  const update = (body: Json) =>
    transport.emit("message", {
      jsonrpc: "2.0",
      method: "session/update",
      params: { sessionId: "s1", update: body },
    });
  const promptId = () =>
    transport.written.filter((m) => m.method === "session/prompt").at(-1)?.id;
  const endTurn = (stopReason = "end_turn") =>
    transport.emit("message", {
      jsonrpc: "2.0",
      id: promptId(),
      result: { stopReason, usage: { inputTokens: 5, outputTokens: 2, thoughtTokens: 1 } },
    });
  return { ...created, transport, update, endTurn };
}

const settingsOf = (messages: ServerMessage[]) =>
  ofType(messages, "system").at(-1)?.antigravity;

it("reports a declined message", async () => {
  const { proc, messages, endTurn } = await startSession();
  proc.sendInput("one");
  endTurn("refusal");
  await until(() => proc.status === "idle", "the end of the turn");
  expect(ofType(messages, "error")).toEqual([
    expect.objectContaining({ errorCode: "request_refused" }),
  ]);
  expect(ofType(messages, "result")).toEqual([expect.objectContaining({ subtype: "error" })]);
});

describe("AntigravityProcess cost", () => {
  const costs = (messages: ServerMessage[]) => ofType(messages, "session_usage").map((m) => m.cost);

  let used: unknown[] = [];

  async function twoTurns(model: string, options = {}) {
    used = [];
    const session = await startSession({}, options);
    const internal = session.proc as unknown as { _model: string };
    internal._model = model;
    session.proc.on("token_usage", (record) => used.push(record));
    for (const text of ["one", "two"]) {
      session.proc.sendInput(text);
      session.endTurn();
      await until(() => session.proc.status === "idle", text);
    }
    return costs(session.messages);
  }

  it("adds up the estimated price of each turn", async () => {
    // 5 in, 2 out (thinking is part of it) at 1.5 and 7.5 USD.
    const turn = (5 * 1.5 + 2 * 7.5) / 1e6;
    expect(await twoTurns("gemini-helium-low")).toEqual([
      { usd: expect.closeTo(turn, 9), estimated: true },
      { usd: expect.closeTo(turn * 2, 9), estimated: true },
    ]);
    const record = {
      model: "gemini-helium", inputTokens: 5, cachedInputTokens: 0, outputTokens: 2, usd: expect.closeTo(turn, 9),
    };
    expect(used).toEqual([record, record]);
  });

  it("shows none for a model without a price", async () => {
    expect(await twoTurns("gemini-pro-orchestrator")).toEqual([undefined, undefined]);
  });
});

describe("AntigravityProcess plan quota", () => {
  // Recorded from agy 1.6.4: one chunk of its own, then a normal end_turn.
  const NOTICE =
    "Individual quota reached. Please upgrade your subscription to increase your limits. Resets in 1h23m48s.";
  const notice = { sessionUpdate: "agent_message_chunk", content: { type: "text", text: `\n⚠ ${NOTICE}\n` }, messageId: "step-1" };
  const RESET_MS = ((60 + 23) * 60 + 48) * 1000;
  const say = (text: string) => ({ sessionUpdate: "agent_message_chunk", content: { type: "text", text } });

  async function limitedSession() {
    const session = await startSession({ "session/set_model": { result: {} } });
    const events: string[] = [];
    const limits: Array<number | undefined> = [];
    session.proc.on("usage_limit", (at) => { events.push("usage_limit"); limits.push(at); });
    session.proc.on("message", (m) => { if (m.type === "result") events.push("result"); });
    session.proc.on("input_ready", () => events.push("input_ready"));
    return { ...session, events, limits };
  }

  it("ends the turn as an error and reports the reset before the result", async () => {
    const { proc, messages, update, endTurn, events, limits } = await limitedSession();
    proc.sendInput("go");
    update(say("Working on it."));
    const before = Date.now();
    update(notice);
    endTurn();
    await until(() => proc.status === "idle", "turn done");
    expect(events).toEqual(["usage_limit", "result", "input_ready"]);
    expect(limits[0]).toBeGreaterThanOrEqual(before + RESET_MS);
    expect(limits[0]).toBeLessThan(before + RESET_MS + 60_000);
    expect(proc.usageLimitResetAt).toBe(limits[0]);
    expect(ofType(messages, "result").at(-1)).toMatchObject({ subtype: "error", error: NOTICE, inputTokens: 5 });
    const replies = ofType(messages, "assistant").flatMap((m) => m.message.content);
    expect(replies).toEqual([{ type: "text", text: "Working on it." }]);
  });

  it("ends a turn the agent started itself, which nothing else closes", async () => {
    const { proc, messages, update, endTurn, events } = await limitedSession();
    proc.sendInput("go");
    update(say("Started a subagent."));
    endTurn();
    await until(() => proc.status === "idle", "turn done");
    events.length = 0;
    update(notice);
    expect(events).toEqual(["usage_limit", "result", "input_ready"]);
    expect(proc.status).toBe("idle");
    expect(ofType(messages, "result").at(-1)).toMatchObject({ subtype: "error", error: NOTICE });
  });

  it("keeps a turn that went on after the notice", async () => {
    const { proc, messages, update, endTurn, limits } = await limitedSession();
    proc.sendInput("go");
    update(notice);
    update(say("Done after all."));
    endTurn();
    await until(() => proc.status === "idle", "turn done");
    expect(limits).toEqual([]);
    expect(ofType(messages, "result").at(-1)).toMatchObject({ subtype: "success", result: "Done after all." });
  });

  it("tells sessions when the model moves to another quota", async () => {
    const { proc, update, endTurn } = await limitedSession();
    const changed = vi.fn();
    proc.on("usage_limit_changed", changed);
    proc.sendInput("go");
    update(notice);
    endTurn();
    await until(() => proc.status === "idle", "turn done");
    expect(changed).not.toHaveBeenCalled();
    // Known only as a full model id here, so it goes through set_model.
    (proc as unknown as { _models: Array<{ id: string }> })._models.push({ id: "claude-opus-5-5" });
    await proc.setModel("claude-opus-5-5");
    expect(proc.model).toBe("claude-opus-5-5");
    expect(changed).toHaveBeenCalledTimes(1);
    expect(proc.usageLimitResetAt).toBeUndefined();
  });
});

describe("AntigravityProcess settings", () => {
  it("reports model families, thinking levels, the plan and the version", async () => {
    const { proc } = await startSession();
    expect(proc.settings).toMatchObject({
      model: "gemini-3.1-pro-low",
      baseModel: "gemini-3.1-pro",
      thoughtLevel: "low",
      thoughtLevels: ["low", "high"],
      tier: { id: "g1-ultra", name: "Google AI Ultra" },
      agentVersion: "1.5.12",
    });
    expect(proc.settings.modelOptions).toEqual([
      { id: "gemini-3.8-flash", name: "Gemini 3.8 Flash", thoughtLevels: ["low", "medium", "high"] },
      { id: "gemini-3.1-pro", name: "Gemini 3.1 Pro", thoughtLevels: ["low", "high"] },
    ]);
  });

  it("switches the model family and the thinking level through config options", async () => {
    const { proc, transport, messages } = await startSession({
      "session/set_config_option": {
        result: {
          configOptions: configOptions("gemini-3.8-flash", "high", ["low", "medium", "high"]),
        },
      },
    });
    await proc.setModel("gemini-3.8-flash");
    expect(transport.written.at(-1)).toMatchObject({
      method: "session/set_config_option",
      params: { configId: "model", value: "gemini-3.8-flash" },
    });
    expect(settingsOf(messages)).toMatchObject({
      model: "gemini-3.8-flash-high",
      baseModel: "gemini-3.8-flash",
      thoughtLevel: "high",
      thoughtLevels: ["low", "medium", "high"],
    });
    await expect(proc.setThoughtLevel("xhigh")).rejects.toThrow("no xhigh");
    await proc.setThoughtLevel("medium");
    expect(transport.written.at(-1)).toMatchObject({
      params: { configId: "thought_level", value: "medium" },
    });
  });

  it("follows config changes the agent reports and passes the start options", async () => {
    const { proc, transport, update, messages } = await startSession(
      {
        "session/set_model": { result: {} },
        "session/set_config_option": {
          result: { configOptions: configOptions("gemini-3.8-flash", "low", ["low", "medium", "high"]) },
        },
      },
      {
        model: "gemini-3.8-flash-high",
        thoughtLevel: "low",
        additionalDirectories: ["/extra"],
      },
    );
    const sent = (method: string) => transport.written.find((m) => m.method === method);
    expect(sent("session/new")?.params).toMatchObject({ additionalDirectories: ["/extra"] });
    expect(sent("session/set_model")?.params).toMatchObject({ modelId: "gemini-3.8-flash-high" });
    expect(proc.settings.model).toBe("gemini-3.8-flash-low");

    update({
      sessionUpdate: "config_option_update",
      configOptions: configOptions("gemini-3.1-pro", "high", ["low", "high"]),
    });
    expect(settingsOf(messages)).toMatchObject({ model: "gemini-3.1-pro-high" });
  });

  it("reports context usage and turn statistics", async () => {
    const { proc, update, endTurn, messages } = await startSession();
    proc.sendInput("hi");
    update({ sessionUpdate: "usage_update", used: 900, size: 1000000 });
    update({ sessionUpdate: "usage_update", used: 1200, size: 1000000 });
    // Held back until the turn ends.
    expect(settingsOf(messages)?.contextUsage).toBeUndefined();
    update({
      sessionUpdate: "tool_call",
      toolCallId: "t1",
      kind: "read",
      name: "read_file",
      status: "in_progress",
      rawInput: { Path: "/workspace/a.txt" },
    });
    endTurn();
    await until(() => results(messages).length > 0, "result");
    expect(results(messages)[0]).toMatchObject({
      subtype: "success",
      inputTokens: 5,
      outputTokens: 2,
      thoughtTokens: 1,
      toolCalls: 1,
      fileEdits: 0,
    });
    expect(results(messages)[0].duration).toBeGreaterThanOrEqual(0);
    expect(settingsOf(messages)?.contextUsage).toEqual({ used: 1200, size: 1000000 });
    expect(
      ofType(messages, "system").filter((m) => m.subtype === "antigravity_settings"),
    ).toHaveLength(1);
  });

  it("emits antigravity_settings immediately on idle usage_update (e.g. post-load)", async () => {
    const { update, messages } = await startSession();
    const beforeCount = ofType(messages, "system").filter(
      (m) => m.subtype === "antigravity_settings",
    ).length;
    update({ sessionUpdate: "usage_update", used: 4200, size: 1000000 });
    const afterSettings = ofType(messages, "system").filter(
      (m) => m.subtype === "antigravity_settings",
    );
    expect(afterSettings.length).toBe(beforeCount + 1);
    const init = ofType(messages, "system").find((message) => message.subtype === "init");
    expect(init?.acpSettings).toBeDefined();
    expect(init?.acpSettings).toEqual(init?.antigravity);
    expect(afterSettings.at(-1)?.acpSettings).toEqual(afterSettings.at(-1)?.antigravity);
    expect(afterSettings.at(-1)?.antigravity?.contextUsage).toEqual({
      used: 4200,
      size: 1000000,
    });
  });

  it("emits context_compaction for manual /compact and auto-compaction drops, and replays stored compactions on load", async () => {
    const { proc, update, endTurn, messages } = await startSession();
    const recorded: Array<{ afterUserTurns: number; trigger?: string; preTokens?: number; postTokens?: number; summary?: string }> = [];
    proc.on("compaction", (record) => recorded.push(record));

    // Seed initial context usage while idle.
    update({ sessionUpdate: "usage_update", used: 60_000, size: 1_000_000 });

    // Manual /compact
    proc.sendInput("/compact focus on tests");
    expect(proc.status).toBe("compacting");
    update({ sessionUpdate: "usage_update", used: 18_000, size: 1_000_000 });
    update({ sessionUpdate: "agent_message_chunk", content: { text: "Compacted summary" } });
    endTurn();
    await until(() => results(messages).length === 1, "manual compact result");

    const manualCard = ofType(messages, "context_compaction")[0];
    expect(manualCard).toMatchObject({
      type: "context_compaction",
      provider: "antigravity",
      trigger: "manual",
      preTokens: 60_000,
      postTokens: 18_000,
      summary: "Compacted summary",
    });
    expect(recorded).toHaveLength(1);
    expect(recorded[0]).toMatchObject({
      afterUserTurns: 1,
      trigger: "manual",
      preTokens: 60_000,
      postTokens: 18_000,
      summary: "Compacted summary",
    });

    // Normal turn with small drop (<10,000) does NOT trigger auto-compaction
    proc.sendInput("small turn");
    update({ sessionUpdate: "usage_update", used: 12_000, size: 1_000_000 });
    endTurn();
    await until(() => results(messages).length === 2, "turn 2");
    expect(ofType(messages, "context_compaction")).toHaveLength(1);

    // Normal turn with >=30% and >=10,000 drop triggers auto-compaction
    update({ sessionUpdate: "usage_update", used: 80_000, size: 1_000_000 });
    proc.sendInput("big turn");
    update({ sessionUpdate: "usage_update", used: 25_000, size: 1_000_000 });
    endTurn();
    await until(() => results(messages).length === 3, "turn 3");
    const autoCard = ofType(messages, "context_compaction")[1];
    expect(autoCard).toMatchObject({
      type: "context_compaction",
      provider: "antigravity",
      trigger: "auto",
      preTokens: 80_000,
      postTokens: 25_000,
    });
    expect(recorded).toHaveLength(2);
    expect(recorded[1]).toMatchObject({ afterUserTurns: 3, trigger: "auto" });

    // Replay stored compactions on session/load
    const loadTransport = new ReplayTransport(loadTrace("trace-load"));
    const loaded = createProcess(loadTransport);
    loaded.proc.start("/workspace", {
      sessionId: "00000000-0000-4000-8000-000000000001",
      compactions: [
        {
          afterUserTurns: 2,
          id: "cmp-replayed",
          timestamp: "2026-11-20T00:00:00Z",
          trigger: "manual",
          preTokens: 50_000,
          postTokens: 15_000,
          summary: "Earlier summary",
        },
      ],
    });
    await loaded.proc.waitUntilReady();
    expect(loaded.proc.status).toBe("idle");
    const replayedCards = ofType(loaded.messages, "context_compaction");
    expect(replayedCards).toHaveLength(1);
    expect(replayedCards[0]).toMatchObject({
      provider: "antigravity",
      id: "cmp-replayed",
      trigger: "manual",
      preTokens: 50_000,
      postTokens: 15_000,
      summary: "Earlier summary",
    });
    // Ensure it appeared after the 2nd user_input and before the 3rd user_input.
    const userIndices = loaded.messages
      .map((m, idx) => (m.type === "user_input" ? idx : -1))
      .filter((idx) => idx >= 0);
    const compactionIndex = loaded.messages.findIndex(
      (m) => m.type === "context_compaction",
    );
    expect(compactionIndex).toBeGreaterThan(userIndices[1]);
    expect(compactionIndex).toBeLessThan(userIndices[2]);
  });
});

describe("AntigravityProcess start mode", () => {
  const withAuto: Json = {
    result: {
      ...(SESSION.result as Json),
      modes: {
        currentModeId: "default",
        availableModes: [{ id: "default" }, { id: "auto" }, { id: "plan" }],
      },
    },
  };

  it("starts a new session in auto, like the agy CLI, when the account has it", async () => {
    const { proc, transport } = await startSession({ "session/new": withAuto });
    expect(proc.permissionMode).toBe("auto");
    expect(transport.written.find((m) => m.method === "session/set_mode")?.params)
      .toMatchObject({ modeId: "auto" });
  });

  it("keeps the mode that was asked for, and default where auto is missing", async () => {
    const asked = await startSession(
      { "session/new": withAuto },
      { permissionMode: "default" },
    );
    expect(asked.proc.permissionMode).toBe("default");
    const without = await startSession();
    expect(without.proc.permissionMode).toBe("default");
    expect(without.transport.written.map((m) => m.method)).not.toContain("session/set_mode");
  });
});

describe("AntigravityProcess bypass mode", () => {
  it("allows every request itself while the agent stays in default", async () => {
    const { proc, transport, update, messages } = await startSession();
    await proc.setPermissionMode("acceptEdits");
    await proc.setPermissionMode("bypassPermissions");
    expect(transport.written.at(-1)).toMatchObject({
      method: "session/set_mode",
      params: { modeId: "default" },
    });
    // The agent's own report of `default` is not the end of bypass.
    update({ sessionUpdate: "current_mode_update", currentModeId: "default" });
    expect(proc.permissionMode).toBe("bypassPermissions");

    proc.sendInput("run it");
    transport.emit("message", {
      jsonrpc: "2.0",
      id: "1",
      method: "session/request_permission",
      params: {
        toolCall: { toolCallId: "t1", kind: "execute", rawInput: { CommandLine: "ls" } },
        options: [
          { optionId: "allow", kind: "allow_once" },
          { optionId: "deny", kind: "reject_once" },
        ],
      },
    });
    expect(transport.written.at(-1)).toEqual({
      jsonrpc: "2.0",
      id: "1",
      result: { outcome: { outcome: "selected", optionId: "allow" } },
    });
    expect(ofType(messages, "permission_request")).toHaveLength(0);

    update({ sessionUpdate: "current_mode_update", currentModeId: "plan" });
    expect(proc.permissionMode).toBe("plan");
  });

  it("does not report an approval the agent offers no option for", async () => {
    const { proc, transport } = await startSession();
    proc.sendInput("run it");
    transport.emit("message", {
      jsonrpc: "2.0",
      id: "1",
      method: "session/request_permission",
      params: {
        toolCall: { toolCallId: "t1", kind: "execute" },
        options: [{ optionId: "deny", kind: "reject_once" }],
      },
    });
    expect(proc.approve("t1")).toBe(false);
    expect(proc.getPendingPermissions()).toHaveLength(1);
  });
});

describe("AntigravityProcess attachments", () => {
  it("allows reading the files of the conversation and still asks for edits", async () => {
    const directory = realpathSync(mkdtempSync(join(tmpdir(), "agy-attachments-")));
    const Path = join(directory, "a.csv");
    writeFileSync(Path, "a");
    try {
      const { proc, transport, messages } = await startSession();
      proc.attachmentDirectory = directory;
      proc.sendInput("read it");
      const ask = (id: string, kind: string, path: string) => transport.emit("message", {
        jsonrpc: "2.0",
        id,
        method: "session/request_permission",
        params: {
          toolCall: { toolCallId: `t${id}`, kind, title: "File", rawInput: { Path: path } },
          options: [
            { optionId: "allow", kind: "allow_once" },
            { optionId: "deny", kind: "reject_once" },
          ],
        },
      });
      ask("1", "read", Path);
      expect(transport.written.at(-1)).toMatchObject({
        id: "1", result: { outcome: { outcome: "selected", optionId: "allow" } },
      });
      expect(ofType(messages, "permission_request")).toHaveLength(0);
      ask("2", "edit", Path);
      ask("3", "read", join(directory, "..", "elsewhere"));
      expect(ofType(messages, "permission_request").map((m) => m.toolUseId)).toEqual(["t2", "t3"]);
    } finally {
      rmSync(directory, { recursive: true, force: true });
    }
  });
});

describe("AntigravityProcess always allow", () => {
  const options = [
    { optionId: "allow", kind: "allow_once" },
    { optionId: "deny", kind: "reject_once" },
  ];
  const ask = (
    transport: ScriptedTransport,
    id: string,
    toolCall: Json,
  ) =>
    transport.emit("message", {
      jsonrpc: "2.0",
      id,
      method: "session/request_permission",
      params: { toolCall, options },
    });
  const run = (toolCallId: string, CommandLine: string): Json => ({
    toolCallId,
    kind: "execute",
    rawInput: { CommandLine },
  });
  // As recorded from agy: `write_file` names its file in three places.
  const edit = (toolCallId: string, path: string): Json => ({
    toolCallId,
    name: "write_file",
    kind: "edit",
    locations: [{ path }],
    rawInput: { Content: "x", Path: path },
    content: [{ type: "diff", path, newText: "x" }],
  });

  it("remembers a command for the session and answers its repeats itself", async () => {
    const { proc, transport, messages } = await startSession();
    proc.sendInput("go");
    ask(transport, "1", run("t1", "npm test"));
    const request = ofType(messages, "permission_request")[0];
    expect(request.input.availableDecisions).toEqual([
      "accept",
      "acceptForSession",
      "decline",
    ]);
    expect(proc.approveAlways("t1")).toBe(true);
    // Antigravity only knows "once"; the session grant lives in the Bridge.
    expect(transport.written.at(-1)).toMatchObject({
      id: "1",
      result: { outcome: { optionId: "allow" } },
    });
    expect(ofType(messages, "tool_result").at(-1)).toMatchObject({
      permissionOutcome: "approved_for_session",
    });

    ask(transport, "2", run("t2", "npm test"));
    expect(transport.written.at(-1)).toMatchObject({
      id: "2",
      result: { outcome: { optionId: "allow" } },
    });
    // Another command still asks.
    ask(transport, "3", run("t3", "rm -rf build"));
    expect(ofType(messages, "permission_request")).toHaveLength(2);
  });

  it("generalizes safe single commands by prefix like agy CLI and keeps unsafe forms exact", async () => {
    expect(extractAntigravityCommandGrantKey("git push origin ios/v1.0.0")).toBe(
      "prefix:git push",
    );
    expect(
      extractAntigravityCommandGrantKey("git push origin android/v1.0.0"),
    ).toBe("prefix:git push");
    expect(
      extractAntigravityCommandGrantKey("git -C /repo/wt add file.ts"),
    ).toBe("prefix:git -C /repo/wt add");
    expect(
      extractAntigravityCommandGrantKey("git -C /repo/other add file.ts"),
    ).toBe("prefix:git -C /repo/other add");
    expect(extractAntigravityCommandGrantKey("dart format lib/a.dart")).toBe(
      "prefix:dart format",
    );
    expect(
      extractAntigravityCommandGrantKey("gh run view 12345 --json jobs"),
    ).toBe("prefix:gh run view");
    expect(
      extractAntigravityCommandGrantKey("gh run rerun 12345 --failed"),
    ).toBe("prefix:gh run rerun");
    expect(
      extractAntigravityCommandGrantKey(
        "node scripts/release/monitor.mjs preflight --sha abc",
      ),
    ).toBe("prefix:node scripts/release/monitor.mjs");
    expect(
      extractAntigravityCommandGrantKey("bash scripts/release/run-checks.sh"),
    ).toBe("prefix:bash scripts/release/run-checks.sh");
    expect(
      extractAntigravityCommandGrantKey("bash -c 'echo hi'"),
    ).toBe("exact:bash -c 'echo hi'");
    expect(
      extractAntigravityCommandGrantKey("git push origin main && rm -rf /"),
    ).toBe("exact:git push origin main && rm -rf /");
    expect(
      extractAntigravityCommandGrantKey("git push $(evil)"),
    ).toBe("exact:git push $(evil)");
    expect(extractAntigravityCommandGrantKey("rm -rf build")).toBe(
      "exact:rm -rf build",
    );
    expect(extractAntigravityCommandGrantKey("sudo git push origin main")).toBe(
      "exact:sudo git push origin main",
    );

    const { proc, transport, messages } = await startSession();
    const emittedGrants: Array<Record<string, unknown>> = [];
    proc.on("permission_grants", (grants) => emittedGrants.push(grants as Record<string, unknown>));

    proc.sendInput("push tags");
    ask(transport, "1", run("t1", "git push origin ios/v1.171.0+321"));
    expect(proc.approveAlways("t1")).toBe(true);
    expect(emittedGrants.at(-1)).toEqual({
      commands: ["prefix:git push"],
    });

    // Another tag push with the same safe prefix is auto-approved.
    ask(transport, "2", run("t2", "git push origin android/v1.171.0+321"));
    expect(transport.written.at(-1)).toMatchObject({
      id: "2",
      result: { outcome: { optionId: "allow" } },
    });
    expect(ofType(messages, "permission_request")).toHaveLength(1);

    // Chained or different subcommands still prompt.
    ask(transport, "3", run("t3", "git push origin main && rm -rf build"));
    ask(transport, "4", run("t4", "git reset --hard HEAD"));
    expect(ofType(messages, "permission_request")).toHaveLength(3);
  });

  it("does not let a session grant cover zsh process substitution or glob qualifiers", async () => {
    const { proc, transport, messages } = await startSession();
    proc.sendInput("show the diff");
    ask(transport, "1", run("t1", "git diff HEAD~1"));
    expect(proc.approveAlways("t1")).toBe(true);

    // zsh runs the embedded commands; each one has to reach the user.
    ask(transport, "2", run("t2", "git diff =(touch /tmp/marker)"));
    ask(transport, "3", run("t3", "git diff *(e:'touch /tmp/marker':)"));
    expect(ofType(messages, "permission_request")).toHaveLength(3);
    expect(transport.written.some((m) => m.id === "2" || m.id === "3")).toBe(false);

    // The plain form is still covered.
    ask(transport, "4", run("t4", "git diff --stat HEAD~2"));
    expect(transport.written.at(-1)).toMatchObject({
      id: "4",
      result: { outcome: { optionId: "allow" } },
    });
    expect(ofType(messages, "permission_request")).toHaveLength(3);
  });

  it("does not let a session grant cover commands that hide shell syntax behind `$` or quoting", async () => {
    const { proc, transport, messages } = await startSession();
    proc.sendInput("show the diff");
    ask(transport, "1", run("t1", "git diff HEAD~1"));
    expect(proc.approveAlways("t1")).toBe(true);
    ask(transport, "2", run("t2", "git -C packages/bridge status"));
    expect(proc.approveAlways("t2")).toBe(true);

    const hidden = [
      // a quote that zsh reads as a literal character inside $[...]
      "git diff $[##'] *(e:\"touch /tmp/marker\":) \\'",
      "git diff $[##'] =(touch /tmp/marker) \\'",
      // the value of a variable used as a pattern
      "git diff $~PWD",
      // one quoted word that names a file in the working directory
      "'git -C packages/bridge' status",
    ];
    hidden.forEach((command, i) => {
      ask(transport, `h${i}`, run(`h${i}`, command));
    });
    expect(
      ofType(messages, "permission_request").map((m) => m.input.command),
    ).toEqual(["git diff HEAD~1", "git -C packages/bridge status", ...hidden]);
    expect(
      transport.written.some((m) => typeof m.id === "string" && m.id.startsWith("h")),
    ).toBe(false);

    // The plain forms are still covered.
    ask(transport, "7", run("t7", "git diff --stat HEAD~2"));
    ask(transport, "8", run("t8", "git -C packages/bridge status --short"));
    expect(transport.written.slice(-2)).toMatchObject([
      { id: "7", result: { outcome: { optionId: "allow" } } },
      { id: "8", result: { outcome: { optionId: "allow" } } },
    ]);
    expect(ofType(messages, "permission_request")).toHaveLength(2 + hidden.length);
  });

  it("restores previously granted commands, edits, and MCP tools on resume", async () => {
    const { proc, transport, messages } = await startSession(
      { "session/load": SESSION },
      {
        sessionId: "conv-grants",
        permissionGrants: {
          allowEdits: true,
          commands: ["prefix:dart format"],
          mcpTools: ["marionette/tap"],
        },
      },
    );
    proc.sendInput("continue");
    ask(transport, "1", run("c1", "dart format apps/mobile/lib/main.dart"));
    ask(transport, "2", edit("e1", "/workspace/lib/main.dart"));
    ask(transport, "3", {
      toolCallId: "m1",
      name: "call_mcp_tool",
      kind: "execute",
      rawInput: { ServerName: "marionette", ToolName: "tap", Arguments: {} },
    });
    expect(ofType(messages, "permission_request")).toHaveLength(0);
    expect(transport.written.slice(-3)).toMatchObject([
      { id: "1", result: { outcome: { optionId: "allow" } } },
      { id: "2", result: { outcome: { optionId: "allow" } } },
      { id: "3", result: { outcome: { optionId: "allow" } } },
    ]);
    // The restored edit grant reaches no further than a new one.
    ask(transport, "4", edit("e2", "/workspace/.git/config"));
    ask(transport, "5", edit("e3", "/home/u/.ssh/authorized_keys"));
    expect(
      ofType(messages, "permission_request").map((m) => m.toolUseId),
    ).toEqual(["e2", "e3"]);
  });

  it("allows later file edits in the working directories once edits were allowed for the session", async () => {
    const { proc, transport, messages } = await startSession(
      {},
      { additionalDirectories: ["/extra/shared"] },
    );
    proc.sendInput("go");
    ask(transport, "1", edit("e1", "/workspace/README.md"));
    ask(transport, "2", edit("e2", "/workspace/src/util.ts"));
    expect(ofType(messages, "permission_request")[0].input.availableDecisions).toEqual([
      "accept",
      "acceptForSession",
      "decline",
    ]);
    expect(proc.approveAlways("e1")).toBe(true);
    // The edit that was already waiting is settled with it.
    expect(proc.getPendingPermissions()).toHaveLength(0);
    ask(transport, "3", edit("e3", "/workspace/new/dir/file.ts"));
    // A directory added to the session is one of its working directories.
    ask(transport, "4", edit("e4", "/extra/shared/notes.md"));
    expect(transport.written.slice(-2)).toMatchObject([
      { id: "3", result: { outcome: { optionId: "allow" } } },
      { id: "4", result: { outcome: { optionId: "allow" } } },
    ]);
    expect(ofType(messages, "permission_request")).toHaveLength(2);
    // Commands are a separate grant.
    ask(transport, "5", run("t1", "ls"));
    expect(ofType(messages, "permission_request")).toHaveLength(3);
  });

  it("keeps asking for edits the session grant does not reach", async () => {
    const { proc, transport, messages } = await startSession();
    const grants: unknown[] = [];
    proc.on("permission_grants", (g) => grants.push(g));
    proc.sendInput("go");
    ask(transport, "1", edit("e1", "/workspace/README.md"));
    expect(proc.approveAlways("e1")).toBe(true);
    expect(grants).toEqual([{ allowEdits: true }]);

    const asked: Array<[string, Json]> = [
      // Outside the working directories.
      ["o1", edit("o1", "/home/u/.ssh/authorized_keys")],
      ["o2", edit("o2", "/home/u/.zshrc")],
      ["o3", edit("o3", "/workspace-other/file.ts")],
      ["o4", edit("o4", "/workspace/../etc/hosts")],
      ["o5", edit("o5", "notes.md")],
      // git's own data, which git and the Bridge's git calls act on.
      ["g1", edit("g1", "/workspace/.git/config")],
      ["g2", edit("g2", "/workspace/.git/hooks/pre-commit")],
      ["g3", edit("g3", "/workspace/sub/.git/config")],
      ["g4", edit("g4", "/workspace/.GIT/config")],
      ["g5", edit("g5", "/workspace/.git")],
      ["g6", edit("g6", "/workspace/HEAD")],
      // No file named, or the places that name it disagree.
      ["n1", { toolCallId: "n1", kind: "edit", title: "File a.txt" }],
      [
        "n2",
        {
          ...edit("n2", "/workspace/a.txt"),
          rawInput: { Content: "x", Path: "/home/u/.zshrc" },
        },
      ],
      [
        "n3",
        {
          ...edit("n3", "/workspace/a.txt"),
          locations: [{ path: "/workspace/a.txt" }, { path: "/workspace/.git/config" }],
        },
      ],
    ];
    for (const [id, toolCall] of asked) {
      const before = ofType(messages, "permission_request").length;
      ask(transport, id, toolCall);
      const requests = ofType(messages, "permission_request");
      expect(requests.length, id).toBe(before + 1);
      // No "for this session" on a request the grant would not cover.
      expect(requests.at(-1)?.input.availableDecisions, id).toEqual(["accept", "decline"]);
      expect(proc.reject(id)).toBe(true);
    }
    // An edit in the project is still answered here.
    ask(transport, "last", edit("e9", "/workspace/src/util.ts"));
    expect(transport.written.at(-1)).toMatchObject({
      id: "last",
      result: { outcome: { optionId: "allow" } },
    });
  });

  it("grants nothing when an edit outside the working directories is allowed for the session", async () => {
    const { proc, transport, messages } = await startSession();
    const grants: unknown[] = [];
    proc.on("permission_grants", (g) => grants.push(g));
    proc.sendInput("go");
    ask(transport, "1", edit("o1", "/home/u/notes.md"));
    // An older app may still send "always": it counts as this one request.
    expect(proc.approveAlways("o1")).toBe(true);
    expect(transport.written.at(-1)).toMatchObject({
      id: "1",
      result: { outcome: { optionId: "allow" } },
    });
    expect(ofType(messages, "tool_result").at(-1)).toMatchObject({
      permissionOutcome: "approved",
    });
    expect(grants).toEqual([]);
    ask(transport, "2", edit("o2", "/home/u/notes.md"));
    ask(transport, "3", edit("e1", "/workspace/README.md"));
    expect(
      ofType(messages, "permission_request").map((m) => m.toolUseId),
    ).toEqual(["o1", "o2", "e1"]);
  });
});

describe("AntigravityProcess MCP tools", () => {
  const options = [
    { optionId: "allow", kind: "allow_once" },
    { optionId: "deny", kind: "reject_once" },
  ];
  // As recorded from agy 1.5.12: an MCP call is `call_mcp_tool`, kind execute.
  const mcpCall = (toolCallId: string, ToolName: string): Json => ({
    toolCallId,
    name: "call_mcp_tool",
    kind: "execute",
    title: `MCP Tool ${ToolName}`,
    rawInput: { ServerName: "dart-mcp", ToolName, Arguments: { command: "listDtdUris" } },
  });
  const ask = (transport: ScriptedTransport, id: string, toolCall: Json) =>
    transport.emit("message", {
      jsonrpc: "2.0",
      id,
      method: "session/request_permission",
      params: { toolCall, options },
    });

  it("shows an MCP call under its server and tool, not as a shell command", async () => {
    const { proc, messages, update } = await startSession();
    proc.sendInput("go");
    update({ sessionUpdate: "tool_call", status: "in_progress", ...mcpCall("m1", "dtd") });
    expect(ofType(messages, "assistant").at(-1)?.message.content).toEqual([
      {
        type: "tool_use",
        id: "m1",
        name: "mcp__dart-mcp__dtd",
        input: { command: "listDtdUris" },
      },
    ]);
    // Arguments also arrive as a JSON string.
    expect(
      describeAcpTool({
        name: "call_mcp_tool",
        kind: "execute",
        rawInput: { ServerName: "marionette", ToolName: "connect", Arguments: '{"uri":"ws://x"}' },
      }),
    ).toEqual({ toolName: "mcp__marionette__connect", input: { uri: "ws://x" } });
  });

  it("remembers an MCP tool for the session whatever its arguments", async () => {
    const { proc, transport, messages } = await startSession();
    proc.sendInput("go");
    ask(transport, "1", mcpCall("m1", "dtd"));
    const request = ofType(messages, "permission_request")[0];
    expect(request.toolName).toBe("mcp__dart-mcp__dtd");
    expect(request.input).toEqual({
      command: "listDtdUris",
      availableDecisions: ["accept", "acceptForSession", "decline"],
    });
    expect(proc.approveAlways("m1")).toBe(true);

    ask(transport, "2", {
      ...mcpCall("m2", "dtd"),
      rawInput: { ServerName: "dart-mcp", ToolName: "dtd", Arguments: { command: "connect" } },
    });
    expect(transport.written.at(-1)).toMatchObject({
      id: "2",
      result: { outcome: { optionId: "allow" } },
    });
    // Another tool of the same server still asks.
    ask(transport, "3", mcpCall("m3", "hot_reload"));
    expect(ofType(messages, "permission_request")).toHaveLength(2);
  });

  describe("the Bridge's session tools", () => {
    const sessionToolServer = {
      name: "sozoro",
      command: "/usr/bin/node",
      args: ["/relay.mjs"],
      env: [{ name: "CCPOCKET_SESSION_TOOLS_TOKEN", value: "t" }],
      toolNames: ["list_sessions", "send_message"],
    };
    // As recorded from agy 1.5.20: a server passed in `session/new` is
    // reported as `mcp_<server>_<tool>`, kind other.
    const ownCall = (toolCallId: string, tool: string, args: Json = {}): Json => ({
      toolCallId,
      name: `mcp_sozoro_${tool}`,
      kind: "other",
      title: `Run mcp_sozoro_${tool}`,
      rawInput: { toolSummary: "Summary", ...(args as Record<string, Json>) },
    });

    it("passes the server when the session starts, and none otherwise", async () => {
      const withTools = await startSession({}, { sessionToolServer });
      expect(
        withTools.transport.written.find((m) => m.method === "session/new")?.params,
      ).toMatchObject({
        mcpServers: [
          {
            name: "sozoro",
            command: "/usr/bin/node",
            args: ["/relay.mjs"],
            env: [{ name: "CCPOCKET_SESSION_TOOLS_TOKEN", value: "t" }],
          },
        ],
      });
      const without = await startSession();
      expect(
        without.transport.written.find((m) => m.method === "session/new")?.params,
      ).toMatchObject({ mcpServers: [] });
    });

    it("approves its own tools without asking the user", async () => {
      const { proc, transport, messages, update } = await startSession(
        {},
        { sessionToolServer },
      );
      proc.sendInput("go");
      const call = ownCall("t1", "send_message", { to: "b", message: "hi" });
      update({ sessionUpdate: "tool_call", status: "in_progress", ...call });
      expect(ofType(messages, "assistant").at(-1)?.message.content).toEqual([
        {
          type: "tool_use",
          id: "t1",
          name: "mcp__sozoro__send_message",
          input: { to: "b", message: "hi" },
        },
      ]);
      ask(transport, "1", call);
      expect(transport.written.at(-1)).toMatchObject({
        id: "1",
        result: { outcome: { outcome: "selected", optionId: "allow" } },
      });
      expect(ofType(messages, "permission_request")).toHaveLength(0);
    });

    it("still asks for a tool the Bridge did not pass", async () => {
      const { proc, transport, messages } = await startSession(
        {},
        { sessionToolServer },
      );
      proc.sendInput("go");
      ask(transport, "1", ownCall("t1", "delete_everything"));
      expect(ofType(messages, "permission_request")).toHaveLength(1);

      // A server of that name from the user's own agy settings is not ours.
      ask(transport, "3", {
        toolCallId: "t3",
        name: "call_mcp_tool",
        kind: "execute",
        title: "MCP Tool send_message",
        rawInput: { ServerName: "sozoro", ToolName: "send_message", Arguments: {} },
      });
      expect(ofType(messages, "permission_request")).toHaveLength(2);

      // Without the server, the same names are not trusted either.
      const plain = await startSession();
      plain.proc.sendInput("go");
      ask(plain.transport, "2", ownCall("t2", "send_message"));
      expect(ofType(plain.messages, "permission_request")).toHaveLength(1);
    });

    it("normalizes both mcp_sozoro_ and legacy mcp_ccpocket_ session tool calls", async () => {
      const sozoroServer = { ...sessionToolServer, name: "sozoro" };
      const { proc, messages, update } = await startSession(
        {},
        { sessionToolServer: sozoroServer },
      );
      proc.sendInput("go");
      update({
        sessionUpdate: "tool_call",
        status: "in_progress",
        toolCallId: "t-new",
        name: "mcp_sozoro_send_message",
        kind: "other",
        title: "Run mcp_sozoro_send_message",
        rawInput: { toolSummary: "Summary", to: "b", message: "new" },
      });
      update({
        sessionUpdate: "tool_call",
        status: "in_progress",
        toolCallId: "t-old",
        name: "mcp_ccpocket_send_message",
        kind: "other",
        title: "Run mcp_ccpocket_send_message",
        rawInput: { toolSummary: "Summary", to: "b", message: "old" },
      });
      const toolUses = ofType(messages, "assistant").flatMap((m) => m.message.content);
      expect(toolUses).toContainEqual({
        type: "tool_use",
        id: "t-new",
        name: "mcp__sozoro__send_message",
        input: { to: "b", message: "new" },
      });
      expect(toolUses).toContainEqual({
        type: "tool_use",
        id: "t-old",
        name: "mcp__ccpocket__send_message",
        input: { to: "b", message: "old" },
      });
    });
  });
});

describe("AntigravityProcess turns that stay open over background work (agy 1.5.15+)", () => {
  const timer = {
    toolCallId: "sched",
    name: "schedule",
    kind: "other",
    title: "Run schedule",
    rawInput: { DurationSeconds: 10, Prompt: "check the build" },
  };

  it("reports a quiet background wait without settling the prompt and clears it on wake", async () => {
    const { proc, messages, update } = await startSession();
    const waits: boolean[] = [];
    proc.on("background_wait_changed", () => waits.push(proc.waitingForBackground));
    vi.useFakeTimers();
    try {
      proc.sendInput("go");
      update({ sessionUpdate: "tool_call", status: "in_progress", ...timer });
      vi.advanceTimersByTime(10_000);
      expect(waits).toEqual([]);
      update({ sessionUpdate: "agent_message_chunk", content: { text: "Scheduled." } });
      update({ sessionUpdate: "usage_update", used: 100, size: 1000 });
      vi.advanceTimersByTime(5_000);
      expect(waits).toEqual([true]);
      const replies = () => ofType(messages, "assistant").flatMap((msg) =>
        msg.message.content.flatMap((c) => (c.type === "text" ? [c.text] : [])),
      );
      expect(replies()).toEqual(["Scheduled."]);
      expect(proc.status).toBe("running");
      expect(proc.isTurnActive).toBe(true);
      expect(results(messages)).toEqual([]);
      update({ sessionUpdate: "tool_call_update", status: "completed", ...timer });
      expect(waits).toEqual([true, false]);
      expect(replies()).toEqual(["Scheduled."]);
      expect(proc.isTurnActive).toBe(true);
    } finally {
      proc.stop();
      vi.useRealTimers();
    }
  });

  it("keeps foreground calls active and clears a command wait on new output or steer", async () => {
    const { proc, update } = await startSession();
    vi.useFakeTimers();
    try {
      proc.sendInput("go");
      const usage = { sessionUpdate: "usage_update", used: 100, size: 1000 };
      update({
        sessionUpdate: "tool_call", toolCallId: "cmd", status: "in_progress",
        name: "run_command", kind: "execute", rawInput: { CommandLine: "sleep 60" },
      });
      update(usage);
      const other = { toolCallId: "read", kind: "read", name: "view_file" };
      update({ sessionUpdate: "tool_call", status: "in_progress", ...other });
      vi.advanceTimersByTime(10_000);
      expect(proc.waitingForBackground).toBe(false);
      update({ sessionUpdate: "tool_call_update", status: "completed", ...other });
      update(usage);
      vi.advanceTimersByTime(5_000);
      expect(proc.waitingForBackground).toBe(true);
      update({ sessionUpdate: "agent_thought_chunk", content: { text: "Checking" } });
      expect(proc.waitingForBackground).toBe(false);
      update(usage);
      vi.advanceTimersByTime(5_000);
      expect(proc.waitingForBackground).toBe(true);
      proc.sendInput("new instructions");
      expect(proc.waitingForBackground).toBe(false);
    } finally {
      proc.stop();
      vi.useRealTimers();
    }
  });

  it("ignores a daemon and cancels a pending wait on interruption", async () => {
    const { proc, update } = await startSession();
    vi.useFakeTimers();
    try {
      proc.sendInput("go");
      const usage = { sessionUpdate: "usage_update", used: 100, size: 1000 };
      update({
        sessionUpdate: "tool_call", toolCallId: "server", status: "in_progress",
        name: "run_command", kind: "execute", rawInput: { IsDaemon: true },
      });
      update(usage);
      vi.advanceTimersByTime(10_000);
      expect(proc.waitingForBackground).toBe(false);
      update({ sessionUpdate: "tool_call", status: "in_progress", ...timer });
      update(usage);
      proc.interrupt();
      vi.advanceTimersByTime(10_000);
      expect(proc.waitingForBackground).toBe(false);
    } finally {
      proc.stop();
      vi.useRealTimers();
    }
  });

  it("lists a timer as background work while its turn goes on, and splits the text around it", async () => {
    const { proc, messages, update, endTurn } = await startSession();
    proc.sendInput("go");
    update({ sessionUpdate: "usage_update", used: 100, size: 1000 });
    update({ sessionUpdate: "tool_call", status: "in_progress", ...timer });
    // Not yet: the model has not been called again since the timer was set.
    expect(ofType(messages, "background_tasks").at(-1)?.tasks ?? []).toEqual([]);
    update({ sessionUpdate: "agent_message_chunk", content: { text: "Timer set." } });
    update({ sessionUpdate: "usage_update", used: 120, size: 1000 });
    expect(ofType(messages, "background_tasks").at(-1)?.tasks).toEqual([
      { taskId: "sched", taskType: "antigravity_timer", description: "Timer: check the build" },
    ]);
    expect(proc.status).toBe("running");

    update({ sessionUpdate: "tool_call_update", status: "completed", ...timer });
    expect(ofType(messages, "background_tasks").at(-1)?.tasks).toEqual([]);
    update({ sessionUpdate: "agent_message_chunk", content: { text: "It rang." } });
    endTurn();
    await until(() => proc.status === "idle", "turn done");

    const texts = ofType(messages, "assistant").flatMap((m) =>
      m.message.content.flatMap((c) => (c.type === "text" ? [c.text] : [])),
    );
    expect(texts).toEqual(["Timer set.", "It rang."]);
    expect(results(messages)).toHaveLength(1);
    expect(proc.expectsFollowUp).toBe(false);
  });

  it("does not list a call the turn is still waiting on", async () => {
    const { proc, messages, update } = await startSession();
    proc.sendInput("go");
    update({ sessionUpdate: "usage_update", used: 100, size: 1000 });
    update({
      sessionUpdate: "tool_call",
      status: "in_progress",
      toolCallId: "c1",
      name: "run_command",
      kind: "execute",
      title: "sleep 5",
      rawInput: { CommandLine: "sleep 5" },
    });
    expect(ofType(messages, "background_tasks").at(-1)?.tasks ?? []).toEqual([]);
  });

  it("does not hold the completion back for a server left running", async () => {
    const { proc, messages, update, endTurn } = await startSession();
    proc.sendInput("start the server");
    update({
      sessionUpdate: "tool_call",
      status: "in_progress",
      toolCallId: "srv",
      name: "run_command",
      kind: "execute",
      title: "npm run dev",
      rawInput: { CommandLine: "npm run dev", IsDaemon: true },
    });
    update({ sessionUpdate: "agent_message_chunk", content: { text: "started" } });
    endTurn();
    await until(() => proc.status === "idle", "turn done");
    expect(proc.expectsFollowUp).toBe(false);
    // Still listed as running.
    expect(ofType(messages, "background_tasks").at(-1)?.tasks).toEqual([
      { taskId: "srv", taskType: "antigravity_terminal", description: "npm run dev" },
    ]);
  });
});

describe("AntigravityProcess with a server left running", () => {
  it("keeps listing it when a later turn is interrupted", async () => {
    const { proc, transport, messages, update, endTurn } = await startSession();
    proc.sendInput("start the server");
    update({
      sessionUpdate: "tool_call",
      status: "in_progress",
      toolCallId: "srv",
      name: "run_command",
      kind: "execute",
      title: "npm run dev",
      rawInput: { CommandLine: "npm run dev", IsDaemon: true },
    });
    endTurn();
    await until(() => proc.status === "idle", "first turn done");

    proc.sendInput("something else");
    proc.interrupt();
    const second = transport.written.filter((m) => m.method === "session/prompt").at(-1);
    transport.emit("message", { jsonrpc: "2.0", id: second?.id, result: { stopReason: "cancelled" } });
    await until(() => proc.status === "idle", "interrupted");
    expect(ofType(messages, "background_tasks").at(-1)?.tasks).toEqual([
      { taskId: "srv", taskType: "antigravity_terminal", description: "npm run dev" },
    ]);
  });
});

describe("AntigravityProcess turns the agent starts itself", () => {
  const timer = {
    toolCallId: "sched",
    name: "schedule",
    kind: "other",
    title: "Run schedule",
    rawInput: { DurationSeconds: 10, Prompt: "check the build" },
  };
  /** A turn that sets a timer and ends, as recorded from agy 1.5.12. */
  const turnWithTimer = async () => {
    const session = await startSession();
    session.proc.sendInput("go");
    session.update({ sessionUpdate: "tool_call", status: "in_progress", ...timer });
    session.update({ sessionUpdate: "agent_message_chunk", content: { text: "waiting" } });
    session.endTurn();
    await until(() => session.proc.status === "idle", "first turn done");
    return session;
  };
  const statuses = (messages: ServerMessage[]) =>
    ofType(messages, "status").map((m) => m.status);

  it("runs again when a timer wakes the agent and ends on the last usage report", async () => {
    const { proc, transport, messages, update } = await turnWithTimer();
    vi.useFakeTimers();
    try {
      expect(proc.expectsFollowUp).toBe(true);
      expect(ofType(messages, "background_tasks").at(-1)?.tasks).toEqual([
        { taskId: "sched", taskType: "antigravity_timer", description: "Timer: check the build" },
      ]);
      // The timer fires: the agent answers seconds later, so run from now.
      update({ sessionUpdate: "tool_call_update", status: "completed", ...timer });
      expect(proc.status).toBe("running");
      expect(proc.expectsFollowUp).toBe(false);
      expect(ofType(messages, "background_tasks").at(-1)?.tasks).toEqual([]);
      expect(ofType(messages, "tool_result").at(-1)).toMatchObject({ toolUseId: "sched" });
      // The call is not announced a second time.
      const toolUses = () =>
        ofType(messages, "assistant").filter((m) =>
          m.message.content.some((c) => c.type === "tool_use"),
        );
      expect(toolUses()).toHaveLength(1);

      update({ sessionUpdate: "usage_update", used: 10, size: 100 });
      update({
        sessionUpdate: "tool_call",
        status: "in_progress",
        toolCallId: "c1",
        name: "run_command",
        kind: "execute",
        rawInput: { CommandLine: "echo woke" },
      });
      expect(proc.status).toBe("running");
      expect(proc.isTurnActive).toBe(true);
      expect(proc.isWaitingForInput).toBe(false);

      transport.emit("message", {
        jsonrpc: "2.0",
        id: "p1",
        method: "session/request_permission",
        params: {
          toolCall: { toolCallId: "c1", kind: "execute", rawInput: { CommandLine: "echo woke" } },
          options: [
            { optionId: "allow", kind: "allow_once" },
            { optionId: "deny", kind: "reject_once" },
          ],
        },
      });
      expect(proc.status).toBe("waiting_approval");
      // Waiting for the user is not the end of the turn.
      vi.advanceTimersByTime(60_000);
      expect(proc.status).toBe("waiting_approval");
      expect(proc.approve("c1")).toBe(true);
      expect(proc.status).toBe("running");

      update({ sessionUpdate: "tool_call_update", status: "completed", toolCallId: "c1" });
      // A usage report followed at once by more work does not end the turn.
      update({ sessionUpdate: "usage_update", used: 20, size: 100 });
      update({ sessionUpdate: "agent_message_chunk", content: { text: "finished" } });
      vi.advanceTimersByTime(60_000);
      expect(proc.status).toBe("running");
      expect(results(messages)).toHaveLength(1);

      update({ sessionUpdate: "usage_update", used: 30, size: 100 });
      vi.advanceTimersByTime(5_000);
      expect(proc.status).toBe("idle");
      expect(results(messages)).toHaveLength(2);
      expect(results(messages)[1]).toMatchObject({
        subtype: "success",
        result: "finished",
        toolCalls: 1,
      });
      expect(statuses(messages).slice(-4)).toEqual([
        "running",
        "waiting_approval",
        "running",
        "idle",
      ]);
    } finally {
      vi.useRealTimers();
    }
  });

  it("ends the turn after a denial, which the agent follows with silence", async () => {
    const { proc, transport, messages, update } = await turnWithTimer();
    vi.useFakeTimers();
    try {
      const call = { toolCallId: "c1", kind: "execute", rawInput: { CommandLine: "echo woke" } };
      update({ sessionUpdate: "tool_call", status: "in_progress", ...call });
      transport.emit("message", {
        jsonrpc: "2.0",
        id: "p1",
        method: "session/request_permission",
        params: {
          toolCall: call,
          options: [
            { optionId: "allow", kind: "allow_once" },
            { optionId: "deny", kind: "reject_once" },
          ],
        },
      });
      expect(proc.reject("c1")).toBe(true);
      // As recorded: the call goes in progress, fails, and nothing follows.
      update({ sessionUpdate: "tool_call_update", status: "in_progress", ...call });
      update({ sessionUpdate: "tool_call_update", status: "failed", ...call });
      expect(proc.status).toBe("running");
      vi.advanceTimersByTime(5_000);
      expect(proc.status).toBe("idle");
      expect(results(messages)).toHaveLength(2);
    } finally {
      vi.useRealTimers();
    }
  });

  it("goes back to idle without a result when the agent never answers", async () => {
    const { proc, messages, update } = await turnWithTimer();
    vi.useFakeTimers();
    try {
      update({ sessionUpdate: "tool_call_update", status: "completed", ...timer });
      expect(proc.status).toBe("running");
      // A usage report alone is not the agent's answer.
      update({ sessionUpdate: "usage_update", used: 10, size: 100 });
      vi.advanceTimersByTime(10_000);
      expect(proc.status).toBe("running");
      vi.advanceTimersByTime(20_000);
      expect(proc.status).toBe("idle");
      expect(results(messages)).toHaveLength(1);
    } finally {
      vi.useRealTimers();
    }
  });

  it("expects a follow-up from a background command only for a while", async () => {
    const session = await startSession();
    const { proc, messages, update, endTurn } = session;
    vi.useFakeTimers();
    try {
      proc.sendInput("go");
      const server = {
        toolCallId: "srv",
        name: "run_command",
        kind: "execute",
        rawInput: { CommandLine: "npm run dev" },
      };
      update({ sessionUpdate: "tool_call", status: "in_progress", ...server });
      // A call that finished within the turn is not background work.
      update({ sessionUpdate: "tool_call", status: "in_progress", toolCallId: "ls", kind: "execute", rawInput: { CommandLine: "ls" } });
      update({ sessionUpdate: "tool_call_update", status: "completed", toolCallId: "ls" });
      endTurn();
      await vi.advanceTimersByTimeAsync(0);
      expect(proc.status).toBe("idle");
      expect(ofType(messages, "background_tasks").at(-1)?.tasks).toEqual([
        { taskId: "srv", taskType: "antigravity_terminal", description: "npm run dev" },
      ]);
      expect(proc.expectsFollowUp).toBe(true);
      const reports = ofType(messages, "background_tasks").length;
      // Still running after five minutes: taken for one that never ends.
      vi.advanceTimersByTime(5 * 60_000);
      expect(proc.expectsFollowUp).toBe(false);
      // Reported again so a held completion is looked at once more.
      expect(ofType(messages, "background_tasks")).toHaveLength(reports + 1);
      expect(ofType(messages, "background_tasks").at(-1)?.tasks).toHaveLength(1);
    } finally {
      vi.useRealTimers();
    }
  });

  it("interrupts a turn no prompt is open for", async () => {
    const { proc, transport, messages, update } = await turnWithTimer();
    update({ sessionUpdate: "agent_thought_chunk", content: { text: "checking" } });
    expect(proc.status).toBe("running");
    proc.interrupt();
    expect(transport.written.at(-1)).toMatchObject({ method: "session/cancel" });
    expect(results(messages).at(-1)).toMatchObject({ subtype: "interrupted" });
    expect(proc.status).toBe("idle");
    expect(proc.isTurnActive).toBe(false);
  });

  it("lets a prompt take over the turn and end it with its answer", async () => {
    const { proc, messages, update, endTurn } = await turnWithTimer();
    vi.useFakeTimers();
    try {
      update({ sessionUpdate: "agent_message_chunk", content: { text: "building" } });
      update({ sessionUpdate: "usage_update", used: 10, size: 100 });
      proc.sendInput("also run the tests");
      vi.advanceTimersByTime(60_000);
      expect(proc.status).toBe("running");
      expect(results(messages)).toHaveLength(1);
    } finally {
      vi.useRealTimers();
    }
    endTurn();
    await until(() => results(messages).length === 2, "prompt answered");
    expect(proc.status).toBe("idle");
  });

  it("ignores the late result of a call it no longer tracks", async () => {
    const { proc, messages, update } = await turnWithTimer();
    // Such as a background command of a turn that was cancelled.
    update({ sessionUpdate: "tool_call_update", status: "completed", toolCallId: "gone" });
    expect(proc.status).toBe("idle");
    expect(ofType(messages, "tool_result").some((m) => m.toolUseId === "gone")).toBe(false);
  });
});

describe("AntigravityProcess questions", () => {
  const schema = {
    type: "object",
    properties: {
      q1: {
        type: "string",
        title: "好きな色は？",
        oneOf: [
          { const: "1", title: "赤" },
          { const: "2", title: "青" },
        ],
      },
      q1_other: { type: "string", title: "Other" },
      q2: {
        type: "array",
        title: "使う道具は？",
        items: { anyOf: [{ const: "a", title: "筆" }, { const: "b", title: "ペン" }] },
      },
    },
  };

  it("maps a form schema to questions and answers back to its values", () => {
    const fields = elicitationFieldsFromSchema(schema);
    expect(fields.map((f) => [f.id, f.type, f.otherId])).toEqual([
      ["q1", "choice", "q1_other"],
      ["q2", "multi", undefined],
    ]);
    expect(
      elicitationContentFromAnswer(
        fields,
        JSON.stringify({ answers: { q1: "青", "使う道具は？": ["筆", "ペン"] } }),
      ),
    ).toEqual({ q1: "2", q2: ["a", "b"] });
    expect(elicitationContentFromAnswer(fields, "紫")).toEqual({ q1_other: "紫" });
  });

  it("shows ask_question as a question form and answers the elicitation", async () => {
    const { proc, transport, update, messages } = await startSession();
    expect(
      transport.written.find((m) => m.method === "initialize")?.params,
    ).toMatchObject({ clientCapabilities: { elicitation: { form: {} } } });
    proc.sendInput("ask me");
    update({
      sessionUpdate: "tool_call",
      toolCallId: "t1",
      kind: "other",
      name: "ask_question",
      status: "in_progress",
      rawInput: {
        questions: [{ question: "好きな色は？", options: ["赤", "青"], is_multi_select: false }],
      },
    });
    transport.emit("message", {
      jsonrpc: "2.0",
      id: "1",
      method: "elicitation/create",
      params: { sessionId: "s1", toolCallId: "t1", mode: "form", requestedSchema: schema },
    });
    expect(proc.status).toBe("waiting_approval");
    const request = ofType(messages, "permission_request")[0];
    expect(request).toMatchObject({ toolUseId: "t1", toolName: "AskUserQuestion" });
    expect((request.input.questions as Json[])[0]).toMatchObject({
      id: "q1",
      question: "好きな色は？",
      options: [{ label: "赤" }, { label: "青" }],
      multiSelect: false,
      isOther: true,
    });
    expect(proc.getPendingPermission()?.toolName).toBe("AskUserQuestion");

    expect(proc.answer("t1", JSON.stringify({ answers: { q1: "赤" } }))).toBe(true);
    expect(transport.written.at(-1)).toEqual({
      jsonrpc: "2.0",
      id: "1",
      result: { action: "accept", content: { q1: "1" } },
    });
    expect(proc.status).toBe("running");
    expect(ofType(messages, "tool_result").at(-1)).toMatchObject({
      toolUseId: "t1",
      permissionOutcome: "answered",
    });
    // The tool's own completion adds no second result.
    update({ sessionUpdate: "tool_call_update", toolCallId: "t1", status: "completed" });
    expect(ofType(messages, "tool_result")).toHaveLength(1);
  });

  it("declines a question on reject and cancels it on interrupt", async () => {
    const { proc, transport } = await startSession();
    proc.sendInput("ask me");
    const ask = (id: string) =>
      transport.emit("message", {
        jsonrpc: "2.0",
        id,
        method: "elicitation/create",
        params: { mode: "form", requestedSchema: schema },
      });
    ask("1");
    expect(proc.reject()).toBe(true);
    expect(transport.written.at(-1)).toMatchObject({ id: "1", result: { action: "decline" } });
    ask("2");
    proc.interrupt();
    expect(transport.written.at(-2)).toMatchObject({ id: "2", result: { action: "cancel" } });
    expect(transport.written.at(-1)).toMatchObject({ method: "session/cancel" });
  });
});

describe("AntigravityProcess plan review", () => {
  const planPath = "/home/u/.gemini/antigravity-cli/brain/s1/plan_add_subtract.md";
  const writePlan = (update: (body: Json) => void) => {
    const call = {
      toolCallId: "p1",
      kind: "edit",
      name: "write_file",
      rawInput: {
        Path: planPath,
        Content: "# Plan\n1. do it",
        ArtifactMetadata: { RequestFeedback: true, UserFacing: true },
      },
      content: [{ type: "diff", path: planPath, newText: "# Plan\n1. do it" }],
    };
    update({ sessionUpdate: "tool_call", status: "in_progress", ...call });
    update({ sessionUpdate: "tool_call_update", status: "completed", ...call });
  };
  const planTurn = async () => {
    const session = await startSession();
    await session.proc.setPermissionMode("acceptEdits");
    await session.proc.setPermissionMode("plan");
    session.proc.sendInput("plan it");
    writePlan(session.update);
    session.endTurn();
    // The plan is read from disk, which takes longer than `until` spins.
    await vi.waitFor(() =>
      expect(ofType(session.messages, "permission_request")).toHaveLength(1),
    );
    return session;
  };

  it("offers the plan for approval, then returns to the earlier mode and proceeds", async () => {
    const { proc, transport, messages } = await planTurn();
    const planReq = ofType(messages, "permission_request")[0];
    expect(planReq).toMatchObject({
      toolName: "ExitPlanMode",
      input: { plan: "# Plan\n1. do it" },
    });
    // Emits an assistant ExitPlanMode tool_use right before permission_request so PlanCard renders.
    const exitPlanAssistant = ofType(messages, "assistant").find((m) =>
      m.message.content.some(
        (c) =>
          c.type === "tool_use" &&
          c.name === "ExitPlanMode" &&
          c.id === planReq.toolUseId,
      ),
    );
    expect(exitPlanAssistant?.message.content).toEqual([
      {
        type: "tool_use",
        id: planReq.toolUseId,
        name: "ExitPlanMode",
        input: { plan: "# Plan\n1. do it" },
      },
    ]);
    expect(messages.indexOf(exitPlanAssistant!)).toBeLessThan(
      messages.indexOf(planReq),
    );
    expect(proc.status).toBe("waiting_approval");
    expect(proc.isWaitingForInput).toBe(false);
    // The document shows under its name, not its path in the agy profile.
    const written = ofType(messages, "assistant")
      .flatMap((m) => m.message.content)
      .find((c) => c.type === "tool_use" && c.name === "FileChange");
    expect(written).toMatchObject({
      input: { changes: [{ path: "plan_add_subtract.md" }] },
    });

    expect(proc.approve()).toBe(true);
    await until(
      () => transport.written.filter((m) => m.method === "session/prompt").length === 2,
      "approval prompt",
    );
    expect(proc.permissionMode).toBe("acceptEdits");
    // The message sent on the user's behalf is shown as theirs.
    expect(ofType(messages, "user_input").at(-1)?.text).toBe(
      "Approved. Proceed with the implementation plan.",
    );
    expect(transport.written.at(-1)?.params).toMatchObject({
      prompt: [{ type: "text", text: "Approved. Proceed with the implementation plan." }],
    });
  });

  it("sends feedback as the next message and stays in plan mode", async () => {
    const { proc, transport, messages } = await planTurn();
    expect(proc.reject(undefined, "テストも書いて")).toBe(true);
    expect(proc.permissionMode).toBe("plan");
    expect(transport.written.at(-1)?.params).toMatchObject({
      prompt: [{ type: "text", text: "テストも書いて" }],
    });
    expect(ofType(messages, "tool_result").at(-1)).toMatchObject({
      permissionOutcome: "rejected",
    });
  });

  it("goes idle when the plan is rejected without feedback", async () => {
    const { proc, transport } = await planTurn();
    expect(proc.reject()).toBe(true);
    expect(proc.status).toBe("idle");
    expect(transport.written.filter((m) => m.method === "session/prompt")).toHaveLength(1);
  });

  it("asks for no review outside plan mode", async () => {
    const { proc, update, endTurn, messages } = await startSession();
    proc.sendInput("write it");
    writePlan(update);
    endTurn();
    await until(() => proc.status === "idle", "idle");
    expect(ofType(messages, "permission_request")).toHaveLength(0);
  });

  it("restores modeBeforePlan passed in start options on plan approval", async () => {
    const { proc, transport, update, endTurn, messages } = await startSession(
      {},
      { permissionMode: "plan", modeBeforePlan: "acceptEdits" },
    );
    expect(proc.permissionMode).toBe("plan");
    expect(proc.currentModeBeforePlan).toBe("acceptEdits");
    proc.sendInput("plan it");
    writePlan(update);
    endTurn();
    await vi.waitFor(() =>
      expect(ofType(messages, "permission_request")).toHaveLength(1),
    );
    expect(proc.approve()).toBe(true);
    await until(
      () => transport.written.filter((m) => m.method === "session/prompt").length === 2,
      "approval prompt",
    );
    expect(proc.permissionMode).toBe("acceptEdits");
  });
});

describe("describeAcpTool", () => {
  it("shows the Orchestrator's hand-off as a plan", () => {
    expect(
      describeAcpTool({
        kind: "other",
        name: "exit_plan_mode",
        title: "Run exit_plan_mode",
        rawInput: { plan: "1. Create a.txt\n2. Verify" },
      }),
    ).toEqual({ toolName: "ExitPlanMode", input: { plan: "1. Create a.txt\n2. Verify" } });
  });

  it("turns the step checklist into a todo list", () => {
    expect(
      describeAcpTool({
        kind: "other",
        name: "update_steps",
        title: "Run update_steps",
        rawInput: {
          steps: [
            { status: "done", title: "Create a.txt" },
            { status: "in_progress", title: "Create b.txt" },
            { status: "pending", title: "Run cat command" },
            { status: "skipped", title: "Commit" },
          ],
        },
      }),
    ).toEqual({
      toolName: "TodoWrite",
      input: {
        todos: [
          { content: "Create a.txt", status: "completed", activeForm: "" },
          { content: "Create b.txt", status: "in_progress", activeForm: "" },
          { content: "Run cat command", status: "pending", activeForm: "" },
          {
            content: "Commit (skipped)",
            status: "completed",
            activeForm: "",
            outcome: "skipped",
          },
        ],
      },
    });
    expect(
      describeAcpTool({ kind: "other", name: "update_steps", rawInput: {} }),
    ).toBeUndefined();
  });

  it("names Antigravity tools the way clients render them", () => {
    expect(
      describeAcpTool({ kind: "read", name: "read_file", rawInput: { Path: "/a/b.txt" } }),
    ).toEqual({ toolName: "Read", input: { file_path: "/a/b.txt" } });
    // Project-relative path, brain/ basename, and StartLine/EndLine -> offset/limit
    expect(
      describeAcpTool(
        {
          kind: "read",
          name: "read_file",
          rawInput: { Path: "/workspace/src/app.ts", StartLine: 10, EndLine: 25 },
        },
        "/workspace",
      ),
    ).toEqual({
      toolName: "Read",
      input: { file_path: "src/app.ts", offset: 10, limit: 16 },
    });
    expect(
      describeAcpTool(
        {
          kind: "read",
          name: "read_file",
          rawInput: {
            Path: "/Users/me/.gemini/antigravity-cli/brain/s1/implementation_plan.md",
          },
        },
        "/workspace",
      ),
    ).toEqual({
      toolName: "Read",
      input: { file_path: "implementation_plan.md" },
    });
    expect(
      describeAcpTool({ kind: "search", name: "search_web", rawInput: { query: "acp" } }),
    ).toEqual({ toolName: "WebSearch", input: { query: "acp" } });
    expect(
      describeAcpTool({
        kind: "search",
        name: "grep_search",
        rawInput: { Query: "add", SearchPath: "/a" },
      }),
    ).toEqual({ toolName: "Grep", input: { pattern: "add", path: "/a" } });
    // Only a web tool is a web search, with or without a path.
    expect(
      describeAcpTool({ kind: "search", name: "find_by_name", rawInput: { Pattern: "*.ts" } }),
    ).toEqual({ toolName: "Grep", input: { pattern: "*.ts" } });
    expect(
      describeAcpTool({
        kind: "other",
        name: "invoke_subagent",
        rawInput: {
          TypeName: "image-generator",
          Role: "Image Generator",
          Prompt: "Red apple icon\nMinimal flat style",
        },
      }),
    ).toEqual({
      toolName: "ImageGeneration",
      input: {
        status: "generating",
        revisedPrompt: "Red apple icon Minimal flat style",
      },
    });
    expect(
      describeAcpTool({
        kind: "other",
        name: "invoke_subagent",
        rawInput: { TypeName: "research", Prompt: "look it up" },
      }),
    ).toBeUndefined();
    expect(describeAcpTool({ kind: "other", name: "browser" })).toBeUndefined();
  });

  it("extracts base64 image blocks into tool_result rawContentBlocks and formats locations with displayPath", async () => {
    const { proc, update, messages } = await startSession();
    proc.sendInput("take screenshot");
    update({
      sessionUpdate: "tool_call",
      toolCallId: "img1",
      kind: "edit",
      name: "edit_file",
      status: "in_progress",
      locations: [{ path: "/workspace/src/ui.dart" }],
    });
    const fileTool = ofType(messages, "assistant")
      .flatMap((m) => m.message.content)
      .find((c) => c.type === "tool_use" && c.id === "img1");
    expect(fileTool).toMatchObject({
      name: "FileChange",
      input: { changes: [{ path: "src/ui.dart" }] },
    });
    update({
      sessionUpdate: "tool_call_update",
      toolCallId: "img1",
      status: "completed",
      content: [
        { type: "content", content: { type: "text", text: "ok" } },
        {
          type: "content",
          content: { type: "image", mimeType: "image/png", data: "AAAA" },
        },
        { type: "image", mimeType: "image/jpeg", data: "BBBB" },
      ],
    });
    const result = ofType(messages, "tool_result").find(
      (m) => m.toolUseId === "img1",
    );
    expect(result?.rawContentBlocks).toEqual([
      {
        type: "image",
        source: { type: "base64", media_type: "image/png", data: "AAAA" },
      },
      {
        type: "image",
        source: { type: "base64", media_type: "image/jpeg", data: "BBBB" },
      },
    ]);
  });
});

describe("extractGeneratedImagePaths", () => {
  it("extracts existing local image paths from markdown, file links, and bare paths once", () => {
    const existing = new Set([
      "/home/u/.gemini/antigravity-cli/brain/s1/apple.jpg",
      "/workspace/assets/star.png",
    ]);
    const text = [
      "- File: [apple.jpg](file:///home/u/.gemini/antigravity-cli/brain/s1/apple.jpg)",
      "![Red apple](/home/u/.gemini/antigravity-cli/brain/s1/apple.jpg)",
      "![Star](assets/star.png)",
      "Missing: /tmp/does-not-exist.png",
    ].join("\n");
    expect(
      extractGeneratedImagePaths(text, "/workspace", (p) => existing.has(p)),
    ).toEqual([
      "/home/u/.gemini/antigravity-cli/brain/s1/apple.jpg",
      "/workspace/assets/star.png",
    ]);
  });
});

describe("AntigravityProcess image-generator subagent", () => {
  const imageGenCall = (toolCallId: string, Prompt: string): Json => ({
    toolCallId,
    name: "invoke_subagent",
    kind: "other",
    title: "Run invoke_subagent",
    rawInput: { TypeName: "image-generator", Role: "Image Generator", Prompt },
  });

  it("resolves in the same turn when agy keeps it open until the image is done (agy 1.5.15+)", async () => {
    const generated = "/home/u/.gemini/antigravity-cli/brain/s1/red_circle.jpg";
    const { proc, messages, update, endTurn } = await startSession(
      {},
      {},
      (p) => p === generated,
    );
    proc.sendInput("赤い丸の画像を作って");
    update({ sessionUpdate: "usage_update", used: 100, size: 1000 });
    update({ sessionUpdate: "tool_call", status: "in_progress", ...imageGenCall("img1", "Red circle") });
    update({ sessionUpdate: "tool_call_update", status: "completed", ...imageGenCall("img1", "Red circle") });
    // The model is called again while the subagent works: the call runs beside the turn.
    update({ sessionUpdate: "usage_update", used: 200, size: 1000 });
    expect(ofType(messages, "background_tasks").at(-1)?.tasks).toEqual([
      {
        taskId: "img1",
        taskType: "antigravity_agent",
        subagentType: "image-generator",
        description: "Red circle",
      },
    ]);
    update({
      sessionUpdate: "agent_message_chunk",
      content: { type: "text", text: `生成しました。\n\n![赤い丸](${generated})` },
    });
    endTurn();
    await until(() => proc.status === "idle", "turn done");

    expect(ofType(messages, "tool_result").find((m) => m.toolUseId === "img1")).toMatchObject({
      toolName: "ImageGeneration",
      content: `status: completed\nrevisedPrompt: Red circle\nsavedPath: ${generated}`,
    });
    expect(ofType(messages, "background_tasks").at(-1)?.tasks).toEqual([]);
    expect(proc.expectsFollowUp).toBe(false);
  });

  it("maps image-generator to ImageGeneration and resolves when the follow-up turn reports the file", async () => {
    const generated = "/home/u/.gemini/antigravity-cli/brain/s1/red_apple.jpg";
    const { proc, messages, update, endTurn } = await startSession(
      {},
      {},
      (p) => p === generated,
    );

    proc.sendInput("赤いリンゴのアイコンを作って");
    update({ sessionUpdate: "tool_call", status: "in_progress", ...imageGenCall("img1", "Simple red apple icon") });
    update({ sessionUpdate: "tool_call_update", status: "completed", ...imageGenCall("img1", "Simple red apple icon") });
    update({
      sessionUpdate: "agent_message_chunk",
      content: { type: "text", text: "生成をリクエストしました。お待ちください。" },
    });
    endTurn();
    await until(() => proc.status === "idle", "first turn done");

    vi.useFakeTimers();
    try {
      // Tool use uses the ImageGeneration card name and stays pending while the subagent runs.
      const toolUse = ofType(messages, "assistant")
        .flatMap((m) => m.message.content)
        .find((c) => c.type === "tool_use" && c.id === "img1");
      expect(toolUse).toEqual({
        type: "tool_use",
        id: "img1",
        name: "ImageGeneration",
        input: { status: "generating", revisedPrompt: "Simple red apple icon" },
      });
      expect(ofType(messages, "tool_result")).toHaveLength(0);
      expect(proc.expectsFollowUp).toBe(true);
      expect(ofType(messages, "background_tasks").at(-1)?.tasks).toEqual([
        {
          taskId: "img1",
          taskType: "antigravity_agent",
          subagentType: "image-generator",
          description: "Simple red apple icon",
        },
      ]);

      // Follow-up self-started turn delivers the generated image path and markdown preview.
      update({
        sessionUpdate: "agent_message_chunk",
        content: {
          type: "text",
          text: `生成しました。\n\n- [red_apple.jpg](file://${generated})\n\n![赤いリンゴ](${generated})`,
        },
      });
      update({ sessionUpdate: "usage_update", used: 12000, size: 1048576 });
      vi.advanceTimersByTime(5000);

      const finalAssistant = ofType(messages, "assistant").at(-1);
      expect(finalAssistant?.omitAssistantImagePaths).toEqual([generated]);

      const imageResult = ofType(messages, "tool_result").find(
        (m) => m.toolUseId === "img1",
      );
      expect(imageResult).toEqual({
        type: "tool_result",
        toolUseId: "img1",
        toolName: "ImageGeneration",
        content: `status: completed\nrevisedPrompt: Simple red apple icon\nsavedPath: ${generated}`,
      });
      expect(ofType(messages, "background_tasks").at(-1)?.tasks).toEqual([]);
      expect(proc.expectsFollowUp).toBe(false);
    } finally {
      vi.useRealTimers();
    }
  });

  it("tracks parallel image-generator calls across separate follow-up turns", async () => {
    const imgA = "/home/u/.gemini/antigravity-cli/brain/s1/a.png";
    const imgB = "/home/u/.gemini/antigravity-cli/brain/s1/b.png";
    const existing = new Set([imgA, imgB]);
    const { proc, messages, update, endTurn } = await startSession(
      {},
      {},
      (p) => existing.has(p),
    );

    proc.sendInput("2枚作って");
    update({ sessionUpdate: "tool_call", status: "in_progress", ...imageGenCall("img1", "Prompt A") });
    update({ sessionUpdate: "tool_call_update", status: "completed", ...imageGenCall("img1", "Prompt A") });
    update({ sessionUpdate: "tool_call", status: "in_progress", ...imageGenCall("img2", "Prompt B") });
    update({ sessionUpdate: "tool_call_update", status: "completed", ...imageGenCall("img2", "Prompt B") });
    endTurn();
    await until(() => proc.status === "idle", "first turn done");

    vi.useFakeTimers();
    try {
      // First image arrives; second stays pending.
      update({ sessionUpdate: "agent_message_chunk", content: { type: "text", text: `1枚目: ${imgA}` } });
      update({ sessionUpdate: "usage_update", used: 100, size: 1000 });
      vi.advanceTimersByTime(5000);

      expect(ofType(messages, "tool_result")).toHaveLength(1);
      expect(ofType(messages, "tool_result")[0]).toMatchObject({
        toolUseId: "img1",
        toolName: "ImageGeneration",
        content: expect.stringContaining(`savedPath: ${imgA}`),
      });
      expect(proc.expectsFollowUp).toBe(true);
      expect(ofType(messages, "background_tasks").at(-1)?.tasks).toHaveLength(1);

      // Second image arrives.
      update({ sessionUpdate: "agent_message_chunk", content: { type: "text", text: `2枚目: ${imgB}` } });
      update({ sessionUpdate: "usage_update", used: 200, size: 1000 });
      vi.advanceTimersByTime(5000);

      expect(ofType(messages, "tool_result")).toHaveLength(2);
      expect(ofType(messages, "tool_result")[1]).toMatchObject({
        toolUseId: "img2",
        toolName: "ImageGeneration",
        content: expect.stringContaining(`savedPath: ${imgB}`),
      });
      expect(proc.expectsFollowUp).toBe(false);
    } finally {
      vi.useRealTimers();
    }
  });

  it("closes a pending image generation as failed when a follow-up reports no image", async () => {
    const { proc, messages, update, endTurn } = await startSession({}, {}, () => false);
    proc.sendInput("作って");
    update({ sessionUpdate: "tool_call", status: "in_progress", ...imageGenCall("img1", "Prompt A") });
    update({ sessionUpdate: "tool_call_update", status: "completed", ...imageGenCall("img1", "Prompt A") });
    endTurn();
    await until(() => proc.status === "idle", "first turn done");

    vi.useFakeTimers();
    try {
      update({
        sessionUpdate: "agent_message_chunk",
        content: { type: "text", text: "申し訳ありません、画像を生成できませんでした。" },
      });
      update({ sessionUpdate: "usage_update", used: 100, size: 1000 });
      vi.advanceTimersByTime(5000);

      expect(ofType(messages, "tool_result")).toEqual([
        {
          type: "tool_result",
          toolUseId: "img1",
          toolName: "ImageGeneration",
          content: "status: failed\nrevisedPrompt: Prompt A",
        },
      ]);
      expect(proc.expectsFollowUp).toBe(false);
    } finally {
      vi.useRealTimers();
    }
  });

  it("replays image-generator calls and resolves their images on session/load", async () => {
    const generated = "/home/u/.gemini/antigravity-cli/brain/s1/replayed.jpg";
    const reference = "/workspace/input.png";
    const transport = new ScriptedTransport({
      initialize: {
        result: {
          agentInfo: { version: "1.5.12" },
          agentCapabilities: { sessionCapabilities: {} },
        },
      },
      "session/set_mode": { result: {} },
    });
    const origWrite = transport.write.bind(transport);
    transport.write = (message: Json) => {
      origWrite(message);
      if (message.method === "session/load") {
        setImmediate(() => {
          const emitUpdate = (update: Json) =>
            transport.emit("message", {
              jsonrpc: "2.0",
              method: "session/update",
              params: { sessionId: "s1", update },
            });
          emitUpdate({ sessionUpdate: "user_message_chunk", content: { type: "text", text: "リンゴを作って" } });
          emitUpdate({ sessionUpdate: "tool_call", status: "completed", ...imageGenCall("img1", `Red apple from ${reference}`) });
          emitUpdate({ sessionUpdate: "agent_message_chunk", content: { type: "text", text: `Using ![input](${reference})` } });
          emitUpdate({
            sessionUpdate: "agent_message_chunk",
            content: { type: "text", text: `\n\n![リンゴ](${generated})` },
          });
          transport.emit("message", { jsonrpc: "2.0", id: message.id, ...SESSION });
        });
      }
    };

    const { proc, messages } = createProcess(transport, LOGIN, (p) => p === generated || p === reference);
    proc.start("/workspace", { sessionId: "s1" });
    await proc.waitUntilReady();
    expect(proc.status).toBe("idle");

    expect(ofType(messages, "assistant").at(-1)?.omitAssistantImagePaths).toEqual([generated]);
    expect(ofType(messages, "tool_result")).toEqual([
      {
        type: "tool_result",
        toolUseId: "img1",
        toolName: "ImageGeneration",
        content: `status: completed\nrevisedPrompt: Red apple from ${reference}\nsavedPath: ${generated}`,
        skipGallery: true,
      },
    ]);
  });

  it("ignores reference images mentioned in the launch turn, paths outside session roots, and timer wakeups", async () => {
    const refInWorkspace = "/workspace/ref_icon.png";
    const outsidePath = "/etc/outside.png";
    const otherSessionBrain = "/home/u/.gemini/antigravity-cli/brain/other/x.png";
    const realGenerated = "/home/u/.gemini/antigravity-cli/brain/s1/final.png";
    const existing = new Set([
      refInWorkspace,
      outsidePath,
      otherSessionBrain,
      realGenerated,
    ]);
    const { proc, messages, update, endTurn } = await startSession(
      {},
      {},
      (p) => existing.has(p),
    );

    // Launch turn mentions an existing reference image AND sets a timer.
    proc.sendInput("ref_icon.png を参考に作って");
    update({ sessionUpdate: "tool_call", status: "in_progress", ...imageGenCall("img1", "From ref") });
    update({ sessionUpdate: "tool_call_update", status: "completed", ...imageGenCall("img1", "From ref") });
    update({
      sessionUpdate: "tool_call",
      status: "in_progress",
      toolCallId: "sched1",
      name: "schedule",
      kind: "other",
      rawInput: { Prompt: "ping" },
    });
    update({
      sessionUpdate: "agent_message_chunk",
      content: { type: "text", text: `[ref_icon.png](file://${refInWorkspace}) を参考に生成中です。` },
    });
    endTurn();
    await until(() => proc.status === "idle", "launch turn done");

    // Reference image in launch turn must NOT resolve img1.
    expect(ofType(messages, "tool_result")).toHaveLength(0);

    vi.useFakeTimers();
    try {
      // Timer fires before image-generator finishes: must NOT mark img1 failed,
      // and paths outside cwd / session brain must be ignored.
      update({ sessionUpdate: "tool_call_update", status: "completed", toolCallId: "sched1" });
      update({
        sessionUpdate: "agent_message_chunk",
        content: { type: "text", text: `タイマー確認中 (${outsidePath}, ${otherSessionBrain})` },
      });
      update({ sessionUpdate: "usage_update", used: 50, size: 1000 });
      vi.advanceTimersByTime(5000);

      expect(
        ofType(messages, "tool_result").some((m) => m.toolUseId === "img1"),
      ).toBe(false);
      expect(proc.expectsFollowUp).toBe(true);

      // Now the real generated image arrives.
      update({
        sessionUpdate: "agent_message_chunk",
        content: { type: "text", text: `完成: ${realGenerated}` },
      });
      update({ sessionUpdate: "usage_update", used: 80, size: 1000 });
      vi.advanceTimersByTime(5000);

      expect(
        ofType(messages, "tool_result").find((m) => m.toolUseId === "img1"),
      ).toEqual({
        type: "tool_result",
        toolUseId: "img1",
        toolName: "ImageGeneration",
        content: `status: completed\nrevisedPrompt: From ref\nsavedPath: ${realGenerated}`,
      });
    } finally {
      vi.useRealTimers();
    }
  });

  it("clears pending image generation on permission denial and unexpected process exit", async () => {
    const { proc, transport, messages, update, endTurn } = await startSession();
    proc.sendInput("作って");
    update({ sessionUpdate: "tool_call", status: "in_progress", ...imageGenCall("img_denied", "Denied prompt") });
    transport.emit("message", {
      jsonrpc: "2.0",
      id: "perm1",
      method: "session/request_permission",
      params: {
        toolCall: imageGenCall("img_denied", "Denied prompt"),
        options: [
          { optionId: "allow", kind: "allow_once" },
          { optionId: "deny", kind: "reject_once" },
        ],
      },
    });
    expect(proc.reject("img_denied")).toBe(true);
    expect(ofType(messages, "tool_result").at(-1)).toEqual({
      type: "tool_result",
      toolUseId: "img_denied",
      content: "Rejected",
      permissionOutcome: "rejected",
      toolName: "ImageGeneration",
    });
    endTurn();
    await until(() => proc.status === "idle", "turn 1 done");

    // Launch another image generation, go idle, then crash the process.
    proc.sendInput("もう一度");
    update({ sessionUpdate: "tool_call", status: "in_progress", ...imageGenCall("img_crash", "Crash prompt") });
    update({ sessionUpdate: "tool_call_update", status: "completed", ...imageGenCall("img_crash", "Crash prompt") });
    endTurn();
    await until(() => proc.status === "idle", "turn 2 done");
    expect(ofType(messages, "background_tasks").at(-1)?.tasks).toHaveLength(1);

    transport.emit("exit", 1);
    expect(
      ofType(messages, "tool_result").find((m) => m.toolUseId === "img_crash"),
    ).toEqual({
      type: "tool_result",
      toolUseId: "img_crash",
      toolName: "ImageGeneration",
      content: "status: failed\nrevisedPrompt: Crash prompt",
    });
    expect(ofType(messages, "background_tasks").at(-1)?.tasks).toEqual([]);
    expect(proc.expectsFollowUp).toBe(false);
  });

  it("does not enter a phantom self-turn on trailing updates before any prompt is sent", async () => {
    const { proc, update } = await startSession({ sessionId: "conv-resumed" });
    expect(proc.status).toBe("idle");
    update({
      sessionUpdate: "tool_call_update",
      status: "in_progress",
      toolCallId: "stale-call",
      kind: "execute",
      title: "stale",
    });
    update({
      sessionUpdate: "agent_thought_chunk",
      content: { text: "trailing replay thought" },
    });
    expect(proc.status).toBe("idle");
    expect(proc.isTurnActive).toBe(false);
  });

  it("flushes buffered assistant output before a newly sent prompt", async () => {
    const { proc, messages, update } = await startSession();
    proc.sendInput("first");
    update({
      sessionUpdate: "agent_thought_chunk",
      content: { text: "prior thinking" },
    });
    update({
      sessionUpdate: "agent_message_chunk",
      content: { text: "prior partial reply" },
    });

    // Flushing before recording the next user turn keeps prior output ahead of it.
    proc.flushPendingOutput();
    const assistantsAfterFlush = ofType(messages, "assistant");
    expect(assistantsAfterFlush).toHaveLength(1);
    expect(assistantsAfterFlush[0].message.content).toEqual([
      { type: "thinking", thinking: "prior thinking" },
      { type: "text", text: "prior partial reply" },
    ]);

    // A second flush / next prompt does not re-emit the already flushed content.
    proc.sendInput("second");
    expect(ofType(messages, "assistant")).toHaveLength(1);
  });
});

describe("AntigravityProcess image-generator subagent reports", () => {
  const imageGenCall = (toolCallId: string, Role: string, Prompt: string): Json => ({
    toolCallId,
    name: "invoke_subagent",
    kind: "other",
    title: "Run invoke_subagent",
    rawInput: { TypeName: "image-generator", Role, Prompt },
  });

  /** A profile directory laid out the way `agy` keeps session `s1`. */
  function profile() {
    const root = mkdtempSync(join(tmpdir(), "agy-subagents-"));
    const appDataDir = join(root, ".gemini", "antigravity-cli");
    const brain = join(appDataDir, "brain", "s1");
    const system = join(brain, ".system_generated");
    mkdirSync(join(system, "subagents"), { recursive: true });
    mkdirSync(join(system, "messages"), { recursive: true });
    let seq = 0;
    return {
      appDataDir,
      cleanup: () => rmSync(root, { recursive: true, force: true }),
      image(name: string): string {
        const path = join(brain, name);
        writeFileSync(path, "jpg");
        return path;
      },
      subagent(
        conversationId: string,
        role: string,
        typeName = "image-generator",
        writtenAt?: number,
      ) {
        const path = join(system, "subagents", `${conversationId}.json`);
        writeFileSync(
          path,
          JSON.stringify({
            conversationId,
            subagentDescriptor: { typeName, role },
            state: "SUBAGENT_STATE_ALIVE",
          }),
        );
        if (writtenAt !== undefined) utimesSync(path, writtenAt, writtenAt);
      },
      /** A subagent file caught half written. */
      partialSubagent(conversationId: string) {
        writeFileSync(join(system, "subagents", `${conversationId}.json`), '{"conversa');
      },
      report(sender: string, content: string) {
        seq++;
        writeFileSync(
          join(system, "messages", `message-000${seq}.json`),
          JSON.stringify({
            id: `message-000${seq}`,
            recipient: "s1",
            sender,
            timestamp: `2026-11-28T03:40:0${seq}Z`,
            content,
          }),
        );
        // An index `agy` keeps beside the messages.
        writeFileSync(join(system, "messages", "read.json"), "{}");
      },
    };
  }

  const tasksOf = (messages: ServerMessage[]) =>
    ofType(messages, "background_tasks")
      .at(-1)
      ?.tasks.map((task) => task.taskId);

  it("closes each call when its subagent reports, though the agent never names a file", async () => {
    const files = profile();
    vi.useFakeTimers({ toFake: ["setInterval", "clearInterval"] });
    try {
      const { proc, messages, update } = await startSession(
        {},
        {},
        undefined,
        files.appDataDir,
      );
      proc.sendInput("2枚作って");
      update({ sessionUpdate: "usage_update", used: 100, size: 1000 });
      for (const [id, role] of [["img1", "C01 Generator"], ["img2", "C02 Generator"]]) {
        update({ sessionUpdate: "tool_call", status: "in_progress", ...imageGenCall(id, role, id) });
        update({ sessionUpdate: "tool_call_update", status: "completed", ...imageGenCall(id, role, id) });
      }
      update({ sessionUpdate: "usage_update", used: 200, size: 1000 });
      expect(tasksOf(messages)).toEqual(["img1", "img2"]);

      // The files do not come in the order of the calls.
      files.subagent("conversation-c02", "C02 Generator");
      files.subagent("conversation-c01", "C01 Generator");
      const second = files.image("scene_c02.jpg");
      files.report(
        "conversation-c02",
        `Final image: \`${second}\`\nCould not do: save it to \`/workspace/scene_c02.png\`.\nEarlier attempt: \`${files.image("scene_c02_attempt1.jpg")}\``,
      );
      vi.advanceTimersByTime(2000);

      expect(ofType(messages, "tool_result")).toEqual([
        {
          type: "tool_result",
          toolUseId: "img2",
          toolName: "ImageGeneration",
          content: `status: completed\nrevisedPrompt: img2\nsavedPath: ${second}`,
        },
      ]);
      expect(tasksOf(messages)).toEqual(["img1"]);

      // The agent reads the report and carries on without a word about it.
      update({ sessionUpdate: "tool_call", status: "in_progress", toolCallId: "r1", kind: "read", title: "Read" });
      update({ sessionUpdate: "tool_call_update", status: "completed", toolCallId: "r1" });
      update({ sessionUpdate: "usage_update", used: 300, size: 1000 });
      expect(tasksOf(messages)).toEqual(["img1"]);

      const first = files.image("scene_c01.jpg");
      files.report("conversation-c01", `${first}\nAll requested elements were generated.`);
      vi.advanceTimersByTime(2000);

      expect(ofType(messages, "tool_result").find((m) => m.toolUseId === "img1")).toMatchObject({
        toolName: "ImageGeneration",
        content: `status: completed\nrevisedPrompt: img1\nsavedPath: ${first}`,
      });
      expect(tasksOf(messages)).toEqual([]);
      proc.stop();
    } finally {
      vi.useRealTimers();
      files.cleanup();
    }
  });

  it("closes a call as failed when its subagent reports no image", async () => {
    const files = profile();
    vi.useFakeTimers({ toFake: ["setInterval", "clearInterval"] });
    try {
      // Left by an earlier call of this session: not this call's subagent.
      files.subagent("conversation-old", "Image Generator");
      files.report("conversation-old", files.image("old.jpg"));
      const { proc, messages, update } = await startSession(
        {},
        {},
        undefined,
        files.appDataDir,
      );
      proc.sendInput("作って");
      update({ sessionUpdate: "tool_call", status: "in_progress", ...imageGenCall("img1", "Image Generator", "Apple") });
      update({ sessionUpdate: "tool_call_update", status: "completed", ...imageGenCall("img1", "Image Generator", "Apple") });
      update({ sessionUpdate: "usage_update", used: 200, size: 1000 });
      vi.advanceTimersByTime(2000);
      expect(ofType(messages, "tool_result")).toHaveLength(0);

      // A subagent of another kind says nothing about the image.
      files.subagent("conversation-research", "Image Generator", "research");
      files.report("conversation-research", files.image("chart.jpg"));
      vi.advanceTimersByTime(2000);
      expect(ofType(messages, "tool_result")).toHaveLength(0);

      files.subagent("conversation-new", "Image Generator");
      files.report("conversation-new", "The image model refused the request.");
      vi.advanceTimersByTime(2000);

      expect(ofType(messages, "tool_result")).toEqual([
        {
          type: "tool_result",
          toolUseId: "img1",
          toolName: "ImageGeneration",
          content: "status: failed\nrevisedPrompt: Apple",
        },
      ]);
      expect(tasksOf(messages)).toEqual([]);
      proc.stop();
    } finally {
      vi.useRealTimers();
      files.cleanup();
    }
  });

  it("gives calls with the same role to subagents in the order they started, and keeps the agent's words out of it", async () => {
    const files = profile();
    vi.useFakeTimers({ toFake: ["setInterval", "clearInterval"] });
    try {
      const { proc, messages, update } = await startSession(
        {},
        {},
        undefined,
        files.appDataDir,
      );
      proc.sendInput("2枚作って");
      update({ sessionUpdate: "usage_update", used: 100, size: 1000 });
      for (const id of ["img1", "img2"]) {
        update({ sessionUpdate: "tool_call", status: "in_progress", ...imageGenCall(id, "Image Generator", id) });
        update({ sessionUpdate: "tool_call_update", status: "completed", ...imageGenCall(id, "Image Generator", id) });
      }
      update({ sessionUpdate: "usage_update", used: 200, size: 1000 });

      // By name the second call's subagent sorts first; by time it is second.
      files.subagent("conversation-aaa", "Image Generator", "image-generator", 2000);
      files.subagent("conversation-zzz", "Image Generator", "image-generator", 1000);
      const second = files.image("second.jpg");
      files.report("conversation-aaa", second);
      vi.advanceTimersByTime(2000);
      expect(ofType(messages, "tool_result").map((m) => m.toolUseId)).toEqual(["img2"]);

      // The agent mentions the image it has: that is not the other call's.
      update({
        sessionUpdate: "agent_message_chunk",
        content: { type: "text", text: `2枚目ができました: ${second}` },
      });
      update({ sessionUpdate: "tool_call", status: "in_progress", toolCallId: "r1", kind: "read", title: "Read" });
      expect(ofType(messages, "tool_result").map((m) => m.toolUseId)).toEqual(["img2"]);

      const first = files.image("first.jpg");
      files.report("conversation-zzz", first);
      vi.advanceTimersByTime(2000);
      expect(ofType(messages, "tool_result").find((m) => m.toolUseId === "img1")).toMatchObject({
        content: `status: completed\nrevisedPrompt: img1\nsavedPath: ${first}`,
      });
      expect(tasksOf(messages)).toEqual([]);
      proc.stop();
    } finally {
      vi.useRealTimers();
      files.cleanup();
    }
  });

  it("keeps a report until its subagent's file can be read", async () => {
    const files = profile();
    vi.useFakeTimers({ toFake: ["setInterval", "clearInterval"] });
    try {
      const { proc, messages, update } = await startSession(
        {},
        {},
        undefined,
        files.appDataDir,
      );
      proc.sendInput("作って");
      update({ sessionUpdate: "tool_call", status: "in_progress", ...imageGenCall("img1", "Image Generator", "Apple") });
      update({ sessionUpdate: "tool_call_update", status: "completed", ...imageGenCall("img1", "Image Generator", "Apple") });
      update({ sessionUpdate: "usage_update", used: 200, size: 1000 });

      const apple = files.image("apple.jpg");
      files.partialSubagent("conversation-new");
      files.report("conversation-new", apple);
      vi.advanceTimersByTime(2000);
      expect(ofType(messages, "tool_result")).toHaveLength(0);

      files.subagent("conversation-new", "Image Generator");
      vi.advanceTimersByTime(2000);
      expect(ofType(messages, "tool_result")).toMatchObject([
        { toolUseId: "img1", content: `status: completed\nrevisedPrompt: Apple\nsavedPath: ${apple}` },
      ]);
      proc.stop();
    } finally {
      vi.useRealTimers();
      files.cleanup();
    }
  });
});

describe("fileChangesFromContent multi-hunk consolidation (agy 1.5.22+)", () => {
  it("merges multiple diff blocks for the same file into a single FileChange with one header", () => {
    const changes = fileChangesFromContent(
      [
        {
          type: "diff",
          path: "/workspace/src/app.ts",
          oldText: "const a = 1;",
          newText: "const a = 2;",
        },
        {
          type: "diff",
          path: "/workspace/src/app.ts",
          oldText: "const b = 10;",
          newText: "const b = 20;",
        },
      ],
      "/workspace",
    );

    expect(changes).toHaveLength(1);
    expect(changes[0]).toEqual({
      path: "/workspace/src/app.ts",
      kind: "update",
      diff: [
        "--- a/src/app.ts",
        "+++ b/src/app.ts",
        "@@ -1,1 +1,1 @@",
        "-const a = 1;",
        "+const a = 2;",
        "@@ -1,1 +1,1 @@",
        "-const b = 10;",
        "+const b = 20;",
      ].join("\n"),
    });
  });

  it("keeps different files separate while consolidating repeated blocks per file in order", () => {
    const changes = fileChangesFromContent(
      [
        { type: "diff", path: "/workspace/a.ts", oldText: "x", newText: "y" },
        { type: "diff", path: "/workspace/b.ts", oldText: null, newText: "new file" },
        { type: "diff", path: "/workspace/a.ts", oldText: "m", newText: "n" },
      ],
      "/workspace",
    );

    expect(changes).toHaveLength(2);
    expect(changes[0].path).toBe("/workspace/a.ts");
    expect(changes[0].kind).toBe("update");
    expect(changes[0].diff.match(/^--- /gm)).toHaveLength(1);
    expect(changes[0].diff).toContain("-x\n+y");
    expect(changes[0].diff).toContain("-m\n+n");
    expect(changes[1]).toEqual({
      path: "/workspace/b.ts",
      kind: "add",
      diff: "--- /dev/null\n+++ b/b.ts\n@@ -0,0 +1,1 @@\n+new file",
    });
  });

  it("skips empty unchanged hunks when another hunk for the same file has changes", () => {
    const changes = fileChangesFromContent(
      [
        { type: "diff", path: "/workspace/a.ts", oldText: "same", newText: "same" },
        { type: "diff", path: "/workspace/a.ts", oldText: "old", newText: "new" },
      ],
      "/workspace",
    );

    expect(changes).toHaveLength(1);
    expect(changes[0].diff).not.toContain("@@ -0,0 +0,0 @@");
    expect(changes[0].diff).toContain("-old\n+new");
  });

  it("consolidates multi-hunk edit_file diffs on permission_request and completion tool_result", async () => {
    const { proc, transport, update, messages } = await startSession();
    proc.sendInput("edit foo.ts in two places");

    const multiHunkContent = [
      { type: "diff", path: "/workspace/foo.ts", oldText: "alpha", newText: "ALPHA" },
      { type: "diff", path: "/workspace/foo.ts", oldText: "omega", newText: "OMEGA" },
    ];
    update({
      sessionUpdate: "tool_call",
      toolCallId: "edit-1",
      kind: "edit",
      name: "edit_file",
      status: "in_progress",
      content: multiHunkContent,
    });
    transport.emit("message", {
      jsonrpc: "2.0",
      id: "perm-edit-1",
      method: "session/request_permission",
      params: {
        toolCall: {
          toolCallId: "edit-1",
          kind: "edit",
          name: "edit_file",
          content: multiHunkContent,
        },
        options: [
          { optionId: "allow", kind: "allow_once" },
          { optionId: "deny", kind: "reject_once" },
        ],
      },
    });

    const req = ofType(messages, "permission_request")[0];
    const reqChanges = req.input.changes as Array<{ path: string; kind: string; diff: string }>;
    expect(reqChanges).toHaveLength(1);
    expect(reqChanges[0].path).toBe("/workspace/foo.ts");
    expect(reqChanges[0].diff.match(/^--- /gm)).toHaveLength(1);
    expect(reqChanges[0].diff).toContain("-alpha\n+ALPHA");
    expect(reqChanges[0].diff).toContain("-omega\n+OMEGA");

    expect(proc.approve("edit-1")).toBe(true);
    update({
      sessionUpdate: "tool_call_update",
      toolCallId: "edit-1",
      kind: "edit",
      status: "completed",
      content: multiHunkContent,
    });

    const completedResult = ofType(messages, "tool_result").find(
      (m) => m.toolUseId === "edit-1" && m.permissionOutcome === undefined,
    );
    expect(completedResult?.content.match(/^--- /gm)).toHaveLength(1);
    expect(completedResult?.content).toContain("-alpha\n+ALPHA");
    expect(completedResult?.content).toContain("-omega\n+OMEGA");
    proc.stop();
  });
});

describe("AntigravityProcess autoReview metadata (agy 1.5.25+)", () => {
  it("extracts autoReview metadata and preserves unknown fields and triggers", () => {
    expect(
      extractAutoReviewMetadata({
        antigravity: {
          autoReview: {
            decision: "escalated",
            mode: "accept-edits",
            trigger: { type: "default_fallback" },
          },
        },
      }),
    ).toEqual({
      decision: "escalated",
      mode: "accept-edits",
      trigger: { type: "default_fallback" },
    });

    expect(
      extractAutoReviewMetadata({
        antigravity: {
          autoReview: {
            decision: "escalated",
            mode: "auto",
            reason: "outside workspace",
            trigger: { type: "policy_rule", rule: "rm -rf", reason: "destructive", extra: 42 },
            customFlag: true,
          },
        },
      }),
    ).toEqual({
      decision: "escalated",
      mode: "auto",
      reason: "outside workspace",
      trigger: { type: "policy_rule", rule: "rm -rf", reason: "destructive", extra: 42 },
      customFlag: true,
    });

    expect(extractAutoReviewMetadata(undefined)).toBeUndefined();
    expect(extractAutoReviewMetadata({ antigravity: { autoReview: true } })).toBeUndefined();
    expect(extractAutoReviewMetadata({ antigravity: { autoReview: {} } })).toBeUndefined();
  });

  it("detects autoReview capability in initialize and propagates metadata from params._meta, toolCall._meta, and tool_call_update._meta", async () => {
    const { proc, transport, update, messages } = await startSession({
      initialize: {
        result: {
          protocolVersion: 1,
          agentInfo: { name: "Antigravity ACP Server", version: "1.5.26" },
          agentCapabilities: {
            sessionCapabilities: { fork: {}, load: {}, list: {} },
            _meta: { antigravity: { autoReview: true } },
          },
        },
      },
    });
    expect(proc.supportsAutoReview).toBe(true);
    proc.sendInput("run commands");

    // 1. params._meta takes precedence over toolCall._meta and tool_call_update._meta
    update({
      sessionUpdate: "tool_call",
      toolCallId: "cmd-1",
      kind: "execute",
      rawInput: { CommandLine: "git push" },
      status: "in_progress",
    });
    update({
      sessionUpdate: "tool_call_update",
      toolCallId: "cmd-1",
      status: "pending",
      _meta: {
        antigravity: {
          autoReview: {
            decision: "escalated",
            mode: "accept-edits",
            trigger: { type: "from_update" },
          },
        },
      },
    });
    transport.emit("message", {
      jsonrpc: "2.0",
      id: "perm-1",
      method: "session/request_permission",
      params: {
        _meta: {
          antigravity: {
            autoReview: {
              decision: "escalated",
              mode: "accept-edits",
              trigger: { type: "default_fallback" },
            },
          },
        },
        toolCall: {
          toolCallId: "cmd-1",
          kind: "execute",
          rawInput: { CommandLine: "git push" },
          _meta: {
            antigravity: {
              autoReview: {
                decision: "escalated",
                mode: "accept-edits",
                trigger: { type: "from_tool_call" },
              },
            },
          },
        },
        options: [
          { optionId: "allow", kind: "allow_once" },
          { optionId: "deny", kind: "reject_once" },
        ],
      },
    });

    const req1 = ofType(messages, "permission_request")[0];
    expect(req1.autoReview).toEqual({
      decision: "escalated",
      mode: "accept-edits",
      trigger: { type: "default_fallback" },
    });
    expect(proc.getPendingPermission("cmd-1")?.autoReview).toEqual(req1.autoReview);
    expect(proc.approve("cmd-1")).toBe(true);

    // 2. Fallback to toolCall._meta when params._meta is absent
    transport.emit("message", {
      jsonrpc: "2.0",
      id: "perm-2",
      method: "session/request_permission",
      params: {
        toolCall: {
          toolCallId: "cmd-2",
          kind: "execute",
          rawInput: { CommandLine: "rm -rf build" },
          _meta: {
            antigravity: {
              autoReview: {
                decision: "escalated",
                mode: "auto",
                trigger: { type: "risk_classifier", reason: "destructive command" },
              },
            },
          },
        },
        options: [
          { optionId: "allow", kind: "allow_once" },
          { optionId: "deny", kind: "reject_once" },
        ],
      },
    });
    const req2 = ofType(messages, "permission_request")[1];
    expect(req2.autoReview).toEqual({
      decision: "escalated",
      mode: "auto",
      trigger: { type: "risk_classifier", reason: "destructive command" },
    });
    expect(proc.approve("cmd-2")).toBe(true);

    // 3. Fallback to tool_call_update._meta when neither params._meta nor toolCall._meta has it
    update({
      sessionUpdate: "tool_call",
      toolCallId: "cmd-3",
      kind: "execute",
      rawInput: { CommandLine: "curl https://example.com" },
      status: "in_progress",
    });
    update({
      sessionUpdate: "tool_call_update",
      toolCallId: "cmd-3",
      status: "pending",
      _meta: {
        antigravity: {
          autoReview: {
            decision: "escalated",
            mode: "auto",
            trigger: { type: "network_access", rule: "deny_external" },
          },
        },
      },
    });
    transport.emit("message", {
      jsonrpc: "2.0",
      id: "perm-3",
      method: "session/request_permission",
      params: {
        toolCall: {
          toolCallId: "cmd-3",
          kind: "execute",
          rawInput: { CommandLine: "curl https://example.com" },
        },
        options: [
          { optionId: "allow", kind: "allow_once" },
          { optionId: "deny", kind: "reject_once" },
        ],
      },
    });
    const req3 = ofType(messages, "permission_request")[2];
    expect(req3.autoReview).toEqual({
      decision: "escalated",
      mode: "auto",
      trigger: { type: "network_access", rule: "deny_external" },
    });
    expect(proc.getPendingPermissions()[0]?.autoReview).toEqual(req3.autoReview);
    expect(proc.approve("cmd-3")).toBe(true);

    // 4. Omitted when no autoReview metadata is present
    transport.emit("message", {
      jsonrpc: "2.0",
      id: "perm-4",
      method: "session/request_permission",
      params: {
        toolCall: {
          toolCallId: "cmd-4",
          kind: "execute",
          rawInput: { CommandLine: "ls" },
        },
        options: [
          { optionId: "allow", kind: "allow_once" },
          { optionId: "deny", kind: "reject_once" },
        ],
      },
    });
    const req4 = ofType(messages, "permission_request")[3];
    expect("autoReview" in req4).toBe(false);
    expect(proc.getPendingPermission("cmd-4")?.autoReview).toBeUndefined();
    proc.stop();
  });
});

describe("AntigravityProcess session/fork (agy 1.5.23+)", () => {
  it("detects sessionCapabilities.fork and forks from the tail without mutating the source session", async () => {
    const { proc, transport } = await startSession({
      initialize: {
        result: {
          protocolVersion: 1,
          agentInfo: { name: "Antigravity ACP Server", version: "1.5.26" },
          agentCapabilities: {
            sessionCapabilities: { fork: {}, load: {}, list: {} },
          },
        },
      },
      "session/fork": {
        result: {
          sessionId: "forked-session-1",
          models: {
            currentModelId: "gemini-3.8-flash-high",
            availableModels: [
              { modelId: "gemini-3.8-flash-high", name: "Gemini 3.8 Flash (High)" },
            ],
          },
          modes: {
            currentModeId: "default",
            availableModes: [{ id: "default" }, { id: "accept-edits" }],
          },
          configOptions: [],
          _meta: { antigravity: { tier: { name: "Google AI Ultra" } } },
        },
      },
      "session/close": { result: {} },
    });

    expect(proc.supportsFork).toBe(true);
    expect(proc.settings.supportsFork).toBe(true);
    const originalId = proc.sessionId;
    const forked = await proc.forkSession();

    expect(forked.sessionId).toBe("forked-session-1");
    expect(forked.state.model).toBe("gemini-3.8-flash-high");
    expect(forked.state.permissionMode).toBe("default");
    expect(forked.state.tier).toEqual({ name: "Google AI Ultra" });
    // Source session keeps its original session ID and state.
    expect(proc.sessionId).toBe(originalId);
    const forkReq = transport.written.find((m) => m.method === "session/fork");
    expect(forkReq?.params).toEqual({
      sessionId: originalId,
      cwd: "/workspace",
      mcpServers: [],
    });
    // Releases the forked handle on the source process.
    const closeReq = transport.written.find((m) => m.method === "session/close");
    expect(closeReq?.params).toEqual({ sessionId: "forked-session-1" });
    proc.stop();
  });

  it("ignores session/close errors after session/fork succeeds", async () => {
    const { proc, transport } = await startSession({
      initialize: {
        result: {
          protocolVersion: 1,
          agentInfo: { name: "Antigravity ACP Server", version: "1.5.26" },
          agentCapabilities: {
            sessionCapabilities: { fork: {}, load: {}, list: {} },
          },
        },
      },
      "session/fork": {
        result: {
          sessionId: "forked-session-2",
          models: { currentModelId: "gemini-3.8-flash-high", availableModels: [] },
          modes: { currentModeId: "default", availableModes: [] },
        },
      },
      "session/close": {
        error: { code: -32601, message: "Method not found" },
      },
    });

    const forked = await proc.forkSession();
    expect(forked.sessionId).toBe("forked-session-2");
    expect(transport.written.some((m) => m.method === "session/close")).toBe(true);
    proc.stop();
  });

  it("also detects snake_case session_capabilities.fork", async () => {
    const { proc } = await startSession({
      initialize: {
        result: {
          protocolVersion: 1,
          agentInfo: { name: "Antigravity ACP Server", version: "1.5.23" },
          agentCapabilities: {
            session_capabilities: { fork: true },
          },
        },
      },
    });
    expect(proc.supportsFork).toBe(true);
    expect(proc.settings.supportsFork).toBe(true);
    proc.stop();
  });

  it("rejects forkSession with a clear error when agy does not advertise fork capability", async () => {
    const { proc } = await startSession({
      initialize: {
        result: {
          protocolVersion: 1,
          agentInfo: { name: "Antigravity ACP Server", version: "1.5.22" },
          agentCapabilities: {
            sessionCapabilities: { load: {}, list: {} },
          },
        },
      },
    });

    expect(proc.supportsFork).toBe(false);
    expect(proc.settings.supportsFork).toBe(false);
    await expect(proc.forkSession()).rejects.toThrow(
      /does not support session fork/i,
    );
    proc.stop();
  });

  it("opts sessionToolServer into eagerMcpServers on session/new, session/load, and session/fork (agy 1.5.26+)", async () => {
    const serverSpec = {
      name: "sozoro",
      command: "node",
      args: ["relay.js"],
      env: [{ name: "TOKEN", value: "abc" }],
      toolNames: ["list_sessions", "send_message", "read_session", "reply_later"],
    };

    const started = await startSession(
      {
        initialize: {
          result: {
            protocolVersion: 1,
            agentInfo: { name: "Antigravity ACP Server", version: "1.5.26" },
            agentCapabilities: {
              sessionCapabilities: { fork: {}, load: {}, list: {} },
            },
          },
        },
        "session/fork": {
          result: {
            sessionId: "forked-eager-1",
            models: { availableModels: [], currentModelId: "gemini-4-neon-high" },
            modes: { availableModes: [], currentModeId: "default" },
          },
        },
        "session/close": { result: {} },
      },
      { sessionToolServer: serverSpec },
    );

    const newReq = started.transport.written.find((m) => m.method === "session/new");
    expect((newReq?.params as Record<string, unknown>)?._meta).toEqual({
      antigravity: { eagerMcpServers: ["sozoro"] },
    });

    await started.proc.forkSession();
    const forkReq = started.transport.written.find((m) => m.method === "session/fork");
    expect((forkReq?.params as Record<string, unknown>)?._meta).toEqual({
      antigravity: { eagerMcpServers: ["sozoro"] },
    });
    started.proc.stop();

    const loaded = await startSession(
      {
        "session/load": {
          result: {
            sessionId: "loaded-eager-1",
            models: { availableModels: [], currentModelId: "gemini-4-neon-high" },
            modes: { availableModes: [], currentModeId: "default" },
          },
        },
      },
      { sessionId: "loaded-eager-1", sessionToolServer: serverSpec },
    );
    const loadReq = loaded.transport.written.find((m) => m.method === "session/load");
    expect((loadReq?.params as Record<string, unknown>)?._meta).toEqual({
      antigravity: { eagerMcpServers: ["sozoro"] },
    });
    loaded.proc.stop();
  });

  it("sends an image without a text", async () => {
    const { proc, transport } = await startSession({
      initialize: { result: { agentCapabilities: { promptCapabilities: { image: true } } } },
    });
    proc.sendInput("", [{ mimeType: "image/png", base64: "YWJjZA==" }]);
    expect(transport.written.at(-1)!.params).toMatchObject({
      prompt: [{ type: "image", data: "YWJjZA==", mimeType: "image/png" }],
    });
    expect((transport.written.at(-1)!.params as any).prompt).toHaveLength(1);
    proc.stop();
  });

  it("reports an image steer rejected while the original ACP prompt is still active", async () => {
    const { proc, transport } = await startSession({
      initialize: { result: { agentCapabilities: { promptCapabilities: { image: true } } } },
    });
    proc.sendInput("original");
    const selected = [{ mimeType: "image/png", base64: "YWJjZA==" }];
    const delivery = proc.steerWorkerImages("supplement", selected);
    const request = transport.written.at(-1)!;
    expect(request.params).toMatchObject({ prompt: [
      { type: "image", data: selected[0].base64, mimeType: selected[0].mimeType },
      { type: "text", text: "supplement" },
    ] });
    transport.emit("message", { jsonrpc: "2.0", id: request.id, error: { code: -32602, message: "unsupported" } });
    await expect(delivery).resolves.toBe(false);
    expect(proc.isTurnActive).toBe(true);
    proc.stop();
  });

  it("detects promptCapabilities.audio and sends PDF, audio, and video prompt blocks (agy 1.5.27+)", async () => {
    const { proc, transport } = await startSession({
      initialize: {
        result: {
          protocolVersion: 1,
          agentInfo: { name: "Antigravity ACP Server", version: "1.5.27" },
          agentCapabilities: {
            promptCapabilities: { image: true, audio: true, embeddedContext: true },
          },
        },
      },
      "session/prompt": { result: { stopReason: "end_turn" } },
    });

    expect(proc.supportsMediaAttachments).toBe(true);
    expect(proc.settings.supportsMediaAttachments).toBe(true);

    const accepted = proc.sendInput(
      "Analyze these files",
      undefined,
      [
        { base64: "JVBERi0xLjQ=", mimeType: "application/pdf", name: "../spec doc.pdf" },
        { base64: "UklGRg==", mimeType: "audio/wav", name: "voice.wav" },
        { base64: "AAAAIGZ0eXA=", mimeType: "video/mp4" },
      ],
    );
    expect(accepted).toBe(true);

    const promptReq = transport.written.find((m) => m.method === "session/prompt");
    expect((promptReq?.params as Record<string, unknown>)?.prompt).toEqual([
      {
        type: "resource",
        resource: {
          uri: "file:///attachment/.._spec%20doc.pdf",
          mimeType: "application/pdf",
          blob: "JVBERi0xLjQ=",
        },
      },
      {
        type: "audio",
        data: "UklGRg==",
        mimeType: "audio/wav",
      },
      {
        type: "resource",
        resource: {
          uri: "file:///attachment/attachment-3.mp4",
          mimeType: "video/mp4",
          blob: "AAAAIGZ0eXA=",
        },
      },
      { type: "text", text: "Analyze these files" },
    ]);
    proc.stop();
  });

  it("emits an error instead of sending media blocks when agy lacks promptCapabilities.audio", async () => {
    const { proc, transport, messages } = await startSession({
      initialize: {
        result: {
          protocolVersion: 1,
          agentInfo: { name: "Antigravity ACP Server", version: "1.5.26" },
          agentCapabilities: {
            promptCapabilities: { image: true, audio: false, embeddedContext: true },
          },
        },
      },
    });

    expect(proc.supportsMediaAttachments).toBe(false);
    expect(proc.settings.supportsMediaAttachments).toBe(false);

    proc.sendInput("Check pdf", undefined, [
      { base64: "JVBERi0xLjQ=", mimeType: "application/pdf", name: "doc.pdf" },
    ]);

    expect(transport.written.some((m) => m.method === "session/prompt")).toBe(false);
    expect(messages.some((m) => m.type === "error" && /1\.5\.27\+/.test(m.message))).toBe(true);
    proc.stop();
  });
});
