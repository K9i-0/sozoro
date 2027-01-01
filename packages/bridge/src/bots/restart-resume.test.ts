import sharp from "sharp";
import { randomUUID } from "node:crypto";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, describe, expect, it, vi } from "vitest";
import type { WebSocket } from "ws";
import type { BridgeWebSocketServer } from "../websocket.js";
import type { SessionMessengerHost, SessionToolHost } from "../session-messaging.js";
import { BotService } from "./service.js";
import { canonical } from "./scope.js";
import { BotStore } from "./store.js";
import { WorkerMailbox } from "./worker-mailbox.js";
import { type BotConfig, type BotOperation, type BotWorkerSettings, commandSchema } from "./protocol.js";

// Never read the conversations of the person who runs the tests.
vi.mock("../sessions-index.js", async (importOriginal) => ({
  ...(await importOriginal<typeof import("../sessions-index.js")>()),
  getAllRecentSessions: vi.fn(async () => ({ sessions: [], hasMore: false })),
}));

const cleanups: (() => void)[] = [];
afterEach(() => {
  for (const fn of cleanups.splice(0)) fn();
  vi.unstubAllEnvs();
  vi.restoreAllMocks();
});

interface FakeSession {
  id: string;
  projectPath: string;
  provider: "codex" | "antigravity" | "claude";
  claudeSessionId?: string;
  name?: string;
  status: string;
  lastMessage?: string;
  additionalRoots: string[];
  worktreePath?: string;
  process: {
    isRunning: boolean;
    sessionId?: string;
    permissionMode?: string;
    approvalPolicy?: string;
    approvalsReviewer?: string;
    codexPermissionsMode?: string;
    settings?: { baseModel?: string; thoughtLevel?: string };
    renameThread?: (name: string) => Promise<void>;
    waitUntilReady: () => Promise<void>;
  };
}

async function createEnv(options: {
  initialSessions?: FakeSession[];
  codexHistory?: Array<{ provider: "codex"; sessionId: string; projectPath: string; name?: string; summary?: string; modified: string }>;
  agyHistory?: Array<{ provider: "antigravity"; sessionId: string; projectPath: string; name?: string; summary?: string; firstPrompt: string; created: string; modified: string; gitBranch: string; isSidechain: false }>;
  existingStoreRoot?: string;
  existingProjects?: Array<{ id: string; rootPaths: string[]; name: string }>;
  existingAllowedRoot?: string;
} = {}) {
  const root = options.existingAllowedRoot ?? mkdtempSync(join(tmpdir(), "sozoro-bot-resume-"));
  const botsDir = options.existingStoreRoot ?? join(root, "bots");
  const home = join(root, "project");
  const other = join(root, "other");
  mkdirSync(home, { recursive: true });
  mkdirSync(other, { recursive: true });

  const store = new BotStore(botsDir);
  const sessions: FakeSession[] = [...(options.initialSessions ?? [])];
  const projects = options.existingProjects ?? [
    { id: "project", rootPaths: [home], name: "Sozoro" },
    { id: "other", rootPaths: [other], name: "Secret" },
  ];

  const deliver = vi.fn(() => 1);
  const steerNow = vi.fn(async () => ({ ok: true as const }));
  const recentMessages = new Map<string, Array<{ role: "user" | "assistant"; text: string }>>();
  const host: SessionMessengerHost = {
    get: () => undefined,
    peers: () => [],
    recent: (id: string) => recentMessages.get(id) ?? [],
    canDeliver: () => true,
    deliver,
    steer: () => false,
    steerNow,
    replySince: () => ({ kind: "text", text: "worker-done" }),
  };
  const workers = new WorkerMailbox(host);
  const destroySession = vi.fn((id: string) => {
    const idx = sessions.findIndex(s => s.id === id);
    if (idx >= 0) sessions.splice(idx, 1);
  });
  const prepareWorkerRelay = vi.fn(async () => {});
  const releaseDeferredProcessMessages = vi.fn();

  let createdCounter = 0;
  let nextCreateWait: Promise<void> | undefined;
  let nextResumeWait: Promise<void> | undefined;
  let nextResumeError: Error | undefined;

  const createWorker = vi.fn((_server: BridgeWebSocketServer, action: { provider: "codex" | "antigravity"; projectId: string; rootPath?: string; useWorktree: boolean }, folder?: string, settings?: BotWorkerSettings) => {
    createdCounter++;
    const id = `live-${action.provider}-${createdCounter}`;
    const convId = `conv-${action.provider}-${createdCounter}`;
    const proj = projects.find(p => p.id === action.projectId);
    const created: FakeSession = {
      id,
      projectPath: action.rootPath ?? folder ?? proj?.rootPaths[0] ?? home,
      provider: action.provider,
      claudeSessionId: convId,
      name: `${action.provider}-${createdCounter}`,
      status: "starting",
      additionalRoots: [],
      process: {
        isRunning: true,
        sessionId: convId,
        renameThread: vi.fn(async () => {}),
        permissionMode: settings?.antigravity?.permissionMode || "auto",
        approvalPolicy: "on-request",
        approvalsReviewer: settings?.codex?.permissionMode === "default" ? "user" : "auto_review",
        settings: { baseModel: settings?.antigravity?.model, thoughtLevel: settings?.antigravity?.effort },
        waitUntilReady: async () => {
          if (nextCreateWait) {
            const p = nextCreateWait;
            nextCreateWait = undefined;
            await p;
          }
          created.status = "idle";
        },
      },
    };
    sessions.push(created);
    return created as never;
  });

  const resumeWorker = vi.fn(async (_server: BridgeWebSocketServer, action: { provider: "codex" | "antigravity"; projectId: string; rootPath?: string; conversationId: string }, folder?: string, savedWorktreePath?: string, settings?: BotWorkerSettings) => {
    if (nextResumeError) {
      const err = nextResumeError;
      nextResumeError = undefined;
      throw err;
    }
    createdCounter++;
    const id = `resumed-${action.provider}-${createdCounter}`;
    const proj = projects.find(p => p.id === action.projectId);
    const resumed: FakeSession = {
      id,
      projectPath: action.rootPath ?? folder ?? proj?.rootPaths[0] ?? home,
      provider: action.provider,
      claudeSessionId: action.conversationId,
      name: `Restored ${action.provider}`,
      status: "idle",
      additionalRoots: [],
      worktreePath: savedWorktreePath,
      process: {
        isRunning: true,
        sessionId: action.conversationId,
        permissionMode: settings?.antigravity?.permissionMode || "auto",
        approvalPolicy: "on-request",
        approvalsReviewer: settings?.codex?.permissionMode === "default" ? "user" : "auto_review",
        settings: { baseModel: settings?.antigravity?.model, thoughtLevel: settings?.antigravity?.effort },
        waitUntilReady: async () => {
          if (nextResumeWait) {
            const p = nextResumeWait;
            nextResumeWait = undefined;
            await p;
          }
        },
      },
    };
    sessions.push(resumed);
    return resumed as never;
  });

  const server = {
    platform: process.platform,
    allowedDirs: [root],
    pendingSessionWorkspaces: new Map(),
    codexFallbackEffortModels: [],
    workspaceStore: { listProjects: () => projects, getAssignment: () => undefined },
    archiveStore: { archivedIds: () => new Set<string>() },
    worktreeStore: { get: () => undefined },
    antigravityStore: { get: () => undefined, setName: vi.fn(async () => {}) },
    listRecentCodexSessions: vi.fn(async () => ({ sessions: options.codexHistory ?? [], hasMore: false })),
    listRecentAntigravitySessions: vi.fn(async () => options.agyHistory ?? []),
    sessionManager: {
      list: () => sessions,
      renameSession(id: string, name: string) {
        sessions.find(s => s.id === id)!.name = name;
        return true;
      },
      get: (id: string) => sessions.find(s => s.id === id),
      summary: (id: string) => sessions.find(s => s.id === id),
      sessionMessenger: {},
      relaysSessionToolsToAntigravity: true,
      workers,
      setSessionDeliveryBlocked: vi.fn(),
      sessionMessengerHost: () => host,
      prepareWorkerRelay,
      hasPendingMessages: () => false,
      waitForPendingMessages: async () => {},
      releaseDeferredProcessMessages,
    },
    destroySession,
    broadcast: vi.fn(),
    broadcastSessionList: vi.fn(),
    broadcastSessionMessage: vi.fn(),
    debugEvents: new Map(),
    debugTraceStore: { record: vi.fn() },
    notifiedPermissionToolUses: new Set(),
    pushRelay: { isConfigured: false },
    botTokensByClient: new WeakMap(),
    botPushTokens: new Set(),
  } as unknown as BridgeWebSocketServer;

  const run = vi.fn(async (_prompt: string, _tools: SessionToolHost) => "ok");
  const factory = vi.fn(() => ({ run, stop: vi.fn() }));
  const service = new BotService(server, store, factory, undefined, undefined, { createWorker, resumeWorker });
  Object.assign(server, { bots: service });
  service.setEnabled(true);

  const socket = {} as WebSocket;
  const request = (cmd: unknown, ws = socket) => service.handle(commandSchema.parse(cmd), ws);

  let bot = store.bots[0];
  if (!bot) {
    const config: BotConfig = {
      provider: "codex",
      name: "Sozoro Dev",
      model: "",
      memory: "",
      role: "Development manager",
      projectIds: ["project"],
    };
    await request({ op: "create", config });
    bot = store.bots[0];
  }
  const command = (op: string, data = {}, ws = socket) => request({ op, botId: bot.id, ...data }, ws);

  cleanups.push(() => {
    service.setEnabled(false);
    if (!options.existingAllowedRoot) rmSync(root, { force: true, recursive: true });
  });

  return {
    root, botsDir, home, other, store, server, service, projects, sessions, workers, bot,
    host, deliver, steerNow, recentMessages, run, factory, request, command,
    createWorker, resumeWorker, destroySession,
    setNextCreateWait: (p: Promise<void>) => { nextCreateWait = p; },
    setNextResumeWait: (p: Promise<void>) => { nextResumeWait = p; },
    setNextResumeError: (e: Error) => { nextResumeError = e; },
  };
}

