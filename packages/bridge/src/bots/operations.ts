import { randomUUID } from "node:crypto";
import { isDeepStrictEqual } from "node:util";
import type { SessionReplyOutcome } from "../session-messaging.js";
import type { BridgeWebSocketServer } from "../websocket.js";
import { stopSessionAndNotify } from "../websocket/handlers/session-catalog.js";
import { createBotWorker } from "../websocket/handlers/session-start.js";
import { type BotAction, type BotCommand, type BotOperation, type BotRecord, type BotSchedule, type BotTarget, BotError, requireBot, sourceOf } from "./protocol.js";
import { removeScheduleFiles, writeScheduleFiles } from "./schedule-runner.js";
import { computeNextAt, validateScheduleSpec } from "./schedule-time.js";
import { BotScope, sameRoots } from "./scope.js";
import { type BotStore, waitingForReply } from "./store.js";
import { validateWatch } from "./watches.js";

const PROPOSAL_LIFETIME = 15 * 60_000;
export const WORKERS_PER_BOT = 3;
export const WORKERS_PER_BRIDGE = 8;

interface OperationsHost {
  enabled(bot: BotRecord): boolean;
  changed(bot: BotRecord): void;
  report(bot: BotRecord, operation: BotOperation): void;
  inCall(bot: BotRecord, callId: string, targetId?: string): boolean;
}

/** Proposal and action ids are global to the Bridge, not scoped to a socket. */
export class BotOperations {
  constructor(
    private server: BridgeWebSocketServer,
    private store: BotStore,
    private scope: BotScope,
    private host: OperationsHost,
  ) {}

  private prepare(bot: BotRecord, action: BotAction, id: string, callId?: string): BotOperation {
    const now = Date.now();
    const op: BotOperation = {
      id, botId: bot.id, action, status: "proposed", createdAt: now, updatedAt: now,
      expiresAt: now + PROPOSAL_LIFETIME, callId,
    };
    if (action.kind === "start" || action.kind === "watch") {
      const project = this.scope.project(bot, action.kind === "start" ? action.projectId : action.watch.projectId,
        action.kind === "start" && action.useWorktree);
      op.roots = project.roots;
      op.projectName = project.name;
      if (action.kind === "watch") {
        validateWatch(action.watch, now);
        requireBot(!!action.watchId === !!action.version, "watch_changed");
        if (!action.watchId) requireBot(bot.watches.length < 32, "watch_limit");
      }
    }
    if ("watchId" in action && action.watchId) {
      const current = bot.watches.find(watch => watch.id === action.watchId);
      requireBot(current && current.version === action.version, "watch_changed");
      if (action.kind === "resumeWatch") {
        requireBot(sameRoots(current.roots, this.scope.project(bot, current.spec.projectId).roots), "scope_changed");
        requireBot(current.spec.mode !== "once" || current.nextAt > now, "invalid_schedule");
      }
    }
    if (action.kind === "schedule") {
      validateScheduleSpec(action.schedule, now);
      if (action.schedule.projectId) {
        const project = this.scope.project(bot, action.schedule.projectId, false);
        op.roots = project.roots;
        op.projectName = project.name;
      }
      requireBot(!!action.scheduleId === !!action.version, "schedule_changed");
      if (!action.scheduleId) requireBot(bot.schedules.length < 32, "schedule_limit");
    }
    if ("scheduleId" in action && action.scheduleId) {
      const current = bot.schedules.find(schedule => schedule.id === action.scheduleId);
      requireBot(current && current.version === action.version, "schedule_changed");
      if (action.kind === "resumeSchedule") {
        if (current.spec.projectId) {
          requireBot(sameRoots(current.roots, this.scope.project(bot, current.spec.projectId).roots), "scope_changed");
        }
        requireBot(current.spec.timing.kind !== "once" || current.spec.timing.at > now, "invalid_schedule");
      }
    }
    if ("targetId" in action) {
      const target = this.scope.targets(bot).find(t => t.sessionId === action.targetId);
      requireBot(target && (action.kind === "stop" ? target.owned : target.canSend));
      if (action.kind === "send") {
        requireBot(!this.server.sessionManager.workers.waiting(target.sessionId, bot.id), "awaiting_reply");
      }
      if (action.kind === "supplement") requireBot(target.status === "running", "supplement_refused");
      op.target = sourceOf(target);
      op.roots = this.scope.project(bot, target.projectId).roots;
    }
    if (callId) requireBot(this.host.inCall(bot, callId, op.target?.sessionId), "call_ended");
    return op;
  }

  propose(bot: BotRecord, action: BotAction, callId?: string): BotOperation {
    requireBot(this.store.operations.filter(op => op.botId === bot.id && op.status === "proposed").length < 32, "proposal_limit");
    const op = this.prepare(bot, action, randomUUID(), callId);
    this.store.operations.push(op);
    this.host.changed(bot);
    return op;
  }

