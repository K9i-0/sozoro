import { randomUUID } from "node:crypto";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, describe, expect, it, vi } from "vitest";
import type { WebSocket } from "ws";
import type { BridgeWebSocketServer } from "../websocket.js";
import type { SessionMessengerHost, SessionToolHost } from "../session-messaging.js";
import { isPathAllowed, prepareFileDownload } from "../websocket/file-access.js";
import { enrichRecentSessionWorkspace } from "../websocket/recent-sessions.js";
import { BotCall } from "./calls.js";
import { BotService } from "./service.js";
import { BotStore } from "./store.js";
import { WorkerMailbox } from "./worker-mailbox.js";
import { type BotConfig, type BotTarget, commandSchema } from "./protocol.js";

const cleanup: (() => void)[] = [];
afterEach(() => {
  for (const f of cleanup.splice(0)) f();
  vi.useRealTimers();
  vi.unstubAllEnvs();
});

async function fixture() {
  const root = mkdtempSync(join(tmpdir(), "sozoro-bots-"));
  const store = new BotStore(join(root, "bots"));
  const home = join(root, "project");
  const other = join(root, "other");
  mkdirSync(home);
  mkdirSync(other);
  const config: BotConfig = {
    provider: "codex", name: "Alice", model: "", memory: "my preference", role: "test", projectIds: ["project"],
  };
  const session = (id: string, projectPath = home, provider = "codex") => ({
    id, projectPath, provider, claudeSessionId: id + "-thread", name: "Same",
    process: { isRunning: true }, status: "idle", lastMessage: "private-" + id, additionalRoots: [] as string[],
  });
  const worker = session("worker");
  const mixed = session("mixed");
  mixed.additionalRoots.push(other);
  const sessions = [worker, session("other", other), session("claude", home, "claude"), mixed];
  const projects = [
    { id: "project", rootPaths: [home], name: "Project" },
    { id: "other", rootPaths: [other], name: "Other" },
  ];
  const deliver = vi.fn(() => 1);
  const host: SessionMessengerHost = {
    get: () => undefined, peers: () => [], recent: () => [],
    canDeliver: () => true, deliver, steer: () => false, steerNow: async () => ({ ok: true }),
    replySince: () => ({ kind: "text", text: "result" }),
  };
  const workers = new WorkerMailbox(host);
  const server = {
    platform: process.platform, allowedDirs: [root], pendingSessionWorkspaces: new Map(),
    codexFallbackEffortModels: [],
    workspaceStore: { listProjects: () => projects, getAssignment: () => undefined },
    sessionManager: {
      list: () => sessions, get: (id: string) => sessions.find(s => s.id === id),
      sessionMessenger: {}, workers, setSessionDeliveryBlocked: vi.fn(), sessionMessengerHost: () => host,
    },
    broadcast: vi.fn(), broadcastSessionList: vi.fn(), pushRelay: { isConfigured: false },
    botTokensByClient: new WeakMap(), botPushTokens: new Set(),
  } as unknown as BridgeWebSocketServer;
  const run = vi.fn(async (_prompt: string, _tools: SessionToolHost) => "summary");
  const factory = vi.fn(() => ({ run, stop: vi.fn() }));
  const check = vi.fn(async () => ({ output: "1 GiB", matches: true }));
  const service = new BotService(server, store, factory, check);
  Object.assign(server, { bots: service });
  service.setEnabled(true);
  const socket = {} as WebSocket;
  const request = (cmd: unknown, ws = socket) => service.handle(commandSchema.parse(cmd), ws);
  await request({ op: "create", config });
  const bot = store.bots[0];
  const command = (op: string, data = {}, ws = socket) => request({ op, botId: bot.id, ...data }, ws);
  const message = { operationId: "assign", action: { kind: "send", targetId: worker.id, prompt: "Work" } };
  cleanup.push(() => {
    service.setEnabled(false);
    rmSync(root, { force: true, recursive: true });
  });
  return { root, home, other, config, store, server, service, projects, workers, bot, worker, sessions,
    host, deliver, factory, run, check, socket, command, request, message };
}

