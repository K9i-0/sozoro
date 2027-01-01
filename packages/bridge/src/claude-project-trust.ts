/**
 * Decides whether Claude Code may load a project's own configuration.
 *
 * Claude Code shows its workspace trust dialog only in interactive terminal
 * sessions. A session started through the Agent SDK or `claude -p` counts as
 * accepted: with the `project` or `local` setting source it runs the
 * `SessionStart` hooks of `<cwd>/.claude/settings.json` and
 * `settings.local.json` and starts the MCP servers of `.mcp.json` before the
 * first prompt. The application that picks the working directory has to make
 * the trust decision, and for a directory it does not trust the SDK
 * documentation says to pass `settingSources: ["user"]`:
 * https://code.claude.com/docs/en/agent-sdk/secure-deployment#working-directories-you-dont-trust
 *
 * Every place where the Bridge starts Claude Code in a project directory asks
 * this module which setting sources to pass. A directory is trusted when
 *
 * - the user approved it on the Bridge machine with
 *   `sozoro-bridge trust-claude-project <directory>`, or
 * - the user accepted Claude Code's own trust dialog for exactly that
 *   directory (`projects["<path>"].hasTrustDialogAccepted` in `~/.claude.json`,
 *   the record Claude Code documents and checks itself), or
 * - it is a worktree under `<project>-worktrees/` that git lists for a
 *   directory trusted in one of those two ways.
 *
 * The Bridge's own record lives in `~/.ccpocket`, outside every project, and
 * the running Bridge only reads it: it has no client message, session tool
 * or bot operation that records an approval. See
 * `docs/claude-project-trust.md`.
 */

import {
  chmodSync,
  existsSync,
  mkdirSync,
  readFileSync,
  realpathSync,
  renameSync,
  writeFileSync,
} from "node:fs";
import { homedir } from "node:os";
import { basename, dirname, join, resolve } from "node:path";
import { BRIDGE_STABLE_PACKAGE_SPEC } from "./distribution.js";
import { readBrandEnv } from "./env.js";
import { listWorktrees } from "./worktree.js";
import { printableHook } from "./worktree-hook-trust.js";

export type ClaudeSettingSource = "user" | "project" | "local";

/** Error code of the notice a session shows when project settings are skipped. */
export const CLAUDE_PROJECT_UNTRUSTED_ERROR_CODE = "claude_project_untrusted";

export const TRUST_CLAUDE_PROJECT_COMMAND = "trust-claude-project";

const TRUSTED_SETTING_SOURCES: readonly ClaudeSettingSource[] = [
  "user",
  "project",
  "local",
];
const UNTRUSTED_SETTING_SOURCES: readonly ClaudeSettingSource[] = ["user"];

/**
 * What the `project` and `local` sources read from a session directory
 * itself. Only used to tell the user what was left out.
 */
const PROJECT_CONFIG_NAMES = [
  ".claude/settings.json",
  ".claude/settings.local.json",
  ".mcp.json",
  "CLAUDE.md",
  ".claude/CLAUDE.md",
  "CLAUDE.local.md",
  ".claude/rules",
  ".claude/skills",
  ".claude/commands",
  ".claude/agents",
] as const;

const WORKTREES_SUFFIX = "-worktrees";

/** Real path of an approved directory, and when it was approved. */
type TrustRecord = Map<string, string>;

export interface ClaudeProjectSettings {
  /** The value for the Agent SDK's `settingSources` and `--setting-sources`. */
  settingSources: ClaudeSettingSource[];
  trusted: boolean;
  /** The session directories that are not trusted. */
  untrusted: string[];
  /** What to approve so that they are: for a worktree, its project. */
  toTrust: string[];
  /** Project configuration that is left out, per session directory. */
  skipped: Array<{ directory: string; found: string[] }>;
}

/** The Bridge's record of approved directories. */
export function claudeProjectTrustFile(
  env: NodeJS.ProcessEnv = process.env,
): string {
  return resolve(
    readBrandEnv("CLAUDE_PROJECT_TRUST_FILE", env)?.trim() ||
      join(homedir(), ".ccpocket", "claude-project-trust.json"),
  );
}

/** A missing, unreadable or malformed record trusts nothing. */
function readTrustRecord(file: string, forWrite = false): TrustRecord {
  let raw: string;
  try {
    raw = readFileSync(file, "utf-8");
  } catch (error) {
    if (forWrite && (error as NodeJS.ErrnoException).code !== "ENOENT") throw error;
    return new Map();
  }
  try {
    const parsed: unknown = JSON.parse(raw);
    const data =
      parsed && typeof parsed === "object"
        ? (parsed as { version?: unknown; projects?: unknown })
        : undefined;
    if (
      data?.version !== 1 ||
      !data.projects ||
      typeof data.projects !== "object" ||
      Array.isArray(data.projects)
    ) {
      throw new Error("unexpected content");
    }
    const record: TrustRecord = new Map();
    for (const [path, entry] of Object.entries(data.projects)) {
      const trustedAt = (entry as { trustedAt?: unknown } | null)?.trustedAt;
      record.set(path, typeof trustedAt === "string" ? trustedAt : "");
    }
    return record;
  } catch (err) {
    if (forWrite) throw err;
    console.warn(
      `[claude-trust] Ignoring ${file}: ${err instanceof Error ? err.message : String(err)}. No project is trusted until it is repaired or removed.`,
    );
    return new Map();
  }
}

