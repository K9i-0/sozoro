import { EventEmitter } from "node:events";
import { execFileSync } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, realpathSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { randomUUID } from "node:crypto";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("./sdk-process.js", () => ({
  SdkProcess: class MockSdkProcess extends EventEmitter {
    public permissionMode = "default";
    public getPendingPermissions = vi.fn(() => []);
    public getPendingPermission = vi.fn(() => undefined);
    public start = vi.fn();
    public stop = vi.fn();
    public status = "idle";
    public isTurnActive = false;
  },
}));

import { SessionManager } from "./session.js";
import { getWorktreeConfig, worktreesRoot } from "./worktree.js";
import { approveHooks, trustHooksCommand } from "./worktree-hook-trust.js";

describe("SessionManager worktree setup errors", () => {
  const savedHookTrustFile = process.env.SOZORO_WORKTREE_HOOK_TRUST_FILE;
  let hookTrustFile: string;
  let projectDir: string;
  let otherCheckout: string | undefined;

  const setupNotices = (manager: SessionManager, id: string) =>
    manager.getHistorySince(id, 0)!.entries.map((entry) => entry.message)
      .filter((msg) => msg.type === "error") as { message: string; errorCode?: string }[];

  beforeEach(() => {
    // Hook approvals of each test go to their own file, never to ~/.ccpocket.
    hookTrustFile = join(mkdtempSync(join(tmpdir(), "wt-session-trust-")), "trust.json");
    process.env.SOZORO_WORKTREE_HOOK_TRUST_FILE = hookTrustFile;
    const rawDir = join(tmpdir(), `wt-session-${randomUUID().slice(0, 8)}`);
    mkdirSync(rawDir, { recursive: true });
    projectDir = realpathSync(rawDir);
    execFileSync("git", ["init"], { cwd: projectDir });
    execFileSync("git", ["config", "user.email", "test@test.com"], { cwd: projectDir });
    execFileSync("git", ["config", "user.name", "Test"], { cwd: projectDir });
    writeFileSync(join(projectDir, "README.md"), "# Test");
    execFileSync("git", ["add", "."], { cwd: projectDir });
    execFileSync("git", ["commit", "-m", "initial"], { cwd: projectDir });
  });

  afterEach(() => {
    if (savedHookTrustFile === undefined) delete process.env.SOZORO_WORKTREE_HOOK_TRUST_FILE;
    else process.env.SOZORO_WORKTREE_HOOK_TRUST_FILE = savedHookTrustFile;
    rmSync(dirname(hookTrustFile), { recursive: true, force: true });
    rmSync(projectDir, { recursive: true, force: true });
    rmSync(worktreesRoot(projectDir), { recursive: true, force: true });
    if (otherCheckout) rmSync(otherCheckout, { recursive: true, force: true });
    otherCheckout = undefined;
  });

  it("records a failed postCreate hook in the chat history", async () => {
    writeFileSync(
      join(projectDir, ".gtrconfig"),
      ["[hook]", "postCreate = echo setup broke >&2; exit 3"].join("\n"),
    );
    approveHooks(projectDir, getWorktreeConfig(projectDir));
    const manager = new SessionManager(() => {});
    const id = manager.create(
      projectDir, undefined, undefined,
      await manager.prepareWorktree(projectDir, { useWorktree: true }),
    );

    const session = manager.get(id)!;
    expect(session.worktreePath).toBeTruthy();
    const errors = manager.getHistorySince(id, 0)!.entries.map((entry) => entry.message)
      .filter((msg) => msg.type === "error");
    expect(errors).toHaveLength(1);
    expect(errors[0]).toMatchObject({ errorCode: "worktree_setup_failed" });
    expect((errors[0] as { message: string }).message).toContain("setup broke");
  });

  it("records a skipped postCreate hook and how to approve it in the chat history", async () => {
    writeFileSync(
      join(projectDir, ".gtrconfig"),
      ["[hooks]", "postCreate = touch hook-ran.txt"].join("\n"),
    );
    const manager = new SessionManager(() => {});
    // A bot worker, a session's worker and a user's start all come through here.
    for (const creationOptions of [undefined, { botWorker: true }]) {
      const id = manager.create(
        projectDir, undefined, undefined,
        await manager.prepareWorktree(projectDir, { useWorktree: true }, creationOptions),
      );

      const session = manager.get(id)!;
      expect(existsSync(join(session.worktreePath!, "README.md"))).toBe(true);
      expect(existsSync(join(session.worktreePath!, "hook-ran.txt"))).toBe(false);
      const notices = setupNotices(manager, id);
      expect(notices).toHaveLength(1);
      expect(notices[0]).toMatchObject({ errorCode: "worktree_setup_failed" });
      expect(notices[0].message).toContain("Skipped 1 postCreate hook(s)");
      expect(notices[0].message).toContain(trustHooksCommand(projectDir));
      expect(notices[0].message).toContain("touch hook-ran.txt");
    }
  });

  it("records an approved postCreate hook that ran in the chat history", async () => {
    writeFileSync(
      join(projectDir, ".gtrconfig"),
      ["[hooks]", "postCreate = touch hook-ran.txt"].join("\n"),
    );
    approveHooks(projectDir, getWorktreeConfig(projectDir));
    const manager = new SessionManager(() => {});
    const id = manager.create(
      projectDir, undefined, undefined,
      await manager.prepareWorktree(projectDir, { useWorktree: true }),
    );

    expect(existsSync(join(manager.get(id)!.worktreePath!, "hook-ran.txt"))).toBe(true);
    expect(setupNotices(manager, id)).toEqual([
      expect.objectContaining({
        errorCode: "worktree_setup_failed",
        message: "Ran postCreate hook: touch hook-ran.txt",
      }),
    ]);
  });

  it("records a failed worktree creation and runs in the project", async () => {
    // Git refuses a branch that another worktree already has checked out.
    execFileSync("git", ["branch", "taken"], { cwd: projectDir });
    otherCheckout = join(tmpdir(), `wt-other-${randomUUID().slice(0, 8)}`);
    execFileSync("git", ["worktree", "add", otherCheckout, "taken"], { cwd: projectDir });
    const manager = new SessionManager(() => {});
    const id = manager.create(
      projectDir, undefined, undefined,
      await manager.prepareWorktree(projectDir, { useWorktree: true, worktreeBranch: "taken" }),
    );

    const session = manager.get(id)!;
    expect(session.worktreePath).toBeUndefined();
    const errors = manager.getHistorySince(id, 0)!.entries.map((entry) => entry.message)
      .filter((msg) => msg.type === "error");
    expect(errors).toHaveLength(1);
    expect((errors[0] as { message: string }).message).toContain(
      `this session runs in ${projectDir}`,
    );
  });

  it("adds nothing when the worktree is set up cleanly", async () => {
    const manager = new SessionManager(() => {});
    const id = manager.create(
      projectDir, undefined, undefined,
      await manager.prepareWorktree(projectDir, { useWorktree: true }),
    );
    expect(
      manager.getHistorySince(id, 0)!.entries.map((entry) => entry.message).filter((msg) => msg.type === "error"),
    ).toEqual([]);
  });

  it("names the prepared worktree's branch after the session", async () => {
    const manager = new SessionManager(() => {});
    const id = manager.create(
      projectDir, undefined, undefined,
      await manager.prepareWorktree(projectDir, { useWorktree: true }),
    );
    expect(manager.get(id)!.worktreeBranch).toBe(`ccpocket/${id}`);
  });

  it("refuses a new worktree that was not prepared", () => {
    const manager = new SessionManager(() => {});
    expect(() => manager.create(projectDir, undefined, undefined, { useWorktree: true }))
      .toThrow("worktree_not_prepared");
    expect(manager.list()).toEqual([]);
  });

  it("throws a failed worktree creation for a bot worker", async () => {
    execFileSync("git", ["branch", "taken"], { cwd: projectDir });
    otherCheckout = join(tmpdir(), `wt-other-${randomUUID().slice(0, 8)}`);
    execFileSync("git", ["worktree", "add", otherCheckout, "taken"], { cwd: projectDir });
    const manager = new SessionManager(() => {});
    await expect(manager.prepareWorktree(
      projectDir, { useWorktree: true, worktreeBranch: "taken" }, { botWorker: true },
    )).rejects.toThrow();
  });
});