  cancel(bot: BotRecord, id: string): void {
    const op = this.store.operations.find(item => item.id === id && item.botId === bot.id);
    requireBot(op?.status === "proposed", "proposal_unavailable");
    this.update(bot, op, "cancelled");
  }

  expire(bot: BotRecord, predicate: (op: BotOperation) => boolean): void {
    let changed = false;
    for (const op of this.store.operations) {
      if (op.botId !== bot.id || op.status !== "proposed" || !predicate(op)) continue;
      op.status = "expired";
      changed = true;
    }
    if (changed) this.host.changed(bot);
  }

  execute(bot: BotRecord, id: string, action: BotAction,
    expected?: Extract<BotCommand, { op: "execute" }>["expected"]): BotOperation {
    let op = this.store.operations.find(operation => operation.id === id);
    if (op) {
      requireBot(op.botId === bot.id && isDeepStrictEqual(op.action, action), "operation_conflict");
      requireBot(!["cancelled", "expired"].includes(op.status), "proposal_unavailable");
      if (op.status !== "proposed") return op;
      requireBot((op.expiresAt ?? 0) > Date.now(), "proposal_unavailable");
      const check = this.prepare(bot, action, id, op.callId);
      requireBot((!op.roots || sameRoots(op.roots, check.roots)) &&
        check.target?.conversationId === op.target?.conversationId &&
        check.target?.projectId === op.target?.projectId &&
        check.target?.provider === op.target?.provider, "scope_changed");
    } else {
      op = this.prepare(bot, action, id);
      if (expected) {
        requireBot((!expected.roots || sameRoots(expected.roots, op.roots)) &&
          expected.provider === op.target?.provider && expected.conversationId === op.target?.conversationId &&
          expected.projectId === op.target?.projectId, "scope_changed");
      }
      this.store.operations.push(op);
    }
    // The reservation is synchronous and durable, before worktree creation,
    // an await, a dispatch, or any other externally observable action.
    delete op.expiresAt;
    this.update(bot, op, "starting");
    void this.perform(bot, op).catch(error => {
      if (this.host.enabled(bot) && waitingForReply(op)) {
        op.error = error instanceof BotError ? error.message : "worker_failed";
        this.update(bot, op, "failure");
        this.host.report(bot, op);
      }
    });
    return op;
  }

  private update(bot: BotRecord, op: BotOperation, status: BotOperation["status"]) {
    op.status = status;
    op.updatedAt = Date.now();
    this.host.changed(bot);
  }

  private checkLimits(bot: BotRecord): void {
    const owned = new Set<string>();
    const active = new Set<string>();
    for (const session of this.server.sessionManager.list()) {
      const info = this.server.sessionManager.get(session.id);
      const owner = info && this.scope.origin(info);
      if (!owner || (session.status === "idle" && !session.backgroundTaskCount)) continue;
      active.add(owner.id);
      if (owner.botId === bot.id) owned.add(owner.id);
    }
    // Includes this operation, all reservations without a runtime id and
    // workers which postponed a reply while idle.
    for (const op of this.store.operations) {
      if (op.action.kind !== "start" || !waitingForReply(op)) continue;
      active.add(op.id);
      if (op.botId === bot.id) owned.add(op.id);
    }
    requireBot(owned.size <= WORKERS_PER_BOT, "bot_worker_limit");
    requireBot(active.size <= WORKERS_PER_BRIDGE, "bridge_worker_limit");
  }