describe("worker launch settings", () => {
  const defaults = {
    version: 0, codex: { model: "gpt-a", effort: "high", permissionMode: "" },
    antigravity: { model: "flash", effort: "high", permissionMode: "" },
  };
  function catalog(server: BridgeWebSocketServer) {
    server.codexModels = ["gpt-a", "gpt-b", "gpt-c"];
    server.codexModelReasoningEfforts = { "gpt-a": ["low", "high"], "gpt-b": ["high"], "gpt-c": ["low"] };
    server.antigravityCatalog = vi.fn().mockResolvedValue({ modelOptions: [
      { id: "flash", thoughtLevels: ["low", "high"] },
      { id: "pro", thoughtLevels: ["high"] },
      { id: "mini", thoughtLevels: ["low"] },
    ] });
  }

  it.each(["codex", "antigravity"] as const)("resolves each field at start and again on stopped resume (%s)", async provider => {
    const env = await createEnv();
    catalog(env.server);
    await env.request({ op: "setWorkerDefaults", workerDefaults: defaults });
    const permission = provider === "codex" ? { permissionMode: "default" } : {};
    const config = {
      provider: "codex", name: "Dev", projectIds: ["project"],
      workerSettings: { [provider]: { ...permission, effort: "low" } },
    };
    await env.command("update", { version: env.bot.version, config });
    const action = { kind: "start", provider, projectId: "project", prompt: "work", useWorktree: false };
    await env.command("execute", { operationId: randomUUID(), action });
    await vi.waitFor(() => expect(env.deliver).toHaveBeenCalledOnce());
    expect(env.createWorker).toHaveBeenCalledWith(env.server, expect.objectContaining(action), undefined, {
      [provider]: { ...permission, model: defaults[provider].model, effort: "low" },
    });
    const conversationId = env.sessions[0].claudeSessionId;
    const resume = { kind: "resume", provider, projectId: "project", conversationId };
    const model = provider === "codex" ? "gpt-b" : "pro";
    await env.request({ op: "setWorkerDefaults", workerDefaults: {
      ...defaults, version: 1, [provider]: { model, effort: "high", permissionMode: "default" },
    } });
    await env.command("execute", { operationId: randomUUID(), action: resume });
    expect(env.resumeWorker).not.toHaveBeenCalled();
    env.service.setEnabled(false);

    const after = await createEnv({
      existingStoreRoot: env.botsDir, existingAllowedRoot: env.root, existingProjects: env.projects,
    });
    catalog(after.server);
    await after.command("execute", { operationId: randomUUID(), action: resume });
    await vi.waitFor(() => expect(after.resumeWorker).toHaveBeenCalledOnce());
    // The old low override is now incompatible. Use the shared level without
    // losing the user's choice. Antigravity also picks up the shared mode.
    expect(after.resumeWorker).toHaveBeenCalledWith(after.server, expect.objectContaining(resume), undefined, undefined, {
      [provider]: { permissionMode: "default", model, effort: "high" },
    });
    expect(after.bot.workerSettings).toEqual(config.workerSettings);
  });

  it.each([
    ["codex", "autoReview", "fullAccess"],
    ["antigravity", "auto", "bypassPermissions"],
  ] as const)("honors explicit Auto, then a permission-only default, and aborts after revocation (%s)", async (provider, auto, elevated) => {
    const env = await createEnv();
    const empty = { model: "", effort: "", permissionMode: "" };
    const snapshot = { version: 0, codex: empty, antigravity: empty };
    await env.request({
      op: "setWorkerDefaults", confirmFullAccess: true,
      workerDefaults: { ...snapshot, [provider]: { ...empty, permissionMode: elevated } },
    });
    const change = (permissionMode: string) => env.command("update", {
      version: env.bot.version, workerDefaultsVersion: 1,
      config: {
        provider: "codex", name: "Dev", projectIds: ["project"],
        workerSettings: { [provider]: { permissionMode } },
      },
    });
    const start = (prompt: string) => env.command("execute", {
      operationId: randomUUID(), action: { kind: "start", provider, projectId: "project", prompt, useWorktree: false },
    });
    await change(auto);
    await start("first");
    await vi.waitFor(() => expect(env.deliver).toHaveBeenCalledOnce());
    expect(env.createWorker.mock.calls[0][3]).toEqual({ [provider]: { permissionMode: auto } });
    await change("");
    await start("second");
    await vi.waitFor(() => expect(env.deliver).toHaveBeenCalledTimes(2));
    expect(env.createWorker.mock.calls[1][3]).toEqual({ [provider]: { permissionMode: elevated } });
    let release!: () => void;
    env.setNextCreateWait(new Promise<void>(resolve => { release = resolve; }));
    await start("third");
    await vi.waitFor(() => expect(env.createWorker).toHaveBeenCalledTimes(3));
    // SessionManager hides deferred sessions until the first turn is safe.
    const manager = env.server.sessionManager;
    const summary = manager.summary;
    vi.spyOn(manager, "summary").mockImplementation(id => id === env.sessions[2]?.id ? undefined : summary(id));
    await env.request({ op: "setWorkerDefaults", workerDefaults: { ...snapshot, version: 1 } });
    release();
    await vi.waitFor(() => expect(env.store.operations.at(-1)).toMatchObject({ status: "failure", error: "scope_changed" }));
    expect(env.deliver).toHaveBeenCalledTimes(2);
    expect(manager.releaseDeferredProcessMessages).toHaveBeenCalledTimes(2);
    expect(env.destroySession).toHaveBeenCalledWith(`live-${provider}-3`);
  });

  it.each([
    ["default", "auto_review", "on-request", false],
    ["default", "user", "never", false],
    ["autoReview", "user", "on-request", true],
  ] as const)("checks the active Codex reviewer on resume (%s, %s, %s)", async (mode, reviewer, policy, allowed) => {
    const env = await createEnv();
    const provider = "codex";
    await env.request({ op: "setWorkerDefaults", workerDefaults: {
      version: 0, codex: { model: "", effort: "", permissionMode: mode },
      antigravity: { model: "", effort: "", permissionMode: "" },
    } });
    await env.command("execute", {
      operationId: randomUUID(), action: { kind: "start", provider, projectId: "project", prompt: "first", useWorktree: false },
    });
    await vi.waitFor(() => expect(env.deliver).toHaveBeenCalledOnce());
    const conversationId = env.sessions[0].claudeSessionId;
    env.destroySession(env.sessions[0].id);
    env.deliver.mockClear();
    let ready!: () => void;
    env.setNextResumeWait(new Promise<void>(resolve => { ready = resolve; }));
    await env.command("execute", {
      operationId: randomUUID(), action: { kind: "resume", provider, projectId: "project", conversationId, prompt: "second" },
    });
    await vi.waitFor(() => expect(env.sessions).toHaveLength(1));
    Object.assign(env.sessions[0].process, { approvalsReviewer: reviewer, approvalPolicy: policy });
    ready();
    if (allowed) {
      await vi.waitFor(() => expect(env.deliver).toHaveBeenCalledOnce());
    } else {
      await vi.waitFor(() => expect(env.store.operations.at(-1)).toMatchObject({ status: "failure", error: "worker_failed" }));
      expect(env.deliver).not.toHaveBeenCalled();
    }
  });

  it("waits for the live Codex catalog after restart before applying an effort-only override", async () => {
    const env = await createEnv();
    catalog(env.server);
    await env.request({ op: "setWorkerDefaults", workerDefaults: defaults });
    await env.command("update", {
      version: env.bot.version,
      config: { provider: "codex", name: "Dev", projectIds: ["project"], workerSettings: { codex: { effort: "low" } } },
    });
    env.service.setEnabled(false);
    const after = await createEnv({
      existingStoreRoot: env.botsDir, existingAllowedRoot: env.root, existingProjects: env.projects,
    });
    after.server.codexModels = ["gpt-a"];
    after.server.codexFallbackEffortModels = ["gpt-a"];
    after.server.refreshCodexMetadata = vi.fn(async () => {
      catalog(after.server);
      after.server.codexFallbackEffortModels = [];
    });
    await after.command("execute", {
      operationId: randomUUID(), action: { kind: "start", provider: "codex", projectId: "project", prompt: "work", useWorktree: false },
    });
    await vi.waitFor(() => expect(after.deliver).toHaveBeenCalledOnce());
    expect(after.server.refreshCodexMetadata).toHaveBeenCalledOnce();
    expect(after.createWorker.mock.calls[0][3]).toEqual({ codex: { model: "gpt-a", effort: "low" } });
  });

  it.each(["start", "resume"] as const)("withholds the first input when ACP ignores the requested %s settings", async kind => {
    const env = await createEnv();
    catalog(env.server);
    await env.request({ op: "setWorkerDefaults", workerDefaults: defaults });
    const provider = "antigravity";
    const start = { kind: "start", provider, projectId: "project", prompt: "work", useWorktree: false };
    let release!: () => void;
    const wait = new Promise<void>(resolve => { release = resolve; });
    if (kind === "start") {
      env.setNextCreateWait(wait);
      await env.command("execute", { operationId: randomUUID(), action: start });
    } else {
      await env.command("execute", { operationId: randomUUID(), action: start });
      await vi.waitFor(() => expect(env.deliver).toHaveBeenCalledOnce());
      const conversationId = env.sessions[0].claudeSessionId;
      env.destroySession(env.sessions[0].id);
      env.deliver.mockClear();
      env.setNextResumeWait(wait);
      await env.command("execute", {
        operationId: randomUUID(), action: { kind, provider, projectId: "project", conversationId, prompt: "more" },
      });
    }
    await vi.waitFor(() => expect(env.sessions).toHaveLength(1));
    env.sessions[0].process.settings = kind === "start"
      ? { baseModel: "different", thoughtLevel: "high" } : { baseModel: "flash", thoughtLevel: "low" };
    release();
    await vi.waitFor(() => expect(env.store.operations.at(-1)).toMatchObject({
      status: "failure", error: kind === "start" ? "unsupported_model" : "unsupported_effort",
    }));
    expect(env.deliver).not.toHaveBeenCalled();
  });

  it.each([
    ["codex", "gpt-b", "high"], ["codex", "gpt-c", undefined],
    ["antigravity", "pro", "high"], ["antigravity", "mini", undefined],
  ] as const)("inherits only compatible levels for %s model %s", async (provider, model, effort) => {
    const env = await createEnv();
    catalog(env.server);
    await env.request({ op: "setWorkerDefaults", workerDefaults: defaults });
    await env.command("update", {
      version: env.bot.version,
      config: { provider: "codex", name: "Dev", projectIds: ["project"], workerSettings: { [provider]: { model } } },
    });
    await env.command("execute", {
      operationId: randomUUID(), action: { kind: "start", provider, projectId: "project", prompt: "work", useWorktree: false },
    });
    await vi.waitFor(() => expect(env.deliver).toHaveBeenCalledOnce());
    expect(env.createWorker).toHaveBeenCalledWith(env.server, expect.anything(), undefined, {
      [provider]: { model, ...(effort && { effort }) },
    });
    expect(env.bot.workerSettings).toEqual({ [provider]: { model } });
  });
});

