import {
  formatSessionMessage, SESSION_TOOL_DEFINITIONS, type SessionMessengerHost,
  type SessionPeer, type SessionToolHost, type SessionReplyOutcome,
} from "../session-messaging.js";
import { requireBot } from "./protocol.js";

export interface WorkerRequest {
  from: SessionPeer;
  operationId: string;
  text: string;
  allowed(): boolean;
  status(state: "queued" | "sent" | "deferred"): void;
  finish(result: SessionReplyOutcome): void;
}

interface Active extends WorkerRequest {
  seq?: number;
  interrupted?: boolean;
  later?: boolean;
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

  constructor(private readonly host: SessionMessengerHost) {}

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

  async supplement(id: string, from: SessionPeer, text: string, operationId: string): Promise<void> {
    // One explicit steer only. Never start a fresh turn if it is refused.
    const result = await this.host.steerNow?.(id, formatSessionMessage("notice", from, text, { botOperationId: operationId }));
    requireBot(result?.ok, "supplement_refused");
  }

  poke(id: string): void {
    const queue = this.queues.get(id);
    if (!queue?.length || this.active.has(id) || !this.host.canDeliver(id)) return;
    const item = queue.shift()!;
    if (!queue.length) this.queues.delete(id);
    if (item.allowed()) {
      this.active.set(id, item);
      try {
        item.seq = this.host.deliver(id, formatSessionMessage("message", item.from, item.text, { botOperationId: item.operationId }));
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

  tools(id: string, normal?: SessionToolHost): SessionToolHost {
    return {
      definitions: normal?.definitions ?? SESSION_TOOL_DEFINITIONS.filter(d =>
        d.name === "reply_later" || d.name === "send_message"),
      call: async (name, args) => {
        const active = this.active.get(id);
        if (name === "reply_later" && active?.allowed()) {
          active.later = true;
          return { text: "Reply later with send_message to " + active.from.sessionId + "." };
        }
        if (name === "send_message" && typeof args.to === "string") {
          const pending = this.deferred.get(id);
          const owed = pending?.get(args.to);
          if (owed) {
            const text = typeof args.message === "string" ? args.message.trim() : "";
            if (!owed.allowed()) {
              this.revoke(owed.from.sessionId, true);
              return { text: "Unavailable.", isError: true };
            }
            if (!text) return { text: "Unavailable.", isError: true };
            pending!.delete(args.to);
            if (!pending!.size) this.deferred.delete(id);
            owed.finish({ kind: "text", text });
            return { text: "Reply delivered." };
          }
        }
        return normal?.call(name, args) ?? { text: "No pending reply for this id.", isError: true };
      },
    };
  }
}
