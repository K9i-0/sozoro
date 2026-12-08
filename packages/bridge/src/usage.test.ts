import type { ExecFileException } from "node:child_process";
import { beforeEach, describe, expect, it, vi } from "vitest";
import {
  fetchAllUsage,
  fetchAntigravityUsage,
  fetchCodexUsage,
  isGlobalCodexRateLimit,
  isUnsupportedUsageSubcommandError,
  mapCodexRateLimits,
  parseAntigravityUsage,
} from "./usage.js";

const fiveHourWindow = {
  usedPercent: 35,
  windowDurationMins: 300,
  resetsAt: 1_800_000_000,
};

const sevenDayWindow = {
  usedPercent: 80,
  windowDurationMins: 10_080,
  resetsAt: 1_800_500_000,
};

describe("mapCodexRateLimits", () => {
  it("maps the usual primary and secondary windows by duration", () => {
    const result = mapCodexRateLimits({
      primary: fiveHourWindow,
      secondary: sevenDayWindow,
    });

    expect(result).toEqual({
      fiveHour: {
        utilization: 35,
        resetsAt: new Date(1_800_000_000 * 1000).toISOString(),
      },
      sevenDay: {
        utilization: 80,
        resetsAt: new Date(1_800_500_000 * 1000).toISOString(),
      },
    });
  });

  it("maps a weekly-only primary window to sevenDay", () => {
    const result = mapCodexRateLimits({
      primary: sevenDayWindow,
      secondary: null,
    });

    expect(result.fiveHour).toBeNull();
    expect(result.sevenDay?.utilization).toBe(80);
  });

  it("does not depend on the upstream window order", () => {
    const result = mapCodexRateLimits({
      primary: sevenDayWindow,
      secondary: fiveHourWindow,
    });

    expect(result.fiveHour?.utilization).toBe(35);
    expect(result.sevenDay?.utilization).toBe(80);
  });
});

describe("isGlobalCodexRateLimit", () => {
  it("accepts the account-wide Codex limit", () => {
    expect(isGlobalCodexRateLimit({ limitId: "codex" })).toBe(true);
  });

  it("accepts legacy rate limits without an identifier", () => {
    expect(isGlobalCodexRateLimit({})).toBe(true);
  });

  it("rejects model-specific Codex limits", () => {
    expect(isGlobalCodexRateLimit({ limitId: "codex_bengalfox" })).toBe(
      false,
    );
  });
});

const {
  initializeMock,
  readMock,
  stopMock,
  claudeUsageMock,
  execFileMock,
} = vi.hoisted(() => ({
  initializeMock: vi.fn(),
  readMock: vi.fn(),
  stopMock: vi.fn(),
  claudeUsageMock: vi.fn(),
  execFileMock: vi.fn(),
}));

vi.mock("node:child_process", () => ({
  execFile: execFileMock,
}));

vi.mock("./claude-usage.js", () => ({
  fetchClaudeUsage: claudeUsageMock,
}));

vi.mock("./codex-process.js", () => ({
  CodexProcess: class {
    initializeOnly = initializeMock;
    readRateLimits = readMock;
    stop = stopMock;
  },
}));

