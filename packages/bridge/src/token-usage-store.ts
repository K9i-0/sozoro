import { randomUUID } from "node:crypto";
import { mkdir, readFile, rename, writeFile } from "node:fs/promises";
import { homedir } from "node:os";
import { basename, dirname, join } from "node:path";
import { readBrandEnv } from "./env.js";

/** Tokens an agent has just used. None is counted twice. */
export interface TokenUsageRecord {
  /** Without `cachedInputTokens`; includes what was written to the cache. */
  inputTokens: number;
  cachedInputTokens: number;
  /** Includes reasoning. */
  outputTokens: number;
  /** At API list prices. Undefined when the price is not known. */
  usd?: number;
}

export type TokenUsageTotals = {
  inputTokens: number;
  cachedInputTokens: number;
  outputTokens: number;
  usd: number;
  /** Some tokens had no known price, so `usd` is too low. */
  unpriced?: true;
};

export type TokenUsageDay = {
  /** `YYYY-MM-DD` in the time zone of the Bridge. */
  date: string;
  providers: Record<string, TokenUsageTotals>;
};

const MAX_DAYS = 400;
const DEFAULT_BRIDGE_PORT = 8765;

/** Bridges on other ports, such as test ones, must not write to the same file. */
export function tokenUsageFileForPort(port: number): string {
  return (
    readBrandEnv("TOKEN_USAGE_FILE") ||
    join(
      homedir(),
      ".ccpocket",
      port === DEFAULT_BRIDGE_PORT ? "token-usage.json" : `token-usage-${port}.json`,
    )
  );
}

function localDate(at: Date): string {
  const two = (n: number) => String(n).padStart(2, "0");
  return `${at.getFullYear()}-${two(at.getMonth() + 1)}-${two(at.getDate())}`;
}

const amount = (value: unknown): number =>
  typeof value === "number" && Number.isFinite(value) && value > 0 ? value : 0;

function totals(value: unknown): TokenUsageTotals {
  const raw = (typeof value === "object" && value !== null ? value : {}) as Record<string, unknown>;
  return {
    inputTokens: amount(raw.inputTokens),
    cachedInputTokens: amount(raw.cachedInputTokens),
    outputTokens: amount(raw.outputTokens),
    usd: amount(raw.usd),
    ...(raw.unpriced === true ? { unpriced: true } : {}),
  };
}

/** Tokens used through this Bridge, by day and provider (docs/token-usage.md). */
export class TokenUsageStore {
  private days = new Map<string, Record<string, TokenUsageTotals>>();
  private ready: Promise<void> | undefined;
  private writing: Promise<void> | undefined;
  private dirty = false;
  /** Everything from here on is recorded as it is used. */
  private since: Date | undefined;
  private imported = false;

  constructor(
    private readonly filePath: string,
    private readonly now: () => Date = () => new Date(),
  ) {}

  init(): Promise<void> {
    return (this.ready ??= this.load());
  }

  private async load(): Promise<void> {
    let text: string;
    try {
      text = await readFile(this.filePath, "utf-8");
    } catch {
      this.since = this.now();
      return;
    }
    try {
      const parsed = JSON.parse(text) as {
        days?: Record<string, Record<string, unknown>>;
        since?: string;
        imported?: boolean;
      };
      if (parsed.since) this.since = new Date(parsed.since);
      this.imported = parsed.imported === true;
      for (const [date, providers] of Object.entries(parsed.days ?? {})) {
        if (!/^\d{4}-\d{2}-\d{2}$/.test(date)) continue;
        this.days.set(
          date,
          Object.fromEntries(
            Object.entries(providers).map(([provider, value]) => [provider, totals(value)]),
          ),
        );
      }
    } catch {
      this.since = this.now();
      // The next write would replace it.
      await rename(this.filePath, `${this.filePath}.broken`).catch(() => {});
    }
  }

  async add(provider: string, record: TokenUsageRecord): Promise<void> {
    const at = this.now();
    await this.init();
    if (this.count(provider, at, record)) await this.save();
  }

  /**
   * Adds what was used before the first start, once. `scan` must leave out
   * what is not before the given time, or it would be counted twice.
   */
  async importPast(
    scan: (
      before: Date,
      onUsed: (provider: string, at: Date, record: TokenUsageRecord) => void,
    ) => Promise<void>,
  ): Promise<void> {
    await this.init();
    if (this.imported || !this.since) return;
    // Keeps the time if the Bridge stops before the end.
    await this.save();
    const past: Array<[string, Date, TokenUsageRecord]> = [];
    await scan(this.since, (...entry) => past.push(entry));
    for (const entry of past) this.count(...entry);
    this.imported = true;
    await this.save();
  }

  private count(provider: string, at: Date, record: TokenUsageRecord): boolean {
    const date = localDate(at);
    const tokens = record.inputTokens + record.cachedInputTokens + record.outputTokens;
    if (!(tokens > 0) && !(record.usd! > 0)) return false;
    const providers = this.days.get(date) ?? {};
    const day = totals(providers[provider]);
    day.inputTokens += amount(record.inputTokens);
    day.cachedInputTokens += amount(record.cachedInputTokens);
    day.outputTokens += amount(record.outputTokens);
    day.usd += amount(record.usd);
    if (record.usd === undefined) day.unpriced = true;
    providers[provider] = day;
    this.days.set(date, providers);
    return true;
  }

  /** The last [count] calendar days that have any usage, oldest first. */
  async recent(count: number): Promise<{ today: string; days: TokenUsageDay[] }> {
    await this.init();
    const now = this.now();
    const first = localDate(new Date(now.getFullYear(), now.getMonth(), now.getDate() - count + 1));
    return {
      today: localDate(now),
      days: [...this.days]
        .filter(([date]) => date >= first)
        .sort(([a], [b]) => (a < b ? -1 : 1))
        .map(([date, providers]) => ({ date, providers })),
    };
  }

  /** Usage that arrives during a write goes into one more write after it. */
  private save(): Promise<void> {
    this.dirty = true;
    return (this.writing ??= this.write().finally(() => {
      this.writing = undefined;
    }));
  }

  private async write(): Promise<void> {
    while (this.dirty) {
      this.dirty = false;
      const kept = [...this.days].sort(([a], [b]) => (a < b ? -1 : 1)).slice(-MAX_DAYS);
      this.days = new Map(kept);
      const dir = dirname(this.filePath);
      const tmp = join(dir, `${basename(this.filePath)}.${randomUUID()}.tmp`);
      try {
        await mkdir(dir, { recursive: true });
        await writeFile(tmp, JSON.stringify({
          version: 1,
          since: this.since,
          imported: this.imported,
          days: Object.fromEntries(kept),
        }), "utf-8");
        await rename(tmp, this.filePath);
      } catch (err) {
        console.warn(`[token-usage] Not saved: ${err instanceof Error ? err.message : String(err)}`);
      }
    }
  }
}