  private async perform(bot: BotRecord, op: BotOperation): Promise<void> {
    const { action } = op;
    const manager = this.server.sessionManager;
    if (action.kind === "start") {
      this.checkLimits(bot);
      if (action.provider === "antigravity") await manager.prepareWorkerRelay();
      const project = this.scope.project(bot, action.projectId, action.useWorktree);
      requireBot(this.host.enabled(bot) && op.status === "starting" &&
        sameRoots(op.roots, project.roots), "scope_changed");
      const session = createBotWorker(this.server, action, project.folderPath);
      // Hidden until ready. No client or other session can win the first
      // turn between publication and synchronous delivery below.
      this.scope.remember(session, op);
      op.target = {
        sessionId: session.id, name: session.provider + "-" + session.id,
        provider: session.provider, projectId: action.projectId, projectName: op.projectName!, checkedAt: Date.now(),
      };
      op.worktreePath = session.worktreePath;
      this.store.save();
      try {
        requireBot("waitUntilReady" in session.process, "worker_failed");
        await session.process.waitUntilReady();
        op.target.conversationId = session.claudeSessionId ?? session.process.sessionId ?? undefined;
        op.target.checkedAt = Date.now();
        this.store.save();
        // Codex publishes init after asynchronously reading the thread goal.
        // Keep the first-turn reservation until the live id and workspace agree.
        while (manager.hasPendingMessages(session.id)) await manager.waitForPendingMessages(session.id);
        requireBot(manager.get(session.id) === session && !!op.target.conversationId &&
          session.claudeSessionId === op.target.conversationId, "worker_failed");
        requireBot(this.host.enabled(bot) && op.status === "starting" &&
          sameRoots(op.roots, this.scope.project(bot, action.projectId).roots), "scope_changed");
        manager.releaseDeferredProcessMessages(session.id);
        this.enqueue(bot, op, action.prompt);
        this.server.broadcastSessionList();
      } catch (error) {
        if (manager.get(session.id) === session && !manager.summary(session.id)) {
          this.server.destroySession(session.id);
        }
        throw error;
      }
      return;
    }
    if (action.kind === "send") {
      this.enqueue(bot, op, action.prompt);
      return;
    }
    if (action.kind === "supplement") {
      await manager.workers.supplement(action.targetId, {
        sessionId: bot.id, name: bot.name, provider: bot.provider,
      }, action.prompt, op.id);
    } else if (action.kind === "stop") {
      requireBot(stopSessionAndNotify(this.server, action.targetId));
    } else if (action.kind === "watch") {
      const previous = bot.watches.find(w => w.id === action.watchId);
      if (previous) bot.watches.splice(bot.watches.indexOf(previous), 1);
      bot.watches.push({
        id: previous?.id ?? randomUUID(), version: (previous?.version ?? 0) + 1,
        state: "active", nextAt: action.watch.at, spec: action.watch, roots: op.roots!,
      });
    } else if ("watchId" in action) {
      const watch = bot.watches.find(item => item.id === action.watchId);
      requireBot(watch);
      if (action.kind === "removeWatch") {
        bot.watches.splice(bot.watches.indexOf(watch), 1);
      } else {
        watch.state = action.kind === "resumeWatch" ? "active" : "paused";
        watch.version++;
        delete watch.pending;
        delete watch.latest;
        if (watch.state === "active" && watch.nextAt < Date.now()) {
          watch.nextAt = Date.now() + watch.spec.intervalMinutes * 60_000;
        }
      }
    } else if (action.kind === "schedule") {
      const previousIndex = action.scheduleId ? bot.schedules.findIndex(s => s.id === action.scheduleId) : -1;
      const previous = previousIndex >= 0 ? bot.schedules[previousIndex] : undefined;
      if (action.scheduleId) requireBot(previous && previous.version === action.version, "schedule_changed");
      const now = Date.now();
      const nextSchedule: BotSchedule = {
        id: previous?.id ?? randomUUID(),
        version: (previous?.version ?? 0) + 1,
        spec: action.schedule,
        ...(op.roots ? { roots: op.roots } : {}),
        nextAt: computeNextAt(action.schedule.timing, action.schedule.timeZone, now),
        state: "active",
        consecutiveFailures: 0,
      };
      writeScheduleFiles(this.store.folder(bot.id), nextSchedule);
      if (previousIndex >= 0) bot.schedules[previousIndex] = nextSchedule;
      else bot.schedules.push(nextSchedule);
    } else if ("scheduleId" in action) {
      const index = bot.schedules.findIndex(item => item.id === action.scheduleId);
      const schedule = index >= 0 ? bot.schedules[index] : undefined;
      requireBot(schedule && schedule.version === action.version, "schedule_changed");
      if (action.kind === "removeSchedule") {
        bot.schedules.splice(index, 1);
        removeScheduleFiles(this.store.folder(bot.id), schedule.id);
      } else {
        schedule.state = action.kind === "resumeSchedule" ? "active" : "paused";
        schedule.version++;
        delete schedule.pending;
        delete schedule.latest;
        if (schedule.state === "active") {
          schedule.consecutiveFailures = 0;
          delete schedule.failureNotified;
          delete schedule.error;
          const now = Date.now();
          if (schedule.nextAt <= now) {
            schedule.nextAt = computeNextAt(schedule.spec.timing, schedule.spec.timeZone, now);
          }
        }
      }
    }
    if (this.host.enabled(bot)) this.update(bot, op, "done");
  }

  private enqueue(bot: BotRecord, op: BotOperation, text: string) {
    const target = op.target!;
    const current = (): BotTarget | undefined => this.host.enabled(bot) && this.scope.assigned(bot, op)
      ? this.scope.targets(bot).find(t => t.sessionId === target.sessionId &&
        t.conversationId === target.conversationId && t.projectId === target.projectId && t.canSend) : undefined;
    const allowed = () => waitingForReply(op) && !!current();
    requireBot(allowed(), "scope_changed");
    this.server.sessionManager.workers.enqueue(target.sessionId, {
      from: { sessionId: bot.id, name: bot.name, provider: bot.provider },
      operationId: op.id, text, allowed,
      status: state => this.update(bot, op, state),
      finish: result => {
        if (!this.host.enabled(bot) || !waitingForReply(op)) return;
        this.finish(bot, op, result.kind === "text" && !current() ? { kind: "error" } : result);
      },
    });
  }

  private finish(bot: BotRecord, op: BotOperation, result: SessionReplyOutcome) {
    if (result.kind === "text") {
      op.reply = result.text;
      this.update(bot, op, "reply");
    } else {
      op.error = result.kind;
      this.update(bot, op, "failure");
    }
    this.host.report(bot, op);
  }
}
