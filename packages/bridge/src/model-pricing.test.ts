import { describe, expect, it } from "vitest";
import { estimateCostUsd } from "./model-pricing.js";

const tokens = (input: number, cachedInput = 0, output = 0, cacheWrite = 0) =>
  ({ input, cachedInput, cacheWrite, output });

describe("estimateCostUsd", () => {
  it("prices each kind of token on its own", () => {
    const model = "gpt-6.3-astra";
    expect(estimateCostUsd(model, tokens(100_000))).toBeCloseTo(0.8);
    expect(estimateCostUsd(model, tokens(0, 100_000))).toBeCloseTo(0.04);
    expect(estimateCostUsd(model, tokens(0, 0, 100_000))).toBeCloseTo(4);
    expect(estimateCostUsd(model, tokens(0, 0, 0, 100_000))).toBeCloseTo(1);
    expect(estimateCostUsd(model, tokens(100_000, 100_000, 100_000, 50_000))).toBeCloseTo(5.34);
    expect(estimateCostUsd(model, tokens(0))).toBe(0);
  });

  it("uses the long rates for all of a request above the limit, counting cached input", () => {
    const model = "gpt-6.2-sol";
    expect(estimateCostUsd(model, tokens(72_000, 200_000, 1_000))).toBeCloseTo(0.174);
    expect(estimateCostUsd(model, tokens(72_001, 200_000, 1_000))).toBeCloseTo(0.343004);
    // Gemini has one price for the whole window.
    expect(estimateCostUsd("gemini-4-neon", tokens(1_000_000))).toBeCloseTo(3);
  });

  it("doubles the price in Fast mode, and has none where there is no such mode", () => {
    expect(estimateCostUsd("gpt-6.2-sol", tokens(100_000), { fast: true })).toBeCloseTo(0.4);
    expect(estimateCostUsd("gemini-4-neon", tokens(100_000), { fast: true })).toBeUndefined();
  });

  it("ignores the thinking level in the ids of Antigravity", () => {
    for (const id of ["gemini-helium", "gemini-helium-low", "gemini-helium-xhigh"]) {
      expect(estimateCostUsd(id, tokens(15_490, 0, 50))).toBeCloseTo(0.02361);
    }
    expect(estimateCostUsd("claude-opus-5-5-high", tokens(0, 0, 0, 1_000_000))).toBeCloseTo(5);
  });

  it.each([
    "gpt-reserve", "codex-auto-review", "gpt-6.3-astra-mini", "gpt-7-sol",
    "gemini-pro-orchestrator", "gemini-pro-orchestrator-neon", "constructor", "",
  ])("has no estimate for %j", (model) => {
    expect(estimateCostUsd(model, tokens(1_000))).toBeUndefined();
  });
});
