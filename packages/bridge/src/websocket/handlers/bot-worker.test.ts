import { mkdirSync, mkdtempSync, realpathSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { expect, it, vi } from "vitest";
import type { BridgeWebSocketServer } from "../../websocket.js";
import { createBotWorker, resumeBotWorker } from "./session-start.js";

async function start(provider: "antigravity" | "codex", saved: unknown, codexAutoReviewDisabled = false) {
  const create = vi.fn((..._args: unknown[]) => "worker");
  const get = vi.fn(() => saved);
  const server = {
    allowedDirs: [],
    debugEvents: new Map(),
    debugTraceStore: { record: vi.fn() },
    codexAutoReviewDisabled,
    sharedStateStore: { get },
    sessionManager: { create, prepareWorktree: async (_path: string, options: unknown) => options, get: () => ({ id: "worker" }) },
  } as unknown as BridgeWebSocketServer;
  await createBotWorker(server, { provider, projectId: "project", useWorktree: false }, process.cwd());
  expect(get).not.toHaveBeenCalled();
  return create.mock.calls[0];
}

it("starts an Antigravity worker with the user's Auto permission only", async () => {
  const args = await start("antigravity", {
    provider: "antigravity", permissionMode: "auto", executionMode: "default", model: "ignored",
  });
  expect(args[7]).toMatchObject({ permissionMode: "auto", model: undefined });
});

it.each([null, { provider: "codex", permissionMode: "bypassPermissions" },
  { provider: "antigravity", permissionMode: "unknown" }])("uses Auto independently of %j", async (saved) => {
  expect((await start("antigravity", saved))[7]).toMatchObject({ permissionMode: "auto" });
});

it("respects the Bridge Auto-review policy for saved Codex permissions", async () => {
  const saved = { provider: "codex", codexPermissionsMode: "fullAccess" };
  expect((await start("codex", saved))[5]).toMatchObject({ codexPermissionsMode: "autoReview" });
  expect((await start("codex", saved, true))[5]).toMatchObject({ codexPermissionsMode: "default" });
});

it("applies per-provider worker permissions, model and effort on start and resume", async () => {
  const create = vi.fn((..._args: unknown[]) => "worker");
  const server = {
    platform: process.platform,
    allowedDirs: [],
    debugEvents: new Map(),
    debugTraceStore: { record: vi.fn() },
    codexAutoReviewDisabled: false,
    antigravityStore: { get: () => ({ model: "remembered-agy" }) },
    sessionManager: { create, prepareWorktree: async (_path: string, options: unknown) => options, get: () => ({ id: "worker" }) },
  } as unknown as BridgeWebSocketServer;

  await createBotWorker(
    server,
    { provider: "codex", projectId: "project", useWorktree: false },
    process.cwd(),
    { codex: { model: "gpt-5.4", effort: "high", permissionMode: "fullAccess" } },
  );
  expect(create.mock.calls[0][5]).toMatchObject({
    codexPermissionsMode: "fullAccess",
    approvalPolicy: "never",
    sandboxMode: "danger-full-access",
    model: "gpt-5.4",
    modelReasoningEffort: "high",
  });
  expect((create.mock.calls[0][5] as Record<string, unknown>).networkAccessEnabled).toBeUndefined();

  await createBotWorker(
    server,
    { provider: "codex", projectId: "project", useWorktree: false },
    process.cwd(),
    { codex: { permissionMode: "default" } },
  );
  expect(create.mock.calls[1][5]).toMatchObject({
    codexPermissionsMode: "default",
    approvalPolicy: "on-request",
    approvalsReviewer: "user",
    sandboxMode: "workspace-write",
    networkAccessEnabled: false,
  });

  await createBotWorker(
    server,
    { provider: "antigravity", projectId: "project", useWorktree: false },
    process.cwd(),
    { antigravity: { model: "flash", effort: "low", permissionMode: "bypassPermissions" } },
  );
  expect(create.mock.calls[2][7]).toMatchObject({
    permissionMode: "bypassPermissions",
    model: "flash",
    thoughtLevel: "low",
  });

  await resumeBotWorker(
    server,
    { provider: "codex", projectId: "project", conversationId: "thread-1" },
    process.cwd(),
    undefined,
    { codex: { model: "gpt-5.4", effort: "xhigh", permissionMode: "fullAccess" } },
  );
  expect(create.mock.calls[3][5]).toMatchObject({
    codexPermissionsMode: "fullAccess",
    model: "gpt-5.4",
    modelReasoningEffort: "xhigh",
  });

  await resumeBotWorker(
    server,
    { provider: "antigravity", projectId: "project", conversationId: "agy-1" },
    process.cwd(),
    undefined,
    { antigravity: { permissionMode: "acceptEdits" } },
  );
  expect(create.mock.calls[4][7]).toMatchObject({
    permissionMode: "acceptEdits",
    model: "remembered-agy",
  });
});

it.each(["codex", "antigravity"] as const)("passes a singleton workspace through start and worktree resume for %s", async provider => {
  const base = realpathSync.native(mkdtempSync(join(tmpdir(), "bot-single-")));
  try {
    const roots = ["first", "a", "b", "c", "mmu", "d", "e"].map(name => join(base, name));
    roots.forEach(path => mkdirSync(path));
    const rootPath = roots[4];
    const checkout = join(base, "mmu-worktrees", "task");
    mkdirSync(checkout, { recursive: true });
    const create = vi.fn((..._args: unknown[]) => "worker");
    const project = { id: "project", name: "Multi", rootPaths: [...roots] };
    const pending = new Map();
    const mapping = { projectPath: rootPath, worktreePath: checkout, worktreeBranch: "task" };
    const server = {
      platform: process.platform, allowedDirs: [base], debugEvents: new Map(),
      debugTraceStore: { record: vi.fn() }, pendingSessionWorkspaces: pending,
      workspaceStore: { getProject: () => project, getAssignment: () => pending.get("worker") },
      worktreeStore: { get: () => mapping },
      sessionManager: { create, prepareWorktree: async (_path: string, options: unknown) => options, get: () => ({ id: "worker" }) },
    } as unknown as BridgeWebSocketServer;
    const action = { provider, projectId: project.id, useWorktree: true };
    const options = (i: number) => create.mock.calls[i][provider === "codex" ? 5 : 7] as Record<string, unknown>;
    const extra = provider === "codex" ? "additionalWritableRoots" : "additionalDirectories";
    await createBotWorker(server, action);
    expect(create.mock.calls[0][0]).toBe(roots[0]);
    expect(options(0)[extra]).toEqual(roots.slice(1));
    await createBotWorker(server, { ...action, rootPath });
    expect(create.mock.calls[1][3]).toMatchObject({ useWorktree: true });
    expect(pending.get("worker")).toEqual({ kind: "project", projectId: project.id, projectName: "Multi", rootPaths: [rootPath] });
    const resume = { provider, projectId: project.id, rootPath, conversationId: "thread" };
    await resumeBotWorker(server, resume, undefined, checkout);
    expect(create.mock.calls[2][3]).toMatchObject({ existingWorktreePath: checkout });
    for (const i of [1, 2]) {
      expect(create.mock.calls[i][0]).toBe(rootPath);
      expect(options(i)[extra]).toBeUndefined();
    }
    expect(pending.get("worker").rootPaths).toEqual([rootPath]);
    mapping.projectPath = roots[0];
    await expect(resumeBotWorker(server, resume, undefined, checkout)).rejects.toThrow();
    await expect(createBotWorker(server, { ...action, rootPath: base })).rejects.toThrow();
    expect(create).toHaveBeenCalledTimes(3);
    expect(project.rootPaths).toEqual(roots);
  } finally {
    rmSync(base, { recursive: true, force: true });
  }
});
