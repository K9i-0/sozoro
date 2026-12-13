import {
  formatSessionMessage, SESSION_TOOL_DEFINITIONS, sessionMessageName,
  type SessionMessengerHost, type SessionPeer, type SessionToolHost,
  type SessionReplyOutcome,
} from "../session-messaging.js";
import { requireBot } from "./protocol.js";
import type { WorkerImages } from "./worker-images.js";

export interface WorkerHost extends SessionMessengerHost {
  deliverImages?(id: string, text: string, images: WorkerImages): number | undefined;
  steerImages?(id: string, text: string, images: WorkerImages): Promise<{ ok: boolean }>;
}

export interface WorkerRequest {
  images?(): WorkerImages | undefined;
  from: SessionPeer;
  operationId: string;
  text: string;
  allowed(): boolean;
  status(state: "queued" | "sent" | "deferred"): void;
  completed?(seq: number): void;
  finish(result: SessionReplyOutcome): void;
}

interface Active extends WorkerRequest {
  seq?: number;
  interrupted?: boolean;
  later?: boolean;
  completedTurn?: boolean;
}

/**
 * A worker owes exactly one answer per confirmed operation. This queue has
 * no links, @-resolution or steering. It never pokes or resets the ordinary
 * SessionMessenger's budget. Each operation must start its own turn.
 */
export class WorkerMailbox {
  private queues = new Map<string, Active[]>();
  private active = new Map<string, Active>();
  private deferred = new Map<string, Map<string, Active>>();

  constructor(private readonly host: WorkerHost) {}

  /** Only the actual bot turn produces a summary. A later manual turn on
   * the same worker must keep its normal completion notification. */
  expectsReport(id: string): boolean {
    const active = this.active.get(id);
    return !!active && !active.interrupted && !active.later && active.allowed();
  }

  waiting(id: string, botId?: string): boolean {
    return [this.active.get(id), ...(this.queues.get(id) ?? []),
      ...(this.deferred.get(id)?.values() ?? [])].some(item =>
      item && (!botId || item.from.sessionId === botId));
  }

  enqueue(id: string, request: WorkerRequest): void {
    requireBot(!this.waiting(id, request.from.sessionId), "awaiting_reply");
    const queue = this.queues.get(id) ?? [];
    queue.push(request);
    this.queues.set(id, queue);
    request.status("queued");
    this.poke(id);
  }

  async supplement(id: string, from: SessionPeer, text: string, operationId: string, images?: WorkerImages): Promise<void> {
    // One explicit steer only. Never start a fresh turn if it is refused.
    const notice = formatSessionMessage("notice", from, text, { botOperationId: operationId });
    const result = images ? await this.host.steerImages?.(id, notice, images) : await this.host.steerNow?.(id, notice);
    requireBot(result?.ok, images ? "worker_image_failed" : "supplement_refused");
  }

  poke(id: string): void {
    const queue = this.queues.get(id);
    if (!queue?.length || this.active.has(id) || !this.host.canDeliver(id)) return;
    const item = queue.shift()!;
    if (!queue.length) this.queues.delete(id);
    if (item.allowed()) {
      this.active.set(id, item);
      try {
        const message = formatSessionMessage("message", item.from, item.text, {
          botOperationId: item.operationId, allowCompletion: !!item.completed,
        });
        const images = item.images?.();
        item.seq = images ? this.host.deliverImages?.(id, message, images) : this.host.deliver(id, message);
        if (item.seq !== undefined) {
          item.status("sent");
          return;
        }
      } catch {
        // Never retry a dispatch whose outcome is uncertain.
      }
      this.active.delete(id);
    }
    item.finish({ kind: "error" });
    this.poke(id);
  }

  interrupt(id: string): void {
    const item = this.active.get(id);
    if (item) item.interrupted = true;
  }

  turnEnded(id: string): void {
    const item = this.active.get(id);
    if (item && item.seq !== undefined) {
      this.active.delete(id);
      const result = item.interrupted ? { kind: "interrupted" } as const
        : this.host.replySince(id, item.seq);
      if (item.later && item.allowed() && !["interrupted", "error"].includes(result.kind)) {
        const pending = this.deferred.get(id) ?? new Map();
        pending.set(item.from.sessionId, item);
        this.deferred.set(id, pending);
        item.status("deferred");
      } else {
        item.finish(result);
        if (item.completedTurn && !item.later && result.kind === "text") item.completed?.(item.seq);
      }
    }
    this.poke(id);
  }

  gone(id: string): void {
    const pending = [this.active.get(id), ...(this.queues.get(id) ?? []),
      ...(this.deferred.get(id)?.values() ?? [])];
    this.active.delete(id);
    this.queues.delete(id);
    this.deferred.delete(id);
    for (const item of pending) item?.finish({ kind: "interrupted" });
  }

  /** Drop reservations on deletion/disable, or fail revoked deliveries
   * after a project change, including requests deferred via reply_later. */
  revoke(botId: string, onlyDisallowed = false): void {
    const removed: Active[] = [];
    const remove = (item: Active) => {
      if (item.from.sessionId !== botId || (onlyDisallowed && item.allowed())) return false;
      removed.push(item);
      return true;
    };
    for (const [id, queue] of this.queues) {
      const filtered = queue.filter(item => !remove(item));
      if (filtered.length) this.queues.set(id, filtered);
      else this.queues.delete(id);
    }
    for (const [id, item] of this.active) if (remove(item)) this.active.delete(id);
    for (const [id, pending] of this.deferred) {
      const item = pending.get(botId);
      if (item && remove(item)) pending.delete(botId);
      if (!pending.size) this.deferred.delete(id);
    }
    if (onlyDisallowed) for (const item of removed) item.finish({ kind: "error" });
  }

