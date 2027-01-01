import { randomUUID } from "node:crypto";
import { existsSync } from "node:fs";
import { isDeepStrictEqual } from "node:util";
import { isAcpProvider } from "../acp-provider-registry.js";
import { isCodexThreadWriterConflict } from "../codex-process.js";
import { canStartClaudeSdk, SdkProcess } from "../sdk-process.js";
import type { SessionInfo } from "../session.js";
import type { SessionReplyOutcome } from "../session-messaging.js";
import type { BridgeWebSocketServer } from "../websocket.js";
import { stopSessionAndNotify } from "../websocket/handlers/session-catalog.js";
import { persistSessionName } from "../websocket/handlers/session-handoff.js";
import { createBotWorker, resumeBotWorker } from "../websocket/handlers/session-start.js";
import { hasSavedWorkerTurn, resolveBotPastSession } from "./past-sessions.js";
import {
  type BotAction,
  type BotCommand,
  type BotOperation,
  type BotRecord,
  type BotSchedule,
  type BotTarget,
  type BotWorkerSettings,
  BotError,
  requireBot,
  sourceOf,
  type WorkerDefaultsInput,
  type WorkerProvider,
  isWorkerProvider,
} from "./protocol.js";
import { removeScheduleFiles, writeScheduleFiles } from "./schedule-runner.js";
import { computeNextAt, validateScheduleSpec } from "./schedule-time.js";
import { BotScope, sameRoots, workerProjectName } from "./scope.js";
import { type BotStore, waitingForReply } from "./store.js";
import type { ImageSelection } from "./worker-images.js";
import { settleClaudeAutoMode, verifyLaunchedWorker, workerCatalog, workerLaunchSettings } from "./worker-settings.js";
import { maxWorkers } from "../workers/limits.js";
import { projectScopeKey } from "../workers/worker-policy.js";
import { validateWatch } from "./watches.js";

const PROPOSAL_LIFETIME = 15 * 60_000;
const START_DEDUPE_WINDOW_MS = 60_000;
const SEND_DEDUPE_WINDOW_MS = 15_000;

// Check the launch snapshot before releasing the first turn, as well as the live policy.
function verifyWorkerSettings(session: SessionInfo, bot: BotRecord, defaults: WorkerDefaultsInput, settings?: BotWorkerSettings) {
  const provider = session.provider;
  requireBot(isWorkerProvider(provider), "worker_failed");
  const fallback = provider === "codex" ? "autoReview" : "auto";
  const expectedMode = settings?.[provider]?.permissionMode || fallback;
  // The owner may revoke a permission while the process is starting.
  const liveMode = bot.workerSettings?.[provider]?.permissionMode || defaults[provider]?.permissionMode || fallback;
  requireBot(liveMode === expectedMode, "scope_changed");
  verifyLaunchedWorker(session, expectedMode, settings?.[provider]);
}

function normalizePromptText(text?: string): string {
  return (text ?? "").trim().replace(/\s+/g, " ");
}

export function isBotAutoExecuteEnabled(): boolean {
  const raw = process.env.BRIDGE_BOT_AUTO_EXECUTE;
  if (raw === undefined || raw === "") return true;
  return raw !== "0" && raw.toLowerCase() !== "false";
}

export interface AutoExecuteResult {
  operation: BotOperation;
  executed: boolean;
  duplicate?: boolean;
  reconnected?: boolean;
}

interface OperationsHost {
  inWorkerCall(id: string): boolean;
  enabled(bot: BotRecord): boolean;
  changed(bot: BotRecord): void;
  report(bot: BotRecord, operation: BotOperation): void;
  inCall(bot: BotRecord, callId: string, targetId?: string): boolean;
  createWorker?: typeof createBotWorker;
  resumeWorker?: typeof resumeBotWorker;
}

/** Proposal and action ids are global to the Bridge, not scoped to a socket. */
export class BotOperations {
  constructor(
    private server: BridgeWebSocketServer,
    private store: BotStore,
    private scope: BotScope,
    private host: OperationsHost,
  ) {}

  /** Shared with the workers of sessions. */
  private get workerDefaults(): WorkerDefaultsInput {
    return this.server.workerStore?.defaults ?? this.store.workerDefaults;
  }

  // Keep the bytes out of the durable ledger and out of action/execute JSON.
  private readonly selections = new Map<BotOperation, ImageSelection>();

  private retain(op: BotOperation, selection?: ImageSelection) {
    if (!selection) return;
    op.imageCount = selection.images.length;
    op.imageDigest = selection.digest;
    this.selections.set(op, selection);
  }

  previews(op: BotOperation) {
    return this.selections.get(op)?.previews;
  }