describe("SessionManager and the Bridge's data directory", () => {
  let home: string;
  let dataDir: string;
  let project: string;

  beforeEach(() => {
    home = realpathSync(mkdtempSync(join(tmpdir(), "wt-session-home-")));
    vi.stubEnv("HOME", home);
    vi.stubEnv("USERPROFILE", home);
    dataDir = join(home, ".ccpocket");
    project = join(home, "repos", "app");
    mkdirSync(join(dataDir, "handoffs"), { recursive: true });
    mkdirSync(project, { recursive: true });
  });

  afterEach(() => {
    vi.unstubAllEnvs();
    rmSync(home, { recursive: true, force: true });
    rmSync(`${dataDir}-worktrees`, { recursive: true, force: true });
  });

  const refusal = (path: string) =>
    `${path} is in the Bridge's own data directory (${dataDir}), which sessions and worktrees cannot use.`;

  it("refuses a session that would work in the data directory", () => {
    symlinkSync(dataDir, join(project, "state"));
    const manager = new SessionManager(() => {});
    for (const path of [dataDir, join(dataDir, "handoffs"), join(dataDir, "missing"), join(project, "state")]) {
      expect(() => manager.create(path)).toThrow(refusal(path));
    }
    expect(manager.list()).toEqual([]);
  });

  it("refuses a session that could write there through another root", () => {
    const manager = new SessionManager(() => {});
    const inside = join(dataDir, "handoffs");
    // Claude, Codex and Antigravity each name their extra directories differently.
    expect(() => manager.create(project, { additionalDirectories: [project, inside] }))
      .toThrow(refusal(inside));
    expect(() => manager.create(project, undefined, undefined, undefined, "codex", {
      additionalWritableRoots: [dataDir],
    })).toThrow(refusal(dataDir));
    expect(() => manager.create(project, undefined, undefined, undefined, "antigravity", undefined, undefined, {
      additionalDirectories: [inside],
    })).toThrow(refusal(inside));
    expect(() => manager.create(project, undefined, undefined, { existingWorktreePath: inside }))
      .toThrow(refusal(inside));
    expect(manager.list()).toEqual([]);
  });

  it("starts a session in a project beside the data directory", () => {
    const manager = new SessionManager(() => {});
    const id = manager.create(project, { additionalDirectories: [join(home, "repos")] });
    expect(manager.get(id)!.projectPath).toBe(project);
  });

  it("creates no worktree for a project in the data directory", async () => {
    execFileSync("git", ["init"], { cwd: dataDir });
    execFileSync("git", ["-c", "user.email=test@test.com", "-c", "user.name=Test", "commit", "--allow-empty", "-m", "initial"], { cwd: dataDir });
    const error = vi.spyOn(console, "error").mockImplementation(() => {});
    const manager = new SessionManager(() => {});

    // A bot worker fails; any other start falls back to the project, where
    // the session is refused.
    await expect(manager.prepareWorktree(dataDir, { useWorktree: true }, { botWorker: true }))
      .rejects.toThrow(refusal(dataDir));
    const prepared = await manager.prepareWorktree(dataDir, { useWorktree: true });
    error.mockRestore();
    expect(prepared?.existingWorktreePath).toBeUndefined();
    expect(() => manager.create(dataDir, undefined, undefined, prepared)).toThrow(refusal(dataDir));
    expect(existsSync(`${dataDir}-worktrees`)).toBe(false);
    expect(manager.list()).toEqual([]);
  });
});
