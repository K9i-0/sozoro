import { describe, expect, it, vi } from "vitest";
import { SdkProcess } from "./sdk-process.js";
import { claudeUsageResetAt } from "./usage-limit.js";

describe("api-key-429-holds-queue-forever (SdkProcess level)", () => {
  it("does not enter the plan usage-limit wait for a 429 on an API-key session", async () => {
    const proc = new SdkProcess();
    const internal = proc as any;
    internal.authClassification = "api_key";
    const limits: Array<number | undefined> = [];
    proc.on("usage_limit", (at) => limits.push(at));
    internal.queryInstance = {
      usage_EXPERIMENTAL_MAY_CHANGE_DO_NOT_RELY_ON_THIS_API_YET: vi.fn(async () => ({
        subscription_type: null, rate_limits_available: false, rate_limits: null,
      })),
      async *[Symbol.asyncIterator]() {
        yield { type: "assistant", error: "rate_limit", message: { role: "assistant", content: [{ type: "text", text: "API Error: Request rejected (429) · this may be a temporary capacity issue." }] } };
        await Promise.resolve();
        yield { type: "result", subtype: "success", session_id: "test", duration_ms: 1 };
      },
    };
    await internal.processMessages(internal.authGeneration, Promise.resolve());
    expect(limits).toEqual([]);
  });

  it("reports 'not plan-limited' when plan rate limits do not apply", async () => {
    const proc = new SdkProcess();
    (proc as any).queryInstance = {
      usage_EXPERIMENTAL_MAY_CHANGE_DO_NOT_RELY_ON_THIS_API_YET: vi.fn(async () => ({
        subscription_type: null, rate_limits_available: false, rate_limits: null,
      })),
    };
    await expect(proc.readUsageLimitResetAt()).resolves.toBeUndefined();
  });
});

async function run(info: Record<string, unknown>) {
  const proc = new SdkProcess();
  const internal = proc as any;
  internal.authClassification = "subscription";
  internal._status = "running";
  const limits: Array<number | undefined> = [];
  proc.on("usage_limit", (at) => limits.push(at));
  internal.queryInstance = {
    async *[Symbol.asyncIterator]() {
      yield { type: "rate_limit_event", rate_limit_info: info };
      yield { type: "assistant", message: { role: "assistant", content: [{ type: "text", text: "served on extra usage" }] } };
      yield { type: "result", subtype: "success", session_id: "test", duration_ms: 1 };
    },
  };
  await internal.processMessages(internal.authGeneration, Promise.resolve());
  return limits;
}

describe("rejected-while-using-overage-queues-input", () => {
  const reset = Math.floor(Date.now() / 1000) + 3600;

  it("does not start the usage-limit wait while extra usage is serving requests", async () => {
    expect(await run({
      status: "rejected", resetsAt: reset, rateLimitType: "five_hour",
      overageStatus: "allowed", isUsingOverage: true,
    })).toEqual([]);
  });

  it("control: still waits when overage is rejected too", async () => {
    expect(await run({
      status: "rejected", resetsAt: reset, rateLimitType: "five_hour",
      overageStatus: "rejected", overageDisabledReason: "out_of_credits", isUsingOverage: false,
    })).toEqual([reset * 1000]);
  });
});

describe("claudeUsageResetAt", () => {
  const future = Math.floor(Date.now() / 1000) + 7200;
  const base = {
    five_hour: { utilization: 10, resets_at: future },
    seven_day: { utilization: 40, resets_at: future },
  };

  it("blocks on the model_scoped window of the session model", () => {
    expect(claudeUsageResetAt({ rate_limits: {
      ...base,
      model_scoped: [{ display_name: "Fable", utilization: 100, resets_at: future }],
    } }, "claude-fable-5-2")).toBe(future * 1000);
  });

  it("ignores model_scoped windows of other models", () => {
    expect(claudeUsageResetAt({ rate_limits: {
      ...base,
      model_scoped: [{ display_name: "Fable", utilization: 100, resets_at: future }],
    } }, "claude-sonnet-5-5")).toBeUndefined();
  });

  it("treats exhausted windows as available while extra usage is enabled", () => {
    expect(claudeUsageResetAt({ rate_limits: {
      ...base,
      five_hour: { utilization: 100, resets_at: future },
      extra_usage: { is_enabled: true },
    } })).toBeUndefined();
    expect(claudeUsageResetAt({ rate_limits: {
      ...base,
      five_hour: { utilization: 100, resets_at: future },
      extra_usage: { is_enabled: false },
    } })).toBe(future * 1000);
  });

  it("skips windows without a utilization reading", () => {
    expect(claudeUsageResetAt({ rate_limits: {
      ...base,
      seven_day_opus: { utilization: null, resets_at: null },
    } }, "claude-opus-5-5")).toBeUndefined();
  });
});
