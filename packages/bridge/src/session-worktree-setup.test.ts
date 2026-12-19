import { EventEmitter } from "node:events";
import { execFileSync } from "node:child_process";
import { mkdirSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { randomUUID } from "node:crypto";
import { tmpdir } from "node:os";
import { join } from "node:path";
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
import { worktreesRoot } from "./worktree.js";

describe("SessionManager worktree setup errors", () => {
  let projectDir: string;
  let otherCheckout: string | undefined;

  beforeEach(() => {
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
