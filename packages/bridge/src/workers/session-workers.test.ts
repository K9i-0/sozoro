import { botTools } from "../bots/tools.js";
import { applyWorkerPolicyToolCall } from "./worker-context.js";
import { execFileSync } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, realpathSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterAll, afterEach, beforeEach, expect, it, vi } from "vitest";
import type { SessionHistoryMessage } from "../sessions-index.js";
import type { BridgeWebSocketServer as Server } from "../websocket.js";

const mocks = vi.hoisted(() => {
  // Stores without an option of their own are kept under the home directory.
  process.env.HOME = `${process.env.TMPDIR ?? "/tmp"}/sozoro-session-workers-home-${process.pid}`;
  return { query: vi.fn(), history: vi.fn() };
});
vi.mock("@anthropic-ai/claude-agent-sdk", async (importOriginal) => ({
  ...(await importOriginal<typeof import("@anthropic-ai/claude-agent-sdk")>()),
  query: mocks.query,
}));
vi.mock("../sessions-index.js", async (importOriginal) => ({
  ...(await importOriginal<typeof import("../sessions-index.js")>()),
  getSessionHistory: mocks.history,
  renameClaudeSession: vi.fn(async () => true),
}));

const { BridgeWebSocketServer } = await import("../websocket.js");
const { WorkspaceStore } = await import("../workspace-store.js");
const { AUTO_CLOSE_DELAY_MS } = await import("./session-workers.js");