  bufferedImageBytes(active = new Set<ImageSelection["images"][number]>()) {
    const images = new Set([...this.selections.values()].flatMap(value => value.images).filter(image => !active.has(image)));
    return [...images].reduce((sum, image) => sum + image.base64.length, 0);
  }

  releaseImages(op: BotOperation) {
    this.selections.delete(op);
  }

  private images(op: BotOperation) {
    const selection = this.selections.get(op);
    requireBot(!op.imageCount || selection?.images.length === op.imageCount, "worker_image_failed");
    return selection?.images;
  }

  private prepare(bot: BotRecord, action: BotAction, id: string, callId?: string): BotOperation {
    const now = Date.now();
    const op: BotOperation = {
      id, botId: bot.id, action, status: "proposed", createdAt: now, updatedAt: now,
      expiresAt: now + PROPOSAL_LIFETIME, callId,
    };
    if (action.kind === "start" || action.kind === "watch" || action.kind === "resume") {
      const project = this.scope.project(
        bot,
        action.kind === "watch" ? action.watch.projectId : action.projectId,
        action.kind === "start" && action.useWorktree,
        action.kind === "start" ? action.rootPath : undefined,
      );
      const rootPath = action.kind === "start" ? action.rootPath :
        action.kind === "resume" ? this.scope.resumeRoot(action.provider, action.conversationId, project) : undefined;
      if (action.kind === "start") {
        const policyKeys = [
          projectScopeKey(project.id, undefined),
          projectScopeKey(undefined, rootPath ?? project.folderPath),
        ].filter((k): k is string => Boolean(k));
        const policy = this.server.workerPolicyStore?.resolve({
          projectKeys: policyKeys,
          botId: bot.id,
        });
        if (policy?.disabledProviders.includes(action.provider)) {
          throw new BotError("provider_disabled");
        }
      }
      if (rootPath !== undefined) op.workerRoot = rootPath;
      op.roots = project.roots;
      op.projectName = workerProjectName(project.name, rootPath);
      if (action.kind === "resume") {
        if (rootPath !== undefined) {
          const owner = this.store.worker(action.provider, action.conversationId);
          op.worktreePath = owner?.worktreePath;
        }
        requireBot(!this.store.privateThreads.has(action.conversationId), "scope_changed");
        if (action.sourceOperationId) {
          const sourceOp = this.store.operations.find(
            item => item.id === action.sourceOperationId && item.botId === bot.id,
          );
          if (sourceOp && (sourceOp.status === "reply" || sourceOp.status === "done")) {
            throw new BotError("already_completed");
          }
        }
        const liveTarget = this.scope.targets(bot).find(
          t => t.provider === action.provider && t.conversationId === action.conversationId,
        );
        if (rootPath !== undefined) {
          const live = this.server.sessionManager.list().find(s => s.provider === action.provider &&
            s.claudeSessionId === action.conversationId);
          requireBot(!live || (liveTarget?.projectId === project.id &&
            this.scope.allowedPath(live.projectPath) === rootPath), "scope_changed");
        }
        if (liveTarget) {
          if (action.prompt) {
            requireBot(liveTarget.canSend, "scope_changed");
            requireBot(!this.server.sessionManager.workers.waiting(liveTarget.sessionId, bot.id), "awaiting_reply");
          }
          op.target = sourceOf(liveTarget);
          const liveInfo = this.server.sessionManager.get(liveTarget.sessionId);
          if (liveInfo?.worktreePath) op.worktreePath = liveInfo.worktreePath;
        } else {
          const owned = this.store.worker(action.provider, action.conversationId)?.botId === bot.id;
          const canResumeNonOwned = !!this.server.sessionManager.sessionMessenger &&
            (action.provider !== "antigravity" || this.server.sessionManager.relaysSessionToolsToAntigravity);
          requireBot(owned || canResumeNonOwned, "scope_changed");
          const previous = this.store.latestForConversation(bot.id, action.provider, action.conversationId);
          op.target = {
            sessionId: action.conversationId,
            provider: action.provider,
            conversationId: action.conversationId,
            name: previous?.target?.name ?? `${action.provider}-${action.conversationId.slice(0, 8)}`,
            projectId: project.id,
            projectName: op.projectName,
            checkedAt: now,
          };
          if (previous?.worktreePath) op.worktreePath = previous.worktreePath;
        }
      }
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
        // The report can outlive the session. Keep the checkout used for this
        // turn, even when the source was started outside this Bot.
        const checkout = this.server.sessionManager.get(target.sessionId)?.worktreePath;
        if (checkout) op.worktreePath = checkout;
      }
      if (action.kind === "supplement") requireBot(target.status === "running", "supplement_refused");
      op.target = sourceOf(target);
      op.roots = this.scope.project(bot, target.projectId).roots;
      if (target.conversationId) op.workerRoot = this.scope.workerRoot(target.provider, target.conversationId);
    }
    if (callId) requireBot(this.host.inCall(bot, callId, op.target?.sessionId), "call_ended");
    return op;
  }

  propose(bot: BotRecord, action: BotAction, callId?: string, selection?: ImageSelection, publish = true): BotOperation {
    requireBot(this.store.operations.filter(op => op.botId === bot.id && op.status === "proposed").length < 32, "proposal_limit");
    const op = this.prepare(bot, action, randomUUID(), callId);
    this.retain(op, selection);
    this.store.operations.push(op);
    if (publish) this.host.changed(bot);
    return op;
  }

  cancel(bot: BotRecord, id: string): void {
    const op = this.store.operations.find(item => item.id === id && item.botId === bot.id);
    requireBot(op && (op.status === "proposed" || op.status === "starting"), "proposal_unavailable");
    const wasStarting = op.status === "starting";
    this.update(bot, op, "cancelled");
    if (wasStarting && op.target?.sessionId) {
      const session = this.server.sessionManager.get(op.target.sessionId);
      if (session && (op.action.kind === "start" || (op.action.kind === "resume" && !op.reconnected))) {
        if (session.status === "starting" || !this.server.sessionManager.summary?.(session.id)) {
          this.server.destroySession?.(session.id);
        } else if (this.scope.origin(session)?.botId === bot.id) {
          stopSessionAndNotify(this.server, session.id);
        }
      }
    }
  }

  private duplicate(operation: BotOperation, reconnected = false): AutoExecuteResult {
    // An image proposal must stay visible as awaiting approval on a tool retry.
    return {
      operation, duplicate: true, executed: !operation.imageCount || operation.status !== "proposed",
      ...(reconnected && { reconnected }),
    };
  }

  private checkResumeDuplicate(op: BotOperation, prompt?: string, selection?: ImageSelection) {
    if (!prompt && !selection) return;
    // A promptless resume will finish without a reply. A new continuation
    // cannot claim that resume (or another pending message) as its delivery.
    requireBot("prompt" in op.action && op.action.prompt, "busy");
    requireBot(op.imageDigest === selection?.digest &&
      normalizePromptText(op.action.prompt) === normalizePromptText(prompt), "awaiting_reply");
  }

  executeAuto(bot: BotRecord, action: BotAction, options: { callId?: string; selection?: ImageSelection } = {}): AutoExecuteResult {
    if (!isBotAutoExecuteEnabled()) {
      return { operation: this.propose(bot, action, options.callId, options.selection), executed: false };
    }
    // Voice targets can be revoked mid-call. Check them before duplicate
    // detection as well, so a prior chat operation cannot leak into a call.
    const prepared = options.callId ? this.prepare(bot, action, randomUUID(), options.callId) : undefined;
    const now = Date.now();
    if (action.kind === "start") {
      const project = this.scope.project(bot, action.projectId, action.useWorktree, action.rootPath);
      const normalized = normalizePromptText(action.prompt);
      const duplicate = this.store.operations.find(
        op => op.botId === bot.id &&
          op.action.kind === "start" &&
          op.action.rootPath === action.rootPath &&
          sameRoots(op.roots, project.roots) &&
          op.action.projectId === action.projectId &&
          op.action.provider === action.provider &&
          op.action.useWorktree === action.useWorktree &&
          op.imageDigest === options.selection?.digest &&
          normalizePromptText(op.action.prompt) === normalized &&
          op.status !== "failure" && op.status !== "cancelled" && op.status !== "expired" &&
          (waitingForReply(op) || now - op.createdAt < START_DEDUPE_WINDOW_MS),
      );
      if (duplicate) return this.duplicate(duplicate);
      if (!action.useWorktree) {
        const busy = this.store.operations.find(
          op => op.botId === bot.id &&
            op.action.kind === "start" &&
            op.action.projectId === action.projectId &&
            !op.action.useWorktree &&
            (op.action.rootPath === undefined ||
              action.rootPath === undefined ||
              op.action.rootPath === action.rootPath) &&
            waitingForReply(op),
        );
        requireBot(!busy, "workspace_busy");
      }
      this.checkLimits(1);
    } else if (action.kind === "resume") {
      const inflight = this.store.operations.find(
        op => op.botId === bot.id &&
          op.action.kind === "resume" &&
          op.action.provider === action.provider &&
          op.action.conversationId === action.conversationId &&
          op.status === "starting",
      );
      if (inflight) {
        this.checkResumeDuplicate(inflight, action.prompt, options.selection);
        return { operation: inflight, executed: true, duplicate: true };
      }
      const liveTarget = this.scope.targets(bot).find(
        t => t.provider === action.provider && t.conversationId === action.conversationId,
      );
      if (liveTarget) {
        if (action.prompt && this.server.sessionManager.workers.waiting(liveTarget.sessionId, bot.id)) {
          const pending = this.store.operations.find(
            op => op.botId === bot.id &&
              waitingForReply(op) &&
              op.target?.provider === action.provider &&
              op.target?.conversationId === action.conversationId,
          );
          if (pending) {
            this.checkResumeDuplicate(pending, action.prompt, options.selection);
            return { operation: pending, executed: true, duplicate: true, reconnected: true };
          }
        }
        if (action.prompt) {
          const normalized = normalizePromptText(action.prompt);
          const duplicate = this.store.operations.find(
            op => op.botId === bot.id &&
              (op.action.kind === "resume" || op.action.kind === "send") &&
              op.target?.provider === action.provider &&
              op.target?.conversationId === action.conversationId &&
              op.imageDigest === options.selection?.digest &&
              normalizePromptText("prompt" in op.action ? op.action.prompt : undefined) === normalized &&
              op.status !== "failure" && op.status !== "cancelled" && op.status !== "expired" &&
              (waitingForReply(op) || now - op.createdAt < SEND_DEDUPE_WINDOW_MS),
          );
          if (duplicate) return this.duplicate(duplicate, true);
        }
      } else {
        this.checkLimits(1);
      }
    } else if (action.kind === "send") {
      const normalized = normalizePromptText(action.prompt);
      const duplicate = this.store.operations.find(
        op => op.botId === bot.id &&
          op.action.kind === "send" &&
          op.action.targetId === action.targetId &&
          op.imageDigest === options.selection?.digest &&
          normalizePromptText(op.action.prompt) === normalized &&
          op.status !== "failure" && op.status !== "cancelled" && op.status !== "expired" &&
          (waitingForReply(op) || now - op.createdAt < SEND_DEDUPE_WINDOW_MS),
      );
      if (duplicate) return this.duplicate(duplicate);
    }

    const op = prepared ?? this.prepare(bot, action, randomUUID());
    this.retain(op, options.selection);
    op.executionMode = "auto";
    this.store.operations.push(op);
    delete op.expiresAt;
    this.update(bot, op, "starting");
    this.run(bot, op);
    return { operation: op, executed: true, reconnected: op.reconnected };
  }

  private fail(bot: BotRecord, op: BotOperation, error: unknown): void {
    // The chat shows only the error code. Keep the cause for diagnosis.
    console.error(
      `[bot] ${op.action.kind} operation ${op.id} failed` +
        (op.target?.sessionId ? ` (session ${op.target.sessionId})` : "") + ":",
      error instanceof Error ? (error.stack ?? error.message) : error,
    );
    if (this.host.enabled(bot) && waitingForReply(op)) {
      op.error = this.errorCodeFor(op.action, error);
      this.update(bot, op, "failure");
      this.host.report(bot, op);
    }
  }

  private errorCodeFor(action: BotAction, error: unknown): string {
    if (error instanceof BotError) return error.message;
    if (action.kind === "resume") {
      if (isCodexThreadWriterConflict(error)) return "codex_thread_writer_conflict";
      if (error instanceof Error && error.message === "workspace_missing") return "workspace_missing";
      return "resume_unavailable";
    }
    return "worker_failed";
  }

  expire(bot: BotRecord, predicate: (op: BotOperation) => boolean): void {
    let changed = false;
    for (const op of this.store.operations) {
      if (op.botId !== bot.id || op.status !== "proposed" || !predicate(op)) continue;
      this.releaseImages(op);
      op.status = "expired";
      changed = true;
    }
    if (changed) this.host.changed(bot);
  }

  execute(bot: BotRecord, id: string, action: BotAction,
    expected?: Extract<BotCommand, { op: "execute" }>["expected"]): BotOperation {
    requireBot(action.kind !== "project", "invalid_arguments");
    let op = this.store.operations.find(operation => operation.id === id);
    if (op) {
      requireBot(op.botId === bot.id && isDeepStrictEqual(op.action, action), "operation_conflict");
      requireBot(!["cancelled", "expired"].includes(op.status), "proposal_unavailable");
      if (op.status !== "proposed") return op;
      // Clients predating image previews must not approve unseen attachments.
      requireBot(op.imageCount === expected?.imageCount, "invalid_arguments");
      requireBot((op.expiresAt ?? 0) > Date.now(), "proposal_unavailable");
      const check = this.prepare(bot, action, id, op.callId);
      requireBot((!op.roots || sameRoots(op.roots, check.roots)) &&
        check.workerRoot === op.workerRoot &&
        ((action.kind !== "send" && !op.workerRoot) || check.worktreePath === op.worktreePath) &&
        check.target?.conversationId === op.target?.conversationId &&
        check.target?.projectId === op.target?.projectId &&
        check.target?.provider === op.target?.provider, "scope_changed");
    } else {
      requireBot(!expected?.imageCount, "proposal_unavailable");
      op = this.prepare(bot, action, id);
      if (expected) {
        // The interrupted-worker button supplies the assignment snapshot.
        // Its durable target is in the resume action itself.
        const resume = action.kind === "resume" ? action : undefined;
        requireBot((!expected.roots || sameRoots(expected.roots, op.roots)) &&
          (expected.provider ?? resume?.provider) === op.target?.provider &&
          (expected.conversationId ?? resume?.conversationId) === op.target?.conversationId &&
          (expected.projectId ?? resume?.projectId) === op.target?.projectId, "scope_changed");
      }
      this.store.operations.push(op);
    }
    // The reservation is synchronous and durable, before worktree creation,
    // an await, a dispatch, or any other externally observable action.
    delete op.expiresAt;
    this.update(bot, op, "starting");
    this.run(bot, op);
    return op;
  }

  private update(bot: BotRecord, op: BotOperation, status: BotOperation["status"]) {
    const target = op.target;
    const previousIssue = target?.conversationId && this.store.workerIssue(target.provider, target.conversationId);
    if (status !== "starting" && status !== "queued") this.releaseImages(op);
    op.status = status;
    op.updatedAt = Date.now();
    this.host.changed(bot);
    if (target?.conversationId && previousIssue !== this.store.workerIssue(target.provider, target.conversationId)) {
      this.server.broadcastSessionList();
    }
  }

  /** Runtime ids of the bot workers that are busy, plus the operations that
   * have yet to get one. */
  activeWorkerIds(): Set<string> {
    const active = new Set<string>();
    for (const session of this.server.sessionManager.list()) {
      const info = this.server.sessionManager.get(session.id);
      if (!info || !this.scope.origin(info) ||
        (session.status === "idle" && !session.backgroundTaskCount)) continue;
      active.add(session.id);
    }
    // Includes this operation, all reservations without a runtime id and
    // workers which postponed a reply while idle.
    for (const op of this.store.operations) {
      const spawnsWorker = op.action.kind === "start" || (op.action.kind === "resume" && !op.reconnected);
      if (!spawnsWorker || !waitingForReply(op)) continue;
      active.add(op.action.kind === "start" || op.target?.sessionId !== op.target?.conversationId
        ? op.target?.sessionId ?? op.id : op.id);
    }
    return active;
  }

  private checkLimits(extra = 0): void {
    const active = this.activeWorkerIds();
    for (const id of this.server.sessionWorkers?.activeWorkerIds() ?? []) active.add(id);
    requireBot(active.size + extra <= maxWorkers(), "bridge_worker_limit");
  }

  // Reserve in the ledger synchronously before waiting for provider startup.
  // Include stopped and starting workers, which are absent from the live list.
  /** Names chosen for workers whose session is still being created. */
  private readonly pendingNames = new Map<BotOperation, string>();

  private workerName(bot: BotRecord, requested?: string): string {
    const used = new Set(this.scope.targets(bot).filter(t => t.owned).map(t => t.name));
    for (const op of this.store.operations) {
      if (op.botId === bot.id && op.action.kind === "start" && op.target) used.add(op.target.name);
      const pending = this.pendingNames.get(op);
      if (op.botId === bot.id && pending) used.add(pending);
    }
    if (!requested) {
      let n = 1;
      while (used.has(`${bot.name} worker${n}`)) n++;
      return `${bot.name} worker${n}`;
    }
    if (!used.has(requested)) return requested;
    for (let n = 2; ; n++) {
      const suffix = ` (${n})`;
      const base = requested.slice(0, 80 - suffix.length).replace(/[\uD800-\uDBFF]$/, "").trimEnd();
      if (!used.has(base + suffix)) return base + suffix;
    }
  }

  private prepareWorker(bot: BotRecord, provider: WorkerProvider) {
    if (provider === "claude") requireBot(canStartClaudeSdk(), "claude_unavailable");
    // Keep ordinary Codex launches synchronous. A background launch with
    // mixed settings can precede the first client's asynchronous model/list.
    const own = bot.workerSettings?.[provider];
    const shared = this.workerDefaults[provider];
    const mixed = (!own?.model && own?.effort && shared?.model) ||
      (own?.model && !own.effort && shared?.effort && own.model !== shared.model);
    if (isAcpProvider(provider)) {
      return Promise.resolve(this.server.sessionManager.prepareWorkerRelay?.()).then(() =>
        mixed ? workerCatalog(this.server, provider) : undefined,
      );
    }
    const model = own?.model || shared?.model || "";
    if (provider === "claude") {
      return mixed && !this.server.claudeModels.includes(model) ? this.server.refreshClaudeModels().then(() => undefined) : undefined;
    }
    if (mixed && (!this.server.codexModels.includes(model) || this.server.codexFallbackEffortModels.includes(model))) {
      return this.server.refreshCodexMetadata().then(() => undefined);
    }
  }

  private async workerReady(session: SessionInfo, settings?: BotWorkerSettings): Promise<void> {
    await session.process.waitUntilReady();
    if (session.process instanceof SdkProcess && (settings?.claude?.permissionMode || "auto") === "auto") {
      await settleClaudeAutoMode(session.process);
    }
  }

  private running = 0;

  /** Operations that are being carried out, e.g. a worktree is created. */
  get runningCount(): number {
    return this.running;
  }

  private run(bot: BotRecord, op: BotOperation): void {
    this.running++;
    void this.perform(bot, op)
      .catch(error => this.fail(bot, op, error))
      .finally(() => { this.running--; });
  }

  private async perform(bot: BotRecord, op: BotOperation): Promise<void> {
    const { action } = op;
    requireBot(action.kind !== "project");
    const manager = this.server.sessionManager;
    if (action.kind === "start") {
      this.checkLimits();
      const preparation = this.prepareWorker(bot, action.provider);
      const catalog = preparation && await preparation;
      const project = this.scope.project(bot, action.projectId, action.useWorktree, action.rootPath);
      requireBot(this.host.enabled(bot) && op.status === "starting" &&
        sameRoots(op.roots, project.roots), "scope_changed");
      const policyKeys = [
        projectScopeKey(project.id, undefined),
        projectScopeKey(undefined, action.rootPath ?? project.folderPath),
      ].filter((k): k is string => Boolean(k));
      const policy = this.server.workerPolicyStore?.resolve({
        projectKeys: policyKeys,
        botId: bot.id,
      });
      requireBot(!policy?.disabledProviders.includes(action.provider), "provider_disabled");
      const name = this.workerName(bot, action.workerName);
      const settings = workerLaunchSettings(
        this.server,
        action.provider,
        bot.workerSettings,
        this.workerDefaults,
        catalog,
        action.model || action.effort ? { model: action.model, effort: action.effort } : undefined,
      );
      // Creating a worktree takes a while. Hold the name meanwhile, so a
      // concurrent start does not pick it too.
      this.pendingNames.set(op, name);
      let session: SessionInfo;
      try {
        // Only microtasks separate the session's creation from the steps
        // below, so the first-turn guard still holds.
        session = await (this.host.createWorker ?? createBotWorker)(this.server, action, project.folderPath, settings);
      } finally {
        this.pendingNames.delete(op);
      }
      // Hidden until ready. No client or other session can win the first
      // turn between publication and synchronous delivery below.
      manager.renameSession(session.id, name);
      this.scope.remember(session, op);
      op.target = {
        sessionId: session.id, name,
        provider: session.provider, projectId: action.projectId, projectName: op.projectName!, checkedAt: Date.now(),
      };
      op.worktreePath = session.worktreePath;
      this.store.save();
      try {
        requireBot("waitUntilReady" in session.process, "worker_failed");
        await this.workerReady(session, settings);
        op.target.conversationId = session.claudeSessionId ?? session.process.sessionId ?? undefined;
        op.target.checkedAt = Date.now();
        this.store.save();
        // Codex publishes init after asynchronously reading the thread goal.
        // Keep the first-turn reservation until the live id and workspace agree.
        while (manager.hasPendingMessages?.(session.id)) await manager.waitForPendingMessages?.(session.id);
        requireBot(manager.get(session.id) === session && !!op.target.conversationId &&
          session.claudeSessionId === op.target.conversationId, "worker_failed");
        requireBot(this.host.enabled(bot) && op.status === "starting" &&
          sameRoots(op.roots, this.scope.project(bot, action.projectId).roots), "scope_changed");
        verifyWorkerSettings(session, bot, this.workerDefaults, settings);
        manager.releaseDeferredProcessMessages?.(session.id);
        this.enqueue(bot, op, action.prompt);
        void persistSessionName(this.server, session.id, name);
        this.server.broadcastSessionList();
      } catch (error) {
        if (manager.get(session.id) === session && !manager.summary?.(session.id)) {
          this.server.destroySession?.(session.id);
        }
        throw error;
      }
      return;
    }
    if (action.kind === "resume") {
      // Prefer reconnecting to an already-live session over spawning a duplicate process.
      const liveTarget = this.scope.targets(bot).find(
        t => t.provider === action.provider && t.conversationId === action.conversationId,
      );
      if (liveTarget) {
        requireBot(this.host.enabled(bot) && op.status === "starting" &&
          sameRoots(op.roots, this.scope.project(bot, action.projectId).roots), "scope_changed");
        op.reconnected = true;
        op.target = sourceOf(liveTarget);
        const liveSession = manager.get(liveTarget.sessionId);
        const ownerOp = this.store.worker(action.provider, action.conversationId);
        if (liveSession && ownerOp?.botId === bot.id) {
          this.scope.remember(liveSession, ownerOp);
        }
        if (action.prompt) {
          this.enqueue(bot, op, action.prompt);
        } else {
          this.update(bot, op, "done");
        }
        return;
      }

      // Verify the conversation is within this bot's assigned scope before resuming.
      const resolvedPast = await resolveBotPastSession(
        this.server,
        this.store,
        this.scope,
        bot,
        action.provider,
        action.conversationId,
        action.projectId,
      );
      requireBot(resolvedPast, "scope_changed");
      if (!resolvedPast.restorable && resolvedPast.unrecoverableReason) {
        throw new BotError(resolvedPast.unrecoverableReason);
      }

      this.checkLimits();
      const preparation = this.prepareWorker(bot, action.provider);
      const catalog = preparation && await preparation;
      const project = this.scope.project(bot, action.projectId, false);
      requireBot(this.host.enabled(bot) && op.status === "starting" &&
        sameRoots(op.roots, project.roots), "scope_changed");

      const rootPath = this.scope.resumeRoot(action.provider, action.conversationId, project);
      requireBot(rootPath === op.workerRoot, "scope_changed");
      const worktreePath = op.worktreePath ?? resolvedPast.worktreePath;
      if (rootPath !== undefined && worktreePath) {
        requireBot(this.scope.isAllowedWorktree(rootPath, worktreePath), "scope_changed");
      }
      const settings = workerLaunchSettings(this.server, action.provider, bot.workerSettings, this.workerDefaults, catalog);
      const session = await (this.host.resumeWorker ?? resumeBotWorker)(
        this.server,
        rootPath === undefined ? action : { ...action, rootPath },
        project.folderPath,
        worktreePath,
        settings,
      );
      const ownerOp = this.store.worker(action.provider, action.conversationId);
      if (ownerOp?.botId === bot.id) {
        const original = ownerOp.target;
        if (!session.name && original?.name && original.name !== `${original.provider}-${original.sessionId}`) {
          manager.renameSession(session.id, original.name);
        }
        this.scope.remember(session, ownerOp);
      }
      op.target = {
        sessionId: session.id,
        name: session.name?.trim() || resolvedPast.name || `${session.provider}-${session.id}`,
        provider: session.provider,
        conversationId: action.conversationId,
        projectId: action.projectId,
        projectName: op.projectName!,
        checkedAt: Date.now(),
      };
      op.worktreePath = session.worktreePath ?? op.worktreePath ?? resolvedPast.worktreePath;
      this.store.save();
      try {
        requireBot("waitUntilReady" in session.process, "resume_unavailable");
        await this.workerReady(session, settings);
        const liveConversationId = session.claudeSessionId ?? session.process.sessionId ?? undefined;
        op.target.conversationId = liveConversationId ?? action.conversationId;
        op.target.name = session.name?.trim() || op.target.name;
        op.target.checkedAt = Date.now();
        this.store.save();
        while (manager.hasPendingMessages?.(session.id)) await manager.waitForPendingMessages?.(session.id);
        requireBot(
          manager.get(session.id) === session &&
          op.target.conversationId === action.conversationId &&
          session.claudeSessionId === action.conversationId,
          "resume_unavailable",
        );
        requireBot(
          this.host.enabled(bot) && op.status === "starting" &&
          sameRoots(op.roots, this.scope.project(bot, action.projectId).roots),
          "scope_changed",
        );
        verifyWorkerSettings(session, bot, this.workerDefaults, settings);
        manager.releaseDeferredProcessMessages?.(session.id);
        this.server.broadcastSessionList();
        if (action.prompt) {
          this.enqueue(bot, op, action.prompt);
        } else {
          this.update(bot, op, "done");
        }
      } catch (error) {
        if (manager.get(session.id) === session && !manager.summary?.(session.id)) {
          this.server.destroySession?.(session.id);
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
      const delivery = manager.workers.supplement(action.targetId, {
        sessionId: bot.id, name: bot.name, provider: bot.provider,
      }, action.prompt, op.id, this.images(op));
      if (op.imageCount) this.update(bot, op, "sent");
      await delivery;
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
        nextAt: computeNextAt(action.schedule.timing, action.schedule.timeZone, now,
          previous && isDeepStrictEqual(previous.spec.timing, action.schedule.timing) ? previous.nextAt : undefined),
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
          delete schedule.pauseDetail;
          const now = Date.now();
          if (schedule.nextAt <= now) {
            schedule.nextAt = computeNextAt(schedule.spec.timing, schedule.spec.timeZone, now);
          }
        }
      }
    }
    if (this.host.enabled(bot) && waitingForReply(op)) this.update(bot, op, "done");
  }

  private readonly pendingClosures = new Map<BotRecord, Set<NodeJS.Timeout>>();

  cancelClosures(bot: BotRecord): void {
    for (const timer of this.pendingClosures.get(bot) ?? []) clearTimeout(timer);
    this.pendingClosures.delete(bot);
  }

  /** The setting of the bot, or else the one all workers share. */
  private closesWorkers(bot: BotRecord): boolean {
    return bot.autoCloseWorkers ?? this.server.workerStore?.defaults.autoCloseWorkers ?? true;
  }

  private completionHandler(bot: BotRecord, op: BotOperation, current: () => BotTarget | undefined) {
    const { sessionId: id, provider, conversationId, projectId } = op.target!;
    if (!this.closesWorkers(bot) || op.callId || !conversationId) return;
    const manager = this.server.sessionManager;
    // Cancel on settings edits, reset or shutdown. Automatic memory updates also
    // increment bot.version and must not invalidate an otherwise valid completion.
    const timers = this.pendingClosures.get(bot) ?? new Set<NodeJS.Timeout>();
    this.pendingClosures.set(bot, timers);
    const eligible = (seq: number) => this.pendingClosures.get(bot) === timers &&
      this.closesWorkers(bot) && op.status === "reply" && current()?.owned &&
      !this.host.inWorkerCall(id) && this.store.latestForConversation(bot.id, provider, conversationId) === op &&
      !this.store.operations.some(other => other.target?.sessionId === id &&
        (other.status === "proposed" || waitingForReply(other))) &&
      manager.canCloseCompletedWorker(id, seq);
    const close = async (seq: number) => {
      if (!eligible(seq)) return;
      const session = manager.get(id)!;
      const project = this.scope.project(bot, projectId);
      const root = this.scope.resumeRoot(provider, conversationId, project);
      // The history is read by conversation id. A removed checkout must not keep the worker open.
      const cwd = (session.worktreePath && existsSync(session.worktreePath) ? session.worktreePath : undefined) ??
        root ?? session.projectPath;
      if (await hasSavedWorkerTurn(this.server, provider, conversationId, cwd, "bot-operation=" + op.id) &&
        manager.get(id) === session && eligible(seq)) stopSessionAndNotify(this.server, id);
    };
    return (seq: number) => {
      if (this.pendingClosures.get(bot) !== timers) return;
      const timer = setTimeout(() => {
        timers.delete(timer);
        // A missing history or changed scope leaves the session open.
        void close(seq).catch(() => {});
      }, 60_000);
      timer.unref();
      timers.add(timer);
    };
  }

  private enqueue(bot: BotRecord, op: BotOperation, text: string) {
    const target = op.target!;
    const current = (): BotTarget | undefined => this.host.enabled(bot) && this.scope.assigned(bot, op)
      ? this.scope.targets(bot).find(t => t.sessionId === target.sessionId &&
        t.provider === target.provider &&
        (op.action.kind !== "send" ||
          this.server.sessionManager.get(t.sessionId)?.worktreePath === op.worktreePath) &&
        t.conversationId === target.conversationId && t.projectId === target.projectId && t.canSend) : undefined;
    const allowed = () => waitingForReply(op) && !!current();
    requireBot(allowed(), "scope_changed");
    const completed = current()?.owned ? this.completionHandler(bot, op, current) : undefined;
    this.server.sessionManager.workers.enqueue(target.sessionId, {
      from: { sessionId: bot.id, name: bot.name, provider: bot.provider },
      operationId: op.id, text, allowed, completed,
      images: () => this.images(op),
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
      op.error = op.imageCount && op.status === "queued" && result.kind === "error"
        ? "worker_image_failed" : result.kind;
      this.update(bot, op, "failure");
    }
    this.host.report(bot, op);
  }
}
