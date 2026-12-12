import { expect, it, vi } from "vitest";
import type { BridgeWebSocketServer } from "../../websocket.js";
import { createBotWorker } from "./session-start.js";

function start(provider: "antigravity" | "codex", saved: unknown, codexAutoReviewDisabled = false) {
  const create = vi.fn((..._args: unknown[]) => "worker");
  const get = vi.fn(() => saved);
  const server = {
    allowedDirs: [],
    debugEvents: new Map(),
    debugTraceStore: { record: vi.fn() },
    codexAutoReviewDisabled,
    sharedStateStore: { get },
    sessionManager: { create, get: () => ({ id: "worker" }) },
  } as unknown as BridgeWebSocketServer;
  createBotWorker(server, { provider, projectId: "project", useWorktree: false }, process.cwd());
  expect(get).toHaveBeenCalledWith(`session_start_defaults.${provider}`);
  return create.mock.calls[0];
}

it("starts an Antigravity worker with the user's Auto permission only", () => {
  const args = start("antigravity", {
    provider: "antigravity", permissionMode: "auto", executionMode: "default", model: "ignored",
  });
  expect(args[7]).toMatchObject({ permissionMode: "auto", model: undefined });
});

it.each([null, { provider: "codex", permissionMode: "bypassPermissions" },
  { provider: "antigravity", permissionMode: "unknown" }])("defaults safely for %j", (saved) => {
  expect(start("antigravity", saved)[7]).toMatchObject({ permissionMode: "default" });
});

it("respects the Bridge Auto-review policy for saved Codex permissions", () => {
  const saved = { provider: "codex", codexPermissionsMode: "autoReview" };
  expect(start("codex", saved)[5]).toMatchObject({ codexPermissionsMode: "autoReview" });
  expect(start("codex", saved, true)[5]).toMatchObject({ codexPermissionsMode: "default" });
});