  private resolveReplyTarget(
    id: string,
    rawTo: string,
  ):
    | { kind: "match"; source: "active" | "deferred"; item: Active }
    | { kind: "ambiguous"; matches: Active[] }
    | { kind: "none" } {
    const wanted = rawTo.trim().replace(/^@/, "");
    if (!wanted) return { kind: "none" };
    const trailingId = wanted.match(/\(([A-Za-z0-9-]+)\)\s*$/)?.[1];
    const candidates: Array<{ source: "active" | "deferred"; item: Active }> = [];
    const active = this.active.get(id);
    if (active) candidates.push({ source: "active", item: active });
    for (const item of this.deferred.get(id)?.values() ?? []) {
      candidates.push({ source: "deferred", item });
    }
    if (!candidates.length) return { kind: "none" };

    const byId = candidates.filter(
      ({ item }) =>
        item.from.sessionId === wanted ||
        (trailingId !== undefined && item.from.sessionId === trailingId),
    );
    if (byId.length === 1) return { kind: "match", ...byId[0] };
    if (byId.length > 1) return { kind: "ambiguous", matches: byId.map(({ item }) => item) };

    const lower = wanted.toLowerCase();
    const byName = candidates.filter(
      ({ item }) =>
        item.from.name.toLowerCase() === lower ||
        sessionMessageName(item.from.name).toLowerCase() === lower,
    );
    if (byName.length === 1) return { kind: "match", ...byName[0] };
    if (byName.length > 1) return { kind: "ambiguous", matches: byName.map(({ item }) => item) };

    if (wanted.length >= 6 && /^[A-Za-z0-9-]+$/.test(wanted)) {
      const byPrefix = candidates.filter(({ item }) =>
        item.from.sessionId.toLowerCase().startsWith(lower),
      );
      if (byPrefix.length === 1) return { kind: "match", ...byPrefix[0] };
      if (byPrefix.length > 1) return { kind: "ambiguous", matches: byPrefix.map(({ item }) => item) };
    }
    return { kind: "none" };
  }

  private pendingBotHint(id: string): string | undefined {
    const items: Active[] = [];
    const active = this.active.get(id);
    if (active) items.push(active);
    for (const item of this.deferred.get(id)?.values() ?? []) items.push(item);
    if (!items.length) return undefined;
    const list = items
      .map((item) => `"${sessionMessageName(item.from.name)}" (id ${item.from.sessionId})`)
      .join(", ");
    return `Pending bot replies for this worker: ${list}. Reply directly with send_message using the bot's id (no user @mention is needed).`;
  }

  tools(id: string, normal?: SessionToolHost, botWorker = false): SessionToolHost {
    const base = normal?.definitions ?? SESSION_TOOL_DEFINITIONS.filter(d =>
      d.name === "reply_later" || d.name === "send_message");
    return {
      definitions: botWorker ? [...base, {
        name: "mark_worker_complete",
        description: "Mark the current bot assignment fully complete before your final answer. This can close the worker after one minute. Never use during a discussion or while waiting for input or replies.",
        params: { operationId: { type: "string", required: true, description: "Current bot-operation id." } },
      }] : base,
      call: async (name, args) => {
        const active = this.active.get(id);
        if (botWorker && name === "mark_worker_complete") {
          if (!active?.completed || active.operationId !== args.operationId ||
            active.interrupted || active.later || !active.allowed()) {
            return { text: "No eligible assignment. Leave the session open.", isError: true };
          }
          active.completedTurn = true;
          return { text: "Marked complete. Send your final answer now." };
        }
        if (name === "reply_later" && active?.allowed()) {
          active.later = true;
          return { text: "Reply later with send_message to " + active.from.sessionId + "." };
        }
        if (name === "send_message" && typeof args.to === "string") {
          const resolved = this.resolveReplyTarget(id, args.to);
          if (resolved.kind === "ambiguous") {
            const list = resolved.matches
              .map((item) => `"${sessionMessageName(item.from.name)}" (id ${item.from.sessionId})`)
              .join(", ");
            return {
              text: `Several bots are waiting for your reply matching "${args.to.trim()}". Use the exact id: ${list}`,
              isError: true,
            };
          }
          if (resolved.kind === "match") {
            const { source, item: owed } = resolved;
            const text = typeof args.message === "string" ? args.message.trim() : "";
            if (!owed.allowed()) {
              this.revoke(owed.from.sessionId, true);
              return { text: "Unavailable.", isError: true };
            }
            if (!text) return { text: "Unavailable.", isError: true };
            if (source === "active") {
              this.active.delete(id);
            } else {
              const pending = this.deferred.get(id);
              pending?.delete(owed.from.sessionId);
              if (pending && !pending.size) this.deferred.delete(id);
            }
            owed.finish({ kind: "text", text });
            return { text: "Reply delivered." };
          }
        }
        if (!normal) {
          return { text: "No pending reply for this id.", isError: true };
        }
        const fallback = await normal.call(name, args);
        if (name === "send_message" && fallback.isError) {
          const hint = this.pendingBotHint(id);
          if (hint) {
            return { ...fallback, text: `${fallback.text}\n${hint}` };
          }
        }
        return fallback;
      },
    };
  }
}