describe("fetchCodexUsage", () => {
  beforeEach(() => {
    vi.resetAllMocks();
    initializeMock.mockResolvedValue(undefined);
    readMock.mockResolvedValue({ rateLimits: { primary: sevenDayWindow } });
    claudeUsageMock.mockResolvedValue(null);
  });

  it("reads fresh account limits on each refresh without a session", async () => {
    expect((await fetchAllUsage())[0].sevenDay?.utilization).toBe(80);
    readMock.mockResolvedValue({
      rateLimits: { primary: { ...sevenDayWindow, usedPercent: 100 } },
    });
    expect((await fetchAllUsage())[0].sevenDay?.utilization).toBe(100);
    expect(readMock).toHaveBeenCalledTimes(2);
    expect(stopMock).toHaveBeenCalledTimes(2);
    expect(initializeMock).toHaveBeenCalledWith(expect.any(String), 10_000);
  });

  it("prefers the account-wide bucket over the legacy view", async () => {
    readMock.mockResolvedValue({
      rateLimits: { limitId: "codex_other", primary: fiveHourWindow },
      rateLimitsByLimitId: {
        codex: { limitId: "codex", primary: sevenDayWindow },
      },
    });
    expect((await fetchCodexUsage()).sevenDay?.utilization).toBe(80);
  });

  it("shares concurrent requests without caching later reads", async () => {
    const first = fetchCodexUsage();
    const second = fetchCodexUsage();
    expect(first).toBe(second);
    await Promise.all([first, second]);
    expect(readMock).toHaveBeenCalledTimes(1);
    await fetchCodexUsage();
    expect(readMock).toHaveBeenCalledTimes(2);
  });

  it("clears old quota on RPC failure and allows retry", async () => {
    await fetchCodexUsage();
    readMock.mockRejectedValueOnce(new Error("Unauthorized"));
    expect(await fetchCodexUsage()).toEqual({
      provider: "codex", fiveHour: null, sevenDay: null,
      error: "Failed to fetch Codex usage: Unauthorized",
    });
    expect(stopMock).toHaveBeenCalledTimes(2);
    expect((await fetchCodexUsage()).sevenDay?.utilization).toBe(80);
  });

  it("stops the connection when initialization fails", async () => {
    initializeMock.mockRejectedValue(new Error("initialize timed out"));
    expect((await fetchCodexUsage()).error).toContain("initialize timed out");
    expect(readMock).not.toHaveBeenCalled();
    expect(stopMock).toHaveBeenCalledOnce();
  });

  it.each([
    { rateLimits: { limitId: "codex_other", primary: sevenDayWindow } },
    { rateLimits: { primary: null, secondary: null } },
    { rateLimits: { primary: { ...sevenDayWindow, resetsAt: null } } },
    { rateLimits: { primary: { ...sevenDayWindow, usedPercent: NaN } } },
    { rateLimits: { primary: { ...sevenDayWindow, windowDurationMins: 60 } } },
  ])("returns an error when no supported account quota is available: %j", async (response) => {
    readMock.mockResolvedValue(response);
    expect(await fetchCodexUsage()).toMatchObject({
      fiveHour: null, sevenDay: null, error: expect.any(String),
    });
    expect(stopMock).toHaveBeenCalledOnce();
  });
});

describe("fetchAllUsage", () => {
  const claudeUsage = {
    provider: "claude",
    fiveHour: { utilization: 42, resetsAt: "2026-11-01T03:00:00.000Z" },
    sevenDay: null,
  };

  beforeEach(() => {
    vi.resetAllMocks();
    initializeMock.mockResolvedValue(undefined);
    readMock.mockResolvedValue({ rateLimits: { primary: sevenDayWindow } });
  });

  it("returns Claude before Codex when both are available", async () => {
    claudeUsageMock.mockResolvedValue(claudeUsage);
    const providers = await fetchAllUsage();
    expect(providers.map((p) => p.provider)).toEqual(["claude", "codex"]);
    expect(providers[0]).toEqual(claudeUsage);
    expect(providers[1].sevenDay?.utilization).toBe(80);
  });

  it("omits Claude when its plan limits do not apply", async () => {
    claudeUsageMock.mockResolvedValue(null);
    expect((await fetchAllUsage()).map((p) => p.provider)).toEqual(["codex"]);
  });

  it("keeps Codex usage when Claude usage fails", async () => {
    claudeUsageMock.mockResolvedValue({
      provider: "claude", fiveHour: null, sevenDay: null,
      error: "Failed to fetch Claude usage: boom",
    });
    const providers = await fetchAllUsage();
    expect(providers[0].error).toContain("boom");
    expect(providers[1].sevenDay?.utilization).toBe(80);
  });

  it("keeps Codex usage even if the Claude adapter rejects", async () => {
    claudeUsageMock.mockRejectedValue(new Error("unexpected"));
    const providers = await fetchAllUsage();
    expect(providers.map((p) => p.provider)).toEqual(["codex"]);
  });
});

