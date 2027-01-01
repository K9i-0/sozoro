import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, expect, it, vi } from "vitest";
import { OpenSessions } from "./open-sessions.js";
import type { SessionManager } from "./session.js";

let dir: string;
let file: string;
beforeEach(() => {
  dir = mkdtempSync(join(tmpdir(), "open-sessions-"));
  file = join(dir, "open.json");
});
afterEach(() => rmSync(dir, { recursive: true, force: true }));

it("reopens active conversations across restart without replaying inputs", async () => {
  const rows = [
    { id: "a", provider: "claude", status: "running", claudeSessionId: "one",
      permissionMode: "plan", claudeSettings: { model: "opus", effort: "high" },
      sandboxEnabled: true, queuedInput: { text: "secret" } },
    { id: "b", provider: "codex", status: "idle", claudeSessionId: "two",
      codexSettings: { model: "model", networkAccessEnabled: true, profile: "dev" } },
    { id: "c", provider: "antigravity", status: "waiting_approval", claudeSessionId: "three",
      pendingPermission: { input: "secret" } },
    { id: "d", provider: "copilot", claudeSessionId: "four" },
    { id: "e", provider: "claude" },
    { id: "f", provider: "claude", claudeSessionId: "bot" },
  ];
  const manager = {
    list: () => rows.map(row => ({ ...row, projectPath: dir })),
    get: (id: string) => ({ launchedBy: id === "f" ? "bot" : undefined }),
  } as unknown as SessionManager;
  const store = new OpenSessions(file);
  store.save(manager);
  expect(readFileSync(file, "utf8")).not.toContain("secret");
  const resume = vi.fn(async () => {});
  await new OpenSessions(file).restore(resume);
  expect(resume).toHaveBeenCalledTimes(4);
  expect(resume).toHaveBeenCalledWith(expect.objectContaining({
    type: "resume_session", sessionId: "one", permissionMode: "plan",
    projectPath: dir, model: "opus", effort: "high", sandboxMode: "on",
  }));
  expect(resume).toHaveBeenCalledWith(expect.objectContaining({
    sessionId: "two", model: "model", profile: "dev", networkAccessEnabled: true,
  }));
  rows.length = 0;
  store.save(manager);
  expect(existsSync(file)).toBe(false);
});

it("isolates failures and ignores duplicates, malformed entries and forks", async () => {
  const row = { type: "resume_session", projectPath: dir, provider: "claude", sessionId: "id" };
  writeFileSync(file, JSON.stringify([
    null, {}, row, row, { ...row, sessionId: "fork", forkSession: true },
    { ...row, provider: "codex" },
  ]));
  const resume = vi.fn(async () => {}).mockRejectedValueOnce(new Error("missing"));
  await new OpenSessions(file).restore(resume);
  expect(resume).toHaveBeenCalledTimes(2);
});