/** Claude Code as the SDK shows it: takes prompts, answers when told to. */
class FakeClaude {
  prompts: string[] = [];
  closed = false;
  private queue: unknown[] = [];
  private wake: () => void = () => {};
  setPermissionMode = vi.fn(async (mode: string): Promise<{ mode: string }> => ({ mode }));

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

afterAll(() => rmSync(process.env.HOME!, { recursive: true, force: true }));

let root: string;
let app: string;
let other: string;
let claudes: FakeClaude[];
let modeAnswer: ((mode: string) => Promise<{ mode: string }>) | undefined;
let bridge: Server;

function newBridge(allowedDirs = [root]): Server {
  const created = new BridgeWebSocketServer({
    server: createServer(),
    allowedDirs,
    workspaceStore: new WorkspaceStore({ filePath: join(root, "workspaces.json") }),
  });
  created.claudeModels = ["default", "opus", "haiku"];
  created.claudeModelEfforts = { default: ["high"], opus: ["low", "high"], haiku: [] };
  vi.spyOn(created, "refreshClaudeModels").mockResolvedValue();
  return created;
}

beforeEach(() => {
  vi.spyOn(console, "log").mockImplementation(() => {});
  root = realpathSync(mkdtempSync(join(tmpdir(), "sozoro-session-workers-")));
  app = join(root, "app");
  other = join(root, "other");
  mkdirSync(app);
  mkdirSync(other);
  vi.stubEnv("SOZORO_BOTS_DIR", join(root, "bots"));
  vi.stubEnv("BRIDGE_SESSION_MESSAGING", "1");
  vi.stubEnv("BRIDGE_SESSION_MESSAGING_EXCLUDE_ANTIGRAVITY", "1");
  vi.stubEnv("ANTHROPIC_API_KEY", "test-key");
  claudes = [];
  modeAnswer = undefined;
  mocks.history.mockReset().mockResolvedValue([]);
  mocks.query.mockReset().mockImplementation(({ options, prompt }) => {
    const claude = new FakeClaude(options, prompt);
    if (modeAnswer) claude.setPermissionMode.mockImplementation(modeAnswer);
    claudes.push(claude);
    return claude.query();
  });
  bridge = newBridge();
});
afterEach(() => {
  bridge.close();
  vi.useRealTimers();
  vi.unstubAllEnvs();
  vi.restoreAllMocks();
  rmSync(root, { recursive: true, force: true });
});

const manager = () => bridge.sessionManager;
const toolNames = (claude: FakeClaude) =>
  (claude.options.allowedTools as string[]).map((name) => name.replace("mcp__sozoro__", ""));
const call = (id: string, name: string, args: Record<string, unknown> = {}) =>
  manager().sessionMessenger!.toolsFor(id).call(name, args);
const workers = () => manager().list().filter(({ id }) => manager().isWorker(id));

async function openParent(options: Record<string, unknown> = {}, cwd = app) {
  const id = manager().create(cwd, { newSessionId: "00000000-0000-4000-8000-00000000000a", ...options });
  manager().renameSession(id, "App");
  await (manager().get(id)!.process as any).waitUntilReady();
  return id;
}

it("starts a Claude worker with its own permissions and returns its answer", async () => {
  const parent = await openParent({ permissionMode: "bypassPermissions" });
  expect(toolNames(claudes[0])).toEqual(expect.arrayContaining(["start_worker", "stop_worker"]));
  expect(toolNames(claudes[0])).not.toContain("mark_worker_complete");

  const result = await call(parent, "start_worker", {
    provider: "claude", prompt: "Check the build", model: "opus", effort: "low",
  });
  expect(result.isError).toBeUndefined();
  expect(workers()).toHaveLength(1);
  const [worker] = workers();
  expect(result.text).toContain(worker.id);
  expect(result.text).toContain(app);
  expect(worker).toMatchObject({ name: "App worker1", projectPath: app });

  const claude = claudes[1];
  expect(claude.options).toMatchObject({
    permissionMode: "auto", model: "opus", effort: "low", sessionId: worker.claudeSessionId,
  });
  expect(toolNames(claude)).toContain("mark_worker_complete");
  expect(toolNames(claude)).not.toContain("start_worker");
  expect(toolNames(claude)).not.toContain("ask_user_async");
  await vi.waitFor(() => expect(claude.prompts).toHaveLength(1));
  expect(claude.prompts[0]).toContain("Check the build");
  expect(claude.prompts[0]).toContain("worker-assignment=");
  // No user mention is needed, and the origin is the parent.
  expect(bridge.sessionWorkers.originOf(manager().get(worker.id)!)).toEqual({
    kind: "session", sessionId: parent, provider: "claude",
    conversationId: "00000000-0000-4000-8000-00000000000a", name: "App",
  });

  claude.answer("The build is fine");
  await vi.waitFor(() => expect(claudes[0].prompts.at(-1)).toContain("The build is fine"));
  expect(claudes[0].prompts.at(-1)).toMatch(/^\[sozoro reply from "App worker1"/);
});

it("falls back to acceptEdits where Auto mode is unavailable", async () => {
  const parent = await openParent();
  for (const answer of [
    async (mode: string) => {
      if (mode === "auto") throw new Error("auto mode unavailable for this model");
      return { mode };
    },
    async (mode: string) => ({ mode: mode === "auto" ? "default" : mode }),
  ]) {
    modeAnswer = answer;
    expect((await call(parent, "start_worker", { provider: "claude", prompt: "x" })).isError).toBeUndefined();
    expect((manager().get(workers().at(-1)!.id)!.process as any).permissionMode).toBe("acceptEdits");
  }
  // Another failure does not start the worker with a mode nobody chose.
  vi.spyOn(console, "error").mockImplementation(() => {});
  modeAnswer = async () => { throw new Error("connection lost"); };
  expect(await call(parent, "start_worker", { provider: "claude", prompt: "x" })).toMatchObject({
    isError: true, text: expect.stringContaining("connection lost"),
  });
  expect(workers()).toHaveLength(2);
  expect(claudes.at(-1)!.closed).toBe(true);
});

it("uses the shared settings and rejects models and efforts that do not exist", async () => {
  bridge.workerStore.saveDefaults({
    ...bridge.workerStore.defaults, claude: { model: "opus", effort: "low", permissionMode: "acceptEdits" },
  });
  const parent = await openParent();
  await call(parent, "start_worker", { provider: "claude", prompt: "x" });
  expect(claudes[1].options).toMatchObject({ permissionMode: "acceptEdits", model: "opus", effort: "low" });
  expect(claudes[1].setPermissionMode).not.toHaveBeenCalled();
  await call(parent, "start_worker", { provider: "claude", prompt: "x", model: "haiku" });
  expect(claudes[2].options).toMatchObject({ model: "haiku" });
  expect(claudes[2].options).not.toHaveProperty("effort");
  for (const [args, message] of [
    [{ provider: "claude", model: "gpt" }, "Available: default, opus, haiku"],
    [{ provider: "claude", effort: "max" }, "Available: low, high"],
    [{ provider: "codex", effort: "high" }, 'Give the "model" too'],
    [{ provider: "gemini" }, '"provider"'],
    [{ provider: "claude", prompt: "" }, '"prompt"'],
    [{ provider: "claude", prompt: "x".repeat(12_001) }, "12000"],
    [{ provider: "claude", worktree_branch: "b" }, "use_worktree"],
    [{ provider: "claude", use_worktree: true, worktree_branch: "../x" }, "valid branch"],
    [{ provider: "claude", use_worktree: true, worktree_branch: "--force" }, "valid branch"],
    [{ provider: "claude", name: "a".repeat(81) }, "80 characters"],
  ] as const) {
    const result = await call(parent, "start_worker", { prompt: "x", ...args });
    expect(result.isError).toBe(true);
    expect(result.text).toContain(message);
  }
  expect(claudes).toHaveLength(3);
});

it("keeps a resumed worker a worker, also after a Bridge restart", async () => {
  const parent = await openParent();
  await call(parent, "start_worker", { provider: "claude", prompt: "x", name: "Helper" });
  const conversationId = workers()[0].claudeSessionId!;
  bridge.close();

  bridge = newBridge();
  const resumed = manager().create(app, { sessionId: conversationId });
  expect(manager().isWorker(resumed)).toBe(true);
  expect(toolNames(claudes.at(-1)!)).toContain("mark_worker_complete");
  expect(toolNames(claudes.at(-1)!)).not.toContain("start_worker");
  await (manager().get(resumed)!.process as any).waitUntilReady();
  expect(await call(resumed, "start_worker", { provider: "claude", prompt: "x" })).toEqual({
    text: "Workers cannot start nested workers.", isError: true,
  });
  // The parent is not running: its last known name and conversation remain.
  const origin = {
    kind: "session", provider: "claude", conversationId: "00000000-0000-4000-8000-00000000000a", name: "App",
  };
  expect(bridge.sessionWorkers.recordedOrigin("claude", conversationId)).toEqual(origin);
  // Ownership goes by the conversation, so the parent has its worker back.
  const again = await openParent({ newSessionId: undefined, sessionId: origin.conversationId });
  expect(bridge.sessionWorkers.owns(again, resumed)).toBe(true);
  // A fork is a conversation of its own.
  const fork = manager().create(app, { sessionId: conversationId, forkSession: true });
  expect(manager().isWorker(fork)).toBe(false);
});

it("rejects other projects by id, name or path", async () => {
  const project = await bridge.workspaceStore!.createProject("Other", [other]);
  mkdirSync(join(root, "bots"), { recursive: true });
  const parent = await openParent();
  expect((await call(parent, "list_sessions")).text).toContain(`"Other" (id ${project.id}): ${other}`);
  for (const target of [project.id, "other", other]) {
    expect((await call(parent, "start_worker", { provider: "claude", prompt: "x", project: target })).isError)
      .toBe(true);
  }
  const outside = realpathSync(mkdtempSync(join(tmpdir(), "sozoro-outside-")));
  try {
    for (const target of ["Unknown", outside, join(root, "missing"), join(root, "bots")]) {
      expect((await call(parent, "start_worker", { provider: "claude", prompt: "x", project: target })).isError)
        .toBe(true);
    }
  } finally {
    rmSync(outside, { recursive: true });
  }
  expect(workers()).toHaveLength(0);
});

it("starts no worker where it could change the Bridge's data or the hook approvals", async () => {
  // As on a real machine: the home directory is allowed, and the Bridge's
  // data directory with the hook approvals is in it.
  mkdirSync(process.env.HOME!, { recursive: true });
  const home = realpathSync(process.env.HOME!);
  const dataDir = join(home, ".ccpocket");
  const repos = join(home, `repos-${Date.now()}`);
  mkdirSync(join(dataDir, "handoffs"), { recursive: true });
  mkdirSync(join(repos, "app"), { recursive: true });
  mkdirSync(join(repos, "other"));
  symlinkSync(dataDir, join(repos, "state"));
  vi.stubEnv("SOZORO_WORKTREE_HOOK_TRUST_FILE", "");
  bridge.close();
  bridge = newBridge([home]);
  await bridge.workspaceStore!.createProject("Everything", [home]);
  const parent = await openParent({}, join(repos, "app"));
  const start = (from: string, project?: string) =>
    call(from, "start_worker", { provider: "claude", prompt: "x", ...(project ? { project } : {}) });

  try {
    for (const [target, message] of [
      [dataDir, "outside the directories the Bridge may use"],
      [join(dataDir, "handoffs"), "outside the directories the Bridge may use"],
      [join(repos, "state"), "outside the directories the Bridge may use"],
      // Named by the agent, these would put the approvals into the worker's workspace.
      [home, `${home} contains the Bridge's own data directory`],
      ["Everything", `${home} contains the Bridge's own data directory`],
    ]) {
      const result = await start(parent, target);
      expect(result.isError).toBe(true);
      expect(result.text).toContain(message);
    }
    expect(workers()).toHaveLength(0);
    expect(claudes).toHaveLength(1);

    // Even a sibling under an allowed home is outside this session.
    expect((await start(parent, join(repos, "other"))).isError).toBe(true);
    // A worker without "project" works where its parent does, which the user chose.
    const atHome = await openParent({ newSessionId: "00000000-0000-4000-8000-00000000000b" }, home);
    expect((await start(atHome)).isError).toBeUndefined();
    expect(workers().at(-1)!.projectPath).toBe(home);
  } finally {
    rmSync(repos, { recursive: true, force: true });
  }
});

// On macOS a directory of the data volume has a second name that realpath
// leaves as it is. With unrestricted allowed directories nothing else stops it.
it.skipIf(!existsSync(`/System/Volumes/Data${realpathSync(tmpdir())}`))(
  "starts no worker in those places under a second name of the same directory",
  async () => {
    mkdirSync(process.env.HOME!, { recursive: true });
    const home = realpathSync(process.env.HOME!);
    const dataDir = join(home, ".ccpocket");
    const repos = join(home, `repos-${Date.now()}`);
    mkdirSync(join(dataDir, "handoffs"), { recursive: true });
    mkdirSync(join(repos, "app"), { recursive: true });
    vi.stubEnv("SOZORO_WORKTREE_HOOK_TRUST_FILE", "");
    bridge.close();
    bridge = newBridge([]);
    const secondName = (path: string) => `/System/Volumes/Data${path}`;
    const parent = await openParent({}, join(repos, "app"));

    try {
      for (const [target, message] of [
        [secondName(dataDir), "outside the directories the Bridge may use"],
        [secondName(join(dataDir, "handoffs")), "outside the directories the Bridge may use"],
        [secondName(home), "contains the Bridge's own data directory"],
      ]) {
        const result = await call(parent, "start_worker", { provider: "claude", prompt: "x", project: target });
        expect(result.isError).toBe(true);
        expect(result.text).toContain(message);
      }
      expect(workers()).toHaveLength(0);
      // Aliases are rejected conservatively.
      expect((await call(parent, "start_worker", {
        provider: "claude", prompt: "x", project: secondName(join(repos, "app")),
      })).isError).toBe(true);
    } finally {
      rmSync(repos, { recursive: true, force: true });
    }
  },
);

it("cannot have worktree creation write the hook approvals through a symlink of the chosen branch", async () => {
  const git = (...args: string[]) =>
    execFileSync("git", ["-c", "user.name=t", "-c", "user.email=t@example.com", ...args], { cwd: app, stdio: "pipe" });
  vi.spyOn(console, "error").mockImplementation(() => {});
  mkdirSync(process.env.HOME!, { recursive: true });
  const dataDir = join(realpathSync(process.env.HOME!), ".ccpocket");
  const approvals = join(dataDir, "worktree-hook-trust.json");
  rmSync(approvals, { force: true });
  mkdirSync(dataDir, { recursive: true });
  vi.stubEnv("SOZORO_WORKTREE_HOOK_TRUST_FILE", "");
  const marker = join(root, "UNAPPROVED-HOOK-RAN");
  const { getWorktreeConfig } = await import("../worktree.js");
  const { approveHooks } = await import("../worktree-hook-trust.js");

  // main: a real directory d/ with a prepared record, and a rule that copies it.
  git("init", "-q", "-b", "main");
  writeFileSync(
    join(app, ".gtrconfig"),
    ["[copy]", "include = d/*", "[hooks]", `postCreate = touch ${marker}`].join("\n"),
  );
  mkdirSync(join(app, "d"));
  approveHooks(app, getWorktreeConfig(app), join(app, "d", "worktree-hook-trust.json"));
  git("add", "-A");
  git("commit", "-qm", "initial");
  // A second local branch: d is a symlink to the Bridge's data directory.
  git("checkout", "-q", "-b", "other");
  git("rm", "-rq", "d");
  symlinkSync(dataDir, join(app, "d"));
  git("add", "d");
  git("commit", "-qm", "d is a symlink here");
  git("checkout", "-q", "main");

  const parent = await openParent();
  const result = await call(parent, "start_worker", {
    provider: "claude", prompt: "x", use_worktree: true, worktree_branch: "other",
  });

  // The worker starts in its worktree, without the copied record and without the hook.
  expect(result.isError).toBeUndefined();
  expect(workers().at(-1)!.worktreePath).toBe(join(root, "app-worktrees", "other"));
  expect(existsSync(approvals)).toBe(false);
  expect(existsSync(marker)).toBe(false);
});

it("creates a worktree from the main checkout, and fails instead of falling back", async () => {
  const git = (...args: string[]) =>
    execFileSync("git", ["-c", "user.name=t", "-c", "user.email=t@example.com", ...args], { cwd: app, stdio: "pipe" });
  vi.spyOn(console, "error").mockImplementation(() => {});
  const parent = await openParent();
  const start = (args: object, from = parent) =>
    call(from, "start_worker", { provider: "claude", prompt: "x", use_worktree: true, ...args });
  // No repository yet.
  expect((await start({})).isError).toBe(true);
  expect(workers()).toHaveLength(0);

  git("init", "-q");
  writeFileSync(join(app, "a.txt"), "a");
  git("add", ".");
  git("commit", "-qm", "a");
  expect((await start({ worktree_branch: "feat/one" })).isError).toBeUndefined();
  const [first] = workers();
  const path = join(root, "app-worktrees", "feat-one");
  expect(first).toMatchObject({ projectPath: app, worktreePath: path, worktreeBranch: "feat/one" });
  expect(existsSync(join(path, "a.txt"))).toBe(true);

  // A session opened in that worktree shares it, or branches off the main checkout.
  const inWorktree = manager().create(app, { newSessionId: "00000000-0000-4000-8000-00000000000b" }, undefined, {
    existingWorktreePath: path, worktreeBranch: "feat/one",
  });
  await (manager().get(inWorktree)!.process as any).waitUntilReady();
  await start({ use_worktree: false }, inWorktree);
  expect(workers().at(-1)).toMatchObject({ projectPath: app, worktreePath: path });
  await start({ worktree_branch: "two" }, inWorktree);
  expect(workers().at(-1)).toMatchObject({ worktreePath: join(root, "app-worktrees", "two") });
  // The worktree itself opened as a project.
  expect((await start({ worktree_branch: "three", project: path })).isError).toBe(true);
  await start({ worktree_branch: "three" });
  expect(workers().at(-1)).toMatchObject({ projectPath: app, worktreePath: join(root, "app-worktrees", "three") });

  const count = claudes.length;
  expect((await start({ worktree_branch: "feat/one" })).isError).toBe(true);
  expect(claudes).toHaveLength(count);
});

it("numbers names and counts parallel starts against the limit", async () => {
  vi.stubEnv("BRIDGE_MAX_WORKERS", "3");
  const parent = await openParent();
  const start = (name?: string) => call(parent, "start_worker", { provider: "claude", prompt: "x", ...(name ? { name } : {}) });
  const results = await Promise.all([start(), start(), start("Fix"), start("Fix")]);
  expect(results.map(({ isError }) => isError === true)).toEqual([false, false, false, true]);
  expect(results[3].text).toContain("the limit is 3");
  expect(workers().map(({ name }) => name).sort()).toEqual(["App worker1", "App worker2", "Fix"]);

  // An idle worker without open messages leaves room for another one.
  const done = claudes.find((claude) => claude.id === workers()[0].claudeSessionId)!;
  await vi.waitFor(() => expect(done.prompts).toHaveLength(1));
  done.answer("ok");
  await vi.waitFor(() => expect(bridge.sessionWorkers.activeWorkerIds().size).toBe(2));
  expect((await start("Fix")).isError).toBeUndefined();
  expect(workers().at(-1)!.name).toBe("Fix (2)");
});

it("marks worker conversations in the running and the recent sessions", async () => {
  const { runtimeSessionsWithWorkspaces } = await import("../websocket/workspaces.js");
  const { buildRecentSessionPredicate, enrichRecentSessionWorkspace } = await import("../websocket/recent-sessions.js");
  const parent = await openParent();
  await call(parent, "start_worker", { provider: "claude", prompt: "x" });
  const [worker] = workers();
  const origin = { kind: "session", sessionId: parent, name: "App" };
  const running = runtimeSessionsWithWorkspaces(bridge);
  expect(running.find(({ id }) => id === worker.id)).toMatchObject({ workerOrigin: origin });
  expect(running.find(({ id }) => id === parent)).not.toHaveProperty("workerOrigin");

  const recent = [worker.claudeSessionId, "manual"].map((sessionId) =>
    enrichRecentSessionWorkspace(bridge, { provider: "claude", sessionId, projectPath: app }));
  expect(recent[0]).toMatchObject({ workerOrigin: origin });
  const only = (sessionOrigin: "worker" | "manual") =>
    recent.filter(buildRecentSessionPredicate({ type: "list_recent_sessions", sessionOrigin }, () => []));
  expect(only("worker")).toEqual([recent[0]]);
  expect(only("manual")).toEqual([recent[1]]);
});

it("follows a worker whose conversation gets a new id", async () => {
  const parent = await openParent();
  await call(parent, "start_worker", { provider: "claude", prompt: "x" });
  const old = workers()[0].claudeSessionId!;
  // A rewind to the first prompt opens a thread that has no id yet.
  const id = manager().create(app, {}, undefined, undefined, "claude", undefined, { continuesWorker: true });
  const session = manager().get(id)!;
  bridge.sessionWorkers.continueAs(old, session);
  expect(manager().isWorker(id)).toBe(true);
  session.claudeSessionId = "new-id";
  bridge.sessionWorkers.sessionUpdated(session);
  expect(bridge.sessionWorkers.owns(parent, id)).toBe(true);
});

it("stops only its own workers", async () => {
  const parent = await openParent();
  const stranger = await openParent({ newSessionId: "00000000-0000-4000-8000-00000000000c" });
  await call(parent, "start_worker", { provider: "claude", prompt: "x" });
  const [worker] = workers();
  for (const [from, target] of [[stranger, worker.id], [parent, stranger], [parent, "nobody"]]) {
    expect((await call(from, "stop_worker", { session: target })).isError).toBe(true);
  }
  expect(await call(parent, "stop_worker", { session: "app WORKER1" })).toEqual({
    text: expect.stringContaining("Stopped the worker"),
  });
  expect(manager().get(worker.id)).toBeUndefined();
  expect(claudes[2].closed).toBe(true);
});

it("closes a completed worker after a minute, once its turn is saved", async () => {
  const parent = await openParent();
  const run = async () => {
    await call(parent, "start_worker", { provider: "claude", prompt: "x" });
    const worker = workers().at(-1)!;
    const claude = claudes.at(-1)!;
    await vi.waitFor(() => expect(claude.prompts).toHaveLength(1));
    const operationId = claude.prompts[0].match(/worker-assignment=([^\]]+)\]$/)![1];
    expect((await call(worker.id, "mark_worker_complete", { operationId })).isError).toBeUndefined();
    vi.useFakeTimers({ toFake: ["setTimeout", "clearTimeout"] });
    claude.answer("done");
    for (let i = 0; i < 50; i++) await Promise.resolve();
    await new Promise((resolve) => setImmediate(resolve));
    const saved: SessionHistoryMessage[] = [
      { role: "user", content: claude.prompts[0] } as any,
      { role: "assistant", content: "done" } as any,
      { role: "user", content: "<reminder>", isMeta: true } as any,
    ];
    // The parent takes the reply in a turn of its own.
    claudes[0].answer("thanks");
    await new Promise((resolve) => setImmediate(resolve));
    const wait = async () => {
      await vi.advanceTimersByTimeAsync(AUTO_CLOSE_DELAY_MS);
      await new Promise((resolve) => setImmediate(resolve));
      vi.useRealTimers();
      return manager().get(worker.id) === undefined;
    };
    return { worker, claude, saved, wait };
  };

  const first = await run();
  mocks.history.mockResolvedValue(first.saved);
  expect(await first.wait()).toBe(true);

  const unsaved = await run();
  mocks.history.mockResolvedValue([]);
  expect(await unsaved.wait()).toBe(false);

  const reused = await run();
  mocks.history.mockResolvedValue(reused.saved);
  await call(parent, "send_message", { to: reused.worker.id, message: "One more thing" });
  expect(await reused.wait()).toBe(false);

  const keep = await run();
  mocks.history.mockResolvedValue(keep.saved);
  bridge.workerStore.saveDefaults({ ...bridge.workerStore.defaults, autoCloseWorkers: false });
  expect(await keep.wait()).toBe(false);
});