describe("parseAntigravityUsage", () => {
  // Shape of `agy -p /usage --output-format json` (agy 1.5.12).
  const report = JSON.stringify({
    status: "SUCCESS",
    response: "Gemini Models\tWeekly Limit Remaining\t100%",
    command: {
      name: "usage",
      data: {
        groups: [
          {
            name: "Gemini Models",
            buckets: [
              {
                id: "gemini-weekly",
                window: "weekly",
                remaining_fraction: 0.75,
                reset_time: "2026-11-26T12:30:14Z",
              },
              {
                id: "gemini-5h",
                window: "5h",
                remaining_fraction: 0.994420051574707,
                reset_time: "2026-11-19T17:30:14Z",
              },
            ],
          },
          {
            name: "Claude and GPT models",
            buckets: [
              { id: "3p-weekly", window: "weekly", remaining_fraction: 1, reset_time: "2026-11-26T14:16:16Z" },
            ],
          },
          { name: "Empty", buckets: [] },
        ],
      },
    },
  });

  it("turns each quota group into its own entry with used percentages", () => {
    const usage = parseAntigravityUsage(report);
    expect(usage).toHaveLength(2);
    expect(usage[0]).toMatchObject({
      provider: "antigravity",
      label: "Gemini Models",
      sevenDay: { utilization: 25, resetsAt: "2026-11-26T12:30:14Z" },
      fiveHour: { resetsAt: "2026-11-19T17:30:14Z" },
    });
    expect(usage[0].fiveHour?.utilization).toBeCloseTo(0.558, 2);
    // A group may lack a window.
    expect(usage[1]).toEqual({
      provider: "antigravity",
      label: "Claude and GPT models",
      fiveHour: null,
      sevenDay: { utilization: 0, resetsAt: "2026-11-26T14:16:16Z" },
    });
  });

  it("returns nothing for a report without groups and rejects non-JSON", () => {
    expect(parseAntigravityUsage('{"status":"SUCCESS"}')).toEqual([]);
    expect(() => parseAntigravityUsage("not json")).toThrow();
  });
});

function makeExecError(
  message: string,
  extra: Partial<ExecFileException> = {},
): ExecFileException {
  return Object.assign(new Error(message), extra);
}

describe("isUnsupportedUsageSubcommandError", () => {
  it.each([
    [
      "unexpected argument from older agy",
      makeExecError("Command failed", { code: 2 }),
      'Error: unexpected argument "usage".\nPrompts are read only from -p/--print.',
    ],
    [
      "unknown command",
      makeExecError("Command failed", { code: 1 }),
      'Error: unknown command "usage" for "agy"',
    ],
    [
      "undefined --json flag",
      makeExecError("Command failed", { code: 2 }),
      "flags provided but not defined: -json",
    ],
    [
      "root usage dump",
      makeExecError("Command failed", { code: 2 }),
      "Usage of agy:\n  --print",
    ],
  ])("returns true for %s", (_label, err, stderr) => {
    expect(isUnsupportedUsageSubcommandError(err, stderr)).toBe(true);
  });

  it("returns false for spawn errors, timeouts, and runtime failures", () => {
    expect(
      isUnsupportedUsageSubcommandError(
        makeExecError("spawn agy ENOENT", { code: "ENOENT" }),
        'Error: unexpected argument "usage".',
      ),
    ).toBe(false);
    expect(
      isUnsupportedUsageSubcommandError(
        makeExecError("Command timed out", { killed: true, signal: "SIGTERM" }),
        'Error: unexpected argument "usage".',
      ),
    ).toBe(false);
    expect(
      isUnsupportedUsageSubcommandError(
        makeExecError("Command failed", { code: 1 }),
        "Error: Authentication required",
      ),
    ).toBe(false);
    expect(
      isUnsupportedUsageSubcommandError(
        makeExecError("Command failed", { code: 1 }),
        "dial tcp: i/o timeout",
      ),
    ).toBe(false);
  });
});

