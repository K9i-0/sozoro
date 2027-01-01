import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { execFileSync } from "node:child_process";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { hasSavedWorkerTurn } from "../bots/past-sessions.js";
import type { BotRecord } from "../bots/protocol.js";
import { DebugTraceStore } from "../debug-trace-store.js";
import { BridgeWebSocketServer } from "../websocket.js";
import { resumeBotWorker } from "../websocket/handlers/session-start.js";
import { WorkspaceStore } from "../workspace-store.js";

type Json = Record<string, any>;

/** A `copilot --acp` that answers every prompt and writes down what it got. */
const CLI = `#!${process.execPath}
const fs = require("node:fs"), path = require("node:path");
if (process.argv.includes("--help")) { console.log("  --acp  Start as an ACP server"); process.exit(); }
let session, approval = "off", model = "gpt", effort = "low";
// In one step: the test reads the file at any time.
const save = () => {
  const file = path.join(__dirname, session.id + ".json");
  fs.writeFileSync(file + ".new", JSON.stringify({ ...session, approval, model, effort }));
  fs.renameSync(file + ".new", file);
};
const send = (message) => process.stdout.write(JSON.stringify({ jsonrpc: "2.0", ...message }) + "\\n");
const text = (sessionUpdate, text, messageId) => send({ method: "session/update", params: { sessionId: session.id, update: { sessionUpdate, messageId, content: { type: "text", text } } } });
const select = (id, currentValue, values, category = id) => ({ id, category, type: "select", name: id, currentValue, options: values.map((value) => ({ value, name: value })) });
const MODE = "https://agentclientprotocol.com/protocol/session-modes#agent";
const config = () => ({ configOptions: [select("mode", MODE, [MODE]), select("model", model, ["gpt", "sonnet"]), select("reasoning_effort", effort, ["low", "high"], "thought_level"), select("allow_all", approval, ["off", "auto", "on"])] });
const handle = {
  initialize: () => ({ agentInfo: { version: "1" }, agentCapabilities: { loadSession: true, sessionCapabilities: { list: {}, close: {} } } }),
  "session/new": ({ cwd, mcpServers }) => { session = { id: "c" + process.pid, cwd, mcpServers, turns: [] }; save(); return { sessionId: session.id, ...config() }; },
  "session/load": ({ sessionId, mcpServers }) => {
    session = JSON.parse(fs.readFileSync(path.join(__dirname, sessionId + ".json"), "utf8"));
    for (const turn of session.turns) { text("user_message_chunk", turn); text("agent_message_chunk", "did " + turn, "m"); }
    if (mcpServers.length) { session.mcpServers = mcpServers; save(); }
    return config();
  },
  "session/list": () => ({ sessions: fs.readdirSync(__dirname).filter((name) => /^c\\d+\\.json$/.test(name))
    .map((name) => JSON.parse(fs.readFileSync(path.join(__dirname, name), "utf8")))
    .filter((s) => s.turns.length).map((s) => ({ sessionId: s.id, cwd: s.cwd, title: "Titled", updatedAt: "2026-12-01T00:00:00Z" })) }),
  "session/set_config_option": ({ configId, value }) => {
    if (configId === "allow_all") approval = value; else if (configId === "model") model = value; else if (configId === "reasoning_effort") effort = value;
    if (session) save();
    return config();
  },
  "session/prompt": ({ prompt }) => {
    const turn = prompt.find(({ type }) => type === "text").text;
    session.turns.push(turn); save();
    text("agent_message_chunk", "did " + turn.split("\\n")[1], "m");
    return { stopReason: "end_turn" };
  },
  "session/close": () => ({}),
};
require("node:readline").createInterface({ input: process.stdin }).on("line", (line) => {
  const { id, method, params } = JSON.parse(line);
  if (method && handle[method]) send({ id, result: handle[method](params) });
});
`;

