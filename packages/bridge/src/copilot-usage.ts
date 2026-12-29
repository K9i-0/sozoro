import { isRecord, stringOr } from "./acp-protocol.js";
import { copilotServerRequest } from "./copilot-server.js";
import type { UsageInfo } from "./usage.js";
import type { BridgeWebSocketServer } from "./websocket.js";

const MAX_AGE_MS = 15 * 60_000;
const REFRESH_MAX_AGE_MS = 60_000;

/**
 * Reads the answer to `account.getQuota`. `premium_interactions` is the budget
 * of the plan, in AI credits or in premium requests, whichever it is billed
 * in. A plan without a limit has nothing to show.
 */
export function parseCopilotQuota(result: unknown): UsageInfo[] {
  const snapshots = isRecord(result) ? result.quotaSnapshots : undefined;
  const budget = isRecord(snapshots) ? snapshots.premium_interactions : undefined;
  if (!isRecord(budget) || budget.isUnlimitedEntitlement === true) return [];
  const { entitlementRequests: included, remainingPercentage: remaining } = budget;
  if (typeof included !== "number" || !(included > 0)) return [];
  if (typeof remaining !== "number" || !Number.isFinite(remaining)) return [];
  return [{
    provider: "copilot",
    fiveHour: null,
    sevenDay: null,
    month: {
      utilization: Math.min(100, Math.max(0, 100 - remaining)),
      resetsAt: stringOr(budget.resetDate),
    },
  }];
}

/** The plan's usage as one Bridge has read it. A reading sends no prompt. */
export class CopilotUsageCache {
  private reading: Promise<UsageInfo[]> | undefined;
  private lastRead: { at: number; usage: UsageInfo[]; usageAt: number } | undefined;

  constructor(
    private readonly readQuota: () => Promise<unknown> = () => copilotServerRequest("account.getQuota", {}),
  ) {}

  get last(): UsageInfo[] {
    return this.lastRead?.usage ?? [];
  }

  /** Only a reading that is still fresh. Does not start the CLI. */
  get recent(): UsageInfo[] {
    return this.lastRead && Date.now() - this.lastRead.usageAt < MAX_AGE_MS ? this.lastRead.usage : [];
  }

  /** `refresh`: a person asked for it, so a recent reading is not enough. */
  read(refresh: boolean): Promise<UsageInfo[]> {
    // A newer reading is on its way, whoever asked for it.
    if (this.reading) return this.reading;
    const maxAge = refresh ? REFRESH_MAX_AGE_MS : MAX_AGE_MS;
    if (this.lastRead && Date.now() - this.lastRead.at < maxAge) return Promise.resolve(this.last);
    this.reading = this.readQuota()
      .then(parseCopilotQuota)
      .catch((err: unknown) => {
        console.warn(`[ws] Failed to read GitHub Copilot usage: ${err instanceof Error ? err.message : err}`);
        // The last one stands, and the CLI is not asked again right away.
        return undefined;
      })
      .then((usage) => {
        const at = Date.now();
        this.lastRead = usage
          ? { at, usage, usageAt: at }
          : { at, usage: this.last, usageAt: this.lastRead?.usageAt ?? 0 };
        this.reading = undefined;
        return this.last;
      });
    return this.reading;
  }
}

const caches = new WeakMap<BridgeWebSocketServer, CopilotUsageCache>();

export function copilotUsage(server: BridgeWebSocketServer): CopilotUsageCache {
  let cache = caches.get(server);
  if (!cache) caches.set(server, (cache = new CopilotUsageCache()));
  return cache;
}
