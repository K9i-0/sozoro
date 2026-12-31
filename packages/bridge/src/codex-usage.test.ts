import { describe, expect, it } from "vitest";
import { CodexUsageTracker } from "./codex-usage.js";

const counts = (input: number, cached: number, output: number, reasoning = 0, cacheWrite = 0) => ({
  totalTokens: input + output,
  inputTokens: input,
  cachedInputTokens: cached,
  cacheWriteInputTokens: cacheWrite,
  outputTokens: output,
  reasoningOutputTokens: reasoning,
});
// The shape app-server 0.177.3 sends.
const params = (total: object, last: object = total) =>
  ({ threadId: "t", turnId: "u", tokenUsage: { total, last, modelContextWindow: 258_400 } });
const MODEL = "gpt-6.2-sol"; // 2 / 0.1 / 10 USD, cache write 2.5

describe("CodexUsageTracker", () => {
  it("reports the context window and adds up the price of each request", () => {
    const tracker = new CodexUsageTracker(false);
    const first = tracker.update(params(counts(100_000, 80_000, 1_000)), MODEL, false)!;
    expect(first.contextUsage).toEqual({ used: 101_000, size: 258_400 });
    expect(first.cost).toEqual({ usd: expect.closeTo(0.058), estimated: true });
    const second = tracker.update(
      params(counts(210_000, 180_000, 3_000), counts(110_000, 100_000, 2_000)), MODEL, false,
    )!;
    expect(second.contextUsage).toEqual({ used: 112_000, size: 258_400 });
    expect(second.cost!.usd).toBeCloseTo(0.058 + 0.05);
  });

  it("counts repeated totals once, and nothing for a thread that was rolled back", () => {
    const tracker = new CodexUsageTracker(false);
    const usd = tracker.update(params(counts(100_000, 0, 0)), MODEL, false)!.cost!.usd;
    expect(tracker.update(params(counts(100_000, 0, 0)), MODEL, false)!.cost!.usd).toBe(usd);
    expect(tracker.update(params(counts(50_000, 0, 0)), MODEL, false)!.cost!.usd).toBe(usd);
    expect(tracker.update(params(counts(60_000, 0, 0)), MODEL, false)!.cost!.usd).toBeCloseTo(usd + 0.02);
  });

  it("does not charge cache writes twice, and doubles for Fast", () => {
    const usage = params(counts(100_000, 0, 0, 0, 100_000));
    expect(new CodexUsageTracker(false).update(usage, MODEL, false)!.cost!.usd).toBeCloseTo(0.25);
    expect(new CodexUsageTracker(false).update(usage, MODEL, true)!.cost!.usd).toBeCloseTo(0.5);
  });

  it("prices the earlier turns of a resumed thread, but does not count them for the turn", () => {
    const tracker = new CodexUsageTracker(true);
    // 1M tokens of many requests: not one long request, and of unknown speed.
    const resumed = tracker.update(params(counts(1_000_000, 0, 0), counts(50_000, 0, 0)), MODEL, true)!;
    expect(resumed.cost!.usd).toBeCloseTo(2);
    expect(resumed.contextUsage!.used).toBe(50_000);
    expect(tracker.takeTurn()).toEqual({});
    tracker.startTurn();
    tracker.update(params(counts(1_300_000, 0, 0), counts(300_000, 0, 0)), MODEL, false);
    expect(tracker.takeTurn()).toMatchObject({ inputTokens: 300_000 });
  });

  it("hands on what each request used, without the turns before a resume", () => {
    const used: unknown[] = [];
    const tracker = new CodexUsageTracker(true, (record) => used.push(record));
    tracker.update(params(counts(1_000_000, 0, 0)), MODEL, false);
    tracker.update(params(counts(1_100_000, 80_000, 1_000)), MODEL, false);
    tracker.update(params(counts(1_100_000, 80_000, 1_000)), MODEL, false);
    tracker.update(params(counts(1_100_010, 80_000, 1_000)), "unknown", false);
    expect(used).toEqual([
      { model: MODEL, inputTokens: 20_000, cachedInputTokens: 80_000, outputTokens: 1_000, usd: expect.closeTo(0.058) },
      { model: "unknown", inputTokens: 10, cachedInputTokens: 0, outputTokens: 0, usd: undefined },
    ]);
  });

  it("sums the requests of a turn, with cached input apart", () => {
    const tracker = new CodexUsageTracker(false);
    tracker.startTurn();
    tracker.update(params(counts(1_000, 0, 50, 20)), MODEL, false);
    tracker.update(params(counts(3_000, 1_500, 80, 30)), MODEL, false);
    expect(tracker.takeTurn()).toEqual({
      inputTokens: 1_500, cachedInputTokens: 1_500, outputTokens: 80, thoughtTokens: 30,
    });
    expect(tracker.takeTurn()).toEqual({});
  });

  it("shows no cost from the first request that has no price", () => {
    const tracker = new CodexUsageTracker(false);
    tracker.update(params(counts(1_000, 0, 0)), MODEL, false);
    expect(tracker.update(params(counts(2_000, 0, 0)), "gpt-reserve", false)!.cost).toBeUndefined();
    const later = tracker.update(params(counts(3_000, 0, 0)), MODEL, false)!;
    expect(later.cost).toBeUndefined();
    expect(later.contextUsage).toBeDefined();
    expect(new CodexUsageTracker(false).update(params(counts(1, 0, 0)), undefined, false)!.cost).toBeUndefined();
  });

  it("ignores other shapes, and a window of unknown size", () => {
    const tracker = new CodexUsageTracker(false);
    for (const other of [undefined, {}, { usage: { inputTokens: 1 } }, { tokenUsage: { total: null } }]) {
      expect(tracker.update(other, MODEL, false)).toBeUndefined();
    }
    const total = counts(1_000, 0, 0);
    expect(tracker.update({ tokenUsage: { total, last: total, modelContextWindow: null } }, MODEL, false)!.contextUsage)
      .toBeUndefined();
  });
});