describe.skipIf(process.platform === "win32")("Copilot among the other agents", () => {
  let dir: string;
  let app: string;
  let bridge: BridgeWebSocketServer;

  beforeEach(async () => {
    vi.spyOn(console, "log").mockImplementation(() => {});
    dir = realpathSync(mkdtempSync(join(tmpdir(), "sozoro-copilot-workers-")));
    app = join(dir, "app");
    mkdirSync(app);
    mkdirSync(join(dir, "cli"));
    const bin = join(dir, "cli", "copilot");
    writeFileSync(bin, CLI);
    chmodSync(bin, 0o755);
    vi.stubEnv("SOZORO_COPILOT_BIN", bin);
    vi.stubEnv("SOZORO_BOTS_DIR", join(dir, "bots"));
    vi.stubEnv("BRIDGE_BOTS", "1");
    vi.stubEnv("BRIDGE_SESSION_MESSAGING", "1");
    // Leaves out Antigravity only.
    vi.stubEnv("BRIDGE_SESSION_MESSAGING_EXCLUDE_ANTIGRAVITY", "1");
    bridge = new BridgeWebSocketServer({
      server: createServer(),
      allowedDirs: [dir],
      debugTraceStore: new DebugTraceStore(join(dir, "debug")),
      detectAcpProvider: async (id) => id === "copilot",
      workspaceStore: new WorkspaceStore({ filePath: join(dir, "workspaces.json") }),
    });
    await (bridge as any).refreshAcpAvailability();
    // The tools are handed out by a listener of their own.
    await vi.waitFor(() => expect((bridge.sessionManager as any).sessionToolRelay.isReady).toBe(true), { timeout: 4_000 });
  });
  afterEach(async () => {
    bridge.close();
    await bridge.debugTraceStore.flush();
    vi.unstubAllEnvs();
    vi.restoreAllMocks();
    rmSync(dir, { recursive: true, force: true });
  });

  const manager = () => bridge.sessionManager;
  const stored = (conversationId: string): Json =>
    JSON.parse(readFileSync(join(dir, "cli", `${conversationId}.json`), "utf8"));
  const conversation = (id: string) => manager().get(id)!.claudeSessionId!;
  const workers = () => manager().list().filter(({ id }) => manager().isWorker(id));
  /** Reaches the Bridge the way the MCP server started by the CLI does. */
  const relay = async (conversationId: string, body: Json): Promise<Json> => {
    const env = Object.fromEntries(stored(conversationId).mcpServers[0].env.map(({ name, value }: Json) => [name, value]));
    const response = await fetch(env.CCPOCKET_SESSION_TOOLS_URL, {
      method: "POST", headers: { Authorization: `Bearer ${env.CCPOCKET_SESSION_TOOLS_TOKEN}` }, body: JSON.stringify(body),
    });
    return response.json() as Promise<Json>;
  };
  const tools = async (id: string) =>
    (await relay(id, { op: "list" })).tools.map(({ name }: Json) => name as string);
  const open = async (options: Json = {}) => {
    const id = manager().create(app, {}, undefined, undefined, "copilot", undefined, undefined, options);
    await (manager().get(id)!.process as any).waitUntilReady();
    await manager().waitForPendingMessages(id);
    return id;
  };

  it("announces what it can do", () => {
    expect((bridge as any).protocolCapabilities()).toContain("copilot_sozoro_tools_v1");
    expect(manager().relaysSessionToolsToAntigravity).toBe(false);
  });

  it("starts a worker, gets its answer, and has the tools again after a resume", async () => {
    const parent = await open();
    const id = conversation(parent);
    expect(await tools(id)).toEqual([
      "list_sessions", "send_message", "read_session", "reply_later",
      "start_worker", "stop_worker", "get_worker_context", "update_worker_policy", "ask_user_async",
    ]);
    const start = (args: Json) => relay(id, { op: "call", name: "start_worker", arguments: { provider: "copilot", prompt: "Check it", ...args } });
    expect(await start({ model: "sonnet", effort: "high" })).toMatchObject({ text: expect.stringContaining("; copilot)") });
    const [worker] = workers();
    expect(worker).toMatchObject({ provider: "copilot", projectPath: app });
    const workerId = conversation(worker.id);
    expect(stored(workerId)).toMatchObject({ approval: "auto", model: "sonnet", effort: "high" });
    expect(await tools(workerId)).toEqual(["list_sessions", "send_message", "read_session", "reply_later", "mark_worker_complete"]);
    await vi.waitFor(() => expect(stored(id).turns[0]).toContain("sozoro reply from"), { timeout: 4_000 });
    expect(stored(id).turns[0]).toContain("did Check it");
    expect(await start({ model: "opus" })).toMatchObject({ isError: true, text: expect.stringContaining("Available: gpt, sonnet") });

    // What closes a finished worker by itself.
    const marker = stored(workerId).turns[0].match(/worker-assignment=[\w-]+/)[0];
    expect(await hasSavedWorkerTurn(bridge, "copilot", workerId, app, marker)).toBe(true);
    expect(await hasSavedWorkerTurn(bridge, "copilot", workerId, app, "worker-assignment=other")).toBe(false);

    manager().destroy(worker.id);
    await expect(relay(workerId, { op: "list" })).resolves.toEqual({ error: "Unknown token" });
    const resumed = await open({ sessionId: workerId });
    expect(manager().isWorker(resumed)).toBe(true);
    expect(await tools(workerId)).toContain("mark_worker_complete");
  });

  it("follows the worker policy", async () => {
    await bridge.workspaceStore!.createProject("App", [app]);
    const id = conversation(await open());
    const call = (name: string, args: Json = {}) => relay(id, { op: "call", name, arguments: args });
    const context = () => call("get_worker_context", { include_usage: false });
    expect(await context()).toMatchObject({ text: expect.stringContaining("- copilot: models=") });
    expect(await call("update_worker_policy", { scope: "global", disabled_providers: "copilot" })).toHaveProperty("isError", true);
    bridge.workerPolicyStore.replaceScope({ version: bridge.workerPolicyStore.version, scope: "global", disabledProviders: ["copilot"] });
    expect(await context()).toMatchObject({ text: expect.stringContaining("- copilot: DISABLED by worker policy") });
    expect(await call("start_worker", { provider: "copilot", prompt: "Check it" }))
      .toMatchObject({ isError: true, text: expect.stringContaining("disabled for workers") });
    expect(workers()).toEqual([]);

    // An agent is not told about a CLI that is not there.
    (bridge as any).availableAcpProviders.delete("copilot");
    expect(await context()).not.toMatchObject({ text: expect.stringContaining("- copilot:") });
  });

  it("can only ask the user while session messaging is off", async () => {
    bridge.close();
    vi.stubEnv("BRIDGE_SESSION_MESSAGING", "0");
    bridge = new BridgeWebSocketServer({
      server: createServer(), allowedDirs: [dir], debugTraceStore: new DebugTraceStore(join(dir, "debug")),
    });
    const [server] = stored(conversation(await open())).mcpServers;
    expect(server.args).toContain("--question-only");
    expect(server.env).toEqual([]);
  });

  it("works for a bot, which finds and reads the conversation later", async () => {
    const request = (command: Json) => bridge.bots.handle(command as never, {} as never);
    const project = await bridge.workspaceStore!.createProject("App", [app]);
    await request({ op: "create", config: {
      name: "Ada", provider: "copilot", model: "", role: "", memory: "", projectIds: [project.id],
      workerSettings: { copilot: { model: "gpt", effort: "high", permissionMode: "default" } },
    } });
    const bot = bridge.bots.store.bots.at(-1)! as BotRecord;
    expect(await request({ op: "list" })).toMatchObject({
      bots: [{ provider: "copilot", workerSettings: { copilot: { model: "gpt", effort: "high", permissionMode: "default" } } }],
      workerDefaults: { copilot: { model: "", effort: "", permissionMode: "" } },
    });
    await request({ op: "execute", botId: bot.id, operationId: "op-1", action: {
      kind: "start", provider: "copilot", projectId: project.id, prompt: "Look around", useWorktree: false,
    } });
    const operation = () => bridge.bots.store.operations[0];
    // The worker is done; what the bot then says about it is another matter.
    Object.assign(bridge.bots, { agentFactory: () => ({ run: vi.fn(async () => "summary"), stop: vi.fn() }) });
    await vi.waitFor(() => expect(operation()).toMatchObject({ status: "reply", reply: "did Look around" }), { timeout: 4_000 });
    const { conversationId, sessionId } = operation().target!;
    expect(stored(conversationId!)).toMatchObject({ approval: "off", model: "gpt", effort: "high" });

    manager().destroy(sessionId);
    const { readBotPastSession, listBotPastSessions } = await import("../bots/past-sessions.js");
    const { store, scope } = bridge.bots;
    expect(await listBotPastSessions(bridge, store, scope, bot, { provider: "copilot" }))
      .toMatchObject([{ provider: "copilot", conversationId, restorable: true }]);
    const past = await readBotPastSession(bridge, store, scope, bot, "copilot", conversationId!);
    expect(past.messages.map(({ role }) => role)).toEqual(["user", "assistant"]);
    expect(past.messages[0].text).toContain("Look around");
  });

  it("resumes a bot's worker on its branch when the worktree is gone", async () => {
    const git = (...args: string[]) => execFileSync("git", args, { cwd: app, encoding: "utf8" });
    git("init", "-q", "-b", "main");
    git("-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-q", "--allow-empty", "-m", "start");
    git("branch", "feature");
    const project = await bridge.workspaceStore!.createProject("App", [app]);
    const first = await open();
    const conversationId = conversation(first);
    manager().destroy(first);
    vi.spyOn(bridge.worktreeStore, "get").mockReturnValue({
      worktreePath: join(dir, "gone"), worktreeBranch: "feature", projectPath: app,
    });
    vi.spyOn(bridge.worktreeStore, "set").mockImplementation(() => {});
    const worker = await resumeBotWorker(bridge, { provider: "copilot", projectId: project.id, conversationId });
    expect(worker.worktreePath).toBeDefined();
    expect(execFileSync("git", ["branch", "--show-current"], { cwd: worker.worktreePath, encoding: "utf8" }).trim()).toBe("feature");
  });

  it("asks before the shared settings let its workers do everything", async () => {
    const request = (command: Json) => bridge.bots.handle(command as never, {} as never);
    const { workerDefaults } = await request({ op: "workerDefaults" }) as Json;
    const next = { ...workerDefaults, copilot: { model: "", effort: "", permissionMode: "bypassPermissions" } };
    await expect(request({ op: "setWorkerDefaults", workerDefaults: next })).rejects.toThrow("invalid_arguments");
    await request({ op: "setWorkerDefaults", workerDefaults: next, confirmFullAccess: true });
    expect(existsSync(join(dir, "bots", "workers.json"))).toBe(true);
    expect(bridge.workerStore.defaults.copilot.permissionMode).toBe("bypassPermissions");
  });
});
