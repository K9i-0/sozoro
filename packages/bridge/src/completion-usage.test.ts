import { describe, expect, it } from "vitest";
import {
  COMPLETION_HALF_LIFE_MS,
  addCompletionUse,
  completionUseKey,
} from "./completion-usage.js";

describe("addCompletionUse", () => {
  it("starts at one and adds one per use", () => {
    const first = addCompletionUse(null, 1000);
    expect(first).toEqual({ score: 1, usedAt: 1000 });
    expect(addCompletionUse(first, 1000)).toEqual({ score: 2, usedAt: 1000 });
  });

  it("halves the earlier uses after one half-life", () => {
    expect(
      addCompletionUse({ score: 4, usedAt: 0 }, COMPLETION_HALF_LIFE_MS),
    ).toEqual({ score: 3, usedAt: COMPLETION_HALF_LIFE_MS });
  });

  it("does not grow a score when the clock went back", () => {
    expect(addCompletionUse({ score: 4, usedAt: 5000 }, 1000)).toEqual({
      score: 5,
      usedAt: 1000,
    });
  });

  it("replaces a malformed value", () => {
    for (const value of ["x", [1], { score: "4", usedAt: 0 }, { score: 4 }]) {
      expect(addCompletionUse(value, 7)).toEqual({ score: 1, usedAt: 7 });
    }
  });
});

describe("completionUseKey", () => {
  it("separates the kinds", () => {
    expect(completionUseKey("command", "review")).toBe(
      "completion_use/command:review",
    );
    expect(completionUseKey("plugin", "review")).toBe(
      "completion_use/plugin:review",
    );
  });
});