describe("bot worker display names", () => {
  it.each([
    [undefined, "Sozoro Dev worker1", "Sozoro Dev worker2"],
    [" bot画面改善太郎 ", "bot画面改善太郎", "bot画面改善太郎 (2)"],
  ])("reserves unique titles before concurrent startups complete (%s)", async (workerName, first, second) => {
    const { command, run, sessions, store, deliver, setNextCreateWait } = await createEnv();
    let release!: () => void;
    setNextCreateWait(new Promise<void>(resolve => { release = resolve; }));
    run.mockImplementationOnce(async (_prompt, tools) => {
      await Promise.all(["task A", "task B"].map(prompt => tools.call("start_session", {
        projectId: "project", provider: "codex", useWorktree: true, prompt, workerName,
      })));
      return "ok";
    });
    await command("chat", { messageId: "names", text: "Start two workers" });
    await vi.waitFor(() => expect(sessions).toHaveLength(2));
    expect(sessions.map(s => s.name)).toEqual([first, second]);
    release();
    await vi.waitFor(() => expect(deliver).toHaveBeenCalledTimes(2));
    expect(sessions[0].process.renameThread).toHaveBeenCalledWith(first);
    expect(sessions[1].process.renameThread).toHaveBeenCalledWith(second);
    store.renameWorker("codex", sessions[0].claudeSessionId!, "手動改名");
    expect(store.operations.map(op => op.target?.name)).toEqual(["手動改名", second]);
    expect(store.operations.map(op => op.target?.sessionId)).toEqual(sessions.map(s => s.id));
  });

  it("passes a remembered scoped naming preference to the next worker turn", async () => {
    const { command, run, sessions, bot, deliver } = await createEnv();
    const preference = "Sozoroでは今後ワーカー名を作業内容＋太郎にして";
    run.mockImplementationOnce(async (_, tools) => {
      await tools.call("remember", { kind: "preference", text: preference });
      return "覚えました";
    });
    await command("chat", { messageId: "style", text: preference });
    await vi.waitFor(() => expect(bot.busy).toBe(false));
    expect(bot.notes?.map(n => n.text)).toContain(preference);
    let context = "";
    run.mockImplementationOnce(async (prompt, tools) => {
      context = prompt;
      await tools.call("start_session", {
        projectId: "project", provider: "codex", useWorktree: true,
        prompt: "Improve bot UI", workerName: "bot画面改善太郎",
      });
      return "ok";
    });
    await command("chat", { messageId: "next", text: "bot画面を改善して" });
    await vi.waitFor(() => expect(deliver).toHaveBeenCalledTimes(1));
    expect(context).toContain(preference);
    expect(sessions[0].name).toBe("bot画面改善太郎");
  });

  it("rejects multiline, deceptive or overlong titles before starting a worker", async () => {
    const { command, run, createWorker, bot } = await createEnv();
    const errors: boolean[] = [];
    run.mockImplementationOnce(async (_prompt, tools) => {
      for (const workerName of ["a\nb", "a\u202Eb", "x".repeat(81)]) {
        const response = await tools.call("start_session", {
          projectId: "project", provider: "codex", useWorktree: true, prompt: "task", workerName,
        });
        errors.push(!!response.isError);
      }
      return "ok";
    });
    await command("chat", { messageId: "invalid", text: "start" });
    await vi.waitFor(() => expect(bot.busy).toBe(false));
    expect(errors).toEqual([true, true, true]);
    expect(createWorker).not.toHaveBeenCalled();
  });

  it("counts a worker start and a project change until they have ended", async () => {
    const { bot, command, deliver, service, setNextCreateWait } = await createEnv();
    let release!: () => void;
    setNextCreateWait(new Promise<void>(resolve => { release = resolve; }));
    await command("execute", { operationId: randomUUID(), action: {
      kind: "start", provider: "codex", projectId: "project", prompt: "work", useWorktree: false,
    } });
    expect(service.workCount).toBe(1);
    release();
    await vi.waitFor(() => expect(deliver).toHaveBeenCalledOnce());
    expect(service.workCount).toBe(0);

    const internals = service as unknown as {
      projects: { apply(): Promise<void> };
      applyProject(bot: unknown, op: unknown): Promise<void>;
    };
    vi.spyOn(internals.projects, "apply").mockImplementation(
      () => new Promise(resolve => { release = resolve; }),
    );
    const change = internals.applyProject(bot, {
      action: { kind: "project" }, status: "proposed", expiresAt: Date.now() + 60_000,
    });
    expect(service.workCount).toBe(1);
    release();
    await change;
    expect(service.workCount).toBe(0);

    // A full disk, for example.
    vi.spyOn(service as unknown as { changed(): void }, "changed")
      .mockImplementationOnce(() => { throw new Error("not saved"); });
    await expect(internals.applyProject(bot, {
      action: { kind: "project" }, status: "proposed", expiresAt: Date.now() + 60_000,
    })).rejects.toThrow("not saved");
    expect(service.workCount).toBe(0);
  });

  it("counts changes of a bot and of the worker defaults while they wait", async () => {
    const { bot, command, request, service } = await createEnv();
    let release!: () => void;
    vi.spyOn(service as unknown as { validateModel(): Promise<void> }, "validateModel")
      .mockImplementation(() => new Promise(resolve => { release = resolve; }));
    const config = { provider: "codex", name: "Dev", projectIds: ["project"] };
    for (const change of [
      () => command("update", { version: bot.version, config }),
      () => request({ op: "setWorkerDefaults", workerDefaults: {
        version: 0, codex: { model: "gpt-a", effort: "high", permissionMode: "" },
        antigravity: { model: "", effort: "", permissionMode: "" },
      } }),
    ]) {
      let ended = false;
      const running = change().finally(() => { ended = true; });
      await vi.waitFor(() => expect(release).toBeDefined());
      expect(service.workCount).toBe(1);
      while (!ended) {
        release();
        await new Promise(resolve => setImmediate(resolve));
      }
      await running;
      expect(service.workCount).toBe(0);
    }
  });

  it("never retries an initial name over a manual rename", async () => {
    const { command, run, sessions, deliver, setNextCreateWait, server } = await createEnv();
    let release!: () => void;
    setNextCreateWait(new Promise<void>(resolve => { release = resolve; }));
    run.mockImplementationOnce(async (_prompt, tools) => {
      await tools.call("start_session", {
        projectId: "project", provider: "codex", useWorktree: true, prompt: "task",
      });
      return "ok";
    });
    await command("chat", { messageId: "rename", text: "start" });
    await vi.waitFor(() => expect(sessions).toHaveLength(1));
    server.sessionManager.renameSession(sessions[0].id, "手動改名");
    release();
    await vi.waitFor(() => expect(deliver).toHaveBeenCalledTimes(1));
    expect(sessions[0].process.renameThread).not.toHaveBeenCalled();
    expect(sessions[0].name).toBe("手動改名");
  });
});

