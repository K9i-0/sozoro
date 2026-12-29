import { randomUUID } from "node:crypto";
import { mkdirSync, mkdtempSync, realpathSync, rmSync } from "node:fs";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterAll, afterEach, beforeEach, expect, it, vi } from "vitest";
import type { WebSocket } from "ws";
import type { SessionToolHost } from "../session-messaging.js";
import type { BridgeWebSocketServer as Server } from "../websocket.js";
import { commandSchema, type BotRecord } from "./protocol.js";

const mocks = vi.hoisted(() => {
  // Stores without an option of their own are kept under the home directory.
  process.env.HOME = `${process.env.TMPDIR ?? "/tmp"}/sozoro-claude-workers-home-${process.pid}`;
  return { query: vi.fn(), history: vi.fn(), recent: vi.fn() };
});
vi.mock("@anthropic-ai/claude-agent-sdk", async (importOriginal) => ({
  ...(await importOriginal<typeof import("@anthropic-ai/claude-agent-sdk")>()),
  query: mocks.query,
}));
vi.mock("../sessions-index.js", async (importOriginal) => ({
  ...(await importOriginal<typeof import("../sessions-index.js")>()),
  getSessionHistory: mocks.history,
  getAllRecentSessions: mocks.recent,
  renameClaudeSession: vi.fn(async () => true),
}));

const { BridgeWebSocketServer } = await import("../websocket.js");
const { WorkspaceStore } = await import("../workspace-store.js");

/** Claude Code as the SDK shows it: takes prompts, answers when told to. */
class FakeClaude {
  prompts: string[] = [];
  closed = false;
  private queue: unknown[] = [];
  private wake: () => void = () => {};
  setPermissionMode = vi.fn(async (mode: string) => ({ mode: autoWorks || mode !== "auto" ? mode : "default" }));

  constructor(readonly options: Record<string, any>, prompt: AsyncIterable<any>) {
    void (async () => {
      for await (const message of prompt) {
        const { content } = message.message;
        this.prompts.push(typeof content === "string" ? content : content.at(-1).text);
      }
    })();
  }
  get id(): string {
    return this.options.sessionId ?? this.options.resume;
  }
  query() {
    const self = this;
    return {
      async *[Symbol.asyncIterator]() {
        while (!self.closed) {
          while (self.queue.length) yield self.queue.shift();
          await new Promise<void>((resolve) => { self.wake = resolve; });
        }
      },
      close: () => { self.closed = true; self.wake(); },
      supportedCommands: async () => [],
      initializationResult: async () => ({ account: { apiKeySource: "ANTHROPIC_API_KEY" } }),
      setPermissionMode: this.setPermissionMode,
    };
  }
  answer(text: string) {
    this.queue.push(
      { type: "system", subtype: "init", session_id: this.id, model: "opus", apiKeySource: "ANTHROPIC_API_KEY" },
      { type: "assistant", session_id: this.id, message: { id: `m${Math.random()}`, role: "assistant", model: "opus", content: [{ type: "text", text }] } },
      { type: "result", subtype: "success", result: text, session_id: this.id, total_cost_usd: 0, duration_ms: 1 },
    );
    this.wake();
  }
}

let root: string;
let app: string;
let claudes: FakeClaude[];
let autoWorks: boolean;
let bridge: Server;
let bot: BotRecord;
let composed: Map<string, SessionToolHost>;
const run = vi.fn(async (_prompt: string, _tools: SessionToolHost) => "summary");

const manager = () => bridge.sessionManager;
const request = (command: unknown) => bridge.bots.handle(commandSchema.parse(command), {} as WebSocket);
const operations = () => bridge.bots.store.operations;
const toolNames = (claude: FakeClaude) =>
  (claude.options.allowedTools as string[]).map((name) => name.replace("mcp__sozoro__", ""));
const config = () => ({ name: "Ada", provider: "codex", projectIds: [bot?.projectIds[0]] });

async function execute(action: Record<string, unknown>) {
  const operationId = randomUUID();
  await request({ op: "execute", botId: bot.id, operationId, action });
  return () => operations().find((op) => op.id === operationId)!;
}
const start = (extra: object = {}) => execute({
  kind: "start", provider: "claude", projectId: bot.projectIds[0], prompt: "Check the build", useWorktree: false, ...extra,
});
/** One turn of the bot, which uses its tools. */
async function chat<T>(use: (tools: SessionToolHost) => Promise<T>): Promise<T> {
  let result!: T;
  run.mockImplementationOnce(async (_prompt, tools) => { result = await use(tools); return "ok"; });
  await request({ op: "chat", botId: bot.id, text: "Go", messageId: randomUUID() });
  await vi.waitFor(() => expect(bot.busy).toBeFalsy());
  return result;
}