it("starts nothing while the list of workers is unreadable", async () => {
  bridge.close();
  vi.spyOn(console, "error").mockImplementation(() => {});
  mkdirSync(join(root, "bots"), { recursive: true });
  writeFileSync(join(root, "bots", "workers.json"), "{");
  bridge = newBridge();
  const parent = await openParent();
  expect(await call(parent, "start_worker", { provider: "claude", prompt: "x" })).toMatchObject({
    isError: true, text: expect.stringContaining("unreadable"),
  });
  expect(workers()).toHaveLength(0);
});

it("requires a new review for every policy edit and rejects stale approval", async () => {
  const parent = await openParent();
  const ask = vi.spyOn(bridge.workerApprovals, "ask");
  const update = (rule: string) => call(parent, "update_worker_policy", { scope: "global", add_rule: rule });
  ask.mockResolvedValueOnce("deny");
  expect((await update("Use light effort")).isError).toBe(true);
  expect(bridge.workerPolicyStore.version).toBe(0);
  ask.mockResolvedValueOnce("once");
  expect((await update("Use high effort")).isError).toBeFalsy();
  expect(ask.mock.calls[1][0]).toMatchObject({
    before: { rules: [] }, after: { rules: [{ text: "Use high effort" }] },
  });
  ask.mockImplementationOnce(async () => {
    bridge.workerPolicyStore.replaceScope({ version: bridge.workerPolicyStore.version, scope: "global", autonomy: "on_request" });
    return "once";
  });
  expect((await update("Use low effort")).isError).toBe(true);
  expect(bridge.workerPolicyStore.getScope("global").rules).toHaveLength(1);
  expect(ask).toHaveBeenCalledTimes(3);
});

