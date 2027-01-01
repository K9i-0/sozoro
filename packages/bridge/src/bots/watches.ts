import { execFile } from "node:child_process";
import { createHash } from "node:crypto";
import { promisify } from "node:util";
import { type BotRecord, type BotWatch, type WatchSpec, BotError, requireBot } from "./protocol.js";

const execute = promisify(execFile);
const WATCH_TIMEOUT = 15_000;
const WATCH_BYTES = 64 * 1024;

export function describeCheck(spec: WatchSpec): { command: string; args: string[]; output: string } {
  switch (spec.check) {
    case "issues":
    case "pulls":
      return {
        command: "gh",
        args: [spec.check === "issues" ? "issue" : "pr", "list", "--limit", "30", "--json", "number,title,updatedAt"],
        output: "number,title,updatedAt",
      };
    case "checks":
      return {
        command: "gh", args: ["run", "list", "--limit", "20", "--json", "databaseId,workflowName,status,conclusion"],
        output: "databaseId,workflowName,status,conclusion",
      };
    case "worktrees":
      return { command: "git", args: ["worktree", "list", "--porcelain"], output: "worktree,branch" };
    case "disk":
      return { command: "df", args: ["-Pk", "."], output: "available GiB" };
    case "codexVersion":
      return { command: "codex", args: ["--version"], output: "version" };
  }
}

export function validateWatch(spec: WatchSpec, now: number): void {
  requireBot(spec.at > now && spec.at - now < 366 * 86400_000, "invalid_schedule");
  try {
    new Intl.DateTimeFormat("en", { timeZone: spec.timeZone });
  } catch {
    throw new BotError("invalid_schedule");
  }
  if (spec.mode === "condition") {
    requireBot(spec.check !== "codexVersion", "invalid_condition");
    if (spec.check === "disk") requireBot(spec.thresholdGB, "invalid_condition");
  }
}

interface Observation { output: string; matches: boolean }

export function observe(spec: WatchSpec, raw: string): Observation {
  switch (spec.check) {
    case "issues":
    case "pulls":
    case "checks": {
      const rows = JSON.parse(raw);
      requireBot(Array.isArray(rows) && rows.every(row => row && typeof row === "object" &&
        Number.isSafeInteger(row.number ?? row.databaseId)), "invalid_output");
      const output = rows.map((row) => spec.check === "checks"
        ? [row.databaseId, row.workflowName, row.status, row.conclusion]
        : [row.number, row.title, row.updatedAt]).sort((a, b) => a[0] - b[0]);
      return {
        output: JSON.stringify(output),
        matches: spec.check === "checks"
          ? rows.some(row => row.conclusion === "failure")
          : rows.length > 0,
      };
    }
    case "disk": {
      const fields = raw.trim().split("\n").at(-1)?.trim().split(/\s+/);
      const free = Number(fields?.[3]) / 1024 ** 2;
      requireBot(Number.isFinite(free) && free >= 0, "invalid_output");
      return { output: free.toFixed(2) + " GiB free", matches: free < (spec.thresholdGB ?? 0) };
    }
    case "worktrees": {
      const lines = raw.split(/\r?\n/).filter(line => /^(worktree|branch) /.test(line));
      requireBot(lines.length > 0, "invalid_output");
      return { output: lines.join("\n"), matches: lines.filter(line => line.startsWith("worktree ")).length > 1 };
    }
    case "codexVersion":
      requireBot(raw.trim(), "invalid_output");
      return { output: raw.trim(), matches: true };
  }
}

export async function runCheck(spec: WatchSpec, cwd: string): Promise<Observation> {
  const { command, args } = describeCheck(spec);
  try {
    const { stdout } = await execute(command, args, {
      cwd, shell: false, timeout: WATCH_TIMEOUT, maxBuffer: WATCH_BYTES,
      env: { ...process.env, GH_PROMPT_DISABLED: "1", GIT_TERMINAL_PROMPT: "0", GH_PAGER: "", LC_ALL: "C" },
    });
    return observe(spec, stdout);
  } catch (error) {
    const err = error as NodeJS.ErrnoException & { killed?: boolean; stderr?: string };
    if (err.killed) throw new BotError("timeout");
    if (err.code === "ERR_CHILD_PROCESS_STDIO_MAXBUFFER") throw new BotError("output_limit");
    if (err.code === "ENOENT") throw new BotError("command_missing");
    if (/auth|sign in|log in|401|403/i.test(err.stderr ?? "")) throw new BotError("auth_required");
    if (error instanceof BotError) throw error;
    throw new BotError("check_failed");
  }
}

export function recordObservation(watch: BotWatch, { output, matches }: Observation): void {
  const { mode } = watch.spec;
  const value = mode === "condition" ? String(matches)
    : createHash("sha256").update(output).digest("hex");
  const changed = mode === "once" ||
    (mode === "condition" ? matches && watch.lastValue !== "true"
      : watch.lastValue !== undefined && value !== watch.lastValue);
  watch.lastValue = value;
  if (watch.pending !== undefined) watch.latest = output.slice(0, 4000);
  else if (changed) watch.pending = output.slice(0, 4000);
  delete watch.error;
}

interface WatchHost {
  /** Returns the approved cwd only if the same version is still allowed. */
  current(bot: BotRecord, watch: BotWatch): string | undefined;
  changed(bot: BotRecord): void;
  /** Claims the pending report when a turn can start. */
  report(bot: BotRecord, watch: BotWatch, text: string): boolean;
}

export class WatchRunner {
  private inFlight = new Set<string>();

  get runningCount(): number {
    return this.inFlight.size;
  }

  constructor(private host: WatchHost, private check = runCheck) {}

  async tick(bot: BotRecord, watch: BotWatch, now: number): Promise<void> {
    if (watch.state !== "active" || this.inFlight.has(watch.id)) return;
    const once = watch.spec.mode === "once";
    const due = now >= watch.nextAt;
    if (!due && !(once && watch.pending !== undefined)) return;
    const cwd = this.host.current(bot, watch);
    if (!cwd) {
      watch.state = "paused";
      watch.version++;
      watch.error = "scope_changed";
      this.host.changed(bot);
      return;
    }
    const version = watch.version;
    const valid = () => watch.version === version && this.host.current(bot, watch) === cwd;
    this.inFlight.add(watch.id);
    try {
      if (due && !(once && watch.pending !== undefined)) {
        watch.lastRun = now;
        if (!once) {
          const period = watch.spec.intervalMinutes * 60_000;
          watch.nextAt += (Math.floor((now - watch.nextAt) / period) + 1) * period;
        }
        this.host.changed(bot);
        try {
          const observation = await this.check(watch.spec, cwd);
          if (!valid()) return;
          recordObservation(watch, observation);
        } catch (error) {
          if (!valid()) return;
          watch.error = error instanceof BotError ? error.message : "check_failed";
          if (once) watch.state = "done";
          this.host.changed(bot);
          return;
        }
      }
      if (!valid()) return;
      const report = watch.latest === undefined || watch.latest === watch.pending
        ? watch.pending : JSON.stringify({ firstChange: watch.pending, latest: watch.latest });
      if (report !== undefined && (bot.limitedUntil ?? 0) <= now &&
          this.host.report(bot, watch, report)) {
        // A one-shot remains active until its model turn has produced a
        // report. Keep its pending output over a restart or a usage limit.
        if (!once) {
          delete watch.pending;
          delete watch.latest;
        }
      }
      this.host.changed(bot);
    } finally {
      this.inFlight.delete(watch.id);
    }
  }
}
