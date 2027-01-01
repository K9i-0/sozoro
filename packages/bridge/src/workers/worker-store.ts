import { mkdirSync, readFileSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { z } from "zod";
import {
  copilotWorkerSettings,
  type SharedWorkerDefaults,
  requireBot,
  sharedWorkerDefaultsSchema,
  WORKER_PROVIDERS,
  type WorkerDefaultsInput,
} from "../bots/protocol.js";
import { atomicWrite, type BotStore } from "../bots/store.js";
import { PROVIDERS, type Provider } from "../providers.js";

const recordSchema = z.object({
  provider: z.enum(WORKER_PROVIDERS),
  conversationId: z.string().min(1),
  name: z.string(),
  createdAt: z.number(),
  parentOnly: z.boolean().optional(),
  parent: z.object({
    provider: z.enum(PROVIDERS),
    conversationId: z.string().optional(),
    name: z.string().optional(),
  }),
});
const fileSchema = z.object({
  version: z.literal(1),
  workerDefaults: sharedWorkerDefaultsSchema.omit({ copilot: true }).optional(),
  workers: z.array(recordSchema),
  // Apart from the rest: a Bridge from before Copilot workers skips this, but
  // rejects a file with an agent it does not know anywhere else.
  copilot: z
    .object({
      workerDefaults: copilotWorkerSettings.required(),
      workers: z.array(recordSchema),
    })
    .optional(),
});

/** A worker that another session started. Bot workers are in the bot ledger. */
export type WorkerRecord = z.infer<typeof recordSchema>;

/**
 * `SOZORO_WORKERS_FILE`, or a file next to the bots of a Bridge that keeps
 * those apart (tests, a second Bridge), or `~/.ccpocket/workers.json`.
 */
export function workersFile(env: NodeJS.ProcessEnv = process.env): string {
  return resolve(
    env.SOZORO_WORKERS_FILE ||
      join(env.SOZORO_BOTS_DIR || join(homedir(), ".ccpocket"), "workers.json"),
  );
}

export const emptyWorkerDefaults = (): SharedWorkerDefaults => ({
  version: 0,
  claude: { model: "", effort: "", permissionMode: "" },
  codex: { model: "", effort: "", permissionMode: "" },
  antigravity: { model: "", effort: "", permissionMode: "" },
  copilot: { model: "", effort: "", permissionMode: "" },
  autoCloseWorkers: true,
});

/**
 * Which conversations are workers of other sessions, and the settings all
 * workers share. Neither depends on the bots being turned on. An unreadable
 * file is left as it is: without it a worker could not be told from an
 * ordinary session, so none can be started until it is repaired.
 */
export class WorkerStore {
  readonly available: boolean;
  defaults = emptyWorkerDefaults();
  private workers = new Map<string, WorkerRecord>();

  constructor(private readonly file = workersFile()) {
    let available = true;
    try {
      const data = fileSchema.parse(JSON.parse(readFileSync(file, "utf8")));
      this.defaults = {
        ...this.defaults,
        ...data.workerDefaults,
        ...(data.copilot ? { copilot: data.copilot.workerDefaults } : {}),
      };
      for (const record of [...data.workers, ...(data.copilot?.workers ?? [])]) {
        this.workers.set(keyOf(record), record);
      }
    } catch (error) {
      if ((error as NodeJS.ErrnoException).code !== "ENOENT") {
        available = false;
        console.error(
          `[workers] ${file} is unreadable. Sessions cannot start workers until it is repaired and the Bridge restarts.`,
        );
      }
    }
    this.available = available;
  }

  /**
   * Settle the shared settings with the copy in the bot ledger. An older
   * Bridge knows only that copy, so the one saved later wins; the bot ledger
   * keeps the older shape, which that Bridge can still read.
   */
  adoptBotDefaults(bots: BotStore): void {
    const saved = bots.workerDefaults;
    if (saved.version > this.defaults.version || !this.available) {
      this.defaults = {
        ...this.defaults,
        version: saved.version,
        codex: saved.codex,
        antigravity: saved.antigravity,
      };
    } else {
      bots.workerDefaults = botWorkerDefaults(this.defaults);
    }
  }

  worker(provider: Provider, conversationId: string): WorkerRecord | undefined {
    return this.workers.get(keyOf({ provider, conversationId }));
  }

  names(): string[] {
    return [...this.workers.values()].map((record) => record.name);
  }

  record(record: WorkerRecord): void {
    this.commit(new Map(this.workers).set(keyOf(record), record));
  }

  /** The conversation goes on under another id (a Codex rewind). */
  move(provider: Provider, from: string, to: string): void {
    const record = this.worker(provider, from);
    if (!record || from === to) return;
    this.record({ ...record, conversationId: to });
  }

  /** What an older app leaves out stays as it is. */
  saveDefaults(input: WorkerDefaultsInput): void {
    requireBot(input.version === this.defaults.version, "version_conflict");
    const next = {
      ...this.defaults,
      ...input,
      version: input.version + 1,
    } as SharedWorkerDefaults;
    this.commit(this.workers, next);
  }

  private commit(
    workers: Map<string, WorkerRecord>,
    defaults = this.defaults,
  ): void {
    requireBot(this.available, "invalid_store");
    mkdirSync(dirname(this.file), { recursive: true, mode: 0o700 });
    const { copilot, ...workerDefaults } = defaults;
    const records = [...workers.values()];
    const ofCopilot = (record: WorkerRecord) =>
      record.provider === "copilot" || record.parent.provider === "copilot";
    atomicWrite(
      this.file,
      JSON.stringify({
        version: 1,
        workerDefaults,
        workers: records.filter((record) => !ofCopilot(record)),
        copilot: { workerDefaults: copilot, workers: records.filter(ofCopilot) },
      }),
    );
    this.workers = workers;
    this.defaults = defaults;
  }
}

export function botWorkerDefaults({
  version,
  codex,
  antigravity,
}: SharedWorkerDefaults) {
  return { version, codex, antigravity };
}

function keyOf(record: { provider: string; conversationId: string }): string {
  return `${record.provider}:${record.conversationId}`;
}