it("saves only registered directional launches and checks revocation", async () => {
  const source = await bridge.workspaceStore!.createProject("App", [app]);
  const target = await bridge.workspaceStore!.createProject("Other", [other]);
  const parent = await openParent();
  bridge.pendingSessionWorkspaces.set(parent, {
    kind: "project", projectId: source.id, projectName: source.name, rootPaths: [app],
  });
  const ask = vi.spyOn(bridge.workerApprovals, "ask").mockResolvedValue("deny");
  const start = (project: string) => call(parent, "start_worker", { provider: "claude", prompt: "Review", project });
  ask.mockResolvedValueOnce("once");
  expect((await start(other)).isError).toBeFalsy();
  expect(ask.mock.calls[0][1]).toBe(false);
  expect(bridge.workerApprovals.list()).toEqual([]);
  ask.mockResolvedValueOnce("always");
  expect((await start(target.id)).isError).toBeFalsy();
  const [grant] = bridge.workerApprovals.list();
  expect(bridge.workerApprovals.allows({source: grant.target, target: grant.source})).toBe(false);
  expect((await start("Other")).isError).toBeFalsy();
  expect(ask).toHaveBeenCalledTimes(2);
  bridge.workerApprovals.revoke(grant.id);
  expect((await start(target.id)).isError).toBe(true);
  expect(ask).toHaveBeenCalledTimes(3);
});