beforeEach(async () => {
  vi.spyOn(console, "log").mockImplementation(() => {});
  root = realpathSync(mkdtempSync(join(tmpdir(), "sozoro-claude-workers-")));
  app = join(root, "app");
  mkdirSync(app);
  vi.stubEnv("SOZORO_BOTS_DIR", join(root, "bots"));
  vi.stubEnv("BRIDGE_BOTS", "1");
  vi.stubEnv("BRIDGE_SESSION_MESSAGING", "1");
  vi.stubEnv("BRIDGE_SESSION_MESSAGING_EXCLUDE_ANTIGRAVITY", "1");
  vi.stubEnv("ANTHROPIC_API_KEY", "test-key");
  claudes = [];
  autoWorks = true;
  run.mockReset().mockResolvedValue("summary");
  mocks.history.mockReset().mockResolvedValue([]);
  mocks.recent.mockReset().mockResolvedValue({ sessions: [], hasMore: false });
  mocks.query.mockReset().mockImplementation(({ options, prompt }) => {
    const claude = new FakeClaude(options, prompt);
    claudes.push(claude);
    return claude.query();
  });
  bridge = new BridgeWebSocketServer({
    server: createServer(), allowedDirs: [root],
    workspaceStore: new WorkspaceStore({ filePath: join(root, "workspaces.json") }),
  });
  bridge.claudeModels = ["default", "opus", "haiku"];
  bridge.claudeModelEfforts = { default: ["high"], opus: ["low", "high"], haiku: [] };
  vi.spyOn(bridge, "refreshClaudeModels").mockResolvedValue();
  vi.spyOn(bridge, "listRecentCodexSessions").mockResolvedValue({ sessions: [], hasMore: false } as never);
  vi.spyOn(bridge, "listRecentAntigravitySessions").mockResolvedValue([]);
  Object.assign(bridge.bots, { agentFactory: () => ({ run, stop: vi.fn() }) });
  composed = new Map();
  const tools = manager().workers.tools.bind(manager().workers);
  vi.spyOn(manager().workers, "tools").mockImplementation((id, normal, botWorker) => {
    const host = tools(id, normal, botWorker);
    composed.set(id, host);
    return host;
  });
  const project = await bridge.workspaceStore!.createProject("App", [app]);
  await request({ op: "create", config: { name: "Ada", provider: "codex", projectIds: [project.id] } });
  bot = bridge.bots.store.bots.at(-1)!;
});
afterEach(() => {
  bridge.close();
  vi.useRealTimers();
  vi.unstubAllEnvs();
  vi.restoreAllMocks();
  rmSync(root, { recursive: true, force: true });
});
afterAll(() => rmSync(process.env.HOME!, { recursive: true, force: true }));

it("starts a Claude worker, reports its answer and closes it when it is complete", async () => {
  const op = await start();
  await vi.waitFor(() => expect(claudes[0]?.prompts).toHaveLength(1));
  const [claude] = claudes;
  expect(claude.options).toMatchObject({ permissionMode: "auto", sessionId: op().target!.conversationId });
  expect(toolNames(claude)).toContain("mark_worker_complete");
  expect(toolNames(claude)).not.toContain("start_worker");
  expect(claude.prompts[0]).toContain("Check the build");
  expect(claude.prompts[0]).toContain(` bot-operation=${op().id}]`);
  const { sessionId, conversationId } = op().target!;
  expect(bridge.bots.scope.targets(bot)).toMatchObject([
    { sessionId, provider: "claude", owned: true, canSend: true, name: "Ada worker1" },
  ]);
  expect(await composed.get(sessionId)!.call("mark_worker_complete", { operationId: op().id }))
    .not.toHaveProperty("isError");

  vi.useFakeTimers({ toFake: ["setTimeout", "clearTimeout"] });
  mocks.history.mockResolvedValue([
    { role: "user", content: claude.prompts[0] }, { role: "assistant", content: "Fine" },
  ]);
  claude.answer("Fine");
  await vi.waitFor(() => expect(op()).toMatchObject({ status: "reply", reply: "Fine" }));
  await vi.advanceTimersByTimeAsync(59_000);
  expect(manager().get(sessionId)).toBeDefined();
  await vi.advanceTimersByTimeAsync(2_000);
  await vi.waitFor(() => expect(manager().get(sessionId)).toBeUndefined());
  expect(mocks.history).toHaveBeenCalledWith(conversationId);
});