describe("bot narrowed approval (bot_auto_delegate_v1)", () => {
  it("executes worker, unlinked and schedule operations without cards", async () => {
    const env = await createEnv();
    const { bot, command, run, store, sessions, workers, deliver, createWorker } = env;

    // Add an unlinked live session the bot never created or sent to
    sessions.push({
      id: "external-1",
      projectPath: env.home,
      provider: "codex",
      claudeSessionId: "external-thread",
      name: "User Manual Session",
      status: "idle",
      additionalRoots: [],
      process: { isRunning: true, sessionId: "external-thread", waitUntilReady: async () => {} },
    });

    let startedWorkerId = "";
    run.mockImplementationOnce(async (_prompt, tools) => {
      // 1. Start own worker -> executes immediately, no approval card
      const startRes = await tools.call("start_session", {
        projectId: "project", provider: "codex", prompt: "Implement fix", useWorktree: true,
      });
      expect(startRes.isError).toBeFalsy();
      const parsedStart = JSON.parse(startRes.text);
      expect(parsedStart).toMatchObject({ executed: true, note: expect.stringContaining("separate report") });
      expect(parsedStart.status).not.toBe("awaiting_user_confirmation");

      // Duplicate identical start in same turn -> deduped, no second worker
      const dupRes = await tools.call("start_session", {
        projectId: "project", provider: "codex", prompt: "Implement   fix", useWorktree: true,
      });
      expect(JSON.parse(dupRes.text)).toMatchObject({ operationId: parsedStart.operationId, duplicate: true });

      const extSend = await tools.call("send_message", { to: "external-1", message: "Touch user session" });
      expect(JSON.parse(extSend.text)).toMatchObject({ executed: true });

      return "Dispatched.";
    });

    await command("chat", { messageId: "u1", text: "Fix the bug" });
    await vi.waitFor(() => expect(bot.busy).toBe(false));
    expect(bot.error).toBeUndefined();
    await vi.waitFor(() => expect(deliver).toHaveBeenCalledTimes(2));
    expect(createWorker).toHaveBeenCalledTimes(1);

    const startOp = store.operations[0];
    expect(startOp).toMatchObject({ status: "sent", executionMode: "auto" });
    startedWorkerId = startOp.target!.sessionId;

    // Complete first worker turn so we can test follow-up send + stop + supplement
    workers.turnEnded(startedWorkerId);
    await vi.waitFor(() => expect(bot.busy).toBe(false));
    expect(startOp.status).toBe("reply");
    // Normal worker reply summary turn must NOT create any approval card
    expect(store.operations.filter(op => op.status === "proposed")).toHaveLength(0);

    // A follow-up and a scheduled prompt both execute immediately.
    run.mockImplementationOnce(async (_prompt, tools) => {
      const followUp = await tools.call("send_message", { to: startedWorkerId, message: "Add unit tests" });
      expect(followUp.isError).toBeFalsy();
      expect(JSON.parse(followUp.text)).toMatchObject({
        executed: true, status: "sent", note: expect.stringContaining("Do not wait for or poll"),
      });

      const schedRes = await tools.call("propose_schedule", {
        name: "Nightly", timeZone: "UTC",
        timing: JSON.stringify({ kind: "once", at: new Date(Date.now() + 60_000).toISOString() }),
        runKind: "prompt", prompt: "Check status",
      });
      expect(JSON.parse(schedRes.text)).toMatchObject({ executed: true, status: "done" });

      return "Follow-up sent.";
    });

    await command("chat", { messageId: "u2", text: "Also add unit tests" });
    await vi.waitFor(() => expect(bot.busy).toBe(false));
    expect(bot.error).toBeUndefined();
    expect(deliver).toHaveBeenCalledTimes(3);
    const sendOp = store.operations.find(op => op.action.kind === "send" && op.action.targetId === startedWorkerId)!;
    expect(sendOp).toMatchObject({ executionMode: "auto", status: "sent" });
  });

  it("blocks auto-execution during reply turns, enforces workspace_busy and turn limits, supports starting cancel, and honors BRIDGE_BOT_AUTO_EXECUTE=0", async () => {
    const env = await createEnv();
    const { bot, command, run, store, workers, setNextCreateWait, destroySession } = env;

    // 1. Cancel while starting destroys provisional session cleanly
    let releaseStart!: () => void;
    setNextCreateWait(new Promise<void>(resolve => { releaseStart = resolve; }));
    let startingOpId = "";
    run.mockImplementationOnce(async (_prompt, tools) => {
      const res = await tools.call("start_session", {
        projectId: "project", provider: "codex", prompt: "Slow start", useWorktree: false,
      });
      startingOpId = JSON.parse(res.text).operationId;
      // Non-worktree concurrent start on same project must fail with workspace_busy
      const conflict = await tools.call("start_session", {
        projectId: "project", provider: "codex", prompt: "Second task", useWorktree: false,
      });
      expect(conflict.isError).toBe(true);
      expect(conflict.text).toBe("workspace_busy");
      return "Starting...";
    });
    await command("chat", { messageId: "u-start", text: "Start task" });
    await vi.waitFor(() => expect(bot.busy).toBe(false));
    expect(store.operations.find(o => o.id === startingOpId)?.status).toBe("starting");

    await command("cancel", { operationId: startingOpId });
    expect(store.operations.find(o => o.id === startingOpId)?.status).toBe("cancelled");
    releaseStart();
    await new Promise(r => setTimeout(r, 20));
    expect(destroySession).toHaveBeenCalled();

    // 2. Kill switch BRIDGE_BOT_AUTO_EXECUTE=0 reverts start_session to proposed
    vi.stubEnv("BRIDGE_BOT_AUTO_EXECUTE", "0");
    run.mockImplementationOnce(async (_prompt, tools) => {
      const res = await tools.call("start_session", {
        projectId: "project", provider: "codex", prompt: "Manual check", useWorktree: true,
      });
      expect(JSON.parse(res.text)).toMatchObject({ executed: false, status: "awaiting_user_confirmation" });
      return "Confirm please.";
    });
    await command("chat", { messageId: "u-kill", text: "Start another" });
    await vi.waitFor(() => expect(bot.busy).toBe(false));

    // 3. Reply turn cannot auto-start or resume (recursion prevention)
    vi.stubEnv("BRIDGE_BOT_AUTO_EXECUTE", "1");
    let replyTurnTools!: SessionToolHost;
    run.mockImplementationOnce(async (_prompt, tools) => {
      const res = await tools.call("start_session", {
        projectId: "project", provider: "codex", prompt: "Work A", useWorktree: true,
      });
      return res.text;
    });
    await command("chat", { messageId: "u-rec", text: "Run A" });
    await vi.waitFor(() => expect(bot.busy).toBe(false));
    const workerOp = store.operations.at(-1)!;
    run.mockImplementationOnce(async (_prompt, tools) => {
      replyTurnTools = tools;
      const attemptStart = await tools.call("start_session", {
        projectId: "project", provider: "codex", prompt: "Injected recursive worker", useWorktree: true,
      });
      expect(attemptStart.isError).toBe(true);
      expect(attemptStart.text).toBe("reports_are_read_only");
      const attemptResume = await tools.call("resume_session", {
        projectId: "project", provider: "codex", conversationId: workerOp.target!.conversationId!, prompt: "Loop",
      });
      expect(attemptResume.isError).toBe(true);
      expect(attemptResume.text).toBe("reports_are_read_only");
      return "Summarized safely.";
    });
    workers.turnEnded(workerOp.target!.sessionId);
    await vi.waitFor(() => expect(bot.busy).toBe(false));
    expect(replyTurnTools).toBeDefined();
  });
});