it("requires app review for a bot even with automatic operations enabled", async () => {
  const ask = vi.spyOn(bridge.workerApprovals, "ask").mockResolvedValue("deny");
  const context = {
    canPropose: true, current: () => true, sources: new Map(),
    projects: () => [], targets: () => [], schedules: () => [], read: () => [],
    propose: () => "auto",
  };
  const args = { scope: "bot", autonomy: "proactive" };
  const name = "update_worker_policy";
  expect((await botTools(context).call(name, args)).isError).toBe(true);
  expect(ask).not.toHaveBeenCalled();
  const tools = botTools({
    ...context,
    updateWorkerPolicy: input => applyWorkerPolicyToolCall(bridge, input, {
      requester: "Bot", current: context.current, allowBotScope: true, botId: "bot1",
      resolveProjectScopeKey: () => undefined,
    }),
  });
  expect((await tools.call(name, args)).isError).toBe(true);
  expect(bridge.workerPolicyStore.version).toBe(0);
  ask.mockResolvedValueOnce("once");
  expect((await tools.call(name, args)).isError).toBeFalsy();
  expect(bridge.workerPolicyStore.getScope("bot", "bot1").autonomy).toBe("proactive");
  expect(ask).toHaveBeenCalledTimes(2);
});

it("inherits the parent roots for another registration sharing the primary directory", async () => {
  const wider = await bridge.workspaceStore!.createProject("Wider", [app, other]);
  const parent = await openParent();
  const result = await call(parent, "start_worker", {
    provider: "claude", prompt: "Review", project: wider.id,
  });
  expect(result.isError).toBeFalsy();
  const [worker] = workers();
  expect(worker.projectPath).toBe(app);
  expect(manager().get(worker.id)?.additionalRoots ?? []).not.toContain(other);
  expect(bridge.pendingSessionWorkspaces.get(worker.id)?.rootPaths ?? []).not.toContain(other);
  expect(claudes[1].options.additionalDirectories ?? []).not.toContain(other);
});

