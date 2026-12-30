import { execFileSync } from "node:child_process";
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { WebSocket } from "ws";
import { trimAcpTranscript } from "./acp-transcript.js";
import { PinStore } from "./pin-store.js";
import { buildHandoffPrompt } from "./session-handoff.js";
import { SharedStateStore } from "./shared-state-store.js";
import { sessionTranscriptMessages } from "./websocket/session-history.js";
import { BridgeWebSocketServer } from "./websocket.js";

type Json = Record<string, any>;

// The other agents' usage would come from the CLIs of this machine.
vi.mock("./usage.js", async (importOriginal) => ({
  ...(await importOriginal<typeof import("./usage.js")>()),
  fetchAllUsage: async () => [{ provider: "codex", fiveHour: null, sevenDay: null }],
}));

/** A `copilot --acp` whose prompts ask for one approval; it stores its sessions. */
const CLI = `#!${process.execPath}
const fs = require("node:fs"), path = require("node:path");
const store = path.join(__dirname, "sessions.json");
const flag = (name) => fs.existsSync(path.join(__dirname, name));
const read = () => fs.existsSync(store) ? JSON.parse(fs.readFileSync(store, "utf8")) : {};
if (process.argv.includes("--help")) { console.log("  --acp  Start as an ACP server"); process.exit(); }
if (process.argv.includes("--headless")) {
  let input = "";
  process.stdin.on("data", (data) => {
    input += data;
    const { id, method, params } = JSON.parse(input.slice(input.indexOf("{")));
    fs.appendFileSync(path.join(__dirname, "asked.jsonl"), JSON.stringify({ method, params }) + "\\n");
    const result = method === "account.getQuota"
      ? { quotaSnapshots: { premium_interactions: { entitlementRequests: 300, remainingPercentage: 75, resetDate: "2027-01-01T00:00:00.000Z" } } }
      : { success: true };
    const body = JSON.stringify({ jsonrpc: "2.0", id, result });
    process.stdout.write("Content-Length: " + Buffer.byteLength(body) + "\\r\\n\\r\\n" + body);
  });
  return;
}
if (!process.argv.includes("--acp")) {
  const input = fs.readFileSync(0, "utf8");
  fs.appendFileSync(path.join(__dirname, "asked.jsonl"), JSON.stringify({ args: process.argv.slice(2), input }) + "\\n");
  if (input.startsWith("Write a concise name")) { console.log("Say hello"); return; }
  if (flag("broken")) { console.error('Error: Model "m1" is not available.'); process.exit(1); }
  console.log("feat: say hello\\n\\nMore.");
  return;
}
let session, prompt, approval = "off";
const send = (message) => process.stdout.write(JSON.stringify({ jsonrpc: "2.0", ...message }) + "\\n");
const update = (update) => send({ method: "session/update", params: { sessionId: session.id, update } });
const text = (sessionUpdate, text, messageId) => update({ sessionUpdate, messageId, content: { type: "text", text } });
const select = (id, currentValue, values) => ({ id, category: id, type: "select", name: id, currentValue, options: values.map((value) => ({ value, name: value })) });
const MODE = "https://agentclientprotocol.com/protocol/session-modes#agent";
const announce = () => setTimeout(() => update({ sessionUpdate: "available_commands_update", availableCommands: [{ name: "rename", description: "" }] }), 5);
const save = () => fs.writeFileSync(store, JSON.stringify({ ...read(), [session.id]: session }));
const config = () => ({ configOptions: [select("mode", MODE, [MODE]), select("model", "m1", ["m1"]), select("allow_all", approval, ["off", "auto", "on"])] });
const handle = {
  initialize: () => ({ agentInfo: { version: "1" }, agentCapabilities: { loadSession: true, sessionCapabilities: { list: {}, close: {} } }, _meta: { steering: { supported: true } } }),
  "session/new": ({ cwd }) => { session = { id: "c" + process.pid, cwd, turns: [] }; announce(); return { sessionId: session.id, ...config() }; },
  "session/load": ({ sessionId }) => {
    session = read()[sessionId]; approval = session.approval; announce();
    for (const turn of session.turns) { text("user_message_chunk", turn); text("agent_message_chunk", "did " + turn, "m"); }
    return config();
  },
  "session/list": () => ({ sessions: Object.values(read()).map((s) => ({ sessionId: s.id, cwd: s.cwd, title: s.name ?? s.turns[0], updatedAt: "2026-12-01T00:00:00Z" })) }),
  "session/set_config_option": ({ configId, value }) => { if (configId === "allow_all" && !flag("stuck")) approval = value; return config(); },
  "session/close": () => ({}),
};
require("node:readline").createInterface({ input: process.stdin }).on("line", (line) => {
  const { id, method, params, result } = JSON.parse(line);
  if (method === "session/prompt") {
    const name = /^\\/rename (.+)$/.exec(params.prompt.at(-1).text)?.[1];
    if (name) {
      session.name = name; save();
      text("agent_message_chunk", "Session renamed to: " + name, "r");
      return send({ id, result: { stopReason: "end_turn" } });
    }
    prompt = { id, text: params.prompt.at(-1).text };
    if (approval === "on") return finish();
    update({ sessionUpdate: "tool_call", toolCallId: "t1", kind: "execute", title: prompt.text, status: "pending", rawInput: { command: prompt.text } });
    send({ id: 900, method: "session/request_permission", params: { sessionId: session.id, toolCall: { toolCallId: "t1", title: prompt.text }, options: [{ optionId: "yes", kind: "allow_once" }] } });
  } else if (method === "session/set_config_option" && flag("slow")) {
    setTimeout(() => send({ id, result: handle[method](params) }), 100);
  } else if (method && handle[method]) send({ id, result: handle[method](params) });
  else if (id === 900 && result.outcome.optionId === "yes") finish();
});
function finish() {
  session.turns.push(prompt.text); session.approval = approval;
  save();
  text("agent_message_chunk", "did " + prompt.text + " env:" + process.env.COPILOT_ALLOW_ALL, "m");
  send({ id: prompt.id, result: { stopReason: "end_turn" } });
}
`;

