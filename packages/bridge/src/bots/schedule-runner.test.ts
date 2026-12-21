import { existsSync, mkdtempSync, readFileSync, rmSync, statSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, describe, expect, it, vi } from "vitest";
import { BotError, type BotRecord, type BotSchedule, type BotWatch, type ScheduleSpec } from "./protocol.js";
import {
  dryRunScheduleScript,
  migrateWatchToSchedule,
  removeScheduleFiles,
  scheduleFolder,
  ScheduleRunner,
  verifySavedScript,
  writeScheduleFiles,
} from "./schedule-runner.js";

const cleanups: (() => void)[] = [];
afterEach(() => {
  for (const fn of cleanups.splice(0)) fn();
});

function tempFolder() {
  const dir = mkdtempSync(join(tmpdir(), "sozoro-schedule-test-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  return dir;
}

const start = Date.UTC(2026, 11, 12, 9, 0);
const period = 300_000;

function makeSchedule(
  botFolder: string,
  overrides: {
    timing?: ScheduleSpec["timing"];
    run?: ScheduleSpec["run"];
    id?: string;
    projectId?: string;
  } = {},
) {
  const schedule: BotSchedule = {
    id: overrides.id ?? "11111111-1111-4111-8111-111111111111",
    version: 1,
    state: "active",
    nextAt: start,
    roots: overrides.projectId ? ["/work"] : undefined,
    spec: {
      name: "Check",
      ...(overrides.projectId ? { projectId: overrides.projectId } : {}),
      timeZone: "UTC",
      timing: overrides.timing ?? { kind: "interval", everyMinutes: 5, startAt: start },
      run: overrides.run ?? { kind: "script", runtime: "bash", script: "echo ok\n", trigger: "on_alert" },
    },
  };
  writeScheduleFiles(botFolder, schedule);
  const bot = { id: "22222222-2222-4222-8222-222222222222", schedules: [schedule], watches: [] } as unknown as BotRecord;
  const execScript = vi.fn(async () => ({ stdout: "ALERT\n", stderr: "", durationMs: 5 }));
  const report = vi.fn(() => true);
  const notifyFailure = vi.fn();
  const changed = vi.fn();
  const runner = new ScheduleRunner({
    current: (b, s) => b.schedules.includes(s) && s.state === "active" ? botFolder : undefined,
    botFolder: () => botFolder,
    changed,
    report,
    notifyFailure,
  }, execScript);
  return {
    bot,
    schedule,
    execScript,
    report,
    notifyFailure,
    changed,
    tick: (n: number) => runner.tick(bot, schedule, start + n * period),
    tickAt: (ms: number) => runner.tick(bot, schedule, ms),
  };
}

describe("schedule skill-folder storage and tamper detection", () => {
  it("writes schedule.json, script file, and PROMPT.md with 0o600 permissions and cleans stale files on update/remove", () => {
    const dir = tempFolder();
    const { schedule } = makeSchedule(dir, {
      run: { kind: "script", runtime: "bash", script: "echo hi\n", prompt: "Summarize", trigger: "always" },
    });
    const folder = scheduleFolder(dir, schedule.id);
    expect(existsSync(join(folder, "schedule.json"))).toBe(true);
    expect(existsSync(join(folder, "run.sh"))).toBe(true);
    expect(existsSync(join(folder, "PROMPT.md"))).toBe(true);
    expect(statSync(join(folder, "run.sh")).mode & 0o777).toBe(0o600);
    expect(verifySavedScript(dir, schedule)).toBe(join(folder, "run.sh"));

    // Switch runtime to python3 and remove prompt
    schedule.spec.run = { kind: "script", runtime: "python3", script: "print('py')\n", trigger: "on_output" };
    writeScheduleFiles(dir, schedule);
    expect(existsSync(join(folder, "run.sh"))).toBe(false);
    expect(existsSync(join(folder, "PROMPT.md"))).toBe(false);
    expect(existsSync(join(folder, "run.py"))).toBe(true);
    expect(verifySavedScript(dir, schedule)).toBe(join(folder, "run.py"));

    // Switch to prompt-only
    schedule.spec.run = { kind: "prompt", prompt: "Daily digest" };
    writeScheduleFiles(dir, schedule);
    expect(existsSync(join(folder, "run.py"))).toBe(false);
    expect(schedule.scriptHash).toBeUndefined();
    expect(readFileSync(join(folder, "PROMPT.md"), "utf8")).toBe("Daily digest");

    removeScheduleFiles(dir, schedule.id);
    expect(existsSync(folder)).toBe(false);
  });

  it("refuses execution with script_tampered when disk content or symlink does not match scriptHash", async () => {
    const dir = tempFolder();
    const { schedule, execScript, tick } = makeSchedule(dir, {
      run: { kind: "script", runtime: "bash", script: "echo safe\n", trigger: "always" },
    });
    const scriptPath = join(scheduleFolder(dir, schedule.id), "run.sh");
    writeFileSync(scriptPath, "echo hacked\n");
    await tick(0);
    expect(execScript).not.toHaveBeenCalled();
    expect(schedule.error).toBe("script_tampered");
    expect(schedule.consecutiveFailures).toBe(1);

    // Symlink replacement also rejected
    const outside = join(dir, "outside.sh");
    writeFileSync(outside, "echo safe\n");
    rmSync(scriptPath);
    symlinkSync(outside, scriptPath);
    expect(() => verifySavedScript(dir, schedule)).toThrow("script_tampered");
  });
});

describe("schedule triggers, deferral, and failure notifications", () => {
  it("supports always trigger on every successful run including empty output", async () => {
    const dir = tempFolder();
    const { tick, execScript, report } = makeSchedule(dir, {
      run: { kind: "script", runtime: "bash", script: "true", trigger: "always" },
    });
    execScript.mockResolvedValue({ stdout: "", stderr: "", durationMs: 2 });
    await tick(0);
    await tick(1);
    expect(report).toHaveBeenCalledTimes(2);
  });

  it("supports on_change baseline without initial noise and ignores failures for baseline", async () => {
    const dir = tempFolder();
    const { tick, execScript, schedule, report } = makeSchedule(dir, {
      run: { kind: "script", runtime: "bash", script: "echo v1", trigger: "on_change" },
    });
    execScript.mockRejectedValueOnce(new BotError("auth_required"));
    await tick(0);
    expect(schedule.error).toBe("auth_required");
    expect(schedule.lastValue).toBeUndefined();

    execScript.mockResolvedValueOnce({ stdout: "v1\r\n", stderr: "", durationMs: 3 });
    await tick(1);
    expect(report).not.toHaveBeenCalled(); // baseline
    expect(schedule.consecutiveFailures).toBe(0);

    execScript.mockResolvedValueOnce({ stdout: "  v1 \n", stderr: "", durationMs: 3 });
    await tick(2);
    expect(report).not.toHaveBeenCalled(); // normalized identical

    execScript.mockResolvedValueOnce({ stdout: "v2\n", stderr: "", durationMs: 3 });
    await tick(3);
    expect(report).toHaveBeenCalledTimes(1);
    expect(report.mock.calls[0][2]).toBe("v2");
  });

  it("supports on_output reporting every non-empty stdout and staying quiet on empty", async () => {
    const dir = tempFolder();
    const { tick, execScript, report } = makeSchedule(dir, {
      run: { kind: "script", runtime: "bash", script: "echo x", trigger: "on_output" },
    });
    execScript.mockResolvedValueOnce({ stdout: "   \n", stderr: "", durationMs: 1 });
    await tick(0);
    expect(report).not.toHaveBeenCalled();

    execScript.mockResolvedValueOnce({ stdout: "item 1", stderr: "", durationMs: 1 });
    await tick(1);
    execScript.mockResolvedValueOnce({ stdout: "item 1", stderr: "", durationMs: 1 });
    await tick(2);
    expect(report).toHaveBeenCalledTimes(2);
  });

  it("supports on_alert edge-triggering, staying quiet while alerting, recovering on empty, and alerting again", async () => {
    const dir = tempFolder();
    const { tick, execScript, report, schedule } = makeSchedule(dir, {
      run: { kind: "script", runtime: "bash", script: "echo alert", trigger: "on_alert" },
    });
    execScript.mockResolvedValueOnce({ stdout: "DISK LOW", stderr: "", durationMs: 1 });
    await tick(0);
    expect(report).toHaveBeenCalledTimes(1);
    expect(schedule.lastValue).toBe("alert");

    // Still non-empty -> stays quiet
    execScript.mockResolvedValueOnce({ stdout: "DISK STILL LOW", stderr: "", durationMs: 1 });
    await tick(1);
    expect(report).toHaveBeenCalledTimes(1);

    // Empty output -> recovers quietly
    execScript.mockResolvedValueOnce({ stdout: "   ", stderr: "", durationMs: 1 });
    await tick(2);
    expect(report).toHaveBeenCalledTimes(1);
    expect(schedule.lastValue).toBe("ok");

    // Next non-empty -> alerts again!
    execScript.mockResolvedValueOnce({ stdout: "DISK LOW AGAIN", stderr: "", durationMs: 1 });
    await tick(3);
    expect(report).toHaveBeenCalledTimes(2);
    expect(report.mock.calls[1][2]).toBe("DISK LOW AGAIN");
  });

  it("defers reports during usage limits, preserves firstChange + latest across recovery, and delivers once limit lifts", async () => {
    const dir = tempFolder();
    const { tick, tickAt, execScript, report, bot, schedule } = makeSchedule(dir, {
      run: { kind: "script", runtime: "bash", script: "echo alert", trigger: "on_alert" },
    });
    bot.limitedUntil = start + 2 * period;
    execScript.mockResolvedValueOnce({ stdout: "ALERT 1", stderr: "", durationMs: 1 });
    await tick(0);
    expect(report).not.toHaveBeenCalled();

    execScript.mockResolvedValueOnce({ stdout: "", stderr: "", durationMs: 1 });
    await tick(1);
    expect(report).not.toHaveBeenCalled();

    // Limit lifts before tick(2) -> delivers deferred report immediately!
    await tickAt(start + 2 * period - 1000);
    expect(report).not.toHaveBeenCalled();
    execScript.mockResolvedValueOnce({ stdout: "", stderr: "", durationMs: 1 });
    await tick(2);
    expect(report).toHaveBeenCalledOnce();
    expect(report.mock.calls[0][2]).toBe(JSON.stringify({ firstChange: "ALERT 1", latest: "" }));
    expect(schedule.pending).toBeUndefined();
  });

  it("notifies chat immediately on once failure, and notifies recurring once at 3 consecutive failures then resets on success", async () => {
    const dir = tempFolder();
    const onceFixture = makeSchedule(dir, {
      id: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
      timing: { kind: "once", at: start },
      run: { kind: "script", runtime: "bash", script: "exit 1", trigger: "always" },
    });
    onceFixture.execScript.mockRejectedValueOnce(new BotError("script_failed"));
    await onceFixture.tick(0);
    expect(onceFixture.schedule.state).toBe("done");
    expect(onceFixture.notifyFailure).toHaveBeenCalledOnce();

    const recurring = makeSchedule(dir, {
      id: "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb",
      run: { kind: "script", runtime: "bash", script: "exit 1", trigger: "always" },
    });
    recurring.execScript.mockRejectedValue(new BotError("timeout"));
    await recurring.tick(0);
    await recurring.tick(1);
    expect(recurring.schedule.consecutiveFailures).toBe(2);
    expect(recurring.notifyFailure).not.toHaveBeenCalled();

    await recurring.tick(2);
    expect(recurring.schedule.consecutiveFailures).toBe(3);
    expect(recurring.notifyFailure).toHaveBeenCalledTimes(1);

    // 4th failure suppressed until a successful run resets consecutiveFailures
    await recurring.tick(3);
    expect(recurring.schedule.consecutiveFailures).toBe(4);
    expect(recurring.notifyFailure).toHaveBeenCalledTimes(1);

    // Recovery resets counter and failureNotified
    recurring.execScript.mockResolvedValueOnce({ stdout: "recovered", stderr: "", durationMs: 2 });
    await recurring.tick(4);
    expect(recurring.schedule.consecutiveFailures).toBe(0);
    expect(recurring.schedule.error).toBeUndefined();

    // 3 more failures notify again once
    await recurring.tick(5);
    await recurring.tick(6);
    expect(recurring.notifyFailure).toHaveBeenCalledTimes(1);
    await recurring.tick(7);
    expect(recurring.notifyFailure).toHaveBeenCalledTimes(2);
  });

  it("executes real bash and node scripts in dryRunScheduleScript with shell=false and captures errors", async () => {
    const dir = tempFolder();
    const okBash = await dryRunScheduleScript({
      run: { kind: "script", runtime: "bash", script: "printf 'hello world\\n'", trigger: "always" },
      cwd: dir,
    });
    expect(okBash).toMatchObject({ ok: true, exitCode: 0, stdout: "hello world\n", stderr: "" });

    const okNode = await dryRunScheduleScript({
      run: { kind: "script", runtime: "node", script: "console.log(JSON.stringify({ n: 42 }));", trigger: "always" },
      cwd: dir,
    });
    expect(okNode).toMatchObject({ ok: true, exitCode: 0, stdout: "{\"n\":42}\n" });

    const failing = await dryRunScheduleScript({
      run: { kind: "script", runtime: "bash", script: "echo err >&2; exit 7", trigger: "always" },
      cwd: dir,
    });
    expect(failing).toMatchObject({ ok: false, exitCode: 7, stderr: "err\n", error: "script_failed" });
  });

  it("migrates all 6 legacy watch types cleanly to bash schedules", () => {
    const checks = ["issues", "pulls", "checks", "disk", "worktrees", "codexVersion"] as const;
    for (const check of checks) {
      for (const mode of ["once", "condition", "change"] as const) {
        const watch: BotWatch = {
          id: "w-" + check + "-" + mode,
          version: 2,
          state: "active",
          roots: ["/work"],
          nextAt: start,
          lastValue: mode === "condition" ? "true" : "abc",
          spec: {
            name: "Legacy " + check,
            projectId: "proj",
            check,
            mode,
            at: start,
            timeZone: "Asia/Tokyo",
            intervalMinutes: 15,
            ...(check === "disk" ? { thresholdGB: 20 } : {}),
          },
        };
        const migrated = migrateWatchToSchedule(watch);
        expect(migrated.id).toBe(watch.id);
        expect(migrated.version).toBe(2);
        expect(migrated.spec.projectId).toBe("proj");
        expect(migrated.spec.timeZone).toBe("Asia/Tokyo");
        expect(migrated.spec.timing.kind).toBe(mode === "once" ? "once" : "interval");
        expect(migrated.spec.run.kind).toBe("script");
        if (migrated.spec.run.kind === "script") {
          expect(migrated.spec.run.runtime).toBe("bash");
          expect(migrated.spec.run.trigger).toBe(mode === "once" ? "always" : mode === "condition" ? "on_alert" : "on_change");
          expect(migrated.spec.run.script.length).toBeGreaterThan(10);
        }
        expect(migrated.lastValue).toBe(mode === "condition" ? "alert" : undefined);
      }
    }
  });

  it("invokes notifyPaused when host.current returns undefined during tick", async () => {
    const dir = tempFolder();
    const notifyPaused = vi.fn();
    const changed = vi.fn();
    const schedule: BotSchedule = {
      id: "cccccccc-cccc-4ccc-8ccc-cccccccccccc",
      version: 1,
      state: "active",
      nextAt: start,
      roots: [dir],
      spec: {
        name: "Scoped job",
        projectId: "proj",
        timeZone: "UTC",
        timing: { kind: "interval", everyMinutes: 5, startAt: start },
        run: { kind: "prompt", prompt: "check" },
      },
    };
    const bot = { id: "dddddddd-dddd-4ddd-8ddd-dddddddddddd", schedules: [schedule], watches: [] } as unknown as BotRecord;
    const runner = new ScheduleRunner({
      current: () => undefined,
      botFolder: () => dir,
      changed,
      report: () => true,
      notifyFailure: vi.fn(),
      notifyPaused,
    });
    await runner.tick(bot, schedule, start);
    expect(schedule.state).toBe("paused");
    expect(schedule.version).toBe(2);
    expect(schedule.error).toBe("scope_changed");
    expect(notifyPaused).toHaveBeenCalledOnce();
    expect(notifyPaused).toHaveBeenCalledWith(bot, schedule);
    expect(changed).not.toHaveBeenCalled();
  });
});
