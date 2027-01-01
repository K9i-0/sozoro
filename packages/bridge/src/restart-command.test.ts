import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { NO_WORK } from "./idle-restart.js";
import { runRestartCommand } from "./restart-command.js";

const { admin } = vi.hoisted(() => ({ admin: vi.fn() }));
vi.mock("./qr-command.js", () => ({ callLocalAdmin: admin }));

describe("restart command", () => {
  const log = vi.spyOn(console, "log");
  const error = vi.spyOn(console, "error");
  beforeEach(() => {
    admin.mockReset();
    log.mockReset().mockImplementation(() => {});
    error.mockReset().mockImplementation(() => {});
  });
  afterEach(() => vi.clearAllMocks());
  const posts = () => admin.mock.calls.filter(([, method]) => method === "POST");

  it("restarts at once without options", async () => {
    admin.mockResolvedValue({ status: 202, body: { restarting: true } });
    expect(await runRestartCommand(8765, {})).toBe(0);
    expect(admin.mock.calls).toEqual([[8765, "POST", "/admin/restart", undefined]]);
  });

  it("waits for a quiet moment and says what is running", async () => {
    const pending = { requestedAt: 1, deadline: 2, work: { ...NO_WORK, working: 2, terminals: 1 } };
    admin.mockImplementation(async (_port, method) =>
      method === "GET"
        ? { status: 200, body: { pending: null } }
        : { status: 202, body: { pending } });
    expect(await runRestartCommand(8765, { whenIdle: true, maxWait: "60" })).toBe(0);
    expect(posts()).toEqual([
      [8765, "POST", "/admin/restart", { whenIdle: true, maxWaitMinutes: 60 }],
    ]);
    const text = log.mock.calls.join("\n");
    expect(text).toContain("2 agents are working");
    expect(text).toContain("1 terminal is open");
    expect(text).toContain("At the latest");
  });

  it("never restarts a Bridge at once that cannot wait", async () => {
    admin.mockResolvedValue({ status: 404, body: {} });
    expect(await runRestartCommand(8765, { whenIdle: true })).toBe(1);
    expect(posts()).toEqual([]);
  });

  it.each([
    { maxWait: "60" },
    { whenIdle: true, maxWait: "" },
    { whenIdle: true, maxWait: "soon" },
    { whenIdle: true, maxWait: "-1" },
  ])("rejects %j", async (options) => {
    expect(await runRestartCommand(8765, options)).toBe(1);
    expect(admin).not.toHaveBeenCalled();
  });

  it("explains why nothing happens", async () => {
    admin.mockRejectedValue(new Error("refused"));
    expect(await runRestartCommand(8765, {})).toBe(1);
    expect(error.mock.calls.join()).toContain("No Bridge answers on port 8765");
    admin.mockResolvedValue({ status: 409, body: { error: "not_supervised" } });
    expect(await runRestartCommand(8765, {})).toBe(1);
    expect(error.mock.calls.join()).toContain("Nothing would start this Bridge again");
  });
});
