import { describe, expect, it, vi } from "vitest";
import { type BotRecord, type BotWatch, BotError } from "./protocol.js";
import { describeCheck, observe, validateWatch, WatchRunner } from "./watches.js";

const start = Date.UTC(2026, 11, 12);
const period = 300_000;
function setup(mode: BotWatch["spec"]["mode"] = "condition") {
  const watch: BotWatch = {
    id: "id", state: "active", version: 1, nextAt: start, roots: ["/work"],
    spec: { check: "disk", projectId: "p", name: "disk", mode, thresholdGB: 3, timeZone: "UTC", at: start, intervalMinutes: 5 },
  };
  const bot = { watches: [watch] } as BotRecord;
  const check = vi.fn(async () => ({ output: "1 GiB", matches: true }));
  const report = vi.fn(() => true);
  const runner = new WatchRunner({
    current: (bot, w) => bot.watches.includes(w) && w.state === "active" ? "/work" : undefined,
    changed: vi.fn(), report,
  }, check);
  return { watch, bot, check, report, tick: (n: number) => runner.tick(bot, watch, start + n * period) };
}

describe("approved read-only checks", () => {
  it("only runs once even while delivery is limited or the check is in flight", async () => {
    const { tick, check, bot, report } = setup("once");
    bot.limitedUntil = start + period;
    await Promise.all([tick(0), tick(0)]);
    expect(report).not.toHaveBeenCalled();
    await tick(1);
    expect(report).toHaveBeenCalledTimes(1);
    expect(check).toHaveBeenCalledTimes(1);
  });

  it("keeps the first matching output across a recovery and reports it together with the latest", async () => {
    const { tick, watch, check, bot, report } = setup();
    bot.limitedUntil = start + 2 * period;
    await tick(0);
    await tick(1);
    expect(report).not.toHaveBeenCalled();
    check.mockResolvedValueOnce({ output: "10 GiB", matches: false });
    await tick(2);
    expect(report).toHaveBeenCalledExactlyOnceWith(bot, watch,
      JSON.stringify({ firstChange: "1 GiB", latest: "10 GiB" }));
    expect(watch.pending).toBeUndefined();
    await tick(3);
    await tick(4);
    expect(report).toHaveBeenCalledTimes(2);
  });

  it("does not treat initial failure, baseline, or unchanged observations as changes", async () => {
    const { tick, check, watch, report } = setup("change");
    check.mockRejectedValueOnce(new BotError("auth_required"));
    await tick(0);
    expect(watch.error).toBe("auth_required");
    expect(watch.lastValue).toBeUndefined();
    await tick(1);
    await tick(2);
    expect(report).not.toHaveBeenCalled();
    check.mockResolvedValueOnce({ output: "2 GiB", matches: true });
    await tick(3);
    expect(report).toHaveBeenCalledTimes(1);
  });

  it.each(["remove", "pause", "replace"])("discards a result after %s", async mutation => {
    const { tick, bot, watch, report } = setup();
    const inFlight = tick(0);
    if (mutation === "remove") bot.watches = [];
    if (mutation === "pause") watch.state = "paused";
    if (mutation === "replace") watch.version++;
    await inFlight;
    expect(watch.lastValue).toBeUndefined();
    expect(report).not.toHaveBeenCalled();
  });

  it("uses fixed commands and stable output, and rejects invalid time zones and intervals", () => {
    const { spec } = setup().watch;
    validateWatch(spec, start - 1);
    expect(() => validateWatch({ ...spec, timeZone: "nonsense" }, start - 1)).toThrow("invalid_schedule");
    expect(() => validateWatch(spec, start)).toThrow("invalid_schedule");
    expect(describeCheck({ ...spec, name: "command $(x)" }).args).toEqual(["-Pk", "."]);
    expect(observe(spec, "/dev/xyz 1000 20 1048576 10% /home").matches).toBe(true);
    const issues = { ...spec, check: "issues" as const };
    const rows = [{ number: 1, title: "A" }, { number: 3, title: "B" }];
    expect(observe(issues, JSON.stringify(rows))).toEqual(observe(issues, JSON.stringify(rows.reverse())));
  });
});