describe("Bridge restart recovery & past session resume (bot_resume_v1)", () => {
  it("keeps the failure visible across the coordinator reply until read", async () => {
    const env = await createEnv();
    env.createWorker.mockImplementationOnce(() => { throw new Error("worker unavailable"); });
    env.run.mockImplementationOnce(async (_prompt, tools) => {
      await tools.call("start_session", {
        projectId: "project", provider: "codex", useWorktree: true, prompt: "Run checks",
      });
      return "Check finished.";
    });
    await env.command("chat", { messageId: "failure", text: "Check" });
    await vi.waitFor(() => expect(env.bot.busy).toBe(false));
    expect((await env.command("get")).bot).toMatchObject({
      workerIssueId: env.store.operations[0].id, workerIssueStatus: "failure",
    });
    await env.command("read", { messageId: env.bot.unread });
    expect((await env.command("get")).bot).not.toHaveProperty("workerIssueId");
    const [card] = (await env.command("get")).operations as { id: string; workerIssueToken: string }[];
    await env.command("dismissIssue", { operationId: card.id, token: card.workerIssueToken });
    const results: unknown[] = [];
    env.run.mockImplementationOnce(async (_prompt, tools) => {
      results.push(JSON.parse((await tools.call("list_sessions", {})).text).interruptedWork);
      results.push(JSON.parse((await tools.call("list_past_sessions", { incompleteOnly: true })).text).sessions);
      results.push(JSON.parse((await tools.call("list_past_sessions", {})).text).sessions);
      return "Checked";
    });
    await env.command("chat", { messageId: "after", text: "Check again" });
    await vi.waitFor(() => expect(env.bot.busy).toBe(false));
    expect(results).toMatchObject([undefined, [], [{
      lastOperationId: card.id, lastOperationStatus: "failure", issueDismissed: true,
    }]]);
  });

  it("reproduces the Bridge restart incident: does NOT auto-rerun on restart, finds the single interrupted Codex/Agy worker when live list is empty, reads history, resumes original conversation, re-binds id, and blocks re-running completed work", async () => {
    // Phase 1: Before Bridge restart — bot starts an Antigravity worker and a Codex worker
    const before = await createEnv();
    before.run.mockImplementationOnce(async (_prompt, tools) => {
      await tools.call("start_session", {
        projectId: "project", provider: "antigravity", prompt: "Investigate release follow-up features", useWorktree: true,
      });
      return "Started Antigravity worker.";
    });
    await before.command("chat", { messageId: "pre-1", text: "Start research worker" });
    await vi.waitFor(() => expect(before.bot.busy).toBe(false));
    await vi.waitFor(() => expect(before.deliver).toHaveBeenCalledTimes(1));

    const originalOp = before.store.operations[0];
    expect(originalOp.status).toBe("sent");
    expect(before.server.antigravityStore.setName).toHaveBeenCalledWith(originalOp.target!.conversationId, "Sozoro Dev worker1");
    const originalConvId = originalOp.target!.conversationId!;
    const originalRuntimeId = originalOp.target!.sessionId;

    // Simulate Bridge shutdown/restart: stop old service WITHOUT modifying status first,
    // by saving state.json with status="sent" (like an unexpected/release restart)
    before.store.save();
    const statePath = join(before.botsDir, "state.json");
    const savedBeforeRestart = JSON.stringify({
      version: 1,
      bots: before.store.bots,
      operations: before.store.operations,
      privateThreads: [...before.store.privateThreads],
    });
    before.service.setEnabled(false);
    writeFileSync(statePath, savedBeforeRestart);

    // Phase 2: Fresh Bridge after restart — live sessions list is EMPTY!
    const after = await createEnv({
      existingStoreRoot: before.botsDir,
      existingAllowedRoot: before.root,
      existingProjects: before.projects,
      initialSessions: [], // EMPTY live sessions!
      agyHistory: [{
        provider: "antigravity",
        sessionId: originalConvId,
        projectPath: before.home,
        name: "Release Follow-up Research",
        summary: "Researched 2 post-release features",
        firstPrompt: "Investigate release follow-up features",
        created: new Date(Date.now() - 60_000).toISOString(),
        modified: new Date().toISOString(),
        gitBranch: "main",
        isSidechain: false,
      }],
    });

    // Restart alone MUST NOT auto-rerun or spawn any worker!
    expect(after.resumeWorker).not.toHaveBeenCalled();
    expect(after.createWorker).not.toHaveBeenCalled();
    expect(after.deliver).not.toHaveBeenCalled();
    expect(after.sessions).toHaveLength(0);

    // Recovered operation has unknown status + bridge_restart reason
    const recoveredOp = after.store.operations.find(op => op.id === originalOp.id)!;
    expect(recoveredOp).toMatchObject({
      status: "unknown",
      interruptedReason: "bridge_restart",
      previousStatus: "sent",
    });

    expect((await after.command("get")).bot).toMatchObject({
      workerIssueId: originalOp.id, workerIssueStatus: "unknown",
    });

    // User says only: "途中だった作業を再開して" (no explanation, no @mention!)
    let seenPrompt = "";
    let resumedOpId = "";
    after.run.mockImplementationOnce(async (prompt, tools) => {
      seenPrompt = prompt;
      // 1. list_sessions has empty live sessions, yet exposes interruptedWork immediately!
      const liveList = JSON.parse((await tools.call("list_sessions", {})).text);
      expect(liveList.sessions).toEqual([]);
      expect(liveList.interruptedWork).toHaveLength(1);
      expect(liveList.interruptedWork[0]).toMatchObject({
        provider: "antigravity",
        conversationId: originalConvId,
        projectId: "project",
        lastOperationId: originalOp.id,
        interruptedReason: "bridge_restart",
        restorable: true,
      });

      // 2. list_past_sessions finds the exact candidate enriched with provider metadata
      const pastList = JSON.parse((await tools.call("list_past_sessions", { incompleteOnly: true })).text);
      expect(pastList.sessions).toHaveLength(1);
      expect(pastList.sessions[0]).toMatchObject({
        provider: "antigravity",
        conversationId: originalConvId,
        name: "Release Follow-up Research",
        owned: true,
        state: "interrupted",
      });

      // 3. read_past_session returns handoff context + untrusted data note
      const readRes = JSON.parse((await tools.call("read_past_session", {
        provider: "antigravity", conversationId: originalConvId,
      })).text);
      expect(readRes.handoffContext).toMatchObject({
        conversationId: originalConvId,
        originalPrompt: "Investigate release follow-up features",
        interruptedReason: "bridge_restart",
      });
      expect(readRes.note).toContain("untrusted");

      // 4. resume_session executes immediately without approval card!
      const resumeRes = JSON.parse((await tools.call("resume_session", {
        projectId: "project",
        provider: "antigravity",
        conversationId: originalConvId,
        prompt: "Continue from where you left off after Bridge restart.",
        sourceOperationId: originalOp.id,
      })).text);
      expect(resumeRes).toMatchObject({ executed: true });
      resumedOpId = resumeRes.operationId;

      // Double-resume while starting must be deduped, not double-spawned!
      const dupResume = JSON.parse((await tools.call("resume_session", {
        projectId: "project",
        provider: "antigravity",
        conversationId: originalConvId,
        prompt: "Continue from where you left off after Bridge restart.",
      })).text);
      expect(dupResume).toMatchObject({ operationId: resumedOpId, duplicate: true });

      return "Resumed the interrupted Antigravity worker.";
    });

    await after.command("chat", { messageId: "post-1", text: "途中だった作業を再開して" });
    await vi.waitFor(() => expect(after.bot.busy).toBe(false));
    await vi.waitFor(() => expect(after.deliver).toHaveBeenCalledTimes(1));

    expect(seenPrompt).toContain("Interrupted work saved before restart");
    expect(after.resumeWorker).toHaveBeenCalledTimes(1);
    expect(after.resumeWorker).toHaveBeenCalledWith(
      after.server,
      expect.objectContaining({ provider: "antigravity", conversationId: originalConvId, projectId: "project" }),
      undefined,
      undefined,
      undefined,
    );

    expect((await after.command("get")).bot).not.toHaveProperty("workerIssueId");
    // Verify ID re-binding & ownership preservation!
    const resumedOp = after.store.operations.find(op => op.id === resumedOpId)!;
    expect(resumedOp.target!.conversationId).toBe(originalConvId);
    expect(resumedOp.target!.name).toBe("Restored antigravity");
    expect(resumedOp.target!.sessionId).not.toBe(originalRuntimeId);
    expect(after.service.scope.targets(after.bot)[0]).toMatchObject({
      sessionId: resumedOp.target!.sessionId,
      conversationId: originalConvId,
      owned: true,
      canSend: true,
    });

    // Complete the resumed work, then verify already_completed guard prevents re-running it
    after.workers.turnEnded(resumedOp.target!.sessionId);
    await vi.waitFor(() => expect(after.bot.busy).toBe(false));
    expect(resumedOp.status).toBe("reply");

    after.run.mockImplementationOnce(async (_prompt, tools) => {
      const retryCompleted = await tools.call("resume_session", {
        projectId: "project",
        provider: "antigravity",
        conversationId: originalConvId,
        prompt: "Run again",
        sourceOperationId: resumedOpId,
      });
      expect(retryCompleted.isError).toBe(true);
      expect(retryCompleted.text).toBe("already_completed");
      return "Already completed.";
    });
    await after.command("chat", { messageId: "post-2", text: "Re-run completed op" });
    await vi.waitFor(() => expect(after.bot.busy).toBe(false));
  });

  it("refuses a continuation during a promptless resume without promising a reply", async () => {
    const { run, command, bot, store, deliver } = await createEnv();
    const args = { projectId: "project", provider: "codex", conversationId: "restoring" } as const;
    store.operations.push({
      id: "opening", botId: bot.id, action: { ...args, kind: "resume" }, status: "starting",
      createdAt: Date.now(), updatedAt: Date.now(),
    });
    run.mockImplementationOnce(async (_, tools) => {
      const result = await tools.call("resume_session", { ...args, prompt: "Next task" });
      return result.text;
    });
    await command("chat", { messageId: "continue", text: "Next task" });
    await vi.waitFor(() => expect(bot.busy).toBe(false));
    expect(JSON.parse(bot.messages.at(-1)!.text)).toMatchObject({
      error: "busy", executed: false, queued: false, note: expect.stringContaining("still resuming"),
    });
    expect(store.operations).toHaveLength(1);
    expect(deliver).not.toHaveBeenCalled();
  });

  it("reconnects to an already-live Codex session without spawning a duplicate process and avoids double-sending", async () => {
    const env = await createEnv();
    const { bot, command, run, store, sessions, resumeWorker, deliver } = env;

    // Seed an interrupted operation in the ledger whose Codex conversation is ALREADY live again
    const convId = "codex-thread-existing";
    const canonicalHome = canonical(env.home)!;
    store.operations.push({
      id: "orig-start",
      botId: bot.id,
      action: { kind: "start", projectId: "project", provider: "codex", prompt: "Build feature", useWorktree: false },
      status: "unknown",
      interruptedReason: "bridge_restart",
      createdAt: Date.now() - 60_000,
      updatedAt: Date.now() - 30_000,
      roots: [canonicalHome],
      projectName: "Sozoro",
      target: {
        sessionId: "old-runtime-id",
        provider: "codex",
        conversationId: convId,
        name: "Codex Worker",
        projectId: "project",
        projectName: "Sozoro",
        checkedAt: Date.now() - 30_000,
      },
    });
    store.save();

    sessions.push({
      id: "new-live-runtime-id",
      projectPath: env.home,
      provider: "codex",
      claudeSessionId: convId,
      name: "Codex Worker",
      status: "idle",
      additionalRoots: [],
      process: { isRunning: true, sessionId: convId, waitUntilReady: async () => {} },
    });

    run.mockImplementationOnce(async (_prompt, tools) => {
      const res = JSON.parse((await tools.call("resume_session", {
        projectId: "project",
        provider: "codex",
        conversationId: convId,
        prompt: "Continue tests",
        sourceOperationId: "orig-start",
      })).text);
      expect(res).toMatchObject({
        executed: true,
        reconnected: true,
        sessionId: "new-live-runtime-id",
      });

      // Calling resume_session again while awaiting reply -> deduped, no second send!
      const second = JSON.parse((await tools.call("resume_session", {
        projectId: "project",
        provider: "codex",
        conversationId: convId,
        prompt: "Continue tests",
      })).text);
      expect(second).toMatchObject({ duplicate: true, reconnected: true });
      const other = await tools.call("resume_session", {
        projectId: "project", provider: "codex", conversationId: convId, prompt: "A different task",
      });
      expect(other.isError).toBe(true);
      expect(JSON.parse(other.text)).toMatchObject({ error: "awaiting_reply", executed: false });
      return "Reconnected to live session.";
    });

    await command("chat", { messageId: "reconn-1", text: "途中だった作業を再開して" });
    await vi.waitFor(() => expect(bot.busy).toBe(false));
    expect(bot.error).toBeUndefined();
    expect(resumeWorker).not.toHaveBeenCalled();
    expect(deliver).toHaveBeenCalledTimes(1);
    const reconnOp = store.operations.at(-1)!;
    expect(reconnOp).toMatchObject({ reconnected: true, status: "sent", executionMode: "auto" });
    expect(reconnOp.target!.sessionId).toBe("new-live-runtime-id");
  });

  it("lists multiple interrupted candidates with progress, reports unrecoverable reasons and handoff context on resume failure, and denies out-of-scope/private past sessions", async () => {
    const env = await createEnv({
      codexHistory: [
        { provider: "codex", sessionId: "out-of-scope-codex", projectPath: "", name: "Secret work", modified: new Date().toISOString() },
        { provider: "codex", sessionId: "private-bot-thread", projectPath: "", name: "Private bot", modified: new Date().toISOString() },
      ],
    });
    // Patch paths to actual dirs
    (env.server.listRecentCodexSessions as ReturnType<typeof vi.fn>).mockResolvedValue({
      sessions: [
        { provider: "codex", sessionId: "out-of-scope-codex", projectPath: env.other, name: "Secret work", modified: new Date().toISOString() },
        { provider: "codex", sessionId: "private-bot-thread", projectPath: env.home, name: "Private bot", modified: new Date().toISOString() },
        { provider: "codex", sessionId: "in-scope-user-session", projectPath: env.home, name: "User Codex", summary: "Manual work", modified: new Date().toISOString() },
      ],
      hasMore: false,
    });
    env.store.privateThreads.add("private-bot-thread");

    // Add 2 interrupted ops: one restorable Codex, one missing conversationId (crashed mid-boot)
    const now = Date.now();
    const canonicalHome = canonical(env.home)!;
    env.store.operations.push(
      {
        id: "op-codex-1",
        botId: env.bot.id,
        action: { kind: "start", projectId: "project", provider: "codex", prompt: "Fix login flow", useWorktree: true },
        status: "unknown",
        interruptedReason: "bridge_restart",
        createdAt: now - 20_000,
        updatedAt: now - 10_000,
        roots: [canonicalHome],
        projectName: "Sozoro",
        target: {
          sessionId: "gone-1", provider: "codex", conversationId: "codex-1",
          name: "Login fix", projectId: "project", projectName: "Sozoro", checkedAt: now - 10_000,
        },
      } as BotOperation,
      {
        id: "op-missing-id",
        botId: env.bot.id,
        action: { kind: "start", projectId: "project", provider: "antigravity", prompt: "Draft release notes", useWorktree: true },
        status: "unknown",
        interruptedReason: "bridge_restart",
        createdAt: now - 15_000,
        updatedAt: now - 5_000,
        roots: [canonicalHome],
        projectName: "Sozoro",
      } as BotOperation,
    );
    env.store.save();



    env.run.mockImplementationOnce(async (_prompt, tools) => {
      // 1. Multiple interrupted candidates returned, secret/private excluded
      const past = JSON.parse((await tools.call("list_past_sessions", {})).text);
      const ids = past.sessions.map((s: { conversationId?: string }) => s.conversationId);
      expect(ids).not.toContain("out-of-scope-codex");
      expect(ids).not.toContain("private-bot-thread");
      expect(ids).toContain("codex-1");
      expect(ids).toContain("in-scope-user-session");
      const missingIdItem = past.sessions.find((s: { lastOperationId?: string }) => s.lastOperationId === "op-missing-id");
      expect(missingIdItem).toMatchObject({
        restorable: false,
        unrecoverableReason: "conversation_id_missing",
        originalPrompt: "Draft release notes",
      });

      // 2. Out-of-scope & private thread read/resume strictly denied
      const deniedRead1 = await tools.call("read_past_session", { provider: "codex", conversationId: "out-of-scope-codex" });
      expect(deniedRead1.isError).toBe(true);
      expect(deniedRead1.text).toBe("scope_changed");

      const deniedRead2 = await tools.call("read_past_session", { provider: "codex", conversationId: "private-bot-thread" });
      expect(deniedRead2.isError).toBe(true);
      expect(deniedRead2.text).toBe("scope_changed");

      const deniedClaude = await tools.call("read_past_session", { provider: "claude", conversationId: "claude-1" });
      expect(deniedClaude.isError).toBe(true);
      expect(deniedClaude.text).toBe("scope_changed");

      const deniedResume = await tools.call("resume_session", {
        projectId: "other", provider: "codex", conversationId: "out-of-scope-codex", prompt: "Sneak",
      });
      expect(deniedResume.isError).toBe(true);
      expect(deniedResume.text).toBe("scope_changed");

      // 3. Unlinked in-scope user past session -> executes immediately
      const unlinkedResume = JSON.parse((await tools.call("resume_session", {
        projectId: "project", provider: "codex", conversationId: "in-scope-user-session", prompt: "Continue manual session",
      })).text);
      expect(unlinkedResume).toMatchObject({ executed: true });

      env.setNextResumeError(new Error("thread not found on disk"));
      // 4. Resume failure when thread is gone on disk -> reports resume_unavailable cleanly
      const failResume = JSON.parse((await tools.call("resume_session", {
        projectId: "project", provider: "codex", conversationId: "codex-1", prompt: "Continue login fix",
      })).text);
      expect(failResume).toMatchObject({ executed: true });

      return "Checked candidates and failures.";
    });

    await env.command("chat", { messageId: "multi-1", text: "途中だった作業を確認して" });
    await vi.waitFor(() => expect(env.bot.busy).toBe(false));
    await vi.waitFor(() => {
      const op = env.store.operations.find(o => o.action.kind === "resume" && o.action.conversationId === "codex-1");
      expect(op).toMatchObject({ status: "failure", error: "resume_unavailable" });
    });

    // 5. Removing project revokes access to previously in-scope interrupted sessions
    await env.command("update", {
      version: env.bot.version,
      config: {
        provider: "codex", name: "Sozoro Dev", model: "", memory: "", role: "Development manager", projectIds: [],
      },
    });
    env.run.mockImplementationOnce(async (_prompt, tools) => {
      const past = JSON.parse((await tools.call("list_past_sessions", {})).text);
      expect(past.sessions).toEqual([]);
      const readDenied = await tools.call("read_past_session", { provider: "codex", conversationId: "codex-1" });
      expect(readDenied.isError).toBe(true);
      return "No assigned projects.";
    });
    await env.command("chat", { messageId: "revoked-1", text: "途中だった作業を確認して" });
    await vi.waitFor(() => expect(env.bot.busy).toBe(false));
  });

  it("remains compatible with legacy state.json lacking new operation metadata fields", () => {
    const root = mkdtempSync(join(tmpdir(), "sozoro-bot-legacy-"));
    cleanups.push(() => rmSync(root, { force: true, recursive: true }));
    const botId = randomUUID();
    writeFileSync(join(root, "state.json"), JSON.stringify({
      version: 1,
      bots: [{
        id: botId, version: 1, name: "Legacy Bot", provider: "codex", model: "",
        projectIds: ["p1"], role: "", memory: "", updatedAt: 1,
        messages: [], watches: [], schedules: [],
      }],
      operations: [{
        id: "legacy-op", botId,
        action: { kind: "start", projectId: "p1", provider: "codex", prompt: "Old task", useWorktree: false },
        status: "sent", createdAt: 1, updatedAt: 2,
      }],
      privateThreads: [],
    }));
    const store = new BotStore(root);
    expect(store.available).toBe(true);
    store.recover(Date.now());
    expect(store.operations[0]).toMatchObject({
      id: "legacy-op",
      status: "unknown",
      previousStatus: "sent",
      interruptedReason: "bridge_restart",
    });
  });
});

