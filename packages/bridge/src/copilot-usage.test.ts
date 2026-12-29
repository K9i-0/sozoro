import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { CopilotUsageCache, parseCopilotQuota } from "./copilot-usage.js";

const quota = (budget: Record<string, unknown>) => ({
  quotaSnapshots: {
    chat: { isUnlimitedEntitlement: true, entitlementRequests: 0, remainingPercentage: 100 },
    premium_interactions: {
      isUnlimitedEntitlement: false,
      entitlementRequests: 300,
      usedRequests: 90,
      remainingPercentage: 70,
      resetDate: "2027-01-01T00:00:00.000Z",
      ...budget,
    },
  },
});

describe("parseCopilotQuota", () => {
  it("reads the budget of the plan", () => {
    expect(parseCopilotQuota(quota({}))).toEqual([{
      provider: "copilot",
      fiveHour: null,
      sevenDay: null,
      month: { utilization: 30, resetsAt: "2027-01-01T00:00:00.000Z" },
    }]);
  });

  it("keeps a budget that was exceeded, or has no reset date, within bounds", () => {
    expect(parseCopilotQuota(quota({ remainingPercentage: -4, resetDate: undefined }))[0].month)
      .toEqual({ utilization: 100, resetsAt: "" });
  });

  it("shows nothing for a plan without a limit, or an answer it does not know", () => {
    expect(parseCopilotQuota(quota({ isUnlimitedEntitlement: true }))).toEqual([]);
    expect(parseCopilotQuota(quota({ entitlementRequests: -1 }))).toEqual([]);
    expect(parseCopilotQuota(quota({ entitlementRequests: 0, remainingPercentage: 0 }))).toEqual([]);
    expect(parseCopilotQuota(quota({ remainingPercentage: null }))).toEqual([]);
    expect(parseCopilotQuota({ quotaSnapshots: {} })).toEqual([]);
    expect(parseCopilotQuota({})).toEqual([]);
  });
});

describe("CopilotUsageCache", () => {
  beforeEach(() => void vi.useFakeTimers());
  afterEach(() => {
    vi.useRealTimers();
    vi.restoreAllMocks();
  });

  it("shares a reading, and reads again after a minute only when a person asks", async () => {
    const readQuota = vi.fn(async () => quota({}));
    const cache = new CopilotUsageCache(readQuota);
    expect(cache.last).toEqual([]);
    await Promise.all([cache.read(false), cache.read(true)]);
    await cache.read(true);
    expect(readQuota).toHaveBeenCalledTimes(1);

    vi.advanceTimersByTime(2 * 60_000);
    await cache.read(false);
    expect(readQuota).toHaveBeenCalledTimes(1);
    readQuota.mockResolvedValueOnce(quota({ remainingPercentage: 60 }));
    // Who asks meanwhile gets the new reading too.
    const refreshed = cache.read(true);
    expect(await cache.read(false)).toMatchObject([{ month: { utilization: 40 } }]);
    await refreshed;
    expect(readQuota).toHaveBeenCalledTimes(2);
    vi.advanceTimersByTime(16 * 60_000);
    await cache.read(false);
    expect(readQuota).toHaveBeenCalledTimes(3);
  });

  it("keeps the last reading when the CLI fails, and does not ask again right away", async () => {
    vi.spyOn(console, "warn").mockImplementation(() => {});
    const readQuota = vi.fn(async () => quota({}));
    const cache = new CopilotUsageCache(readQuota);
    const [first] = await cache.read(false);
    expect(cache.recent).toEqual([first]);
    readQuota.mockRejectedValue(new Error("offline"));
    vi.advanceTimersByTime(16 * 60_000);
    expect(await cache.read(false)).toEqual([first]);
    expect(await cache.read(true)).toEqual([first]);
    // But it is too old for an agent that plans with it.
    expect(cache.recent).toEqual([]);
    expect(readQuota).toHaveBeenCalledTimes(2);
  });
});
