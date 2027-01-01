import { execFile } from "node:child_process";
import { createHash, randomUUID } from "node:crypto";
import { existsSync, lstatSync, mkdirSync, mkdtempSync, readFileSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { promisify } from "node:util";
import {
  BotError,
  requireBot,
  type BotRecord,
  type BotSchedule,
  type BotScheduleView,
  type BotWatch,
  type ScheduleDryRunResult,
  type ScheduleRun,
  type ScheduleRuntime,
  type ScheduleSpec,
} from "./protocol.js";
import { computeNextAt } from "./schedule-time.js";

function atomicWrite(path: string, data: string | Buffer): void {
  const tmp = path + "." + randomUUID() + ".tmp";
  try {
    writeFileSync(tmp, data, { mode: 0o600, flag: "wx", flush: true });
    renameSync(tmp, path);
  } finally {
    rmSync(tmp, { force: true });
  }
}

const execute = promisify(execFile);

export const DEFAULT_SCHEDULE_TIMEOUT_SEC = 60;
export const SCHEDULE_MAX_BUFFER = 64 * 1024;
export const SCHEDULE_BOT_OUTPUT_LIMIT = 4_000;
export const SCHEDULE_PREVIEW_LIMIT = 500;
export const SCHEDULE_DRY_RUN_OUTPUT_LIMIT = 16_000;

const SAFE_ID_RE = /^[A-Za-z0-9_-]{1,128}$/;
const SCRIPT_FILES: Record<ScheduleRuntime, string> = {
  bash: "run.sh",
  node: "run.mjs",
  python3: "run.py",
};
const ALL_SCRIPT_FILES = Object.values(SCRIPT_FILES);

export function scriptFileName(runtime: ScheduleRuntime): string {
  return SCRIPT_FILES[runtime];
}

export function sha256Hex(content: string | Buffer): string {
  return createHash("sha256").update(content).digest("hex");
}

export function normalizeScheduleOutput(raw: string): string {
  return raw.replace(/\r\n/g, "\n").trim();
}

function assertNotSymlink(path: string): void {
  if (existsSync(path)) {
    requireBot(!lstatSync(path).isSymbolicLink(), "invalid_store");
  }
}

export function scheduleFolder(botFolder: string, scheduleId: string, create = false): string {
  requireBot(SAFE_ID_RE.test(scheduleId), "invalid_id");
  const schedulesRoot = join(botFolder, "schedules");
  assertNotSymlink(schedulesRoot);
  if (create) {
    mkdirSync(schedulesRoot, { recursive: true, mode: 0o700 });
    assertNotSymlink(schedulesRoot);
  }
  const folder = join(schedulesRoot, scheduleId);
  assertNotSymlink(folder);
  if (create) {
    mkdirSync(folder, { recursive: true, mode: 0o700 });
    assertNotSymlink(folder);
  }
  return folder;
}

export function writeScheduleFiles(botFolder: string, schedule: BotSchedule): string | undefined {
  const folder = scheduleFolder(botFolder, schedule.id, true);
  atomicWrite(join(folder, "schedule.json"), JSON.stringify({
    id: schedule.id,
    version: schedule.version,
    spec: schedule.spec,
  }, null, 2));

  const promptFile = join(folder, "PROMPT.md");
  if (schedule.spec.run.kind === "script") {
    const activeFile = scriptFileName(schedule.spec.run.runtime);
    for (const candidate of ALL_SCRIPT_FILES) {
      if (candidate !== activeFile) rmSync(join(folder, candidate), { force: true });
    }
    const scriptPath = join(folder, activeFile);
    assertNotSymlink(scriptPath);
    atomicWrite(scriptPath, schedule.spec.run.script);
    const hash = sha256Hex(Buffer.from(schedule.spec.run.script, "utf8"));
    schedule.scriptHash = hash;
    if (schedule.spec.run.prompt?.trim()) {
      assertNotSymlink(promptFile);
      atomicWrite(promptFile, schedule.spec.run.prompt);
    } else {
      rmSync(promptFile, { force: true });
    }
    return hash;
  }

  for (const candidate of ALL_SCRIPT_FILES) {
    rmSync(join(folder, candidate), { force: true });
  }
  delete schedule.scriptHash;
  assertNotSymlink(promptFile);
  atomicWrite(promptFile, schedule.spec.run.prompt);
  return undefined;
}

export function removeScheduleFiles(botFolder: string, scheduleId: string): void {
  if (!SAFE_ID_RE.test(scheduleId)) return;
  const folder = join(botFolder, "schedules", scheduleId);
  rmSync(folder, { recursive: true, force: true });
}

export function verifySavedScript(botFolder: string, schedule: BotSchedule): string {
  requireBot(schedule.spec.run.kind === "script", "invalid_schedule");
  requireBot(typeof schedule.scriptHash === "string" && schedule.scriptHash.length === 64, "script_tampered");
  const folder = scheduleFolder(botFolder, schedule.id, false);
  const scriptPath = join(folder, scriptFileName(schedule.spec.run.runtime));
  let stat;
  try {
    stat = lstatSync(scriptPath);
  } catch {
    throw new BotError("script_tampered");
  }
  requireBot(stat.isFile() && !stat.isSymbolicLink(), "script_tampered");
  const bytes = readFileSync(scriptPath);
  requireBot(sha256Hex(bytes) === schedule.scriptHash, "script_tampered");
  return scriptPath;
}

export interface ScriptExecutionParams {
  runtime: ScheduleRuntime;
  scriptPath: string;
  cwd: string;
  timeoutSec?: number;
}

export interface ScriptExecutionResult {
  stdout: string;
  stderr: string;
  durationMs: number;
}

function mapExecError(error: unknown): { code: string; exitCode: number | null; stdout: string; stderr: string; truncated: boolean } {
  const err = error as NodeJS.ErrnoException & {
    killed?: boolean;
    signal?: string | null;
    stdout?: string | Buffer;
    stderr?: string | Buffer;
    code?: string | number;
  };
  const stdout = typeof err.stdout === "string" ? err.stdout : Buffer.isBuffer(err.stdout) ? err.stdout.toString("utf8") : "";
  const stderr = typeof err.stderr === "string" ? err.stderr : Buffer.isBuffer(err.stderr) ? err.stderr.toString("utf8") : "";
  const exitCode = typeof err.code === "number" ? err.code : null;
  let truncated = false;
  let code = "script_failed";
  if (error instanceof BotError) {
    code = error.message;
  } else if (err.code === "ERR_CHILD_PROCESS_STDIO_MAXBUFFER") {
    code = "output_limit";
    truncated = true;
  } else if (err.killed || err.signal === "SIGTERM" || err.signal === "SIGKILL") {
    code = "timeout";
  } else if (err.code === "ENOENT") {
    code = "command_missing";
  } else if (/auth|sign in|log in|401|403/i.test(stderr)) {
    code = "auth_required";
  }
  return { code, exitCode, stdout, stderr, truncated };
}

function scriptEnv(): NodeJS.ProcessEnv {
  return {
    ...process.env,
    GH_PROMPT_DISABLED: "1",
    GIT_TERMINAL_PROMPT: "0",
    GH_PAGER: "",
    LC_ALL: "C",
  };
}

export async function runScheduleScript(params: ScriptExecutionParams): Promise<ScriptExecutionResult> {
  const timeoutMs = (params.timeoutSec ?? DEFAULT_SCHEDULE_TIMEOUT_SEC) * 1000;
  const startedAt = Date.now();
  try {
    const { stdout, stderr } = await execute(params.runtime, [params.scriptPath], {
      cwd: params.cwd,
      shell: false,
      timeout: timeoutMs,
      maxBuffer: SCHEDULE_MAX_BUFFER,
      env: scriptEnv(),
    });
    return {
      stdout: String(stdout ?? ""),
      stderr: String(stderr ?? ""),
      durationMs: Math.max(0, Date.now() - startedAt),
    };
  } catch (error) {
    const mapped = mapExecError(error);
    throw new BotError(mapped.code);
  }
}

export async function dryRunScheduleScript(params: {
  run: Extract<ScheduleRun, { kind: "script" }>;
  cwd?: string;
  saved?: { botFolder: string; schedule: BotSchedule };
}): Promise<ScheduleDryRunResult> {
  const startedAt = Date.now();
  let tempDir: string | undefined;
  try {
    let scriptPath: string;
    let effectiveCwd: string;
    if (params.saved) {
      scriptPath = verifySavedScript(params.saved.botFolder, params.saved.schedule);
      effectiveCwd = params.cwd ?? scheduleFolder(params.saved.botFolder, params.saved.schedule.id, false);
    } else {
      tempDir = mkdtempSync(join(tmpdir(), "sozoro-schedule-dryrun-"));
      scriptPath = join(tempDir, scriptFileName(params.run.runtime));
      atomicWrite(scriptPath, params.run.script);
      effectiveCwd = params.cwd ?? tempDir;
    }
    const timeoutMs = (params.run.timeoutSec ?? DEFAULT_SCHEDULE_TIMEOUT_SEC) * 1000;
    const { stdout, stderr } = await execute(params.run.runtime, [scriptPath], {
      cwd: effectiveCwd,
      shell: false,
      timeout: timeoutMs,
      maxBuffer: SCHEDULE_MAX_BUFFER,
      env: scriptEnv(),
    });
    const outStr = String(stdout ?? "");
    const errStr = String(stderr ?? "");
    const truncated = outStr.length > SCHEDULE_DRY_RUN_OUTPUT_LIMIT || errStr.length > SCHEDULE_DRY_RUN_OUTPUT_LIMIT;
    return {
      ok: true,
      exitCode: 0,
      stdout: outStr.slice(0, SCHEDULE_DRY_RUN_OUTPUT_LIMIT),
      stderr: errStr.slice(0, SCHEDULE_DRY_RUN_OUTPUT_LIMIT),
      durationMs: Math.max(0, Date.now() - startedAt),
      ...(truncated ? { truncated: true } : {}),
    };
  } catch (error) {
    const mapped = mapExecError(error);
    const truncated = mapped.truncated ||
      mapped.stdout.length > SCHEDULE_DRY_RUN_OUTPUT_LIMIT ||
      mapped.stderr.length > SCHEDULE_DRY_RUN_OUTPUT_LIMIT;
    return {
      ok: false,
      exitCode: mapped.exitCode,
      stdout: mapped.stdout.slice(0, SCHEDULE_DRY_RUN_OUTPUT_LIMIT),
      stderr: mapped.stderr.slice(0, SCHEDULE_DRY_RUN_OUTPUT_LIMIT),
      durationMs: Math.max(0, Date.now() - startedAt),
      error: mapped.code,
      ...(truncated ? { truncated: true } : {}),
    };
  } finally {
    if (tempDir) rmSync(tempDir, { recursive: true, force: true });
  }
}

export function recordScheduleOutput(schedule: BotSchedule, rawStdout: string, now: number): boolean {
  requireBot(schedule.spec.run.kind === "script", "invalid_schedule");
  const normalized = normalizeScheduleOutput(rawStdout);
  const outputForBot = normalized.slice(0, SCHEDULE_BOT_OUTPUT_LIMIT);
  const isOnce = schedule.spec.timing.kind === "once";
  const { trigger } = schedule.spec.run;

  let triggered = false;
  switch (trigger) {
    case "always":
      triggered = true;
      break;
    case "on_change": {
      const hash = sha256Hex(normalized);
      triggered = isOnce || (schedule.lastValue !== undefined && hash !== schedule.lastValue);
      schedule.lastValue = hash;
      break;
    }
    case "on_output":
      triggered = normalized.length > 0;
      break;
    case "on_alert": {
      const alerted = normalized.length > 0;
      triggered = alerted && schedule.lastValue !== "alert";
      schedule.lastValue = alerted ? "alert" : "ok";
      break;
    }
  }

  schedule.lastSuccess = now;
  schedule.consecutiveFailures = 0;
  delete schedule.failureNotified;
  delete schedule.error;
  schedule.lastOutputPreview = normalized.slice(0, SCHEDULE_PREVIEW_LIMIT);

  if (schedule.pending !== undefined) {
    schedule.latest = outputForBot;
  } else if (triggered) {
    schedule.pending = outputForBot;
  }
  return triggered;
}

export function scheduleView(schedule: BotSchedule): BotScheduleView {
  return {
    id: schedule.id,
    version: schedule.version,
    spec: schedule.spec,
    roots: schedule.roots ?? [],
    nextAt: schedule.nextAt,
    state: schedule.state,
    ...(schedule.lastRun !== undefined ? { lastRun: schedule.lastRun } : {}),
    ...(schedule.lastSuccess !== undefined ? { lastSuccess: schedule.lastSuccess } : {}),
    ...(schedule.consecutiveFailures !== undefined ? { consecutiveFailures: schedule.consecutiveFailures } : {}),
    pending: schedule.pending !== undefined,
    ...(schedule.error !== undefined ? { error: schedule.error } : {}),
    ...(schedule.pauseDetail !== undefined ? { pauseDetail: schedule.pauseDetail } : {}),
    ...(schedule.lastOutputPreview !== undefined ? { lastOutputPreview: schedule.lastOutputPreview } : {}),
  };
}

export function recordScheduleFailure(
  schedule: BotSchedule,
  errorCode: string,
): boolean {
  schedule.error = errorCode;
  schedule.consecutiveFailures = (schedule.consecutiveFailures ?? 0) + 1;
  if (schedule.spec.timing.kind === "once") {
    schedule.state = "done";
    delete schedule.pending;
    delete schedule.latest;
    return true;
  }
  if (schedule.consecutiveFailures >= 3 && !schedule.failureNotified) {
    schedule.failureNotified = true;
    return true;
  }
  return false;
}

export function migrateWatchToSchedule(watch: BotWatch): BotSchedule {
  const { spec } = watch;
  const trigger: "always" | "on_change" | "on_alert" =
    spec.mode === "once" ? "always" : spec.mode === "condition" ? "on_alert" : "on_change";
  const timing: ScheduleSpec["timing"] =
    spec.mode === "once"
      ? { kind: "once", at: spec.at }
      : { kind: "interval", everyMinutes: spec.intervalMinutes, startAt: spec.at };

  let script: string;
  switch (spec.check) {
    case "issues":
      script = spec.mode === "condition"
        ? `set -euo pipefail\ngh issue list --limit 30 --json number,title,updatedAt --jq 'if length > 0 then sort_by(.number) else empty end'\n`
        : spec.mode === "change"
          ? `set -euo pipefail\ngh issue list --limit 30 --json number,title,updatedAt --jq 'sort_by(.number)'\n`
          : `set -euo pipefail\ngh issue list --limit 30 --json number,title,updatedAt\n`;
      break;
    case "pulls":
      script = spec.mode === "condition"
        ? `set -euo pipefail\ngh pr list --limit 30 --json number,title,updatedAt --jq 'if length > 0 then sort_by(.number) else empty end'\n`
        : spec.mode === "change"
          ? `set -euo pipefail\ngh pr list --limit 30 --json number,title,updatedAt --jq 'sort_by(.number)'\n`
          : `set -euo pipefail\ngh pr list --limit 30 --json number,title,updatedAt\n`;
      break;
    case "checks":
      script = spec.mode === "condition"
        ? `set -euo pipefail\ngh run list --limit 20 --json databaseId,workflowName,status,conclusion --jq '[.[] | select(.conclusion == "failure")] | if length > 0 then sort_by(.databaseId) else empty end'\n`
        : spec.mode === "change"
          ? `set -euo pipefail\ngh run list --limit 20 --json databaseId,workflowName,status,conclusion --jq 'sort_by(.databaseId)'\n`
          : `set -euo pipefail\ngh run list --limit 20 --json databaseId,workflowName,status,conclusion\n`;
      break;
    case "disk": {
      const threshold = spec.thresholdGB ?? 10;
      script = spec.mode === "condition"
        ? `set -euo pipefail\navail_kb=$(df -Pk . | awk 'NR==2 {print $4}')\nawk -v kb="$avail_kb" -v thresh=${threshold} 'BEGIN { gib = kb / 1048576; if (gib < thresh) printf "%.2f GiB free (threshold: %d GiB)\\n", gib, thresh }'\n`
        : `set -euo pipefail\ndf -Pk . | awk 'NR==2 { printf "%.2f GiB free\\n", $4 / 1048576 }'\n`;
      break;
    }
    case "worktrees":
      script = spec.mode === "condition"
        ? `set -euo pipefail\nout=$(git worktree list --porcelain | grep -E '^(worktree|branch) ' || true)\ncount=$(printf '%s\\n' "$out" | grep -c '^worktree ' || true)\nif [ "$count" -gt 1 ]; then printf '%s\\n' "$out"; fi\n`
        : `set -euo pipefail\ngit worktree list --porcelain | grep -E '^(worktree|branch) '\n`;
      break;
    case "codexVersion":
      script = `set -euo pipefail\ncodex --version\n`;
      break;
  }

  const lastValue = spec.mode === "condition"
    ? (watch.lastValue === "true" ? "alert" : watch.lastValue === "false" ? "ok" : undefined)
    : undefined;

  return {
    id: watch.id,
    version: watch.version,
    spec: {
      name: spec.name,
      projectId: spec.projectId,
      timeZone: spec.timeZone,
      timing,
      run: {
        kind: "script",
        runtime: "bash",
        script,
        trigger,
      },
    },
    roots: [...watch.roots],
    nextAt: watch.nextAt,
    state: watch.state,
    ...(watch.lastRun !== undefined ? { lastRun: watch.lastRun } : {}),
    ...(lastValue !== undefined ? { lastValue } : {}),
    ...(watch.pending !== undefined ? { pending: watch.pending } : {}),
    ...(watch.latest !== undefined ? { latest: watch.latest } : {}),
    ...(watch.error !== undefined ? { error: watch.error } : {}),
    consecutiveFailures: 0,
  };
}

export interface ScheduleHost {
  /** Returns the approved cwd only if the same version is still allowed. */
  current(bot: BotRecord, schedule: BotSchedule): string | undefined;
  botFolder(botId: string): string;
  changed(bot: BotRecord): void;
  /** Claims the pending report when a turn can start. */
  report(bot: BotRecord, schedule: BotSchedule, text: string): boolean;
  /** Emits an immediate chat failure alert (once failures or 3x consecutive recurring failures). */
  notifyFailure(bot: BotRecord, schedule: BotSchedule, error: string): void;
  /** Emits a pause notice when an active schedule loses scope during a runner tick. */
  notifyPaused?(bot: BotRecord, schedule: BotSchedule): void;
}

export class ScheduleRunner {
  private inFlight = new Set<string>();

  get runningCount(): number {
    return this.inFlight.size;
  }

  constructor(
    private host: ScheduleHost,
    private executeScript: typeof runScheduleScript = runScheduleScript,
  ) {}

  async tick(bot: BotRecord, schedule: BotSchedule, now: number): Promise<void> {
    if (schedule.state !== "active" || this.inFlight.has(schedule.id)) return;
    const once = schedule.spec.timing.kind === "once";
    const due = now >= schedule.nextAt;
    const hasPending = schedule.pending !== undefined;
    if (!due && !hasPending) return;
    if (!due && hasPending && (bot.limitedUntil ?? 0) > now) return;

    const cwd = this.host.current(bot, schedule);
    if (!cwd) {
      schedule.state = "paused";
      schedule.version++;
      schedule.error = "scope_changed";
      delete schedule.pending;
      delete schedule.latest;
      if (this.host.notifyPaused) {
        this.host.notifyPaused(bot, schedule);
      } else {
        this.host.changed(bot);
      }
      return;
    }

    const version = schedule.version;
    const valid = () => schedule.version === version && this.host.current(bot, schedule) === cwd;
    this.inFlight.add(schedule.id);
    try {
      if (due && !(once && hasPending)) {
        schedule.lastRun = now;
        if (!once) {
          schedule.nextAt = computeNextAt(
            schedule.spec.timing,
            schedule.spec.timeZone,
            now,
            schedule.nextAt,
          );
        }
        this.host.changed(bot);

        if (schedule.spec.run.kind === "script") {
          try {
            const scriptPath = verifySavedScript(this.host.botFolder(bot.id), schedule);
            const result = await this.executeScript({
              runtime: schedule.spec.run.runtime,
              scriptPath,
              cwd,
              timeoutSec: schedule.spec.run.timeoutSec,
            });
            if (!valid()) return;
            recordScheduleOutput(schedule, result.stdout, now);
            if (once && schedule.pending === undefined) {
              schedule.state = "done";
              this.host.changed(bot);
              return;
            }
          } catch (error) {
            if (!valid()) return;
            const code = error instanceof BotError ? error.message : "script_failed";
            const shouldNotify = recordScheduleFailure(schedule, code);
            this.host.changed(bot);
            if (shouldNotify) this.host.notifyFailure(bot, schedule, code);
            return;
          }
        } else {
          // Prompt-only schedule always wakes the bot.
          if (schedule.pending === undefined) {
            schedule.pending = "";
          }
        }
      }

      if (!valid()) return;
      const report = schedule.latest === undefined || schedule.latest === schedule.pending
        ? schedule.pending
        : JSON.stringify({ firstChange: schedule.pending, latest: schedule.latest });
      if (report !== undefined && (bot.limitedUntil ?? 0) <= now &&
          this.host.report(bot, schedule, report)) {
        if (!once) {
          delete schedule.pending;
          delete schedule.latest;
        }
      }
      this.host.changed(bot);
    } finally {
      this.inFlight.delete(schedule.id);
    }
  }
}