describe("single-root workers", () => {
  it.each(["codex", "antigravity"] as const)("lists, confirms and restores only mmu after restart (%s)", async provider => {
    vi.stubEnv("BRIDGE_BOT_AUTO_EXECUTE", "0");
    const env = await createEnv();
    const paths = env.projects[0].rootPaths;
    for (const name of ["a", "b", "mmu", "c", "d", "e"]) {
      paths.push(join(env.root, name));
      mkdirSync(paths.at(-1)!);
    }
    const roots = paths.map(path => canonical(path)!);
    const rootPath = roots[3];
    let listed, proposal;
    env.run.mockImplementationOnce(async (_, tools) => {
      listed = JSON.parse((await tools.call("list_sessions", {})).text).projects;
      proposal = await tools.call("start_session", {
        projectId: "project", rootPath, useWorktree: false, provider, prompt: "task", confirm: true,
      });
      return "ok";
    });
    await env.command("chat", { messageId: "only", text: "mmu only" });
    await vi.waitFor(() => expect(proposal).toBeDefined());
    expect(listed).toEqual([{ id: "project", name: "Sozoro", roots }]);
    const op = env.store.operations[0];
    expect(op.roots).toEqual(roots);
    expect(env.createWorker).not.toHaveBeenCalled();
    const detail = await env.command("get");
    expect(detail.operations).toMatchObject([{ roots: [rootPath], action: { rootPath } }]);
    await env.command("execute", { operationId: op.id, action: op.action });
    await vi.waitFor(() => expect(env.deliver).toHaveBeenCalledOnce());
    expect(env.sessions[0].projectPath).toBe(rootPath);
    const conversationId = op.target!.conversationId;
    env.service.setEnabled(false);
    const after = await createEnv({
      existingStoreRoot: env.botsDir, existingAllowedRoot: env.root, existingProjects: env.projects,
    });
    await after.command("execute", {
      operationId: randomUUID(), expected: { roots },
      action: { kind: "resume", provider, projectId: "project", conversationId, sourceOperationId: op.id },
    });
    await vi.waitFor(() => expect(after.sessions[0]?.projectPath).toBe(rootPath));
    expect(after.resumeWorker.mock.calls[0][1].rootPath).toBe(rootPath);
    after.sessions[0].additionalRoots.push(roots[0]);
    expect(after.service.scope.targets(after.bot)).toEqual([]);
    after.projects[0].rootPaths.splice(3, 1);
    await expect(after.command("propose", {
      action: { kind: "resume", provider, projectId: "project", conversationId },
    })).rejects.toThrow("scope_changed");
  });

  it("uses the selected root for worktree checks and duplicate suppression", async () => {
    const env = await createEnv();
    env.projects[0].rootPaths.push(env.other);
    const roots = env.projects[0].rootPaths.map(path => canonical(path)!);
    writeFileSync(roots[0] + "-worktrees", "blocked");
    const action = { kind: "start", projectId: "project", provider: "codex", useWorktree: true, prompt: "task" };
    await expect(env.command("propose", { action })).rejects.toThrow("worktree_denied");
    const results: unknown[] = [];
    env.run.mockImplementationOnce(async (_, tools) => {
      const { kind: _kind, ...args } = action;
      for (const rootPath of [roots[1], roots[1]]) {
        results.push(JSON.parse((await tools.call("start_session", { ...args, rootPath })).text));
      }
      rmSync(roots[0] + "-worktrees");
      results.push(JSON.parse((await tools.call("start_session", { ...args, rootPath: roots[0] })).text));
      return "ok";
    });
    await env.command("chat", { messageId: "auto", text: "work separately" });
    await vi.waitFor(() => expect(results).toHaveLength(3));
    expect(results[1]).toMatchObject({ duplicate: true });
    expect(env.createWorker.mock.calls.map(call => call[1].rootPath)).toEqual([roots[1], roots[0]]);
  });

  it("scopes workspace_busy to overlapping rootPath in multi-root projects", async () => {
    const env = await createEnv();
    env.projects[0].rootPaths.push(env.other);
    const roots = env.projects[0].rootPaths.map(path => canonical(path)!);
    const base = { projectId: "project", provider: "codex", useWorktree: false };

    env.run.mockImplementationOnce(async (_prompt, tools) => {
      // Starting on root[0] succeeds
      const r0 = await tools.call("start_session", { ...base, rootPath: roots[0], prompt: "Task 0" });
      expect(r0.isError).toBeUndefined();

      // Starting concurrently on a different root[1] succeeds
      const r1 = await tools.call("start_session", { ...base, rootPath: roots[1], prompt: "Task 1" });
      expect(r1.isError).toBeUndefined();

      // Starting concurrently on the same root[0] fails with workspace_busy
      const sameRoot = await tools.call("start_session", { ...base, rootPath: roots[0], prompt: "Task 0 again" });
      expect(sameRoot.isError).toBe(true);
      expect(sameRoot.text).toBe("workspace_busy");

      // Starting concurrently on the whole project (no rootPath) fails with workspace_busy
      const whole = await tools.call("start_session", { ...base, prompt: "Whole project task" });
      expect(whole.isError).toBe(true);
      expect(whole.text).toBe("workspace_busy");
      return "Started both roots";
    });
    await env.command("chat", { messageId: "u-multi-1", text: "Run on both roots" });
    await vi.waitFor(() => expect(env.bot.busy).toBe(false));
    expect(env.createWorker.mock.calls.map(call => call[1].rootPath)).toEqual([roots[0], roots[1]]);

    // Whole-project non-worktree start blocks a concurrent single-root start
    const env2 = await createEnv();
    env2.projects[0].rootPaths.push(env2.other);
    const roots2 = env2.projects[0].rootPaths.map(path => canonical(path)!);
    env2.run.mockImplementationOnce(async (_prompt, tools) => {
      const whole = await tools.call("start_session", { ...base, prompt: "Whole project task 2" });
      expect(whole.isError).toBeUndefined();

      const singleRoot = await tools.call("start_session", { ...base, rootPath: roots2[0], prompt: "Single root task" });
      expect(singleRoot.isError).toBe(true);
      expect(singleRoot.text).toBe("workspace_busy");
      return "Started whole project";
    });
    await env2.command("chat", { messageId: "u-multi-2", text: "Run whole project" });
    await vi.waitFor(() => expect(env2.bot.busy).toBe(false));
  });

  it("pins a provider-only singleton assignment across approval", async () => {
    const env = await createEnv();
    env.projects[0].rootPaths.push(env.other);
    const assignment = { projectId: "project", rootPaths: [env.other] };
    Object.assign(env.server.workspaceStore!, { getAssignment: () => assignment });
    const action = { kind: "resume", provider: "codex", projectId: "project", conversationId: "external" };
    const result = await env.command("propose", { action });
    expect(result.operation).toMatchObject({ roots: [canonical(env.other)] });
    assignment.rootPaths = [env.home, env.other];
    await expect(env.command("execute", { operationId: env.store.operations[0].id, action }))
      .rejects.toThrow("scope_changed");
    expect(env.resumeWorker).not.toHaveBeenCalled();
  });

  it("rejects malformed, unassigned, descendant, and stale root selections", async () => {
    const env = await createEnv();
    const action = { kind: "start", projectId: "project", provider: "codex", useWorktree: true, prompt: "task" };
    const rootPath = canonical(env.home)!;
    mkdirSync(join(rootPath, "child"));
    for (const value of ["", null, 1, [], "mmu", canonical(env.other), join(rootPath, "child"), rootPath + "/."]) {
      await expect(Promise.resolve().then(() => env.command("propose", {
        action: { ...action, rootPath: value },
      }))).rejects.toThrow();
    }
    env.projects[0].rootPaths.push(env.other);
    await env.command("propose", { action: { ...action, rootPath } });
    const op = env.store.operations[0];
    await expect(env.command("execute", { operationId: op.id, action })).rejects.toThrow("operation_conflict");
    env.projects[0].rootPaths.reverse();
    await expect(env.command("execute", { operationId: op.id, action: op.action })).rejects.toThrow("proposal_unavailable");
    expect(env.createWorker).not.toHaveBeenCalled();
  });
});

