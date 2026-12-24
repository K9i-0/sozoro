import { createHash } from "node:crypto";
import { AntigravityProcess } from "../antigravity-process.js";
import type { BotMessageSchedulePause } from "../bots/protocol.js";
import { isAgentBackgroundTask, type ServerMessage } from "../parser.js";
import { type PushLocale, t } from "../push-i18n.js";
import type { ResultServerMessage } from "./shared.js";
import { workspaceForRuntimeSession } from "./workspaces.js";
import type { BridgeWebSocketServer } from "../websocket.js";

/** Resolve a user-facing Project label, falling back to the cwd basename. */
export function projectLabel(
  server: BridgeWebSocketServer,
  sessionId: string,
): string {
  const session = server.sessionManager.get(sessionId);
  if (!session?.projectPath) return "";
  const workspace = workspaceForRuntimeSession(server, session);
  if (workspace?.projectName) return workspace.projectName;
  const parts = session.projectPath.replace(/\/+$/, "").split("/");
  return parts[parts.length - 1] || "";
}

export function beginPushTokenOperation(
  server: BridgeWebSocketServer,
  token: string,
): number {
  const generation = ++server.nextPushTokenGeneration;
  server.pushTokenGeneration.set(token, generation);
  // Local delivery is disabled synchronously while the relay operation is
  // pending. The app stays on local fallback until a successful ACK.
  server.tokenLocales.delete(token);
  server.tokenPrivacyMode.delete(token);
  server.tokenWorkerNotifications.delete(token);
  return generation;
}

export function enqueuePushTokenOperation(
  server: BridgeWebSocketServer,
  token: string,
  operation: () => Promise<void>,
): Promise<void> {
  const previous = server.pushTokenOperations.get(token);
  const pending = (previous?.catch(() => {}) ?? Promise.resolve()).then(
    operation,
  );
  server.pushTokenOperations.set(token, pending);
  const cleanup = () => {
    if (server.pushTokenOperations.get(token) === pending) {
      server.pushTokenOperations.delete(token);
    }
  };
  void pending.then(cleanup, cleanup);
  return pending;
}

export function isCurrentPushTokenOperation(
  server: BridgeWebSocketServer,
  token: string,
  generation: number,
): boolean {
  return server.pushTokenGeneration.get(token) === generation;
}

/** Get unique locales from tokens acknowledged by the push relay. */
export function getRegisteredLocales(server: BridgeWebSocketServer): PushLocale[] {
  const locales = new Set(server.tokenLocales.values());
  return [...locales];
}

/** Pushes that only report progress; `attention` leaves them out for workers. */
const QUIET_WORKER_EVENTS: ReadonlySet<string> = new Set([
  "session_completed",
  "goal_complete",
  "goal_progress",
]);

function isWorkerSession(
  server: BridgeWebSocketServer,
  sessionId: string,
): boolean {
  return server.sessionManager.isWorker?.(sessionId) === true;
}

/**
 * Hashes of relay tokens that are currently safe for remote delivery and want
 * this event about this session.
 */
function pushTokenHashes(
  server: BridgeWebSocketServer,
  locale: PushLocale,
  sessionId: string,
  eventType: string,
  except?: ReadonlySet<string>,
): string[] {
  const worker = isWorkerSession(server, sessionId);
  return [...server.tokenLocales]
    .filter(([token, tokenLocale]) => {
      if (tokenLocale !== locale || except?.has(token)) return false;
      const wanted = worker
        ? server.tokenWorkerNotifications.get(token)
        : undefined;
      if (wanted === "off") return false;
      return wanted !== "attention" || !QUIET_WORKER_EVENTS.has(eventType);
    })
    .map(([token]) => createHash("sha256").update(token).digest("hex"));
}

/** Whether any registered token has privacy mode enabled (conservative: privacy wins). */
export function isPrivacyMode(server: BridgeWebSocketServer): boolean {
  for (const privacy of server.tokenPrivacyMode.values()) {
    if (privacy) return true;
  }
  return false;
}

/** Get a display label for push notification title: "name (project)" or just project. */
export function sessionLabel(
  server: BridgeWebSocketServer,
  sessionId: string,
): string {
  const session = server.sessionManager.get(sessionId);
  const project = projectLabel(server, sessionId);
  if (session?.name) {
    return project ? `${session.name} (${project})` : session.name;
  }
  return project;
}

/**
 * Identifies the session a notification is about. `sessionId` is the Bridge's
 * runtime id, which stops resolving once the session ends or the Bridge
 * restarts; `providerSessionId` still finds the session among the recent ones.
 */
function sessionPushData(
  server: BridgeWebSocketServer,
  sessionId: string,
  providerSessionId?: string,
): Record<string, string> {
  const session = server.sessionManager.get(sessionId);
  const providerId = providerSessionId ?? session?.claudeSessionId;
  return {
    sessionId,
    provider: session?.provider ?? "claude",
    ...(providerId ? { providerSessionId: providerId } : {}),
    ...(isWorkerSession(server, sessionId) ? { isWorker: "true" } : {}),
  };
}