describe("fetchAntigravityUsage", () => {
  const sampleReport = JSON.stringify({
    status: "SUCCESS",
    command: {
      name: "usage",
      data: {
        groups: [
          {
            name: "Gemini Models",
            buckets: [
              {
                id: "gemini-5h",
                window: "5h",
                remaining_fraction: 0.8,
                reset_time: "2026-12-08T12:00:00Z",
              },
              {
                id: "gemini-weekly",
                window: "weekly",
                remaining_fraction: 0.5,
                reset_time: "2026-12-15T00:00:00Z",
              },
            ],
          },
        ],
      },
    },
  });

  beforeEach(() => {
    execFileMock.mockReset();
  });

  it("uses agy usage --json as the primary command and preserves env and timeout", async () => {
    execFileMock.mockImplementation((_bin, _args, _opts, cb) => {
      cb(null, sampleReport, "");
    });

    const result = await fetchAntigravityUsage("/custom/agy");

    expect(result).toHaveLength(1);
    expect(result[0]).toMatchObject({
      provider: "antigravity",
      label: "Gemini Models",
      sevenDay: { utilization: 50, resetsAt: "2026-12-15T00:00:00Z" },
    });
    expect(result[0].fiveHour?.utilization).toBeCloseTo(20, 5);
    expect(execFileMock).toHaveBeenCalledTimes(1);
    expect(execFileMock).toHaveBeenCalledWith(
      "/custom/agy",
      ["usage", "--json"],
      expect.objectContaining({
        timeout: 60_000,
        maxBuffer: 1024 * 1024,
        env: expect.objectContaining({
          AGY_CLI_DISABLE_AUTO_UPDATE: "true",
          BROWSER: "false",
        }),
      }),
      expect.any(Function),
    );
  });

  it("falls back to agy -p /usage --output-format json when usage subcommand is unsupported", async () => {
    execFileMock
      .mockImplementationOnce((_bin, _args, _opts, cb) => {
        cb(
          makeExecError("Command failed: agy usage --json", { code: 2 }),
          "",
          'Error: unexpected argument "usage".\nPrompts are read only from -p/--print, -i/--prompt-interactive, or stdin, so this argument would have been ignored.',
        );
      })
      .mockImplementationOnce((_bin, _args, _opts, cb) => {
        cb(null, sampleReport, "");
      });

    const result = await fetchAntigravityUsage("agy");

    expect(result).toHaveLength(1);
    expect(result[0].label).toBe("Gemini Models");
    expect(execFileMock).toHaveBeenCalledTimes(2);
    expect(execFileMock).toHaveBeenNthCalledWith(
      1,
      "agy",
      ["usage", "--json"],
      expect.objectContaining({
        timeout: 60_000,
        env: expect.objectContaining({
          AGY_CLI_DISABLE_AUTO_UPDATE: "true",
          BROWSER: "false",
        }),
      }),
      expect.any(Function),
    );
    expect(execFileMock).toHaveBeenNthCalledWith(
      2,
      "agy",
      ["-p", "/usage", "--output-format", "json"],
      expect.objectContaining({
        timeout: 60_000,
        env: expect.objectContaining({
          AGY_CLI_DISABLE_AUTO_UPDATE: "true",
          BROWSER: "false",
        }),
      }),
      expect.any(Function),
    );
  });

  it("does not fall back on auth, network, timeout, or ENOENT errors", async () => {
    const authErr = makeExecError("Command failed", { code: 1 });
    execFileMock.mockImplementationOnce((_bin, _args, _opts, cb) => {
      cb(authErr, "", "Not logged in");
    });
    await expect(fetchAntigravityUsage()).rejects.toBe(authErr);
    expect(execFileMock).toHaveBeenCalledTimes(1);

    execFileMock.mockReset();
    const timeoutErr = makeExecError("Timed out", {
      killed: true,
      signal: "SIGTERM",
    });
    execFileMock.mockImplementationOnce((_bin, _args, _opts, cb) => {
      cb(timeoutErr, "", "");
    });
    await expect(fetchAntigravityUsage()).rejects.toBe(timeoutErr);
    expect(execFileMock).toHaveBeenCalledTimes(1);

    execFileMock.mockReset();
    const enoentErr = makeExecError("spawn agy ENOENT", { code: "ENOENT" });
    execFileMock.mockImplementationOnce((_bin, _args, _opts, cb) => {
      cb(enoentErr, "", "");
    });
    await expect(fetchAntigravityUsage()).rejects.toBe(enoentErr);
    expect(execFileMock).toHaveBeenCalledTimes(1);
  });

  it("propagates JSON parse errors without running fallback", async () => {
    execFileMock.mockImplementationOnce((_bin, _args, _opts, cb) => {
      cb(null, "not json", "");
    });

    await expect(fetchAntigravityUsage()).rejects.toThrow();
    expect(execFileMock).toHaveBeenCalledTimes(1);
  });

  it("propagates fallback errors when both primary and fallback fail", async () => {
    const fallbackErr = makeExecError("fallback failed", { code: 1 });
    execFileMock
      .mockImplementationOnce((_bin, _args, _opts, cb) => {
        cb(
          makeExecError("Command failed", { code: 2 }),
          "",
          'Error: unexpected argument "usage".',
        );
      })
      .mockImplementationOnce((_bin, _args, _opts, cb) => {
        cb(fallbackErr, "", "Authentication required");
      });

    await expect(fetchAntigravityUsage()).rejects.toBe(fallbackErr);
    expect(execFileMock).toHaveBeenCalledTimes(2);
  });
});