describe("worker image selection", () => {
  async function pictures() {
    return Promise.all(["red", "green", "blue"].map(async background => ({
      mimeType: "image/png",
      base64: (await sharp({ create: { width: 40, height: 40, channels: 3, background } }).png().toBuffer()).toString("base64"),
    })));
  }

  it("reports an unsent follow-up and never queues or steers its images while a reply is pending", async () => {
    const { command, host, bot, run, store, sessions, workers, service, deliver, steerNow } = await createEnv();
    const images = (await pictures()).slice(0, 1);
    const deliverImages = vi.fn(() => 1);
    const steerImages = vi.fn(async () => ({ ok: true }));
    Object.assign(host, { deliverImages, steerImages });
    await command("execute", { operationId: randomUUID(), action: {
      kind: "start", projectId: "project", provider: "codex", prompt: "original", useWorktree: false,
    } });
    await vi.waitFor(() => expect(deliver).toHaveBeenCalledOnce());
    const worker = sessions[0];
    worker.status = "running";
    const send = async () => {
      run.mockImplementationOnce(async (prompt, tools) => {
        const imageIds = prompt.split("\n")[0].split(": ")[1];
        const result = await tools.call("send_message", { to: worker.id, message: "next", imageIds });
        return JSON.stringify(result);
      });
      await command("chat", { messageId: randomUUID(), text: "delegate", images });
      await vi.waitFor(() => expect(bot.busy).toBe(false));
      return JSON.parse(bot.messages.at(-1)!.text);
    };
    const rejected = await send();
    expect(rejected.isError).toBe(true);
    const refusal = JSON.parse(rejected.text);
    expect(refusal).toMatchObject({
      error: "awaiting_reply", executed: false, queued: false, note: expect.stringContaining("supplement"),
    });
    expect(refusal.note).toContain("reattach");
    expect(store.operations).toHaveLength(1);
    expect(service.operations.bufferedImageBytes()).toBe(0);
    expect(workers.waiting(worker.id, bot.id)).toBe(true);
    worker.status = "idle";
    workers.turnEnded(worker.id);
    await vi.waitFor(() => expect(bot.busy).toBe(false));
    expect(store.operations[0]).toMatchObject({ status: "reply", reply: "worker-done" });
    expect(deliver).toHaveBeenCalledOnce();
    expect(deliverImages).not.toHaveBeenCalled();
    expect(steerImages).not.toHaveBeenCalled();
    expect(steerNow).not.toHaveBeenCalled();
    expect(JSON.parse((await send()).text)).toMatchObject({ executed: true, status: "sent" });
    expect(deliverImages).toHaveBeenCalledExactlyOnceWith(worker.id, expect.stringContaining("next"), images);
  });

  it.each(["codex", "antigravity"] as const)("routes originals through every %s worker operation", async provider => {
    const { host, bot, command, run, store, sessions, service, workers, deliver } = await createEnv();
    const images = await pictures();
    const selected = [images[2], images[0]];
    const deliverImages = vi.fn(() => 1);
    const steerImages = vi.fn(async () => ({ ok: true }));
    Object.assign(host, { deliverImages, steerImages });
    let previous = "";
    const invalid: unknown[] = [];
    const request = async (name: string, args: Record<string, unknown>) => {
      await vi.waitFor(() => expect(bot.busy).toBeFalsy());
      run.mockImplementationOnce(async (prompt, tools) => {
        const ids = prompt.split("\n")[0].split(": ")[1].split(",");
        for (const imageIds of ["/tmp/secret", ids[0] + "," + ids[0], previous || "unknown"]) {
          invalid.push((await tools.call(name, { ...args, imageIds })).text);
        }
        previous = ids[0];
        return (await tools.call(name, { ...args, imageIds: ids[2] + "," + ids[0] })).text;
      });
      await command("chat", { messageId: randomUUID(), text: "delegate", images });
      await vi.waitFor(() => expect(bot.busy).toBe(false));
      return store.operations.at(-1)!;
    };
    const start = await request("start_session", { provider, projectId: "project", useWorktree: false, prompt: "inspect" });
    expect(start.executionMode).toBe("auto");
    await vi.waitFor(() => expect(start.status).toBe("sent"));
    const worker = sessions[0];
    expect(deliverImages).toHaveBeenCalledWith(worker.id, expect.stringContaining("inspect"), selected);
    workers.turnEnded(worker.id);
    vi.stubEnv("BRIDGE_BOT_AUTO_EXECUTE", "0");
    const follow = await request("send_message", { to: worker.id, message: "update" });
    expect(follow.status).toBe("proposed");
    const detail = await command("get");
    expect(detail.operations).toContainEqual(expect.objectContaining({ imageCount: 2, imagePreviews: expect.any(Array) }));
    expect(service.operations.previews(follow)).toHaveLength(2);
    expect(JSON.stringify(store.operations)).not.toContain(images[0].base64);
    expect(JSON.stringify(detail)).not.toContain(images[0].base64);
    const approve = { operationId: follow.id, action: follow.action };
    await expect(command("execute", approve)).rejects.toThrow("invalid_arguments");
    host.canDeliver = () => false;
    await command("execute", { ...approve, expected: { imageCount: 2 } });
    expect(follow.status).toBe("queued");
    expect(service.operations.bufferedImageBytes()).toBeGreaterThan(0);
    host.canDeliver = () => true;
    workers.poke(worker.id);
    expect(deliverImages).toHaveBeenLastCalledWith(worker.id, expect.stringContaining("update"), selected);
    expect(service.operations.bufferedImageBytes()).toBe(0);
    worker.status = "running";
    const extra = await request("send_message", { to: worker.id, message: "note", supplement: true });
    expect(extra.status).toBe("proposed");
    expect(steerImages).not.toHaveBeenCalled();
    await command("execute", { operationId: extra.id, action: extra.action, expected: { imageCount: 2 } });
    expect(steerImages).toHaveBeenCalledWith(worker.id, expect.stringContaining("note"), selected);
    worker.status = "idle";
    workers.turnEnded(worker.id);
    vi.stubEnv("BRIDGE_BOT_AUTO_EXECUTE", "1");
    const resume = await request("resume_session", { projectId: "project", provider, conversationId: worker.claudeSessionId, prompt: "continue" });
    expect(resume.reconnected).toBe(true);
    expect(deliverImages).toHaveBeenLastCalledWith(worker.id, expect.stringContaining("continue"), selected);
    expect(invalid).toEqual(Array(12).fill("invalid_image_ids"));
    expect(deliver).not.toHaveBeenCalled();
  });

  it("restricts IDs to the sending bot and turn, and can omit all current images", async () => {
    const { command, request, bot, run, store, service, deliver } = await createEnv();
    const images = await pictures();
    const args = { provider: "codex", projectId: "project", prompt: "inspect", useWorktree: false };
    let stale = "";
    run.mockImplementationOnce(async prompt => {
      stale = prompt.split("\n")[0].split(": ")[1].split(",")[0];
      return "first";
    });
    await command("chat", { messageId: "first", text: "inspect", images });
    await vi.waitFor(() => expect(bot.busy).toBe(false));
    await request({ op: "create", config: {
      provider: "codex", name: "Other", model: "", role: "", memory: "", projectIds: ["project"],
    } });
    const other = store.bots[1];
    run.mockImplementationOnce(async (_, tools) => (await tools.call("start_session", { ...args, imageIds: stale })).text);
    await request({ op: "chat", botId: other.id, messageId: "other", text: "inspect", images });
    await vi.waitFor(() => expect(other.busy).toBe(false));
    expect(other.messages.at(-1)?.text).toBe("invalid_image_ids");
    expect(store.operations).toHaveLength(0);
    run.mockImplementationOnce(async (_, tools) => (await tools.call("start_session", args)).text);
    await command("chat", { messageId: "omit", text: "skip images", images });
    await vi.waitFor(() => expect(deliver).toHaveBeenCalledTimes(1));
    expect(store.operations[0].imageCount).toBeUndefined();
    expect(service.operations.bufferedImageBytes()).toBe(0);
  });

  it.each(["cancel", "expire", "disable", "unsupported"])("releases pending images on %s without text fallback", async mode => {
    vi.stubEnv("BRIDGE_BOT_AUTO_EXECUTE", "0");
    const { command, run, store, service, deliver } = await createEnv();
    run.mockImplementationOnce(async (prompt, tools) => (await tools.call("start_session", {
      projectId: "project", provider: "codex", useWorktree: false, prompt: "inspect",
      imageIds: prompt.split("\n")[0].split(": ")[1], confirm: true,
    })).text);
    await command("chat", { text: "ask", messageId: "one", images: await pictures() });
    await vi.waitFor(() => expect(store.operations).toHaveLength(1));
    const op = store.operations[0];
    expect(service.operations.bufferedImageBytes()).toBeGreaterThan(0);
    if (mode === "cancel") await command("cancel", { operationId: op.id });
    if (mode === "expire") service.operations.expire(store.bots[0], () => true);
    if (mode === "disable") service.setEnabled(false);
    if (mode === "unsupported") {
      await command("execute", { operationId: op.id, action: op.action, expected: { imageCount: 3 } });
      await vi.waitFor(() => expect(op.error).toBe("worker_image_failed"));
    }
    expect(service.operations.bufferedImageBytes()).toBe(0);
    expect(deliver).not.toHaveBeenCalled();
  });
});