export function maybeSendPushNotification(
  server: BridgeWebSocketServer,
  sessionId: string,
  msg: ServerMessage,
): void {
  if (!server.pushRelay.isConfigured) return;
  if (server.tokenLocales.size === 0) return;

  const privacy = isPrivacyMode(server);
  const label = privacy ? "" : sessionLabel(server, sessionId);

  if (msg.type === "permission_request") {
    const seen =
      server.notifiedPermissionToolUses.get(sessionId) ?? new Set<string>();
    if (seen.has(msg.toolUseId)) return;
    seen.add(msg.toolUseId);
    server.notifiedPermissionToolUses.set(sessionId, seen);

    const isAskUserQuestion = msg.toolName === "AskUserQuestion";
    const isExitPlanMode = msg.toolName === "ExitPlanMode";
    const eventType = isAskUserQuestion
      ? "ask_user_question"
      : "approval_required";

    // Extract question text for AskUserQuestion (standard mode only)
    let questionText: string | undefined;
    if (!privacy && isAskUserQuestion) {
      const questions = msg.input?.questions;
      const firstQuestion =
        Array.isArray(questions) && questions.length > 0
          ? (questions[0] as Record<string, unknown>)?.question
          : undefined;
      if (typeof firstQuestion === "string" && firstQuestion.length > 0) {
        questionText = firstQuestion.slice(0, 120);
      }
    }

    const data: Record<string, string> = {
      ...sessionPushData(server, sessionId),
      toolUseId: msg.toolUseId,
      toolName: msg.toolName,
    };

    for (const locale of getRegisteredLocales(server)) {
      const tokenHashes = pushTokenHashes(server, locale, sessionId, eventType);
      if (!tokenHashes.length) continue;
      let title: string;
      let body: string;

      if (isExitPlanMode) {
        const titleKey = "plan_ready_title";
        title = label
          ? `${t(locale, titleKey)} - ${label}`
          : t(locale, titleKey);
        body = t(locale, "plan_ready_body");
      } else if (isAskUserQuestion) {
        const titleKey = "ask_title";
        title = label
          ? `${t(locale, titleKey)} - ${label}`
          : t(locale, titleKey);
        body = privacy
          ? t(locale, "ask_body_private")
          : (questionText ?? t(locale, "ask_default_body"));
      } else {
        const titleKey = "approval_title";
        title = label
          ? `${t(locale, titleKey)} - ${label}`
          : t(locale, titleKey);
        body = privacy
          ? t(locale, "approval_body_private")
          : t(locale, "approval_body", { toolName: msg.toolName });
      }

      void server.pushRelay
        .notify({
          eventType,
          title,
          body,
          locale,
          tokenHashes,
          data,
        })
        .catch((err) => {
          const detail = err instanceof Error ? err.message : String(err);
          console.warn(
            `[ws] Failed to send push notification (${eventType}, ${locale}): ${detail}`,
          );
        });
    }
    return;
  }

  if ((msg.type === "result" || msg.type === "goal_state") && msg.notification) {
    if (msg.notification === "none") return;
    const kind = msg.notification;
    const icon = kind === "goal_complete" ? "✅"
      : kind === "goal_progress" ? "💬"
      : kind === "goal_blocked" ? "⚠️" : "⏸";
    for (const locale of getRegisteredLocales(server)) {
      const tokenHashes = pushTokenHashes(server, locale, sessionId, kind);
      if (!tokenHashes.length) continue;
      const copy = t(locale, kind);
      void server.pushRelay.notify({
        eventType: kind,
        title: `${icon} ${copy}${label ? ` - ${label}` : ""}`,
        body: copy,
        locale,
        tokenHashes,
        data: { ...sessionPushData(server, sessionId), provider: "codex" },
      }).catch((err) => {
        console.warn(`[ws] Failed to send ${kind}: ${String(err)}`);
      });
    }
    return;
  }

  if (msg.type === "status" || msg.type === "background_tasks") {
    server.completionGate.update(sessionId);
    return;
  }

  if (msg.type !== "result") return;
  if (msg.subtype === "stopped") {
    server.completionGate.discard(sessionId);
    return;
  }
  if (msg.subtype !== "success" && msg.subtype !== "error") return;
  if (msg.subtype === "error") {
    server.completionGate.discard(sessionId);
  } else if (
    server.completionGate.hold(
      sessionId,
      msg,
      keepsWorkingInBackground(server, sessionId),
    )
  ) {
    return;
  }
  sendCompletionPush(server, sessionId, msg);
}

/**
 * Claude keeps working after a result while background agents are live: it
 * starts a follow-up turn when they report back. Shells and monitors may
 * run indefinitely (dev servers), so they do not delay completion. Codex
 * never starts a follow-up turn, so its background work is ignored too.
 * Antigravity carries on by itself when a timer fires or a background
 * command ends; the process says for how long that is still expected.
 */
