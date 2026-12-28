import { spawnSync } from "node:child_process";
import { randomBytes } from "node:crypto";
import { accessSync, constants, statSync } from "node:fs";
import { basename, delimiter, isAbsolute, join } from "node:path";

/**
 * The environment an agent session starts with.
 *
 * The Bridge is long-lived, and its own environment is the one its login shell
 * produced when it started. Version managers such as mise put versioned
 * install paths on PATH, so after a tool upgrade that PATH points at
 * directories that are gone, and every session inherits it until the Bridge
 * restarts. Asking the user's shell again, in the project directory, at each
 * session start keeps the tools a session uses current without a restart.
 *
 * See docs/session-shell-env.md for the rules and their reasons.
 */

/** Shells whose `-lic` and `printf` behave the way the capture needs. */
const SUPPORTED_SHELLS = new Set(["zsh", "bash", "fish"]);

/**
 * Variables that keep the Bridge's own value, set or unset, whatever the
 * shell reports now.
 *
 * - Bridge settings: the Bridge read them at startup and acts on them.
 * - Agent credentials and provider switches: the Bridge checks them before it
 *   starts a session, and they decide which account pays. A session must not
 *   run on a credential the Bridge did not see when it started.
 */
const PINNED_PREFIXES = [
  "BRIDGE_",
  "SOZORO_",
  "CCPOCKET_",
  "ANTHROPIC_",
  "CLAUDE_",
  "OPENAI_",
  "CODEX_",
  "GEMINI_",
  "ANTIGRAVITY_",
  "COPILOT_",
];

/** As [PINNED_PREFIXES], plus what only describes the capturing shell. */
const PINNED_NAMES = new Set(["CLAUDECODE", "AWS_REGION", "SHLVL", "OLDPWD", "_"]);

const SUCCESS_TTL_MS = 5_000;
const FAILURE_TTL_MS = 60_000;
const TIMEOUT_MS = 3_000;
const SLOW_MS = 500;
const MAX_OUTPUT_BYTES = 8 * 1024 * 1024;

export interface ShellCapture {
  /** Bytes the shell wrote to stdout, or null when there are none. */
  stdout: Buffer | null;
  /** What went wrong, for the log. The output may still be complete. */
  error?: string;
}

export interface SessionShellEnvDeps {
  env: NodeJS.ProcessEnv;
  platform: NodeJS.Platform;
  now: () => number;
  capture: (
    shell: string,
    script: string,
    cwd: string,
    env: NodeJS.ProcessEnv,
  ) => ShellCapture;
  marker: () => string;
  log: (message: string) => void;
  warn: (message: string) => void;
}

export function captureWithShell(
  shell: string,
  script: string,
  cwd: string,
  env: NodeJS.ProcessEnv,
): ShellCapture {
  const result = spawnSync(shell, ["-lic", script], {
    cwd,
    env,
    // No stdin: an rc file that asks a question gets EOF instead of waiting.
    stdio: ["ignore", "pipe", "ignore"],
    timeout: TIMEOUT_MS,
    killSignal: "SIGKILL",
    maxBuffer: MAX_OUTPUT_BYTES,
  });
  // On a timeout the shell may already have printed the environment: an rc
  // file can leave a background process holding stdout open. The output is
  // kept, and the caller uses it when both markers are there.
  if (result.error) {
    return { stdout: result.stdout ?? null, error: result.error.message };
  }
  return { stdout: result.stdout };
}

const defaultDeps: SessionShellEnvDeps = {
  env: process.env,
  platform: process.platform,
  now: () => Date.now(),
  capture: captureWithShell,
  marker: () => `__SOZORO_ENV_${randomBytes(8).toString("hex")}__`,
  log: (message) => console.log(message),
  warn: (message) => console.warn(message),
};

export function isSessionShellEnvEnabled(
  env: NodeJS.ProcessEnv = process.env,
  platform: NodeJS.Platform = process.platform,
): boolean {
  if (platform === "win32") return false;
  const flag = env.BRIDGE_SESSION_SHELL_ENV?.trim().toLowerCase();
  return !(flag === "0" || flag === "false" || flag === "off");
}

/** The user's shell, or undefined when it is one the capture cannot drive. */
export function sessionShell(
  env: NodeJS.ProcessEnv = process.env,
  platform: NodeJS.Platform = process.platform,
): string | undefined {
  const configured = env.SHELL?.trim();
  const shell = configured || (platform === "darwin" ? "/bin/zsh" : "/bin/bash");
  return SUPPORTED_SHELLS.has(basename(shell)) ? shell : undefined;
}

export function isPinnedEnvName(name: string): boolean {
  return PINNED_NAMES.has(name) || PINNED_PREFIXES.some((p) => name.startsWith(p));
}