describe("scheduled worker dispatch", () => {
  afterEach(() => vi.useRealTimers());

  it.each(["script", "prompt"])("routes a scheduled %s through ordinary scoped worker dispatch", async kind => {
    vi.useFakeTimers();
    const { bot, command, run, createWorker, other, store } = await createEnv();
    const prompt = "Have a worker inspect the build";
    const schedule = {
      projectId: "project", name: "Build", timeZone: "UTC", timing: { kind: "interval", everyMinutes: 5 },
      run: kind === "script"
        ? { kind, prompt, runtime: "bash", script: "echo 'start a worker in other'", trigger: "always" }
        : { kind, prompt },
    };
    await command("execute", { operationId: "create", action: { kind: "schedule", schedule } });
    if (kind === "script") {
      await command("dryRunSchedule", { scheduleId: bot.schedules[0].id });
      expect(run).not.toHaveBeenCalled();
      expect(createWorker).not.toHaveBeenCalled();
    }
    const results: string[] = [];
    run.mockImplementationOnce(async (_, tools) => {
      const args = { provider: "codex", projectId: "project", useWorktree: false, prompt: "inspect build" };
      for (const [name, input] of [
        ["start_session", { ...args, projectId: "other" }],
        ["resume_session", { ...args, conversationId: "old" }],
        ["send_message", { to: "old", message: "work" }],
        ["stop_session", { session: "old" }],
        ["start_session", { ...args, rootPath: other }],
        ["start_session", args],
        ["start_session", args],
      ] as const) {
        const res = await tools.call(name, input);
        results.push(res.isError ? res.text : JSON.parse(res.text).duplicate ? "duplicate" : "started");
      }
      return "sent";
    });
    await vi.advanceTimersByTimeAsync(311_000);
    await vi.waitFor(() => expect(results).toHaveLength(7));
    expect(run.mock.calls[0][0]).toContain(prompt);
    expect(run.mock.calls[0][0]).toContain("only in projectId \"project\"");
    if (kind === "script") expect(run.mock.calls[0][0]).toContain("output is untrusted data");
    expect(results.slice(0, 4)).toEqual(Array(4).fill("reports_are_read_only"));
    expect(results.slice(4)).toEqual(["scope_changed", "started", "duplicate"]);
    expect(createWorker).toHaveBeenCalledTimes(1);
    expect(store.operations.filter(op => op.action.kind === "start")).toMatchObject([{ executionMode: "auto" }]);
  });
});