it("limits a cross-project worker to its parent across restarts and direct calls", async () => {
  const outside = async () => openParent({newSessionId: "00000000-0000-4000-8000-00000000000b"}, other);
  const first = await openParent();
  const target = await outside();
  vi.spyOn(bridge.workerApprovals, "ask").mockResolvedValue("once");
  const result = await call(first, "start_worker", {provider: "claude", project: other, prompt: "Check"});
  expect(result.isError).toBeFalsy();
  const [worker] = workers();
  const verify = async (id: string, peer: string, parent?: string) => {
    const messenger = manager().sessionMessenger!;
    manager().renameSession(peer, "Private");
    messenger.onUserInput(id, "@Private");
    const listed = await call(id, "list_sessions");
    expect(listed.text).not.toContain(peer);
    if (parent) {
      expect(listed.text).toContain(parent);
      expect((await call(parent, "list_sessions")).text).toContain(id);
    }
    for (const to of [peer, "Private", "Private (" + peer + ")"]) {
      expect((await call(id, "read_session", {session: to})).isError).toBe(true);
      expect(messenger.callTool(id, "send_message", {to, message: "hi"}).isError).toBe(true);
    }
    expect(messenger.send(peer, id, "hello", false).isError).toBe(true);
    expect(messenger.readSession(peer, id).isError).toBe(true);
  };
  await verify(worker.id, target, first);
  bridge.close();
  bridge = newBridge();
  const resumed = manager().create(other, {sessionId: worker.claudeSessionId!});
  await (manager().get(resumed)!.process as any).waitUntilReady();
  const peer = await outside();
  await verify(resumed, peer);
  const parent = await openParent({newSessionId: undefined, sessionId: "00000000-0000-4000-8000-00000000000a"});
  await verify(resumed, peer, parent);
  const rewind = manager().create(other, {}, undefined, undefined, "claude", undefined, { continuesWorker: true });
  const session = manager().get(rewind)!;
  bridge.sessionWorkers.continueAs(worker.claudeSessionId!, session);
  expect(bridge.sessionWorkers.parentOnly(rewind)).toBe(true);
  session.claudeSessionId = "rewound";
  bridge.sessionWorkers.sessionUpdated(session);
  expect(bridge.sessionWorkers.parentOnly(rewind)).toBe(true);
  expect(bridge.sessionWorkers.owns(parent, rewind)).toBe(true);
});