function writeTrustRecord(file: string, record: TrustRecord): void {
  mkdirSync(dirname(file), { recursive: true, mode: 0o700 });
  const projects = Object.fromEntries(
    [...record].map(([path, trustedAt]) => [path, { trustedAt }]),
  );
  const temporary = `${file}.${process.pid}.tmp`;
  writeFileSync(
    temporary,
    `${JSON.stringify({ version: 1, projects }, null, 2)}\n`,
    { mode: 0o600, flag: "wx" },
  );
  // The mode option does not apply to a leftover file that already existed.
  chmodSync(temporary, 0o600);
  renameSync(temporary, file);
}

function realDirectory(directory: string): string | undefined {
  try {
    return realpathSync.native(resolve(directory));
  } catch {
    return undefined;
  }
}

/** Directories approved with `sozoro-bridge trust-claude-project`. */
export function listTrustedClaudeProjects(
  file = claudeProjectTrustFile(),
): Array<{ directory: string; trustedAt: string }> {
  return [...readTrustRecord(file)]
    .map(([directory, trustedAt]) => ({ directory, trustedAt }))
    .sort((a, b) => a.directory.localeCompare(b.directory));
}

/**
 * Record a directory as trusted and return its real path. Only the
 * `trust-claude-project` subcommand calls this; nothing in the running
 * Bridge does.
 */
export function trustClaudeProject(
  directory: string,
  file = claudeProjectTrustFile(),
): string {
  const real = realDirectory(directory);
  if (!real) throw new Error(`${directory} does not exist`);
  const record = readTrustRecord(file, true);
  record.set(real, new Date().toISOString());
  writeTrustRecord(file, record);
  return real;
}

/** Remove a directory from the record. Returns whether it was there. */
export function revokeClaudeProjectTrust(
  directory: string,
  file = claudeProjectTrustFile(),
): boolean {
  const record = readTrustRecord(file, true);
  // The directory may be gone; its recorded name can still be removed.
  const real = realDirectory(directory);
  const removed = [real, resolve(directory)]
    .map((name) => name !== undefined && record.delete(name))
    .includes(true);
  if (removed) writeTrustRecord(file, record);
  return removed;
}

/** Where Claude Code keeps `projects["<path>"].hasTrustDialogAccepted`. */
function claudeCodeConfigFile(env: NodeJS.ProcessEnv = process.env): string {
  const configDir = env.CLAUDE_CONFIG_DIR?.trim();
  return configDir
    ? join(configDir, ".claude.json")
    : join(homedir(), ".claude.json");
}

/**
 * Whether the user accepted Claude Code's trust dialog for exactly this
 * directory. Claude Code writes the record for that dialog (terminal or VS
 * Code); SDK and `claude -p` runs do not write it. Claude Code also lets a
 * repository root's record cover its subdirectories; that is not followed
 * here, because finding the root means running git in a directory that is not
 * trusted yet.
 */
function isTrustedInClaudeCode(real: string): boolean {
  try {
    const config: unknown = JSON.parse(
      readFileSync(claudeCodeConfigFile(), "utf-8"),
    );
    if (!config || typeof config !== "object") return false;
    const projects = (config as { projects?: unknown }).projects;
    if (!projects || typeof projects !== "object") return false;
    if (!Object.hasOwn(projects, real)) return false;
    const entry = (projects as Record<string, unknown>)[real];
    return (
      !!entry &&
      typeof entry === "object" &&
      (entry as { hasTrustDialogAccepted?: unknown }).hasTrustDialogAccepted ===
        true
    );
  } catch {
    // Missing, unreadable or invalid: no decision was recorded.
    return false;
  }
}

function isRecordedAsTrusted(real: string, record: TrustRecord): boolean {
  return record.has(real) || isTrustedInClaudeCode(real);
}

/**
 * The checkout a Bridge worktree belongs to, from its location alone:
 * `<parent>/<name>-worktrees/<branch>` belongs to `<parent>/<name>`. Nothing
 * inside the worktree is read, so its content cannot name a trusted checkout.
 */
function mainCheckoutByLocation(real: string): string | undefined {
  const root = dirname(real);
  const name = basename(root);
  if (!name.endsWith(WORKTREES_SUFFIX) || name === WORKTREES_SUFFIX) {
    return undefined;
  }
  return realDirectory(
    join(dirname(root), name.slice(0, -WORKTREES_SUFFIX.length)),
  );
}

