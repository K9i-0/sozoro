import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { IdleRestart, NO_WORK, QUIET_MS, type BridgeWork } from "./idle-restart.js";

describe("IdleRestart", () => {
  let work: BridgeWork;
  const restart = vi.fn();
  let idleRestart: IdleRestart;

  beforeEach(() => {
    vi.useFakeTimers();
    vi.spyOn(console, "log").mockImplementation(() => {});
    work = { ...NO_WORK };
    restart.mockReset();
    idleRestart = new IdleRestart(() => work, restart);
  });
  afterEach(() => {
    idleRestart.cancel();
    vi.useRealTimers();
    vi.restoreAllMocks();
  });

  it("does nothing until asked", () => {
    vi.advanceTimersByTime(60_000);
    expect(restart).not.toHaveBeenCalled();
    expect(idleRestart.status()).toBeUndefined();
  });

  it.each(Object.keys(NO_WORK) as (keyof BridgeWork)[])(
    "waits while there is work: %s",
    (kind) => {
      work[kind] = 1;
      idleRestart.start();
      vi.advanceTimersByTime(24 * 60 * 60_000);
      expect(restart).not.toHaveBeenCalled();
      expect(idleRestart.status()?.work[kind]).toBe(1);
      work[kind] = 0;
      vi.advanceTimersByTime(QUIET_MS + 2_000);
      expect(restart).toHaveBeenCalledOnce();
      expect(idleRestart.status()).toBeUndefined();
    },
  );

  it("does not take the moment between two turns for the end", () => {
    work.working = 1;
    idleRestart.start();
    for (let i = 0; i < 20; i++) {
      work.working = 0;
      vi.advanceTimersByTime(QUIET_MS - 1_000);
      work.working = 1;
      vi.advanceTimersByTime(2_000);
    }
    expect(restart).not.toHaveBeenCalled();
  });

  it("restarts at the time limit in any case, and only once", () => {
    work.working = 1;
    idleRestart.start(60_000);
    vi.advanceTimersByTime(59_000);
    expect(restart).not.toHaveBeenCalled();
    vi.advanceTimersByTime(60_000);
    expect(restart).toHaveBeenCalledOnce();
  });

  it("can be canceled, and takes a new time limit", () => {
    work.working = 1;
    idleRestart.start(60_000);
    vi.advanceTimersByTime(50_000);
    idleRestart.start(60_000);
    vi.advanceTimersByTime(50_000);
    idleRestart.start();
    expect(idleRestart.status()?.deadline).toBeUndefined();
    vi.advanceTimersByTime(24 * 60 * 60_000);
    expect(idleRestart.cancel()).toBe(true);
    expect(idleRestart.cancel()).toBe(false);
    work.working = 0;
    vi.advanceTimersByTime(60_000);
    expect(restart).not.toHaveBeenCalled();
  });
});