it("applies the settings of the bot over the shared ones, and falls back from Auto", async () => {
  bridge.workerStore.saveDefaults({
    ...bridge.workerStore.defaults, claude: { model: "opus", effort: "low", permissionMode: "acceptEdits" },
  });
  await start();
  await vi.waitFor(() => expect(claudes[0]?.prompts).toHaveLength(1));
  expect(claudes[0].options).toMatchObject({ model: "opus", effort: "low", permissionMode: "acceptEdits" });

  const save = (claude: object) =>
    request({ op: "update", botId: bot.id, version: bot.version, config: { ...config(), workerSettings: { claude } } });
  await expect(save({ model: "gpt", effort: "" })).rejects.toThrow("unsupported_model");
  await expect(save({ model: "opus", effort: "max" })).rejects.toThrow("unsupported_effort");
  await save({ model: "haiku", permissionMode: "auto" });
  // An older app leaves the settings out, and they stay.
  await request({ op: "update", botId: bot.id, version: bot.version, config: { ...config(), workerSettings: { codex: {} } } });
  expect(bot.workerSettings).toEqual({ claude: { model: "haiku", permissionMode: "auto" } });
  expect(await request({ op: "list" })).toMatchObject({
    bots: [{ workerSettings: { claude: { model: "haiku", effort: "", permissionMode: "auto" } } }],
  });

  autoWorks = false;
  const op = await start({ useWorktree: false, prompt: "Another", projectId: bot.projectIds[0] });
  await vi.waitFor(() => expect(claudes[1]?.prompts).toHaveLength(1));
  expect(claudes[1].options).toMatchObject({ model: "haiku", permissionMode: "auto" });
  expect(claudes[1].options).not.toHaveProperty("effort");
  expect((manager().get(op().target!.sessionId)!.process as any).permissionMode).toBe("acceptEdits");
});

it("accepts an effort for Claude's default model", async () => {
  const defaults = bridge.workerStore.defaults;
  await request({ op: "setWorkerDefaults", workerDefaults: { ...defaults, claude: { model: "", effort: "high", permissionMode: "" } } });
  await start();
  await vi.waitFor(() => expect(claudes[0]?.prompts).toHaveLength(1));
  expect(claudes[0].options).toMatchObject({ effort: "high" });
  expect(claudes[0].options).not.toHaveProperty("model");
});

it("says so when Claude is not set up", async () => {
  vi.spyOn(console, "error").mockImplementation(() => {});
  for (const name of ["ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "BRIDGE_ALLOW_CLAUDE_OAUTH", "CLAUDE_CODE_USE_BEDROCK", "CLAUDE_CODE_USE_VERTEX"]) {
    vi.stubEnv(name, "");
  }
  const op = await start();
  await vi.waitFor(() => expect(op()).toMatchObject({ status: "failure", error: "claude_unavailable" }));
  expect(claudes).toHaveLength(0);
});

it("finds, reads and resumes past Claude sessions of its projects", async () => {
  const conversationId = randomUUID();
  const row = { provider: "claude", firstPrompt: "Fix login", created: new Date().toISOString(), modified: new Date().toISOString(), gitBranch: "", isSidechain: false };
  mocks.recent.mockResolvedValue({
    sessions: [
      { ...row, sessionId: conversationId, projectPath: app, name: "Login" },
      { ...row, sessionId: randomUUID(), projectPath: root, name: "Elsewhere" },
      { ...row, sessionId: randomUUID(), projectPath: app, name: "Subagent", isSidechain: true },
    ],
    hasMore: false,
  });
  mocks.history.mockResolvedValue([
    { role: "user", content: "Fix login" },
    { role: "user", content: "Skill text", isMeta: true },
    { role: "assistant", content: [{ type: "text", text: "Fixed" }] },
  ]);
  const args = { provider: "claude", conversationId };
  const { list, read, resumed } = await chat(async (tools) => ({
    list: JSON.parse((await tools.call("list_past_sessions", { provider: "claude" })).text),
    read: JSON.parse((await tools.call("read_past_session", args)).text),
    resumed: JSON.parse((await tools.call("resume_session", { ...args, projectId: bot.projectIds[0], prompt: "Continue" })).text),
  }));
  expect(list.sessions).toMatchObject([{ provider: "claude", conversationId, name: "Login", restorable: true }]);
  expect(read.messages).toEqual([{ role: "user", text: "Fix login" }, { role: "assistant", text: "Fixed" }]);
  expect(resumed.executed).toBe(true);
  await vi.waitFor(() => expect(claudes[0]?.prompts).toHaveLength(1));
  expect(claudes[0].options).toMatchObject({ resume: conversationId, permissionMode: "auto" });
  expect(claudes[0].options).not.toHaveProperty("sessionId");
  expect(claudes[0].prompts[0]).toContain("Continue");
  const session = manager().list()[0];
  expect(session).toMatchObject({ claudeSessionId: conversationId });
  expect(manager().get(session.id)!.pastMessages).toHaveLength(3);
});

it("gets a later answer from a Claude session the user started", async () => {
  const id = manager().create(app, { newSessionId: randomUUID() });
  await (manager().get(id)!.process as any).waitUntilReady();
  expect(toolNames(claudes[0])).toEqual(expect.arrayContaining(["start_worker", "ask_user_async"]));
  const op = await execute({ kind: "send", targetId: id, prompt: "Tell me when it is done" });
  await vi.waitFor(() => expect(claudes[0].prompts).toHaveLength(1));
  const tools = composed.get(id)!;
  expect((await tools.call("reply_later", {})).isError).toBeUndefined();
  claudes[0].answer("I will");
  await vi.waitFor(() => expect(op().status).toBe("deferred"));
  expect(await tools.call("send_message", { to: bot.id, message: "Done now" })).toEqual({ text: "Reply delivered." });
  expect(op()).toMatchObject({ status: "reply", reply: "Done now" });
});