/** Reads the `env -0` output between the two markers. */
export function parseShellEnvOutput(
  stdout: Buffer,
  marker: string,
): Record<string, string> | undefined {
  const markerBytes = Buffer.from(marker);
  const start = stdout.indexOf(markerBytes);
  if (start < 0) return undefined;
  const bodyStart = start + markerBytes.length;
  const end = stdout.indexOf(markerBytes, bodyStart);
  if (end < 0) return undefined;

  const result: Record<string, string> = {};
  for (const entry of stdout.subarray(bodyStart, end).toString("utf8").split("\0")) {
    const eq = entry.indexOf("=");
    if (eq <= 0) continue;
    result[entry.slice(0, eq)] = entry.slice(eq + 1);
  }
  return Object.keys(result).length > 0 ? result : undefined;
}

/** The shell's environment, with the pinned variables as the Bridge has them. */
export function mergeSessionEnv(
  shellEnv: Record<string, string>,
  bridgeEnv: NodeJS.ProcessEnv,
): NodeJS.ProcessEnv {
  const result: NodeJS.ProcessEnv = {};
  for (const [name, value] of Object.entries(shellEnv)) {
    if (!isPinnedEnvName(name)) result[name] = value;
  }
  for (const [name, value] of Object.entries(bridgeEnv)) {
    if (value !== undefined && isPinnedEnvName(name)) result[name] = value;
  }
  return result;
}

interface CacheEntry {
  at: number;
  /** null: the capture failed, and the Bridge environment stands in. */
  env: NodeJS.ProcessEnv | null;
}

export type SessionEnvResolver = (cwd: string) => NodeJS.ProcessEnv;

/**
 * Builds a resolver with its own cache. It never throws: when the shell
 * cannot be asked, it returns `deps.env` itself, the environment sessions had
 * before this existed.
 */
export function createSessionEnvResolver(
  overrides: Partial<SessionShellEnvDeps> = {},
): SessionEnvResolver {
  const deps = { ...defaultDeps, ...overrides };
  const cache = new Map<string, CacheEntry>();

  return (cwd) => {
    if (!isSessionShellEnvEnabled(deps.env, deps.platform)) return deps.env;
    const shell = sessionShell(deps.env, deps.platform);
    if (!shell) return deps.env;

    const cached = cache.get(cwd);
    if (cached) {
      const ttl = cached.env ? SUCCESS_TTL_MS : FAILURE_TTL_MS;
      if (deps.now() - cached.at < ttl) return cached.env ?? deps.env;
    }

    const marker = deps.marker();
    const script = `printf '%s' '${marker}'; /usr/bin/env -0; printf '%s' '${marker}'`;
    const startedAt = deps.now();
    let captured: ShellCapture;
    try {
      captured = deps.capture(shell, script, cwd, deps.env);
    } catch (err) {
      captured = {
        stdout: null,
        error: err instanceof Error ? err.message : String(err),
      };
    }
    const elapsed = deps.now() - startedAt;
    const shellEnv = captured.stdout
      ? parseShellEnvOutput(captured.stdout, marker)
      : undefined;

    if (!shellEnv) {
      cache.set(cwd, { at: deps.now(), env: null });
      deps.warn(
        `[session-env] Could not read the environment from ${shell} in ${cwd} after ${elapsed}ms (${captured.error ?? "no environment in the output"}); sessions use the Bridge environment`,
      );
      return deps.env;
    }

    const env = mergeSessionEnv(shellEnv, deps.env);
    cache.set(cwd, { at: deps.now(), env });
    const message = `[session-env] Read the environment from ${shell} in ${cwd} in ${elapsed}ms`;
    if (elapsed >= SLOW_MS) {
      deps.warn(
        `${message}; the Bridge waits this long at every session start (BRIDGE_SESSION_SHELL_ENV=0 turns it off)`,
      );
    } else {
      deps.log(message);
    }
    return env;
  };
}

/** The resolver the sessions of this Bridge share. */
export const resolveSessionEnv: SessionEnvResolver = createSessionEnvResolver();

/**
 * Where the Bridge finds an agent CLI: on its own PATH, not on the session's.
 *
 * Spawning a bare command with a custom `env` makes Node look it up on that
 * env's PATH, which would move the lookup of `codex` or `agy` to whatever the
 * project pins. The agent CLIs are the Bridge's own dependencies, so they
 * stay where the Bridge found them at startup.
 */
export function resolveBridgeCommand(
  command: string,
  env: NodeJS.ProcessEnv = process.env,
): string {
  if (isAbsolute(command) || command.includes("/")) return command;
  for (const dir of (env.PATH ?? "").split(delimiter)) {
    if (!dir) continue;
    const candidate = join(dir, command);
    try {
      accessSync(candidate, constants.X_OK);
      if (statSync(candidate).isFile()) return candidate;
    } catch {
      // Not in this directory.
    }
  }
  return command;
}
