import { randomUUID } from "node:crypto";
import { existsSync, lstatSync, mkdirSync, readFileSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { join, resolve } from "node:path";
import {
  type BotMessage, type BotRecord, type BotOperation, type BotWorkerDefaults, requireBot, workerDefaultsSchema,
} from "./protocol.js";
import { migrateWatchToSchedule, writeScheduleFiles } from "./schedule-runner.js";
import { computeNextAt } from "./schedule-time.js";

interface Registry {
  version: 1;
  hasCreatedBot?: boolean;
  workerDefaults?: BotWorkerDefaults;
  bots: BotRecord[];
  // Apart from `bots`: a Bridge from before Copilot bots would run them on
  // Antigravity. It drops this key when it saves, so a copy is kept next to the
  // registry, and is read only when the key is gone.
  copilotBots?: PlacedBot[];
  operations: BotOperation[];
  // Keep old ids hidden even after resetting or deleting their bot.
  privateThreads: string[];
}

/** A bot and its place among all bots, because their order is the user's. */
interface PlacedBot { index: number; bot: BotRecord }

export function botDirectory(): string {
  return resolve(process.env.SOZORO_BOTS_DIR || join(homedir(), ".ccpocket", "bots"));
}

export function atomicWrite(path: string, data: string | Buffer): void {
  const tmp = path + "." + randomUUID() + ".tmp";
  try {
    writeFileSync(tmp, data, { mode: 0o600, flag: "wx", flush: true });
    renameSync(tmp, path);
  } finally {
    rmSync(tmp, { force: true });
  }
}

export function appendBotMessage(bot: BotRecord, input: Omit<BotMessage, "id" | "at"> & { id?: string }, at = Date.now()) {
  const message: BotMessage = { id: randomUUID(), at, ...input };
  bot.messages.push(message);
  if (bot.messages.length > 400) bot.messages.splice(0, bot.messages.length - 400);
  if (message.role !== "user" && message.role !== "voice") bot.unread = message.id;
  return message;
}

export const waitingForReply = (op: BotOperation): boolean =>
  ["starting", "queued", "sent", "deferred"].includes(op.status);

/**
 * Only the Bridge event loop mutates the ledger. In particular there is no
 * await between testing an operation id and durably reserving its side effect.
 * A failed read must never turn an old ledger into an empty one.
 */
export class BotStore {
  hasCreatedBot = false;
  workerDefaults: BotWorkerDefaults = {
    version: 0,
    codex: { model: "", effort: "", permissionMode: "" },
    antigravity: { model: "", effort: "", permissionMode: "" },
  };
  readonly bots: BotRecord[];
  readonly operations: BotOperation[];
  readonly privateThreads: Set<string>;
  private readonly file: string;
  private readonly copilotFile: string;
  private readonly index: string;
  private indexed = -1;
  private workerIndex?: Map<string, { start: BotOperation; latest: BotOperation }>;
  readonly available: boolean;
  readonly privacyUnknown: boolean;

  constructor(readonly root = botDirectory()) {
    this.file = join(root, "state.json");
    this.copilotFile = join(root, "copilot-bots.json");
    this.index = join(root, "private-threads.json");
    this.bots = [];
    this.operations = [];
    this.privateThreads = new Set();
    this.privacyUnknown = false;
    let indexOK = false;
    try {
      const read = (path: string) => {
        try { return JSON.parse(readFileSync(path, "utf8")); }
        catch (err) {
          if ((err as NodeJS.ErrnoException).code === "ENOENT") return undefined;
          throw err;
        }
      };
      // Keep a separate denylist so a damaged ledger cannot expose private
      // conversations or prevent the normal Bridge from starting.
      const hidden = read(this.index);
      if (hidden !== undefined) {
        requireBot(Array.isArray(hidden) && hidden.every(id => typeof id === "string"));
        this.privateThreads = new Set(hidden);
        this.indexed = this.privateThreads.size;
        indexOK = true;
      }
      const data: Registry | undefined = read(this.file);
      const copilotBots: PlacedBot[] = data?.copilotBots ?? read(this.copilotFile) ?? [];
      const validBots = (bots: unknown): boolean => Array.isArray(bots) &&
        bots.every(bot => bot && typeof bot.id === "string" && Array.isArray(bot.projectIds) &&
          Array.isArray(bot.watches) && Array.isArray(bot.messages) &&
          (bot.schedules === undefined || Array.isArray(bot.schedules)));
      requireBot(Array.isArray(copilotBots) && validBots(copilotBots.map(item => item?.bot)), "invalid_store");
      let migrated = false;
      if (data !== undefined) {
        requireBot(data.version === 1 && validBots(data.bots) &&
          Array.isArray(data.operations) && data.operations.every(op => op?.action?.kind) &&
          Array.isArray(data.privateThreads), "invalid_store");
        this.bots = data.bots;
        for (const { index, bot } of copilotBots) this.bots.splice(index, 0, bot);
        if (data.workerDefaults !== undefined) this.workerDefaults = workerDefaultsSchema.parse(data.workerDefaults);
        this.hasCreatedBot = !!data.hasCreatedBot || this.bots.length > 0;
        for (const bot of this.bots) {
          bot.schedules ??= [];
          if (bot.watches.length > 0) {
            const folder = this.folder(bot.id);
            for (const watch of bot.watches) {
              if (!bot.schedules.some(s => s.id === watch.id)) {
                const schedule = migrateWatchToSchedule(watch);
                writeScheduleFiles(folder, schedule);
                bot.schedules.push(schedule);
              }
            }
            bot.watches = [];
            migrated = true;
          }
        }
        this.operations = data.operations;
        for (const id of data.privateThreads) this.privateThreads.add(id);
      } else {
        requireBot(!indexOK || !this.privateThreads.size, "invalid_store");
        // The Bridge stopped while it saved the first bot.
        this.bots = copilotBots.map(({ bot }) => bot);
      }
      this.available = true;
      if (migrated) this.save();
    } catch {
      this.available = false;
      this.privacyUnknown = !indexOK;
      console.error("[bots] Private registry unreadable. Bots disabled. Restore the registry and restart Bridge.");
    }
  }

  recover(now: number): void {
    for (const bot of this.bots) {
      if (bot.busy) {
        bot.busy = false;
        bot.error = "interrupted";
        bot.interruptedReason = "bridge_restart";
        delete bot.errorId;
      }
      if (bot.error && !bot.errorId) {
        // Older registries may already contain a failure post. A stopped
        // turn used to leave only the profile error, with no chat entry.
        const last = bot.messages.at(-1);
        if (last?.role === "failure" && last.text === bot.error && !bot.interruptedReason) {
          bot.errorId = last.id;
        } else if (bot.error === "interrupted") {
          const unread = bot.unread;
          bot.errorId = appendBotMessage(bot, {
            role: "failure", text: bot.error, interruptedReason: bot.interruptedReason,
          }, now).id;
          // Do not replace an outstanding report with the recovery notice.
          if (unread && bot.messages.some(m => m.id === unread)) bot.unread = unread;
        } else {
          bot.errorId = randomUUID();
        }
      }
      for (const watch of bot.watches) {
        if (watch.state !== "active" || watch.nextAt >= now) continue;
        if (watch.spec.mode === "once") {
          if (watch.pending === undefined) watch.state = "missed";
        } else {
          const period = watch.spec.intervalMinutes * 60_000;
          watch.nextAt += (Math.floor((now - watch.nextAt) / period) + 1) * period;
        }
      }
      for (const schedule of bot.schedules) {
        if (schedule.state !== "active" || schedule.nextAt >= now) continue;
        if (schedule.spec.timing.kind === "once") {
          if (schedule.pending === undefined) schedule.state = "missed";
        } else {
          schedule.nextAt = computeNextAt(
            schedule.spec.timing,
            schedule.spec.timeZone,
            now,
            schedule.nextAt,
          );
        }
      }
    }
    for (const operation of this.operations) {
      if (waitingForReply(operation)) {
        operation.previousStatus ??= operation.status;
        operation.interruptedReason = "bridge_restart";
        operation.status = "unknown";
      }
      if (operation.status === "proposed") operation.status = "expired";
    }
    this.save();
  }

  /** Latest executed operation by this bot targeting a durable conversation. */
  latestForConversation(botId: string, provider: string, conversationId: string): BotOperation | undefined {
    for (let i = this.operations.length - 1; i >= 0; i--) {
      const op = this.operations[i];
      if (op.botId !== botId) continue;
      if (op.status === "proposed" || op.status === "cancelled" || op.status === "expired") continue;
      if (op.target?.provider === provider && op.target.conversationId === conversationId) {
        return op;
      }
      if (op.action.kind === "resume" && op.action.provider === provider && op.action.conversationId === conversationId) {
        return op;
      }
    }
    return undefined;
  }

  /** Index by provider and durable thread id. History pages can contain
   * hundreds of entries and must not rescan the ledger for each row. */
  private workerEntry(provider: string, conversationId: string) {
    if (!this.workerIndex) {
      this.workerIndex = new Map();
      for (const op of this.operations) {
        if (!op.target?.conversationId) continue;
        const key = op.target.provider + ":" + op.target.conversationId;
        if (op.action.kind === "start") {
          this.workerIndex.set(key, { start: op, latest: op });
        } else if ((op.action.kind === "send" || op.action.kind === "resume") &&
            !["proposed", "cancelled", "expired"].includes(op.status)) {
          const entry = this.workerIndex.get(key);
          if (entry?.start.botId === op.botId) entry.latest = op;
        }
      }
    }
    return this.workerIndex.get(provider + ":" + conversationId);
  }

  worker(provider: string, conversationId: string): BotOperation | undefined {
    return this.workerEntry(provider, conversationId)?.start;
  }

  workerIssue(provider: string, conversationId: string) {
    const latest = this.workerEntry(provider, conversationId)?.latest;
    if (!latest || latest.issueDismissed) return undefined;
    const status = latest.status;
    return status === "failure" || status === "unknown" ? status : undefined;
  }

  // Keep the fallback for offline cards and resume in sync with manual edits.
  renameWorker(provider: string, conversationId: string, name: string | null): void {
    const worker = this.worker(provider, conversationId);
    if (!worker || !this.bots.some(bot => bot.id === worker.botId)) return;
    for (const op of this.operations) {
      const target = op.target;
      if (op.botId === worker.botId && target?.provider === provider && target.conversationId === conversationId) {
        target.name = name || `${provider}-${target.sessionId}`;
      }
    }
    this.save();
  }

  bot(id: string): BotRecord {
    const bot = this.bots.find((item) => item.id === id);
    requireBot(bot, "bot_not_found");
    return bot;
  }

  folder(id: string): string {
    requireBot(/^[0-9a-f-]{36}$/i.test(id), "invalid_id");
    const folder = join(this.root, id);
    mkdirSync(folder, { recursive: true, mode: 0o700 });
    requireBot(!lstatSync(folder).isSymbolicLink(), "invalid_store");
    return folder;
  }

  workspace(id: string): string {
    const path = join(this.folder(id), "workspace");
    mkdirSync(path, { recursive: true, mode: 0o700 });
    requireBot(lstatSync(path).isDirectory(), "invalid_store");
    return path;
  }

  saveProfile(bot: BotRecord): void {
    const path = this.folder(bot.id);
    atomicWrite(join(path, "ROLE.md"), bot.role);
    atomicWrite(join(path, "SOUL.md"), bot.persona ?? "");
    atomicWrite(join(path, "MEMORY.md"), [
      bot.memory, ...(bot.notes ?? []).map(n => "- [" + (n.projectId ?? "user") + "] " + n.text),
    ].filter(Boolean).join("\n"));
  }

  // state.json is authoritative. Publish the staged snapshot before updating
  // the live object, and restore its derived profile on a failed write.
  saveMemory(bot: BotRecord, next: BotRecord): void {
    requireBot(this.bots.includes(bot) && bot.id === next.id, "version_conflict");
    try {
      this.saveProfile(next);
      this.save(next);
    } catch (error) {
      this.saveProfile(bot);
      throw error;
    }
  }

  saveWorkerDefaults(next: BotWorkerDefaults): void {
    requireBot(next.version === this.workerDefaults.version, "version_conflict");
    const snapshot = { ...next, version: next.version + 1 };
    this.save(undefined, snapshot);
    this.workerDefaults = snapshot;
  }

  save(updated?: BotRecord, workerDefaults = this.workerDefaults): void {
    requireBot(this.available, "invalid_store");
    this.workerIndex = undefined;
    mkdirSync(this.root, { recursive: true, mode: 0o700 });
    if (this.indexed !== this.privateThreads.size) {
      atomicWrite(this.index, JSON.stringify([...this.privateThreads]));
      this.indexed = this.privateThreads.size;
    }
    const bots = updated ? this.bots.map(bot => bot.id === updated.id ? updated : bot) : this.bots;
    const copilotBots = bots.map((bot, index) => ({ index, bot })).filter(({ bot }) => bot.provider === "copilot");
    const snapshot: Registry = {
      version: 1,
      hasCreatedBot: this.hasCreatedBot,
      workerDefaults,
      bots: bots.filter(bot => bot.provider !== "copilot"),
      copilotBots,
      operations: this.operations,
      privateThreads: [...this.privateThreads],
    };
    // First, so that a failure leaves the registry as it was.
    const copy = existsSync(this.copilotFile) ? readFileSync(this.copilotFile, "utf8") : undefined;
    if (copilotBots.length || copy !== undefined) {
      atomicWrite(this.copilotFile, JSON.stringify(copilotBots));
    }
    try {
      atomicWrite(this.file, JSON.stringify(snapshot));
    } catch (err) {
      // The copy must not be ahead of the registry.
      if (copy !== undefined) atomicWrite(this.copilotFile, copy);
      else rmSync(this.copilotFile, { force: true });
      throw err;
    }
  }
}