describe("bot model settings", () => {
  it("round-trips overrides, keeps them on legacy edits and restarts on effort changes", async () => {
    const { bot, command, config, factory, request, server, store } = await fixture();
    const model = "gpt-dynamic";
    server.codexModels = [model];
    server.codexModelReasoningEfforts = { [model]: ["low", "high"] };
    const update = (changes: Partial<BotConfig>) => command("update", {
      version: bot.version, config: { ...config, model, ...changes },
    });
    await update({ effort: "low" });
    expect(await request({ op: "list" })).toMatchObject({ bots: [{ model, effort: "low" }] });
    expect(await command("get")).toMatchObject({ bot: { model, effort: "low" } });
    expect(new BotStore(store.root).bot(bot.id).effort).toBe("low");
    await command("chat", { text: "status", messageId: "check" });
    const agent = factory.mock.results[0].value;
    await update({ name: "New name" });
    expect(bot.effort).toBe("low");
    expect(agent.stop).not.toHaveBeenCalled();
    await update({ effort: "high" });
    expect(agent.stop).toHaveBeenCalledOnce();
    server.codexModels = [];
    await update({ effort: "high", name: "Still editable" });
    expect(bot.effort).toBe("high");
    await update({ effort: "" });
    expect(bot.effort).toBeUndefined();
    server.codexModels = [model];
    await update({ effort: "low" });
    await update({ model: "legacy-model" });
    expect(new BotStore(store.root).bot(bot.id).effort).toBeUndefined();
    bot.conversationId = "thread";
    await update({ model: "" });
    expect(bot).toMatchObject({ conversationId: "thread", restoreModelDefaults: true });
  });

  it("finishes an active answer with its original agent and applies changes before queued turns", async () => {
    const { bot, config, server, command, factory, run } = await fixture();
    server.codexModels = ["gpt-a"];
    server.codexModelReasoningEfforts = { "gpt-a": ["low", "high"] };
    const update = (effort: string) => command("update", {
      version: bot.version, config: { ...config, model: "gpt-a", effort },
    });
    await update("low");
    let finish!: (text: string) => void;
    run.mockImplementationOnce(() => new Promise(resolve => { finish = resolve; }));
    await command("chat", { text: "first", messageId: "one" });
    const first = factory.mock.results[0].value;
    await update("high");
    expect(bot.effort).toBe("high");
    expect(first.stop).not.toHaveBeenCalled();
    await command("chat", { text: "next", messageId: "two" });
    finish("first reply");
    await vi.waitFor(() => expect(bot.busy).toBe(false));
    expect(first.stop).toHaveBeenCalledOnce();
    expect(factory).toHaveBeenCalledTimes(2);
    expect(bot.messages.slice(-2).map(m => m.text)).toEqual(["first reply", "summary"]);
  });

  it("keeps a live voice call through a model change but revokes it on a scope change", async () => {
    vi.stubEnv("BRIDGE_BOT_CALLS", "1");
    const { command, server, bot, config } = await fixture();
    const connect = vi.spyOn(BotCall.prototype, "connect").mockResolvedValue({});
    cleanup.push(() => connect.mockRestore());
    server.send = vi.fn();
    server.codexModels = ["gpt-a"];
    server.codexModelReasoningEfforts = { "gpt-a": ["low"] };
    await command("call", { callId: "call", targets: [], sdp: "offer" });
    const next = { ...config, model: "gpt-a", effort: "low" };
    await command("update", { version: bot.version, config: next });
    expect(await command("get")).toMatchObject({ bot: { calling: true, effort: "low" } });
    await command("update", { version: bot.version, config: { ...next, projectIds: [] } });
    expect(await command("get")).toMatchObject({ bot: { calling: false } });
  });

  it("rejects unadvertised efforts without changing the profile", async () => {
    const { bot, command, config, server } = await fixture();
    server.codexModels = ["gpt-small", "gpt-6-astra"];
    server.codexFallbackEffortModels = ["gpt-small"];
    server.codexModelReasoningEfforts = { "gpt-small": ["low"], "gpt-6-astra": ["none", "low"] };
    const version = bot.version;
    for (const [model, effort] of [["", "low"], ["other", "low"], ["gpt-small", "high"], ["gpt-small", "low"], ["gpt-6-astra", "none"]]) {
      await expect(command("update", { version, config: { ...config, model, effort } }))
        .rejects.toThrow("unsupported_effort");
    }
    expect(bot).toMatchObject({ version, model: "" });
  });

  it("uses only the selected Antigravity family's thought levels", async () => {
    const { request, config, server, store } = await fixture();
    const catalog = vi.fn().mockResolvedValue({ modelOptions: [
      { id: "flash", thoughtLevels: ["low"] }, { id: "pro", thoughtLevels: ["high"] },
    ] });
    server.antigravityCatalog = catalog;
    const create = (effort: string) => request({
      op: "create", config: { ...config, provider: "antigravity", model: "flash", effort },
    });
    await create("");
    expect(catalog).not.toHaveBeenCalled();
    await expect(create("high")).rejects.toThrow("unsupported_effort");
    await expect(create("low")).resolves.toMatchObject({ bot: { model: "flash", effort: "low" } });
    catalog.mockRejectedValueOnce(new Error("offline"));
    await expect(create("low")).rejects.toThrow("unsupported_effort");
    expect(store.bots).toHaveLength(3);
    const bot = store.bots[2];
    bot.conversationId = "keep-history";
    const edit = (effort: string) => request({
      op: "update", botId: bot.id, version: bot.version,
      config: { ...config, provider: "antigravity", model: "flash", effort },
    });
    await edit("");
    expect(new BotStore(store.root).bot(bot.id)).toMatchObject({
      conversationId: "keep-history", restoreModelDefaults: true,
    });
    await edit("low");
    expect(bot.restoreModelDefaults).toBeUndefined();
  });
});

