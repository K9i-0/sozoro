import { createHash } from "node:crypto";
import { expect, it, vi } from "vitest";
import { maybeSendPushNotification, sendBotPush, sendCompletionPush } from "../websocket/push-notifications.js";
import type { BridgeWebSocketServer } from "../websocket.js";

it("combines worker successes only for opted-in devices, keeping approval and error pushes for everyone", () => {
  const notify = vi.fn(async (_data: any) => {});
  const server = {
    bots: { enabled: true }, notifiedPermissionToolUses: new Map(), botPushTokens: new Set(["shown"]), tokenPrivacyMode: new Map(),
    tokenLocales: new Map([["shown", "en"], ["hidden", "en"]]),
    pushRelay: { isConfigured: true, notify },
    sessionManager: { get: () => undefined, workers: { expectsReport: () => true } },
  } as unknown as BridgeWebSocketServer;
  const hash = (token: string) => createHash("sha256").update(token).digest("hex");
  sendCompletionPush(server, "worker", { type: "result", subtype: "success" });
  expect(notify.mock.calls.at(-1)?.[0].tokenHashes).toEqual([hash("hidden")]);
  sendBotPush(server, { id: "a", name: "Bot", provider: "codex" }, { id: "m", role: "reply", text: "summary" });
  expect(notify.mock.calls.at(-1)?.[0]).toMatchObject({
    tokenHashes: [hash("shown")], body: "summary", data: { sessionId: "bot-a", botMessageId: "m" },
  });
  sendCompletionPush(server, "worker", { type: "result", subtype: "error" });
  expect(notify.mock.calls.at(-1)?.[0].tokenHashes).toHaveLength(2);
  maybeSendPushNotification(server, "worker", {
    type: "permission_request", toolUseId: "approval", toolName: "Edit", input: {},
  });
  expect(notify.mock.calls.at(-1)?.[0]).toMatchObject({
    eventType: "approval_required", tokenHashes: [hash("shown"), hash("hidden")],
  });
  server.botPushTokens.add("hidden");
  sendCompletionPush(server, "worker", { type: "result", subtype: "success" });
  expect(notify).toHaveBeenCalledTimes(4);
});