describe.skipIf(process.platform === "win32")("Copilot sessions on the Bridge", () => {
  let dir: string;
  let project: string;
  let bridge: BridgeWebSocketServer;
  let sent: Json[];
  let send: (message: Json) => void;

  beforeEach(() => {
    dir = realpathSync(mkdtempSync(join(tmpdir(), "sozoro-copilot-bridge-")));
    project = join(dir, "project");
    mkdirSync(project);
    const bin = join(dir, "copilot");
    writeFileSync(bin, CLI);
    chmodSync(bin, 0o755);
    vi.stubEnv("SOZORO_COPILOT_BIN", bin);
    vi.stubEnv("COPILOT_ALLOW_ALL", "true");
    bridge = new BridgeWebSocketServer({
      server: createServer(),
      allowedDirs: [dir],
      detectAcpProvider: async (id) => id === "copilot",
      pinStore: new PinStore(join(dir, "pins")),
      sharedStateStore: new SharedStateStore(join(dir, "shared")),
    });
    sent = [];
    const ws = { readyState: WebSocket.OPEN, send: (body: string) => sent.push(JSON.parse(body)) } as unknown as WebSocket;
    // Session events are broadcast to connected clients.
    (bridge as any).wss.clients.add(ws);
    send = (message) => void (bridge as any).handleClientMessage(message, ws);
  });

  afterEach(() => {
    bridge.close();
    vi.unstubAllEnvs();
    rmSync(dir, { recursive: true, force: true });
  });

  const next = async (match: (message: Json) => boolean, from = 0): Promise<Json> =>
    vi.waitFor(() => {
      const found = sent.slice(from).find(match);
      if (!found) throw new Error(`not yet: ${JSON.stringify(sent.map(({ type, subtype, message }) => ({ type, subtype, message })))}`);
      return found;
    }, { timeout: 4_000, interval: 10 });
  const created = (message: Json) => message.subtype === "session_created";
  const recent = async () => {
    const from = sent.length;
    send({ type: "list_recent_sessions", provider: "copilot", limit: 20 });
    return (await next((message) => message.type === "recent_sessions", from)).sessions as Json[];
  };

  it("starts, asks, lists the session as soon as it stops, and resumes it", async () => {
    await (bridge as any).refreshAcpAvailability();
    expect(await recent()).toEqual([]);

    send({ type: "start", provider: "copilot", projectPath: project, permissionMode: "default" });
    const { sessionId } = await next(created);
    await next((message) => message.subtype === "init");
    send({ type: "input", sessionId, text: "make it" });
    const request = await next((message) => message.type === "permission_request");
    expect(request).toMatchObject({ sessionId, toolName: "Bash", input: { command: "make it" } });
    send({ type: "approve", sessionId, id: request.toolUseId });
    // The CLI must not see COPILOT_ALLOW_ALL.
    expect(await next((message) => message.type === "result")).toMatchObject({ subtype: "success", result: "did make it env:undefined" });

    send({ type: "stop_session", sessionId });
    await vi.waitFor(() => expect(bridge.sessionManager.get(sessionId)).toBeUndefined());
    const [row] = await recent();
    expect(row).toMatchObject({ provider: "copilot", projectPath: project, name: "make it" });

    const from = sent.length;
    send({ type: "resume_session", provider: "copilot", sessionId: row.sessionId, projectPath: project });
    const resumed = await next(created, from);
    const history = JSON.stringify(bridge.sessionManager.get(resumed.sessionId)!.historyEntries);
    expect(history).toContain("make it");
    expect(history).toContain("did make it");
  });

  /** A stored conversation that ran with everything allowed. */
  const stored = async (stop = true) => {
    await (bridge as any).refreshAcpAvailability();
    send({ type: "start", provider: "copilot", projectPath: project, permissionMode: "bypassPermissions" });
    const { sessionId } = await next(created);
    await next((message) => message.subtype === "init");
    send({ type: "input", sessionId, text: "go" });
    await next((message) => message.type === "result");
    const id = bridge.sessionManager.get(sessionId)!.claudeSessionId!;
    if (stop) {
      send({ type: "stop_session", sessionId });
      await vi.waitFor(() => expect(bridge.sessionManager.get(sessionId)).toBeUndefined());
    }
    return { sessionId, id };
  };
  const modeOf = (sessionId: string) => (bridge.sessionManager.get(sessionId)!.process as any).permissionMode;

  it("asks for a message sent right after leaving bypass", async () => {
    const { sessionId } = await stored(false);
    const from = sent.length;
    send({ type: "set_permission_mode", sessionId, mode: "default" });
    send({ type: "input", sessionId, text: "careful" });
    const first = await next((message) => /permission_request|result/.test(message.type), from);
    expect(first.type).toBe("permission_request");
  });

  /** Makes the CLI ignore changes of the approvals, or take its time. */
  const flag = (name: "stuck" | "slow") => writeFileSync(join(dir, name), "");
  const texts = (sessionId: string) => bridge.sessionManager.get(sessionId)!.historyEntries
    .map(({ message }) => message as Json)
    .filter((message) => message.type === "user_input").map((message) => message.text);
  /** A running session that waits for an approval. */
  const asking = async (permissionMode: string) => {
    await (bridge as any).refreshAcpAvailability();
    send({ type: "start", provider: "copilot", projectPath: project, permissionMode });
    const { sessionId } = await next(created);
    await next((message) => message.subtype === "init");
    send({ type: "input", sessionId, text: "go" });
    const { toolUseId } = await next((message) => message.type === "permission_request");
    return { sessionId, toolUseId, id: bridge.sessionManager.get(sessionId)!.claudeSessionId! };
  };

  it.each(["queue", "steer", undefined])("hands back a message (%s) after a refused mode, which can be sent again", async (delivery) => {
    const { sessionId, toolUseId } = await asking("auto");
    flag("stuck");
    flag("slow");
    const input = { type: "input", sessionId, text: "careful", clientMessageId: "c1", ...(delivery ? { delivery } : {}) };
    send({ type: "set_permission_mode", sessionId, mode: "default" });
    send(input);
    expect(await next((message) => message.type === "input_rejected"))
      .toMatchObject({ clientMessageId: "c1", reason: expect.stringContaining("default mode") });
    expect(texts(sessionId)).toEqual(["go"]);
    expect(bridge.sessionManager.get(sessionId)!.queuedInput).toBeUndefined();
    send({ type: "approve", sessionId, id: toolUseId });
    await next((message) => message.type === "result");
    const from = sent.length;
    send(input);
    expect(await next((message) => message.type === "permission_request", from)).toMatchObject({ input: { command: "careful" } });
    expect(texts(sessionId)).toEqual(["go", "careful"]);
  });

  it("hands back a message that was waiting when the user pressed stop", async () => {
    const { sessionId } = await stored(false);
    flag("slow");
    const from = sent.length;
    send({ type: "set_permission_mode", sessionId, mode: "default" });
    send({ type: "input", sessionId, text: "never mind", clientMessageId: "c1" });
    send({ type: "interrupt", sessionId });
    expect(await next((message) => message.type === "input_rejected", from))
      .toMatchObject({ reason: expect.stringContaining("interrupted") });
    expect(texts(sessionId)).not.toContain("never mind");
  });

  const input = { type: "input", text: "careful", clientMessageId: "c1" };
  const rejected = (from: number) => sent.slice(from).filter(({ type }) => type === "input_rejected");

  it.each(["refused", "interrupted"])("hands back every copy of a message that was %s", async (why) => {
    const { sessionId } = await stored(false);
    flag("slow");
    if (why === "refused") flag("stuck");
    const from = sent.length;
    send({ type: "set_permission_mode", sessionId, mode: "default" });
    send({ ...input, sessionId });
    send({ ...input, sessionId });
    if (why === "interrupted") send({ type: "interrupt", sessionId });
    await vi.waitFor(() => expect(rejected(from)).toHaveLength(2));
    expect(texts(sessionId)).toEqual(["go"]);
  });

  it("ties a message to the mode chosen before its image was read", async () => {
    const { sessionId } = await stored(false);
    (bridge as any).galleryStore = {
      getImageAsBase64: () => new Promise((resolve) => setTimeout(() => resolve({ base64: "AA==", mimeType: "image/png" }), 50)),
    };
    const from = sent.length;
    // Refused at once, long before the image is there.
    send({ type: "set_permission_mode", sessionId, mode: "acceptEdits" });
    send({ ...input, sessionId, imageId: "i1" });
    await vi.waitFor(() => expect(rejected(from)).toMatchObject([{ reason: expect.stringContaining("acceptEdits") }]));
    expect(texts(sessionId)).toEqual(["go"]);
  });

  it("hands back a message stopped while it waits for earlier output", async () => {
    const { sessionId } = await stored(false);
    let drained = () => {};
    vi.spyOn(bridge.sessionManager, "hasPendingMessages").mockReturnValue(true);
    vi.spyOn(bridge.sessionManager, "waitForPendingMessages").mockReturnValue(new Promise((resolve) => { drained = resolve; }));
    const from = sent.length;
    send({ ...input, sessionId });
    await new Promise((resolve) => setTimeout(resolve, 10));
    send({ type: "interrupt", sessionId });
    drained();
    await vi.waitFor(() => expect(rejected(from)).toHaveLength(1));
    expect(texts(sessionId)).toEqual(["go"]);
  });

  it.each(["new", "stored"])("hands back a message when a mode chosen during the startup of a %s session is refused", async (kind) => {
    const { id } = await stored();
    flag("stuck");
    const from = sent.length;
    send({ type: "start", provider: "copilot", projectPath: project, ...(kind === "stored" ? { sessionId: id } : {}) });
    const sessionId = await vi.waitFor(() => {
      const [session] = bridge.sessionManager.list();
      expect(session).toBeDefined();
      return session.id;
    }, { interval: 1 });
    expect((bridge.sessionManager.get(sessionId)!.process as any).isReady).toBe(false);
    // This CLI has no plan mode.
    send({ type: "set_permission_mode", sessionId, mode: kind === "stored" ? "default" : "plan" });
    send({ ...input, sessionId });
    await vi.waitFor(() => expect(rejected(from)).toHaveLength(1), { timeout: 4_000 });
    expect(sent.slice(from).some(({ type }) => type === "input_ack")).toBe(false);
  });

  it.each(["default", "acceptEdits"])("reports a refused resume (%s) before it takes more input", async (permissionMode) => {
    const { sessionId, id } = await stored(false);
    flag("stuck");
    // An image of the assistant is still being read.
    vi.spyOn(bridge.sessionManager, "waitForPendingMessages").mockReturnValue(new Promise(() => {}));
    const from = sent.length;
    send({ type: "resume_session", provider: "copilot", sessionId: id, projectPath: project, permissionMode });
    await next((message) => message.errorCode === "set_permission_mode_rejected", from);
    expect(sent.slice(from).some(({ subtype }) => subtype === "session_resume_failed")).toBe(true);
    expect((bridge.sessionManager.get(sessionId)!.process as any).isRunning).toBe(true);
  });

  /** A turn that waits for an approval, with a message queued behind it. */
  const queueing = async () => {
    const { sessionId, toolUseId } = await asking("auto");
    send({ ...input, sessionId, text: "first", delivery: "queue" });
    const queued = () => bridge.sessionManager.get(sessionId)!.queuedInput;
    await vi.waitFor(() => expect(queued()).toBeDefined());
    flag("slow");
    return { sessionId, queued, itemId: queued()!.itemId, endTurn: () => send({ type: "approve", sessionId, id: toolUseId }) };
  };
  const errors = (from: number) => sent.slice(from).filter(({ type }) => type === "error").map(({ message }) => message);

  it.each(["update_queued_input", "steer_queued_input"])("leaves a queued message as it was when %s follows a refused mode", async (type) => {
    const { sessionId, queued, itemId, endTurn } = await queueing();
    flag("stuck");
    const from = sent.length;
    send({ type: "set_permission_mode", sessionId, mode: "default" });
    send({ type, sessionId, itemId, text: "second" });
    await vi.waitFor(() => expect(errors(from)).toContainEqual(expect.stringMatching(/stays as it was.*default mode/)));
    expect(queued()).toMatchObject({ text: "first" });
    // It is not held back for good.
    endTurn();
    await vi.waitFor(() => expect(texts(sessionId)).toEqual(["go", "first"]), { timeout: 4_000 });
  });

  it.each([
    ["update_queued_input", "second"],
    ["steer_queued_input", "first"],
  ])("does not send a queued message while %s waits, though the turn ends", async (type, text) => {
    const { sessionId, queued, itemId, endTurn } = await queueing();
    const from = sent.length;
    send({ type: "set_permission_mode", sessionId, mode: "default" });
    send({ type, sessionId, itemId, text: "second" });
    endTurn();
    await next((message) => message.type === "result", from);
    expect(modeOf(sessionId)).toBe("auto");
    expect(queued()).toMatchObject({ text: "first" });
    expect(await next((message) => message.type === "permission_request", from)).toMatchObject({ input: { command: text } });
    expect(modeOf(sessionId)).toBe("default");
    expect(texts(sessionId)).toEqual(["go", text]);
    expect(queued()).toBeUndefined();
    expect(errors(from)).toEqual([]);
  });

  it("applies every change that waits before it sends the queued message", async () => {
    const { sessionId, itemId, endTurn } = await queueing();
    const from = sent.length;
    send({ type: "set_permission_mode", sessionId, mode: "default" });
    send({ type: "update_queued_input", sessionId, itemId, text: "second" });
    send({ type: "set_provider_settings", provider: "copilot", sessionId, model: "m1" });
    send({ type: "update_queued_input", sessionId, itemId, text: "third" });
    endTurn();
    expect(await next((message) => message.type === "permission_request", from)).toMatchObject({ input: { command: "third" } });
    expect(texts(sessionId)).toEqual(["go", "third"]);
    expect(errors(from)).toEqual([]);
  });

  /** Starts a stored session whose replay is over but whose mode is not set yet. */
  const settling = async () => {
    const { id } = await stored();
    flag("slow");
    send({ type: "start", provider: "copilot", projectPath: project, sessionId: id, permissionMode: "default", initialPrompt: "first" });
    return vi.waitFor(() => {
      const [session] = bridge.sessionManager.list();
      const proc = bridge.sessionManager.get(session.id)!.process as any;
      expect(proc.sessionId).toBe(id);
      expect([proc.isReplaying, proc.isReady]).toEqual([false, false]);
      return session.id;
    }, { interval: 1 });
  };

  it("keeps the order of messages while a stored session settles", async () => {
    const sessionId = await settling();
    send({ ...input, sessionId, text: "second" });
    await vi.waitFor(() => expect(texts(sessionId)).toHaveLength(3), { timeout: 4_000 });
    expect(texts(sessionId)).toEqual(["go", "first", "second"]);
  });

  it("hands back a message when a stored session does not start in the mode asked for", async () => {
    const sessionId = await settling();
    flag("stuck");
    const from = sent.length;
    send({ ...input, sessionId });
    // The initial prompt and this one.
    await vi.waitFor(() => expect(rejected(from)).toHaveLength(2), { timeout: 4_000 });
    expect(rejected(from)[1]).toMatchObject({ clientMessageId: "c1" });
    expect(sent.slice(from).some(({ type }) => type === "input_ack")).toBe(false);
  });

  it("asks for a message sent right behind a stricter resume", async () => {
    const { sessionId, id } = await stored(false);
    const from = sent.length;
    send({ type: "resume_session", provider: "copilot", sessionId: id, projectPath: project, permissionMode: "default" });
    send({ ...input, sessionId });
    const first = await next((message) => /permission_request|result/.test(message.type), from);
    expect(first.type).toBe("permission_request");
  });

  it("does not join a running session that cannot get the mode asked for", async () => {
    const { sessionId, id } = await stored(false);
    flag("stuck");
    const from = sent.length;
    send({ type: "resume_session", provider: "copilot", sessionId: id, projectPath: project, permissionMode: "default", resumeRequestId: "r1" });
    expect(await next((message) => message.errorCode === "set_permission_mode_rejected", from)).toMatchObject({ requestId: "r1" });
    expect(sent.slice(from).filter(({ subtype }) => subtype === "session_resume_failed")).toHaveLength(1);
    expect(sent.slice(from).some(created)).toBe(false);
    expect(bridge.sessionManager.get(sessionId)!.process.isRunning).toBe(true);
  });

  it.each([
    ["does not start", "start"],
    ["is stopped meanwhile", "stop"],
  ])("fails every request for a session that %s", async (_, how) => {
    const { id } = await stored();
    flag("slow");
    if (how === "start") flag("stuck");
    const from = sent.length;
    const resume = { type: "resume_session", provider: "copilot", sessionId: id, projectPath: project, permissionMode: "default" };
    send({ ...resume, resumeRequestId: "r1" });
    send({ ...resume, resumeRequestId: "r2" });
    if (how === "stop") {
      await vi.waitFor(() => expect(bridge.sessionManager.list()).toHaveLength(1));
      send({ type: "stop_session", sessionId: bridge.sessionManager.list()[0].id });
    }
    const failed = () => sent.slice(from).filter(({ subtype }) => subtype === "session_resume_failed");
    await vi.waitFor(() => expect(failed()).toHaveLength(2), { timeout: 4_000 });
    expect(sent.slice(from).some(created)).toBe(false);
    expect(bridge.sessionManager.list()).toEqual([]);
    if (how === "start") {
      expect(sent.slice(from).filter(({ type, requestId }) => type === "error" && requestId).map(({ message }) => message))
        .toEqual([1, 2].map(() => expect.stringContaining("did not switch to the default mode")));
    }
  });

  it("does not join a session stopped while its earlier output is read", async () => {
    const { sessionId, id } = await stored(false);
    let drained = () => {};
    const drain = vi.spyOn(bridge.sessionManager, "waitForPendingMessages")
      .mockReturnValue(new Promise((resolve) => { drained = resolve; }));
    const from = sent.length;
    send({ type: "resume_session", provider: "copilot", sessionId: id, projectPath: project });
    await vi.waitFor(() => expect(drain).toHaveBeenCalled());
    send({ type: "stop_session", sessionId });
    await vi.waitFor(() => expect(bridge.sessionManager.get(sessionId)).toBeUndefined());
    drained();
    await next(({ subtype }) => subtype === "session_resume_failed", from);
    expect(sent.slice(from).some(created)).toBe(false);
  });

  it("joins a running session after the change under way", async () => {
    const { sessionId, id } = await stored(false);
    send({ type: "set_permission_mode", sessionId, mode: "default" });
    await vi.waitFor(() => expect(modeOf(sessionId)).toBe("default"));
    flag("slow");
    const from = sent.length;
    send({ type: "set_permission_mode", sessionId, mode: "bypassPermissions" });
    send({ type: "resume_session", provider: "copilot", sessionId: id, projectPath: project, permissionMode: "default" });
    expect(await next(created, from)).toMatchObject({ sessionId, permissionMode: "default" });
    expect(modeOf(sessionId)).toBe("default");
  });

  it("approves nothing by joining a running session", async () => {
    const { sessionId, toolUseId, id } = await asking("default");
    const from = sent.length;
    send({ type: "resume_session", provider: "copilot", sessionId: id, projectPath: project, permissionMode: "bypassPermissions" });
    expect(await next(created, from)).toMatchObject({ sessionId, permissionMode: "default" });
    expect(bridge.sessionManager.get(sessionId)!.process as any).toMatchObject({ status: "waiting_approval" });
    expect((bridge.sessionManager.get(sessionId)!.process as any).getPendingPermissions()).toMatchObject([{ toolUseId }]);
  });

  it("applies the mode asked for when it joins a running session", async () => {
    const { sessionId, id } = await stored(false);
    const from = sent.length;
    send({ type: "resume_session", provider: "copilot", sessionId: id, projectPath: project, permissionMode: "default" });
    expect(await next(created, from)).toMatchObject({ sessionId, permissionMode: "default" });
    expect(modeOf(sessionId)).toBe("default");
  });

  it("honours the older mode fields on resume, and restores the mode without any", async () => {
    const { id } = await stored();
    const resume = async (fields: Json) => {
      const from = sent.length;
      send({ type: "resume_session", provider: "copilot", sessionId: id, projectPath: project, ...fields });
      const { sessionId } = await next(created, from);
      const mode = modeOf(sessionId);
      send({ type: "stop_session", sessionId });
      await vi.waitFor(() => expect(bridge.sessionManager.get(sessionId)).toBeUndefined());
      return mode;
    };
    expect(await resume({})).toBe("bypassPermissions");
    expect(await resume({ executionMode: "default" })).toBe("default");
    // approvalPolicy belongs to Codex.
    expect(await resume({ planMode: false, approvalPolicy: "never" })).toBe("default");
  });

  it("records a first message below the conversation it continues", async () => {
    const { id } = await stored();
    const from = sent.length;
    send({ type: "start", provider: "copilot", projectPath: project, sessionId: id, initialPrompt: "then this" });
    const { sessionId } = await next(created, from);
    await next((message) => message.type === "result", from);
    expect(texts(sessionId)).toEqual(["go", "then this"]);
  });

  it("resumes a bypass session as one that asks when the requested mode does not exist", async () => {
    await (bridge as any).refreshAcpAvailability();
    send({ type: "start", provider: "copilot", projectPath: project, permissionMode: "bypassPermissions" });
    const { sessionId } = await next(created);
    await next((message) => message.subtype === "init");
    send({ type: "input", sessionId, text: "go" });
    await next((message) => message.type === "result");
    send({ type: "stop_session", sessionId });
    await vi.waitFor(() => expect(bridge.sessionManager.get(sessionId)).toBeUndefined());
    const [row] = await recent();
    const from = sent.length;
    send({ type: "resume_session", provider: "copilot", sessionId: row.sessionId, projectPath: project, permissionMode: "acceptEdits" });
    const resumed = await next(created, from);
    expect((bridge.sessionManager.get(resumed.sessionId)!.process as any).permissionMode).toBe("default");
  });

  describe("transcript", () => {
    const say = async (sessionId: string, text: string) => {
      const from = sent.length;
      send({ type: "input", sessionId, text });
      await next((message) => message.type === "result", from);
    };
    const transcript = async (sessionId: string) => {
      const from = sent.length;
      send({ type: "get_session_transcript", sessionId, requestId: "transcript-1" });
      return next((message) => message.type === "session_transcript", from);
    };
    const words = (messages: Json[]) =>
      messages.map(({ role, content }) => `${role}: ${typeof content === "string" ? content : content[0].text}`);

    it("has the whole conversation, running or resumed", async () => {
      const { sessionId, id } = await stored(false);
      await say(sessionId, "more");
      const all = ["user: go", "assistant: did go env:undefined", "user: more", "assistant: did more env:undefined"];
      expect(await transcript(sessionId)).toMatchObject({ provider: "copilot", total: 4 });
      expect(words((await transcript(sessionId)).messages)).toEqual(all);

      send({ type: "stop_session", sessionId });
      await vi.waitFor(() => expect(bridge.sessionManager.get(sessionId)).toBeUndefined());
      const from = sent.length;
      send({ type: "resume_session", provider: "copilot", sessionId: id, projectPath: project });
      const resumed = await next(created, from);
      expect(words((await transcript(resumed.sessionId)).messages)).toEqual([
        "user: go", "assistant: did go", "user: more", "assistant: did more",
      ]);
    });

    it("keeps what the chat window drops, and says so", async () => {
      const { sessionId } = await stored(false);
      const session = bridge.sessionManager.get(sessionId)!;
      for (let i = 0; i < 100; i++) {
        session.process.emit("message", { type: "user_input", text: `turn ${i}` });
      }
      expect(JSON.stringify(session.history)).not.toContain("did go");
      const from = sent.length;
      send({ type: "get_history", sessionId });
      expect(await next((message) => message.type === "history", from)).toMatchObject({ olderHistoryAvailable: true });
      expect(await transcript(sessionId)).toMatchObject({ total: 102 });
    });

    it("gives a handoff the conversation and not only the note", async () => {
      const { sessionId } = await stored(false);
      const prompt = buildHandoffPrompt({
        source: "copilot",
        target: "claude",
        note: "All done.",
        history: await sessionTranscriptMessages(bridge, bridge.sessionManager.get(sessionId)!),
      });
      expect(prompt).toContain("The whole conversation, oldest first.");
      expect(prompt).toContain("### User\n\ngo");
      expect(prompt).toContain("### GitHub Copilot\n\ndid go");
    });

    it("keeps what comes after the reading out of it", async () => {
      const { sessionId } = await stored(false);
      const session = bridge.sessionManager.get(sessionId)!;
      const before = await sessionTranscriptMessages(bridge, session);
      session.process.emit("message", { type: "user_input", text: "Write a handoff note" });
      expect(words(before as Json[])).toEqual(["user: go", expect.stringContaining("did go")]);
      expect(session.acpTranscript).toHaveLength(before.length + 1);
    });

    it("reads what a very long session no longer holds from the CLI", async () => {
      const { id } = await stored();
      const from = sent.length;
      send({ type: "resume_session", provider: "copilot", sessionId: id, projectPath: project });
      const { sessionId } = await next(created, from);
      const session = bridge.sessionManager.get(sessionId)!;
      session.process.emit("message", { type: "user_input", text: "latest" });
      session.acpEvictedDigest = trimAcpTranscript(session.acpTranscript!, undefined, 1);
      expect(session.acpTranscript).toHaveLength(1);
      expect(words(await sessionTranscriptMessages(bridge, session) as Json[])).toEqual([
        "user: go", "assistant: did go", "user: latest",
      ]);
      // Pages are compared row by row, and each comes from its own replay.
      expect(await sessionTranscriptMessages(bridge, session))
        .toEqual(await sessionTranscriptMessages(bridge, session));

      // Not a part of the conversation as if it were all of it.
      rmSync(join(dir, "sessions.json"));
      const before = sent.length;
      send({ type: "get_session_transcript", sessionId, requestId: "transcript-2" });
      expect(await next((message) => message.requestId === "transcript-2", before))
        .toMatchObject({ type: "error", errorCode: "session_transcript_failed" });
    });
  });

  const storedName = () => Object.values(JSON.parse(readFileSync(join(dir, "sessions.json"), "utf8")) as Record<string, Json>)[0].name;
  const start = async (options: Json) => {
    await (bridge as any).refreshAcpAvailability();
    send({ type: "start", provider: "copilot", projectPath: project, ...options });
    const { sessionId } = await next(created);
    await next((message) => message.subtype === "init");
    return sessionId as string;
  };

  it("names a new session after the first answer, and the name outlives it", async () => {
    const sessionId = await start({ permissionMode: "bypassPermissions", autoRename: true });
    send({ type: "input", sessionId, text: "hello" });
    await vi.waitFor(() => expect(bridge.sessionManager.get(sessionId)!.name).toBe("Say hello"), { timeout: 4_000 });
    await vi.waitFor(() => expect(storedName()).toBe("Say hello"));
    expect(JSON.stringify(bridge.sessionManager.get(sessionId)!.historyEntries)).not.toContain("renamed");
    send({ type: "stop_session", sessionId });
    await vi.waitFor(() => expect(bridge.sessionManager.get(sessionId)).toBeUndefined());
    expect(await recent()).toMatchObject([{ name: "Say hello" }]);
  });

  it("names no session unless asked to", async () => {
    const sessionId = await start({ permissionMode: "bypassPermissions", autoRename: false });
    send({ type: "input", sessionId, text: "hello" });
    await next((message) => message.type === "result");
    await new Promise((resolve) => setTimeout(resolve, 200));
    expect(bridge.sessionManager.get(sessionId)!.name).toBeUndefined();
    expect(existsSync(join(dir, "asked.jsonl"))).toBe(false);
  });

  it("renames a session that runs, also when it is closed before its turn ends, and one that does not", async () => {
    const { sessionId, id } = await stored(false);
    const rename = async (request: Json) => {
      const from = sent.length;
      send({ type: "rename_session", ...request });
      return (await next((message) => message.type === "rename_result", from)).success;
    };
    expect(await rename({ sessionId, name: "Running" })).toBe(true);
    await vi.waitFor(() => expect(storedName()).toBe("Running"));
    // From a client that still lists it as stored.
    expect(await rename({ sessionId: id, provider: "copilot", providerSessionId: id, name: "Listed" })).toBe(true);
    expect(bridge.sessionManager.get(sessionId)!.name).toBe("Listed");
    await vi.waitFor(() => expect(storedName()).toBe("Listed"));

    send({ type: "set_permission_mode", sessionId, mode: "default" });
    await vi.waitFor(() => expect(modeOf(sessionId)).toBe("default"));
    send({ type: "input", sessionId, text: "wait" });
    await next((message) => message.type === "permission_request");
    expect(await rename({ sessionId, name: "Closed" })).toBe(true);
    expect(storedName()).toBe("Listed");
    send({ type: "stop_session", sessionId });
    await vi.waitFor(() => expect(storedName()).toBe("Closed"), { timeout: 4_000 });

    const recentSession = { sessionId: id, provider: "copilot", providerSessionId: id, projectPath: project };
    expect(await rename({ ...recentSession, name: "Stored" })).toBe(true);
    expect(storedName()).toBe("Stored");
    expect(await recent()).toMatchObject([{ name: "Stored" }]);
    // Copilot cannot take a name back.
    expect(await rename({ ...recentSession, name: "" })).toBe(false);
  });

  it("has Copilot write a commit message, and keeps that conversation out of the list", async () => {
    await (bridge as any).refreshAcpAvailability();
    const git = (...args: string[]) => execFileSync("git", args, { cwd: project, encoding: "utf8" });
    git("init", "-q");
    git("config", "user.name", "t");
    git("config", "user.email", "t@example.com");
    writeFileSync(join(project, "hello.txt"), "hello\n");
    git("add", ".");
    send({ type: "start", provider: "copilot", projectPath: project, permissionMode: "default" });
    const { sessionId } = await next(created);
    await next((message) => message.subtype === "init");
    const commit = async () => {
      const from = sent.length;
      send({ type: "git_commit", projectPath: project, sessionId, autoGenerate: true });
      return next((message) => message.type === "git_commit_result", from);
    };

    writeFileSync(join(dir, "broken"), "");
    expect(await commit()).toMatchObject({
      success: false, error: 'GitHub Copilot could not answer: Error: Model "m1" is not available.',
    });
    rmSync(join(dir, "broken"));
    expect(await commit()).toMatchObject({ success: true, message: "feat: say hello" });
    expect(git("log", "--format=%s").trim()).toBe("feat: say hello");

    const asked = readFileSync(join(dir, "asked.jsonl"), "utf8").trim().split("\n").map((line) => JSON.parse(line));
    // One conversation each, deleted also when it failed.
    expect(asked.map(({ method }) => method)).toEqual([undefined, "session.delete", undefined, "session.delete"]);
    const [{ args, input }, deleted] = asked.slice(2);
    expect(input).toContain("+hello");
    expect(args).toEqual(expect.arrayContaining(["--model", "m1", "--silent"]));
    expect(args.slice(args.indexOf("--available-tools"))).toEqual(["--available-tools", ""]);
    // The model lists no effort levels.
    expect(args).not.toContain("--effort");
    expect(deleted.params).toEqual({ sessionId: args[args.indexOf("--session-id") + 1] });
  });

  it("reports the plan's usage only to a client that wants Copilot's", async () => {
    // As when a client connects to a Bridge that has just started.
    void (bridge as any).refreshAcpAvailability();
    const usage = async (request: Json, results: number) => {
      const from = sent.length;
      const answers = () => sent.slice(from).filter(({ type }) => type === "usage_result");
      send({ type: "get_usage", ...request });
      await vi.waitFor(() => expect(answers()).toHaveLength(results), { timeout: 4_000 });
      return answers().map(({ providers }) => providers.map(({ provider, month }: Json) => [provider, month?.utilization]));
    };
    // The others do not wait for the CLI.
    expect(await usage({ includeProviders: ["copilot"] }, 2)).toEqual([
      [["codex", undefined]],
      [["codex", undefined], ["copilot", 25]],
    ]);
    expect(await usage({ includeProviders: ["copilot"] }, 1)).toEqual([[["codex", undefined], ["copilot", 25]]]);
    expect(await usage({}, 1)).toEqual([[["codex", undefined]]]);
    // Nothing is left of it once the CLI is gone.
    (bridge as any).detectAcpProvider = async () => false;
    await (bridge as any).refreshAcpAvailability();
    expect(await usage({ includeProviders: ["copilot"] }, 1)).toEqual([[["codex", undefined]]]);
    expect(readFileSync(join(dir, "asked.jsonl"), "utf8").trim().split("\n")).toHaveLength(1);
  });

  it("does not read the plan's usage when Copilot was turned off meanwhile", async () => {
    void (bridge as any).refreshAcpAvailability();
    send({ type: "get_usage", includeProviders: ["copilot"] });
    const from = sent.length;
    send({ type: "get_usage" });
    await next(({ type }) => type === "usage_result", from);
    await (bridge as any).acpDetection;
    await new Promise((resolve) => setTimeout(resolve, 300));
    expect(existsSync(join(dir, "asked.jsonl"))).toBe(false);
  });

  it("does not take the plan's usage away with the late answer to an older request", async () => {
    await (bridge as any).refreshAcpAvailability();
    let answerFirst!: (usage: Json[]) => void;
    vi.spyOn(bridge as any, "antigravityUsage")
      .mockReturnValueOnce(new Promise((resolve) => (answerFirst = resolve)))
      .mockResolvedValue([]);
    const last = () => sent.filter(({ type }) => type === "usage_result").at(-1)?.providers.map(({ provider }: Json) => provider);
    send({ type: "get_usage" });
    await vi.waitFor(() => expect(last()).toEqual(["codex"]));
    send({ type: "get_usage", includeProviders: ["copilot"] });
    await vi.waitFor(() => expect(last()).toEqual(["codex", "copilot"]), { timeout: 4_000 });
    answerFirst([{ provider: "antigravity" }]);
    await new Promise((resolve) => setImmediate(resolve));
    expect(last()).toEqual(["codex", "copilot"]);
  });
});