describe("bot coordination", () => {
  it("saves direct preferences and scoped facts only after a successful answer", async () => {
    const { command, bot, run, service, projects, other, store, config } = await fixture();
    await command("update", { version: bot.version, config: { ...config, role: "" } });
    run.mockImplementationOnce(async (prompt, tools) => {
      expect(prompt).toContain("first real task");
      const save = (kind: string, text: string, projectId?: string) =>
        tools.call("remember", { kind, text, projectId });
      expect((await save("role", "管理担当")).isError).toBe(true);
      expect((await save("role", "レビュー担当")).isError).toBeFalsy();
      expect((await save("preference", "短く報告")).isError).toBeFalsy();
      expect((await save("project", "Dart", "project")).isError).toBe(true);
      await tools.call("read_session", { session: "worker" });
      expect((await save("project", "Dart", "other")).isError).toBe(true);
      expect((await save("project", "token=abc", "project")).isError).toBe(true);
      expect((await save("project", "Dart", "project")).isError).toBeFalsy();
      expect(bot.notes).toBeUndefined();
      return "ok";
    });
    await command("chat", { text: "レビュー担当として短く報告", messageId: "first" });
    await vi.waitFor(() => expect(bot.busy).toBe(false));
    expect(bot.messages.at(-1)?.remembered).toHaveLength(3);
    expect(bot.role).toBe("レビュー担当");
    expect(new BotStore(store.root).bot(bot.id).notes?.map(n => n.text)).toEqual(["短く報告", "Dart"]);
    await command("reset", { version: bot.version });
    expect(bot.notes).toHaveLength(2);
    const roots = projects[0].rootPaths;
    projects[0].rootPaths = [];
    service.reconcileScope();
    expect(JSON.stringify((await command("get")).bot)).not.toContain("Dart");
    expect(readFileSync(join(store.folder(bot.id), "MEMORY.md"), "utf8")).not.toContain("Dart");
    projects[0].rootPaths = roots;
    service.reconcileScope();
    expect(bot.notes).toHaveLength(2);
    projects[0].rootPaths = [other];
    service.reconcileScope();
    expect(bot.notes?.map(n => n.text)).toEqual(["短く報告"]);
    await command("update", { version: bot.version, config, forget: [bot.notes![0].id] });
    expect(bot.notes).toEqual([]);
    expect(readFileSync(join(store.folder(bot.id), "MEMORY.md"), "utf8")).toBe(config.memory);
  });

  it("does not store failed answers, one-turn shares or worker instructions as preferences", async () => {
    const { command, bot, run, workers, message, config } = await fixture();
    await command("update", { version: bot.version, config: { ...config, projectIds: ["project", "other"] } });
    run.mockImplementationOnce(async (_, tools) => {
      await tools.call("remember", { kind: "preference", text: "concise" });
      throw new Error("interrupted");
    });
    await command("chat", { text: "concise", messageId: "first" });
    await vi.waitFor(() => expect(bot.busy).toBe(false));
    expect(bot.notes).toBeUndefined();
    run.mockImplementationOnce(async (_, tools) => {
      expect((await tools.call("remember", { kind: "role", text: "shared" })).isError).toBe(true);
      return "ok";
    });
    await command("chat", { text: "shared", messageId: "next", shareClaude: ["claude"] });
    await vi.waitFor(() => expect(bot.busy).toBe(false));
    expect(bot.messages.at(-1)?.text).toBe("ok");
    run.mockImplementationOnce(async (_, tools) => {
      expect((await tools.call("remember", { kind: "role", text: "result" })).isError).toBe(true);
      await tools.call("read_session", { session: "other" });
      expect((await tools.call("remember", { kind: "project", text: "Dart", projectId: "other" })).isError).toBe(true);
      await tools.call("remember", { kind: "project", text: "Dart", projectId: "project" });
      return "done";
    });
    await command("execute", message);
    workers.turnEnded("worker");
    await vi.waitFor(() => expect(bot.notes?.[0].text).toBe("Dart"));
    expect(bot.role).toBe("test");
  });

  it("offers individual roots and recent folders without granting a whole workspace", async () => {
    const { service, command, config, bot, home, other, projects, root, server, worker } = await fixture();
    projects[0].rootPaths.push(other);
    const recent = join(root, "recent");
    mkdirSync(recent);
    service.scope.rememberRecent([{ projectPath: recent }, { projectPath: "/" }]);
    const folders = service.scope.projects().filter(p => p.folderPath);
    expect(folders.map(p => p.folderPath)).toEqual([home, other, recent]);
    await command("update", { version: bot.version, config: { ...config, projectIds: [folders[0].id, folders[2].id] } });
    expect(service.scope.targets(bot).map(t => t.sessionId)).toEqual(["worker"]);
    server.pendingSessionWorkspaces.set(worker.id, { kind: "project", projectId: "project", rootPaths: [home, other] });
    expect(service.scope.targets(bot)).toEqual([]);
    expect(service.scope.projects(bot).map(p => p.folderPath)).toEqual([home, recent]);
    rmSync(recent, { recursive: true });
    symlinkSync(other, recent);
    expect(service.scope.projects(bot).map(p => p.folderPath)).toEqual([home]);
    await command("update", { version: bot.version, config: { ...config, projectIds: folders.slice(0, 2).map(p => p.id) } });
    expect(service.scope.targets(bot).some(t => t.sessionId === "mixed")).toBe(false);
    await command("update", { version: bot.version, config });
    expect(service.scope.targets(bot).find(t => t.sessionId === "mixed")?.projectId).toBe("project");
  });

  it("keeps an unused Bridge idle and schedules checks only while bots exist", async () => {
    vi.useFakeTimers();
    const { service, server, request, config, root } = await fixture();
    expect(vi.getTimerCount()).toBe(1);
    service.setEnabled(false);
    expect(vi.getTimerCount()).toBe(0);
    service.setEnabled(true);
    expect(vi.getTimerCount()).toBe(1);
    const empty = new BotStore(join(root, "empty"));
    const idle = new BotService(server, empty);
    const save = vi.spyOn(empty, "save");
    idle.setEnabled(true);
    expect(vi.getTimerCount()).toBe(1);
    idle.setEnabled(false);
    expect(save).not.toHaveBeenCalled();
    await request({ op: "create", config });
    expect(vi.getTimerCount()).toBe(1);
    for (const bot of [...service.store.bots]) {
      await request({ op: "delete", botId: bot.id, version: bot.version });
    }
    expect(vi.getTimerCount()).toBe(0);
  });

  it("scopes live targets by all roots and allows Claude only by explicit id for Codex", async () => {
    const { bot, service, command, server, config, root, store } = await fixture();
    const targets = service.scope.targets(bot);
    expect(targets.map(t => t.sessionId)).toEqual(["worker"]);
    const detail = await command("get");
    expect((detail.targets as BotTarget[]).find(t => t.provider === "claude")?.lastMessage).toBeUndefined();
    expect(JSON.stringify(detail)).not.toContain("private-other");
    expect(service.scope.targets(bot, new Set(["claude"]))[1]).toMatchObject({ provider: "claude", canSend: false });
    expect(service.scope.targets({ ...bot, provider: "antigravity" }, new Set(["claude"]))).toEqual(targets.map(t =>
      expect.objectContaining({ sessionId: t.sessionId })));
    expect(isPathAllowed(server, store.folder(bot.id))).toBe(false);
    symlinkSync(store.folder(bot.id), join(root, "link"), "junction");
    expect(isPathAllowed(server, join(root, "link"))).toBe(false);
    await command("update", { version: bot.version, config: { ...config, projectIds: [] } });
    expect(service.scope.targets(bot)).toEqual([]);
  });

  it("keeps bot data private even with unrestricted ordinary file downloads", async () => {
    const { server, store, bot, socket, root, home } = await fixture();
    const send = vi.fn();
    Object.assign(server, { fileDownloadAllowAllPaths: true, send });
    const folder = store.folder(bot.id);
    symlinkSync(folder, join(root, "indirect"), "junction");
    for (const path of [folder, join(root, "indirect")]) {
      await prepareFileDownload(server, socket, {
        type: "prepare_file_download", projectPath: home, requestId: "download", filePath: join(path, "MEMORY.md"),
      });
      expect(send).toHaveBeenLastCalledWith(socket, expect.objectContaining({ errorCode: "file_download_not_allowed" }));
    }
  });

  it("requires one exact proposal, delivers once across clients and preserves full worker text with report linkage", async () => {
    const { command, message, host, workers, store, deliver, run, bot } = await fixture();
    const { action } = message;
    const proposed = await command("propose", { action });
    const operationId = (proposed.operation as { id: string }).id;
    expect(deliver).not.toHaveBeenCalled();
    await expect(command("execute", { operationId, action: { ...action, prompt: "changed" } })).rejects.toThrow("operation_conflict");
    await Promise.all([command("execute", { action, operationId }),
      command("execute", { action, operationId }, {} as WebSocket)]);
    expect(deliver).toHaveBeenCalledTimes(1);
    await expect(command("execute", message)).rejects.toThrow("awaiting_reply");
    const raw = "first" + "a".repeat(30000) + "last";
    host.replySince = () => ({ kind: "text", text: raw });
    workers.turnEnded("worker");
    await vi.waitFor(() => expect(bot.busy).toBe(false));
    expect(store.operations[0]).toMatchObject({ status: "reply", reply: raw, reportId: bot.messages[0].id });
    expect(bot.messages[0]).toMatchObject({ role: "reply", text: "summary", operationId });
    expect((await command("get")).bot).toMatchObject({ reportSessionId: "worker" });
    await command("read", { messageId: bot.messages[0].id });
    expect((await command("get")).bot).not.toHaveProperty("reportSessionId", "worker");
    expect(run.mock.calls[0][0]).toContain("last");
    expect(run.mock.calls[0][0]).not.toContain(raw);
    const tools = run.mock.calls[0][1];
    expect((await tools.call("start_session", {})).isError).toBe(true);
  });

  it("proposes an explicit supplement from chat while retaining the original pending reply", async () => {
    const { command, message, bot, deliver, run, worker, store, workers, host } = await fixture();
    const steer = vi.fn(async () => ({ ok: true as const }));
    host.steerNow = steer;
    await command("execute", message);
    worker.status = "running";
    run.mockImplementationOnce(async (_prompt, tools) => {
      const args = { to: worker.id, message: "One more detail" };
      expect((await tools.call("send_message", args)).isError).toBe(true);
      expect((await tools.call("send_message", { ...args, supplement: "yes" })).isError).toBe(true);
      expect((await tools.call("send_message", { ...args, supplement: true })).isError).not.toBe(true);
      return "Confirm the supplement.";
    });
    await command("chat", { messageId: "add", text: "Send a supplement now." });
    await vi.waitFor(() => expect(bot.busy).toBe(false));
    const proposed = store.operations[1];
    expect(proposed.action).toEqual({ kind: "supplement", prompt: "One more detail", targetId: worker.id });
    expect(proposed.status).toBe("proposed");
    expect(steer).not.toHaveBeenCalled();
    const confirm = { operationId: proposed.id, action: proposed.action };
    await command("execute", confirm);
    await command("execute", confirm);
    expect(steer).toHaveBeenCalledTimes(1);
    expect(proposed.status).toBe("done");
    expect(workers.waiting("worker", bot.id)).toBe(true);
    workers.turnEnded("worker");
    expect(store.operations[0]).toMatchObject({ status: "reply", reply: "result" });
    expect(proposed.reply).toBeUndefined();
    expect(deliver).toHaveBeenCalledTimes(1);
  });

  it("links status-only answers to listed sources and detailed answers only to the sessions actually read", async () => {
    const { command, bot, run, sessions, worker } = await fixture();
    sessions.push({ ...worker, id: "second", claudeSessionId: "second-thread" });
    for (const detail of [false, true]) {
      run.mockImplementationOnce(async (_prompt, tools) => {
        await tools.call("list_sessions", {});
        if (detail) await tools.call("read_session", { session: "second" });
        return "Status";
      });
      await command("chat", { messageId: "query-" + detail, text: "Status?" });
      await vi.waitFor(() => expect(bot.busy).toBe(false));
      const sources = bot.messages.at(-1)?.sources;
      expect(sources?.map(source => source.sessionId)).toEqual(detail ? ["second"] : ["worker", "second"]);
      expect(JSON.stringify(sources)).not.toContain("private-");
    }
  });

  it("accounts for reservations when limiting concurrent workers", async () => {
    const { command, bot, store } = await fixture();
    const start = { kind: "start", provider: "codex", projectId: "project", prompt: "Work", useWorktree: false } as const;
    for (const global of [false, true]) {
      store.operations.length = 0;
      for (let i = 0; i < (global ? 8 : 3); i++) store.operations.push({
        id: randomUUID(), action: start, status: "starting", botId: global ? randomUUID() : bot.id,
        createdAt: 0, updatedAt: 0,
      });
      await command("execute", { operationId: randomUUID(), action: start });
      expect(store.operations.at(-1)).toMatchObject({
        status: "failure", error: global ? "bridge_worker_limit" : "bot_worker_limit",
      });
    }
  });

  it("cancels stale content, prevents double starts, and leaves uncertain operations reviewable across restart", async () => {
    const { command, message, store, bot, deliver } = await fixture();
    await command("propose", { action: message.action });
    const id = store.operations[0].id;
    await command("cancel", { operationId: id });
    await expect(command("execute", { operationId: id, action: message.action })).rejects.toThrow("proposal_unavailable");
    await command("execute", message);
    await command("propose", { action: { kind: "start", provider: "codex", projectId: "project", prompt: "Work", useWorktree: true } });
    const recovered = new BotStore(store.root);
    recovered.recover(Date.now());
    expect(recovered.bot(bot.id).memory).toBe("my preference");
    expect(recovered.operations.map(op => op.status)).toEqual(["cancelled", "unknown", "expired"]);
    expect(deliver).toHaveBeenCalledTimes(1);
  });

  it("refuses a direct operation after its target or confirmed roots changed", async () => {
    const { command, deliver, message, store } = await fixture();
    await expect(command("execute", { ...message,
      expected: { provider: "codex", projectId: "project", conversationId: "prior-thread" },
    })).rejects.toThrow("scope_changed");
    await expect(command("execute", { operationId: "stale-roots",
      action: { kind: "start", provider: "codex", projectId: "project", prompt: "Task", useWorktree: false },
      expected: { roots: ["/another"] },
    })).rejects.toThrow("scope_changed");
    expect(deliver).not.toHaveBeenCalled();
    expect(store.operations).toHaveLength(0);
  });

  it("rechecks queued reports and tool calls when the user removes a project", async () => {
    const { command, message, bot, workers, run, config } = await fixture();
    let complete!: (text: string) => void;
    run.mockImplementationOnce(() => new Promise(resolve => { complete = resolve; }));
    await command("chat", { text: "status", messageId: "one" });
    await command("execute", message);
    workers.turnEnded("worker");
    await command("update", { version: 1, config: { ...config, projectIds: [] } });
    expect((await run.mock.calls[0][1].call("list_sessions", {})).isError).toBe(true);
    complete("stale");
    await vi.waitFor(() => expect(bot.busy).toBe(false));
    expect(run).toHaveBeenCalledTimes(1);
    expect(bot.messages.map(m => m.text)).toEqual(["status"]);
  });

  it("invalidates live promises on project root changes, and never exposes worker ids before publication", async () => {
    const { command, message, workers, store, projects, other, service } = await fixture();
    await command("execute", message);
    await workers.tools("worker").call("reply_later", {});
    workers.turnEnded("worker");
    expect(store.operations[0].status).toBe("deferred");
    projects[0].rootPaths = [other];
    service.reconcileScope();
    expect(workers.waiting("worker")).toBe(false);
    expect(store.operations[0].status).toBe("failure");
    Object.assign(store.operations[0], { status: "starting", action: { kind: "start" } });
    expect(JSON.stringify((await command("get")).operations)).not.toContain("worker-thread");
  });

  it("does not transfer ownership on a fork, deletion, or when ordinary messaging is disabled", async () => {
    const { service, worker, store, bot, server, command, message } = await fixture();
    Object.assign(server.sessionManager, { sessionMessenger: null });
    await expect(command("execute", message)).rejects.toThrow();
    const op = { id: "owner", botId: bot.id, action: { kind: "start" }, target: {
      provider: worker.provider, conversationId: worker.claudeSessionId, sessionId: "old",
    }, status: "reply" };
    store.operations.push(op as typeof store.operations[number]);
    store.save();
    expect(service.scope.targets(bot)[0]).toMatchObject({ canSend: true, owned: true });
    expect(service.scope.targets({ ...bot, id: randomUUID() })[0]).toMatchObject({ canSend: false, owned: false });
    worker.claudeSessionId = "fork";
    expect(service.scope.targets(bot)[0].owned).toBe(false);
    worker.claudeSessionId = "worker-thread";
    await command("delete", { version: bot.version });
    expect(store.bots).toHaveLength(0);
    expect(service.scope.origin(worker as never)).toBe(op);
  });

  it("links a stopped worker by provider and thread, including after restart or bot deletion", async () => {
    const { server, store, home, bot, command } = await fixture();
    Object.assign(server.workspaceStore!, { resolveRecentWorkspace: () => undefined });
    const row = { provider: "codex", sessionId: "saved-thread", projectPath: home };
    const view = (entry = row) => enrichRecentSessionWorkspace(server, entry);
    expect(view()).not.toHaveProperty("botOrigin");
    store.operations.push({
      id: "initial", botId: bot.id, createdAt: 1, updatedAt: 2, status: "reply",
      action: { kind: "start", provider: "codex", projectId: "project", prompt: "Private task", useWorktree: false },
      target: { provider: "codex", conversationId: row.sessionId, sessionId: "gone", name: "Task",
        projectId: "project", projectName: "Project", checkedAt: 2 },
    });
    store.save();
    expect(view()).toMatchObject({
      botOrigin: { botId: bot.id, operationId: "initial", name: bot.name, deleted: false },
    });
    expect(JSON.stringify(view())).not.toContain("Private task");
    expect(view({ ...row, provider: "antigravity" })).not.toHaveProperty("botOrigin");
    expect(view({ ...row, sessionId: "fork" })).not.toHaveProperty("botOrigin");
    expect(view({ ...row, sessionId: "gone" })).not.toHaveProperty("botOrigin");
    await command("delete", { version: bot.version });
    const reloaded = new BotService(server, new BotStore(store.root));
    Object.assign(server, { bots: reloaded });
    expect(view()).toMatchObject({ botOrigin: { botId: bot.id, operationId: "initial", deleted: true } });
    expect(JSON.stringify(view())).not.toContain("Alice");
  });

  it("only claims an unread report with the right message id and opts in to pushes per device", async () => {
    const { command, bot, server, service, socket } = await fixture();
    const second = {} as WebSocket;
    service.registerToken(socket, "first");
    service.registerToken(second, "second");
    await service.handle({ op: "notifications", enabled: true }, socket);
    expect([...server.botPushTokens]).toEqual(["first"]);
    await command("chat", { messageId: "one", text: "hi" });
    await vi.waitFor(() => expect(bot.unread).toBeDefined());
    await command("read", { messageId: "old" });
    expect(bot.unread).toBeTruthy();
    await command("read", { messageId: bot.unread });
    expect(bot.unread).toBeUndefined();
    await service.handle({ op: "notifications", enabled: false }, socket);
    expect(server.botPushTokens.size).toBe(0);
  });

  it("handles a corrupted registry without overwriting it or revealing private threads", async () => {
    const { store, service, server } = await fixture();
    store.privateThreads.add("never-publish");
    service.setEnabled(false);
    const file = join(store.root, "state.json");
    writeFileSync(file, "damaged");
    const registry = new BotStore(store.root);
    const disabled = new BotService(server, registry);
    disabled.setEnabled(true);
    expect(disabled.capabilities).toEqual([]);
    expect(registry.privateThreads.has("never-publish")).toBe(true);
    expect(() => registry.save()).toThrow("invalid_store");
    expect(readFileSync(file, "utf8")).toBe("damaged");
  });

  it.each([
    ["once", "NO_REPLY", true],
    ["condition", "NO_REPLY", false],
    ["condition", "NO_REPLY is not a command", true],
  ] as const)("only silences an exact recurring NO_REPLY (%s / %s)", async (mode, answer, notify) => {
    vi.useFakeTimers();
    const { bot, check, run, command, store } = await fixture();
    run.mockResolvedValue(answer);
    const action = { kind: "watch", watch: {
      projectId: "project", name: "Free disk", at: Date.now() + 12_000, mode,
      timeZone: "UTC", check: "disk", intervalMinutes: 5, thresholdGB: 3,
    } };
    await command("propose", { action });
    await vi.advanceTimersByTimeAsync(4000);
    expect(bot.watches).toHaveLength(0);
    expect(check).not.toHaveBeenCalled();
    await command("execute", { operationId: store.operations[0].id, action });
    await vi.advanceTimersByTimeAsync(10_000);
    expect(check).toHaveBeenCalledOnce();
    expect(run).toHaveBeenCalledOnce();
    expect(bot.messages.length).toBe(notify ? 1 : 0);
    expect(!!bot.unread).toBe(notify);
    expect(bot.watches[0].state).toBe(mode === "once" ? "done" : "active");
    await command("chat", { messageId: "user", text: "What changed?" });
    await vi.advanceTimersByTimeAsync(10);
    expect(bot.messages.at(-1)).toMatchObject({ role: "assistant", text: answer });
    expect(bot.unread).toBe(bot.messages.at(-1)?.id);
  });

  it("preserves the active watch until the exact replacement is approved", async () => {
    vi.useFakeTimers();
    const { command, store, bot } = await fixture();
    const watch = {
      projectId: "project", name: "Daily disk", at: Date.now() + 60_000, mode: "change",
      timeZone: "UTC", check: "disk", intervalMinutes: 10,
    };
    const first = { kind: "watch", watch };
    await command("execute", { operationId: "first", action: first });
    const watchId = bot.watches[0].id;
    const next = { ...first, watch: { ...watch, intervalMinutes: 30 }, version: 1, watchId };
    await command("propose", { action: next });
    const operationId = store.operations.at(-1)!.id;
    expect(bot.watches[0].spec.intervalMinutes).toBe(10);
    await command("cancel", { operationId });
    expect(bot.watches[0].spec.intervalMinutes).toBe(10);
    await command("propose", { action: next });
    const newer = store.operations.at(-1)!.id;
    await command("execute", { operationId: "pause", action: { kind: "pauseWatch", watchId, version: 1 } });
    await expect(command("execute", { operationId: newer, action: next })).rejects.toThrow("watch_changed");
    expect(bot.watches[0]).toMatchObject({ version: 2, state: "paused" });
  });

  it("rejects arbitrary watch commands, unknown providers, and unbounded text", () => {
    const start = { kind: "start", prompt: "hello", projectId: "project", useWorktree: false };
    const validate = (action: unknown) => commandSchema.safeParse({ op: "propose", botId: randomUUID(), action }).success;
    expect(validate(start)).toBe(false);
    expect(validate({ ...start, provider: "claude" })).toBe(false);
    expect(validate({ ...start, provider: "codex", prompt: "x".repeat(12001) })).toBe(false);
    expect(validate({ kind: "watch", watch: { command: "sh" } })).toBe(false);
  });
});
