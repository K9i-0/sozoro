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

it("sends localized schedule pause push bodies and respects privacy mode", () => {
  const notify = vi.fn(async (_data: any) => {});
  const server = {
    bots: { enabled: true },
    botPushTokens: new Set(["tok"]),
    tokenPrivacyMode: new Map([["tok", false]]),
    tokenLocales: new Map([["tok", "ja"]]),
    pushRelay: { isConfigured: true, notify },
  } as unknown as BridgeWebSocketServer;

  sendBotPush(server, { id: "a", name: "メンテナー", provider: "codex" }, {
    id: "m1",
    role: "failure",
    text: "scope_changed",
    schedulePause: {
      reason: "path_missing",
      projectName: "メンテナンス",
      paths: ["/missing"],
      schedules: [{ id: "s1", name: "週次チェック" }],
    },
  });
  expect(notify.mock.calls.at(-1)?.[0]).toMatchObject({
    eventType: "session_failed",
    title: "メンテナー",
    body: "スケジュール「週次チェック」が自動一時停止しました",
  });

  sendBotPush(server, { id: "a", name: "メンテナー", provider: "codex" }, {
    id: "m2",
    role: "failure",
    text: "scope_changed",
    schedulePause: {
      reason: "path_missing",
      projectName: "メンテナンス",
      paths: ["/missing"],
      schedules: [{ id: "s1", name: "A" }, { id: "s2", name: "B" }],
    },
  });
  expect(notify.mock.calls.at(-1)?.[0]).toMatchObject({
    eventType: "session_failed",
    title: "メンテナー",
    body: "2件のスケジュールが自動一時停止しました",
  });

  server.tokenPrivacyMode.set("tok", true);
  sendBotPush(server, { id: "a", name: "メンテナー", provider: "codex" }, {
    id: "m3",
    role: "failure",
    text: "scope_changed",
    schedulePause: {
      reason: "path_missing",
      projectName: "メンテナンス",
      paths: ["/secret/path"],
      schedules: [{ id: "s1", name: "秘密の予定" }],
    },
  });
  const privateCall = notify.mock.calls.at(-1)?.[0];
  expect(privateCall).toMatchObject({
    eventType: "session_failed",
    title: "エラー発生",
    body: "スケジュールが自動一時停止しました",
  });
  expect(JSON.stringify(privateCall)).not.toContain("メンテナー");
  expect(JSON.stringify(privateCall)).not.toContain("秘密の予定");
  expect(JSON.stringify(privateCall)).not.toContain("/secret/path");
});

it("applies each device's worker notification setting to workers only", () => {
  const notify = vi.fn(async (_data: any) => {});
  const server = {
    bots: { enabled: false }, botPushTokens: new Set(), tokenPrivacyMode: new Map(), notifiedPermissionToolUses: new Map(),
    tokenLocales: new Map([["all", "en"], ["attention", "en"], ["off", "en"], ["quiet-ja", "ja"]]),
    tokenWorkerNotifications: new Map([["attention", "attention"], ["off", "off"], ["quiet-ja", "off"]]),
    completionGate: { hold: () => false, discard: () => {} },
    pushRelay: { isConfigured: true, notify },
    sessionManager: {
      get: () => undefined, isWorker: (id: string) => id === "worker", workers: { expectsReport: () => false },
    },
  } as unknown as BridgeWebSocketServer;
  const names = new Map(["all", "attention", "off", "quiet-ja"].map(
    (token) => [createHash("sha256").update(token).digest("hex"), token],
  ));
  const push = (sessionId: string, message: Parameters<typeof maybeSendPushNotification>[2]) => {
    notify.mockClear();
    maybeSendPushNotification(server, sessionId, message);
    return notify.mock.calls.map(([sent]) => ({
      event: sent.eventType, to: sent.tokenHashes.map((hash: string) => names.get(hash)), worker: sent.data.isWorker,
    }));
  };
  const everyone = [["all", "attention", "off"], ["quiet-ja"]];
  const goal = (notification: string) =>
    ({ type: "result", subtype: "success", notification }) as Parameters<typeof maybeSendPushNotification>[2];

  // Nobody is left for "ja", so nothing is sent there: an empty list could reach every device.
  expect(push("worker", { type: "result", subtype: "success" }))
    .toEqual([{ event: "session_completed", to: ["all"], worker: "true" }]);
  for (const kind of ["goal_complete", "goal_progress"]) {
    expect(push("worker", goal(kind))).toEqual([{ event: kind, to: ["all"], worker: "true" }]);
  }
  for (const kind of ["goal_blocked", "goal_budget_limited", "goal_usage_limited"]) {
    expect(push("worker", goal(kind))).toEqual([{ event: kind, to: ["all", "attention"], worker: "true" }]);
  }
  expect(push("worker", { type: "result", subtype: "error", error: "x" }))
    .toEqual([{ event: "session_failed", to: ["all", "attention"], worker: "true" }]);
  expect(push("worker", { type: "permission_request", toolUseId: "1", toolName: "Edit", input: {} }))
    .toEqual([{ event: "approval_required", to: ["all", "attention"], worker: "true" }]);
  expect(push("worker", { type: "permission_request", toolUseId: "2", toolName: "AskUserQuestion", input: {} }))
    .toEqual([{ event: "ask_user_question", to: ["all", "attention"], worker: "true" }]);

  const manual = push("manual", { type: "result", subtype: "success" });
  expect(manual.map((sent) => sent.to)).toEqual(everyone);
  expect(manual.every((sent) => sent.worker === undefined)).toBe(true);
});