function isWorktreeOfTrustedProject(
  real: string,
  record: TrustRecord,
): boolean {
  const main = mainCheckoutByLocation(real);
  if (!main || !isRecordedAsTrusted(main, record)) return false;
  // git runs in the trusted checkout, never in the directory being judged.
  return listWorktrees(main).some(
    (worktree) => realDirectory(worktree.worktreePath) === real,
  );
}

/** Whether Claude Code may load this directory's own configuration. */
export function isClaudeProjectTrusted(
  directory: string,
  file = claudeProjectTrustFile(),
): boolean {
  const real = realDirectory(directory);
  if (!real) return false;
  const record = readTrustRecord(file);
  return (
    isRecordedAsTrusted(real, record) ||
    isWorktreeOfTrustedProject(real, record)
  );
}

/** Claude project configuration present in the directory itself. */
export function findClaudeProjectConfig(directory: string): string[] {
  const userConfigDir = realDirectory(
    process.env.CLAUDE_CONFIG_DIR?.trim() || join(homedir(), ".claude"),
  );
  // In the home directory `.claude` is the user's own configuration, which
  // the `user` source still loads.
  const ownConfigDir =
    userConfigDir !== undefined &&
    realDirectory(join(directory, ".claude")) === userConfigDir;
  return PROJECT_CONFIG_NAMES.filter(
    (name) =>
      !(ownConfigDir && name.startsWith(".claude/")) &&
      existsSync(join(directory, name)),
  );
}

/**
 * The setting sources for a Claude Code process whose working directory is
 * `directory`. The `project` source also loads skills, commands and
 * subagents from each additional directory, so all of them have to be trusted
 * before any project source is used.
 *
 * With the project sources Claude Code also reads `.mcp.json`, `CLAUDE.md`
 * and rules from the directories above the working directory, and local
 * settings from the repository root. Trusting a directory accepts those too.
 */
export function claudeProjectSettings(
  directory: string,
  additionalDirectories: readonly string[] = [],
): ClaudeProjectSettings {
  const file = claudeProjectTrustFile();
  const directories = [...new Set([directory, ...additionalDirectories])];
  const untrusted = directories.filter(
    (candidate) => !isClaudeProjectTrusted(candidate, file),
  );
  if (untrusted.length === 0) {
    return {
      settingSources: [...TRUSTED_SETTING_SOURCES],
      trusted: true,
      untrusted,
      toTrust: [],
      skipped: [],
    };
  }
  return {
    settingSources: [...UNTRUSTED_SETTING_SOURCES],
    trusted: false,
    untrusted,
    toTrust: [
      ...new Set(
        untrusted.map((candidate) => {
          const real = realDirectory(candidate);
          return (real && mainCheckoutByLocation(real)) ?? candidate;
        }),
      ),
    ],
    skipped: directories
      .map((candidate) => ({
        directory: candidate,
        found: findClaudeProjectConfig(candidate),
      }))
      .filter(({ found }) => found.length > 0),
  };
}

/**
 * Quote a path for the shell of the Bridge machine (PowerShell on Windows);
 * plain paths stay as they are on other systems.
 */
export function shellQuote(
  value: string,
  platform: NodeJS.Platform = process.platform,
): string {
  if (platform === "win32") return `'${value.replaceAll("'", "''")}'`;
  return /^[A-Za-z0-9_@%+=:,./-]+$/.test(value)
    ? value
    : `'${value.replaceAll("'", "'\\''")}'`;
}

/**
 * The text a session shows when project configuration was found and not
 * loaded, or undefined when there is nothing to report.
 */
export function claudeProjectUntrustedNotice(
  settings: ClaudeProjectSettings,
): string | undefined {
  if (settings.trusted || settings.skipped.length === 0) return undefined;
  // Paths are shown with every character visible, so that a folder name
  // cannot hide part of the command the user is asked to run.
  const found = settings.skipped
    .map(({ directory, found }) => `  ${printableHook(directory)}: ${found.join(", ")}`)
    .join("\n");
  const commands = settings.toTrust
    .map((directory) =>
      printableHook(
        `  npx --yes ${BRIDGE_STABLE_PACKAGE_SPEC} ${TRUST_CLAUDE_PROJECT_COMMAND} ${shellQuote(directory)}`,
      ),
    )
    .join("\n");
  return (
    "Claude project settings were not loaded, because the session's folder is not trusted on the Bridge machine.\n\n" +
    `Not loaded:\n${found}\n\n` +
    "This session uses your user-level Claude settings only. A project's settings can run commands on the Bridge machine when a session starts (hooks, MCP servers), so review them first. " +
    "To load them, run this on the Bridge machine and start a new session:\n\n" +
    `${commands}\n\n` +
    "A folder whose trust prompt you accepted in Claude Code itself is trusted here too."
  );
}