export function keepsWorkingInBackground(
  server: BridgeWebSocketServer,
  sessionId: string,
): boolean {
  const session = server.sessionManager.get(sessionId);
  if (session?.process instanceof AntigravityProcess) {
    return session.process.expectsFollowUp;
  }
  return (
    session?.provider === "claude" &&
    !!session.backgroundTasks?.some(isAgentBackgroundTask)
  );
}

export function sendCompletionPush(
  server: BridgeWebSocketServer,
  sessionId: string,
  msg: ResultServerMessage,
): void {
  if (!server.pushRelay.isConfigured) return;
  if (server.tokenLocales.size === 0) return;
  const privacy = isPrivacyMode(server);
  const label = privacy ? "" : sessionLabel(server, sessionId);
  const isSuccess = msg.subtype === "success";
  const eventType = isSuccess ? "session_completed" : "session_failed";

  const pieces: string[] = [];
  if (isSuccess) {
    if (msg.duration != null) pieces.push(`${msg.duration.toFixed(1)}s`);
    if (msg.cost != null) pieces.push(`$${msg.cost.toFixed(4)}`);
  }
  const stats = pieces.length > 0 ? ` (${pieces.join(", ")})` : "";

  const data: Record<string, string> = {
    ...sessionPushData(server, sessionId, msg.sessionId),
    subtype: msg.subtype,
  };
  if (msg.stopReason) data.stopReason = msg.stopReason;

  for (const locale of getRegisteredLocales(server)) {
    let title: string;
    if (privacy) {
      title = isSuccess
        ? t(locale, "task_completed")
        : t(locale, "error_occurred");
    } else {
      title = label
        ? isSuccess
          ? `✅ ${label}`
          : `❌ ${label}`
        : isSuccess
          ? t(locale, "task_completed")
          : t(locale, "error_occurred");
    }

    let body: string;
    if (privacy) {
      const privateBody = isSuccess
        ? t(locale, "result_success_body_private")
        : t(locale, "result_error_body_private");
      body = isSuccess ? `${privateBody}${stats}` : privateBody;
    } else if (isSuccess) {
      body = msg.result
        ? `${msg.result.slice(0, 120)}${stats}`
        : `${t(locale, "session_completed")}${stats}`;
    } else {
      body = msg.error
        ? msg.error.slice(0, 120)
        : t(locale, "session_failed");
    }

    const summarized = isSuccess && server.bots?.enabled &&
      server.sessionManager.workers.expectsReport(sessionId);
    const tokenHashes = pushTokenHashes(
      server,
      locale,
      sessionId,
      eventType,
      summarized ? server.botPushTokens : undefined,
    );
    if (!tokenHashes.length) continue;
    void server.pushRelay
      .notify({
        eventType,
        title,
        body,
        locale,
        tokenHashes,
        data,
      })
      .catch((err) => {
        const detail = err instanceof Error ? err.message : String(err);
        console.warn(
          `[ws] Failed to send push notification (${eventType}, ${locale}): ${detail}`,
        );
      });
  }
}

/** Bot reports use the existing completion channel but only subscribed tokens. */
export function sendBotPush(
  server: BridgeWebSocketServer,
  bot: { id: string; name: string; provider: string },
  message: {
    id: string;
    role: string;
    text: string;
    schedulePause?: BotMessageSchedulePause;
  },
): void {
  if (!server.pushRelay.isConfigured || !server.botPushTokens.size) return;
  const privateMode = isPrivacyMode(server);
  const failed = message.role === "failure";
  for (const locale of getRegisteredLocales(server)) {
    const tokenHashes = [...server.botPushTokens]
      .filter(token => server.tokenLocales.get(token) === locale)
      .map(token => createHash("sha256").update(token).digest("hex"));
    if (!tokenHashes.length) continue;
    const pause = message.schedulePause;
    const body = pause
      ? privateMode
        ? t(locale, "schedule_paused_body_private")
        : pause.schedules.length === 1
          ? t(locale, "schedule_paused_body", {
              name: pause.schedules[0].name.slice(0, 80),
            })
          : t(locale, "schedule_paused_many_body", {
              count: String(pause.schedules.length),
            })
      : failed
        ? t(locale, "session_failed")
        : privateMode
          ? t(locale, "result_success_body_private")
          : message.text.slice(0, 120);
    void server.pushRelay.notify({
      eventType: failed ? "session_failed" : "session_completed",
      locale, tokenHashes,
      title: privateMode ? t(locale, failed ? "error_occurred" : "task_completed") : bot.name,
      body,
      data: { sessionId: "bot-" + bot.id, botId: bot.id, botMessageId: message.id, provider: bot.provider },
    }).catch(() => console.warn("[bot] Could not deliver report notification."));
  }
}
