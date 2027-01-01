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
 * - the user approved it in the app or with
 *   `sozoro-bridge trust-claude-project <directory>`, and what it can run
 *   (hooks, MCP servers, other settings) is what was approved, or
 * - the user accepted Claude Code's own trust dialog for exactly that
 *   directory (`projects["<path>"].hasTrustDialogAccepted` in `~/.claude.json`,
 *   the record Claude Code documents and checks itself), and it can run
 *   nothing that it could not when the Bridge first saw that, or
 * - it is a worktree under `<project>-worktrees/` that git lists for a
 *   directory trusted in one of those two ways, and it can run nothing that
 *   the project cannot.
 *
 * The Bridge's own record lives in `~/.ccpocket`, outside every project. The
 * running Bridge adds approvals for one client message only, which has to name
 * the content the user was shown; besides, it notes what a directory trusted
 * in Claude Code has. No session tool or bot operation records an approval. See `docs/claude-project-trust.md`.
 */

import { createHash } from "node:crypto";
import {
  chmodSync,
  existsSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  realpathSync,
  renameSync,
  writeFileSync,
} from "node:fs";
import { homedir } from "node:os";
import { basename, dirname, join, resolve } from "node:path";
import { BRIDGE_STABLE_PACKAGE_SPEC } from "./distribution.js";
import {
  type ClaudeConfigFile,
  isUserClaudeDirectory,
  readClaudeProjectConfig,
} from "./claude-project-config.js";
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

interface TrustEntry {
  trustedAt: string;
  /** Hashes of the configuration files that were approved, oldest first. */
  approved: string[];
  /**
   * Taken over from Claude Code's own trust record, with what the directory
   * had at that time. Counts only while Claude Code still trusts it.
   */
  claudeCode?: true;
}

/** By the real path of the approved directory. */
type TrustRecord = Map<string, TrustEntry>;

/** Branches of a project can differ; keep the approvals of the recent ones. */
const MAX_APPROVED_HASHES = 200;

/**
 * - `unconfirmed`: nobody has decided about the directory yet.
 * - `changed`: its project is trusted, but it can run something new.
 */
export type ClaudeTrustState = "trusted" | "unconfirmed" | "changed";

export interface ClaudeProjectSettings {
  /** The value for the Agent SDK's `settingSources` and `--setting-sources`. */
  settingSources: ClaudeSettingSource[];
  trusted: boolean;
  /** `changed` when every directory was trusted at some point. */
  state: ClaudeTrustState;
  /** The session directories that are not trusted. */
  untrusted: string[];
  /**
   * What to name to `trust-claude-project` so that they are: for a worktree
   * its project, unless the worktree has something the project does not have.
   */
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
      const { trustedAt, approved, claudeCode } = (entry ?? {}) as Record<
        string,
        unknown
      >;
      record.set(path, {
        trustedAt: typeof trustedAt === "string" ? trustedAt : "",
        approved: Array.isArray(approved)
          ? approved.filter((hash) => typeof hash === "string")
          : [],
        ...(claudeCode === true ? { claudeCode } : {}),
      });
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
  const projects = Object.fromEntries(record);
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

/** Directories approved in the app or with `trust-claude-project`. */
export function listTrustedClaudeProjects(
  file = claudeProjectTrustFile(),
): Array<{ directory: string; trustedAt: string }> {
  return [...readTrustRecord(file)]
    .map(([directory, { trustedAt }]) => ({ directory, trustedAt }))
    .sort((a, b) => a.directory.localeCompare(b.directory));
}

/** A decision of Claude Code counts only while it stands there. */
function activeEntry(real: string, record: TrustRecord): TrustEntry | undefined {
  const entry = record.get(real);
  return entry?.claudeCode && !isTrustedInClaudeCode(real) ? undefined : entry;
}

/**
 * The record, completed with the directories the user trusted in Claude Code
 * and the Bridge has not seen yet. They are trusted with what they have now;
 * what is added later is asked for like in any other project.
 */
function readTrustRecordFor(
  reals: readonly (string | undefined)[],
  file: string,
): TrustRecord {
  const record = readTrustRecord(file);
  const added = [
    ...new Set(
      reals.flatMap((real) =>
        real === undefined ? [] : [real, mainCheckoutByLocation(real)],
      ),
    ),
  ].filter(
    (real): real is string =>
      real !== undefined && !activeEntry(real, record) && isTrustedInClaudeCode(real),
  );
  if (added.length === 0) return record;
  try {
    const stored = readTrustRecord(file, true);
    for (const real of added) {
      stored.set(real, {
        trustedAt: new Date().toISOString(),
        approved: readClaudeProjectConfig(real, mainCheckoutByLocation(real)).flatMap(
          ({ hash }) => (hash === undefined ? [] : [hash]),
        ),
        claudeCode: true,
      });
    }
    writeTrustRecord(file, stored);
    return stored;
  } catch (err) {
    // Without a baseline a later change would go unnoticed.
    console.warn(
      `[claude-trust] Cannot record what Claude Code trusts in ${file}: ${err instanceof Error ? err.message : String(err)}`,
    );
    return record;
  }
}

function approve(
  record: TrustRecord,
  real: string,
  config: readonly ClaudeConfigFile[],
): void {
  const hashes = config.map(({ path, hash }) => {
    if (hash === undefined) throw new Error(`${path} cannot be reviewed`);
    return hash;
  });
  const entry = activeEntry(real, record);
  const earlier = (entry?.approved ?? []).filter((hash) => !hashes.includes(hash));
  record.set(real, {
    ...(entry?.claudeCode ? { claudeCode: true } : {}),
    trustedAt: new Date().toISOString(),
    approved: [...new Set([...earlier, ...hashes])].slice(-MAX_APPROVED_HASHES),
  });
}

/**
 * Record a directory with its present configuration as trusted and return its
 * real path. For the `trust-claude-project` subcommand, where the person at
 * the Bridge machine names the directory.
 */
export function trustClaudeProject(
  directory: string,
  file = claudeProjectTrustFile(),
): string {
  const real = realDirectory(directory);
  if (!real) throw new Error(`${directory} does not exist`);
  const record = readTrustRecord(file, true);
  approve(record, real, readClaudeProjectConfig(real, mainCheckoutByLocation(real)));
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

/** git runs in the main checkout, never in the directory being judged. */
function isListedWorktree(main: string, real: string): boolean {
  return listWorktrees(main).some(
    (worktree) => realDirectory(worktree.worktreePath) === real,
  );
}

/**
 * The project of a worktree, for what the user is shown before trusting it.
 * Reads the main checkout's own list of worktrees as files, because git must
 * not run there yet. Another repository in the worktrees folder has none.
 */
function projectOfWorktree(real: string): string | undefined {
  const main = mainCheckoutByLocation(real);
  if (main === undefined) return undefined;
  const list = join(main, ".git", "worktrees");
  try {
    return readdirSync(list).some((name) => {
      try {
        const gitdir = readFileSync(join(list, name, "gitdir"), "utf-8").trim();
        return realDirectory(dirname(resolve(list, name, gitdir))) === real;
      } catch {
        return false;
      }
    })
      ? main
      : undefined;
  } catch {
    return undefined;
  }
}

/** Hashes approved for a directory and for its main checkout, if it has one. */
function approvedHashes(
  real: string,
  main: string | undefined,
  record: TrustRecord,
): Set<string | undefined> {
  return new Set([
    ...(activeEntry(real, record)?.approved ?? []),
    ...(main === undefined ? [] : (activeEntry(main, record)?.approved ?? [])),
  ]);
}

function trustState(real: string, record: TrustRecord): ClaudeTrustState {
  const main = mainCheckoutByLocation(real);
  const config = readClaudeProjectConfig(real, main);
  const allApproved = (approved: Set<string | undefined>): boolean =>
    config.every(({ hash }) => hash !== undefined && approved.has(hash));
  const own = activeEntry(real, record) !== undefined;
  if (own && allApproved(approvedHashes(real, undefined, record))) return "trusted";

  if (
    main !== undefined &&
    activeEntry(main, record) &&
    isListedWorktree(main, real)
  ) {
    // A branch can bring hooks of its own: what the project has not been
    // approved for needs an approval, also in a worktree.
    return allApproved(approvedHashes(real, main, record)) ? "trusted" : "changed";
  }
  return own ? "changed" : "unconfirmed";
}

/** `trust-claude-project` approves what the directory it is given has. */
function directoryToApprove(real: string): string {
  const main = projectOfWorktree(real);
  if (main === undefined) return real;
  const inMain = new Set(readClaudeProjectConfig(main).map(({ hash }) => hash));
  return readClaudeProjectConfig(real, main).every(({ hash }) => inMain.has(hash))
    ? main
    : real;
}

/** Whether Claude Code may load this directory's own configuration. */
export function isClaudeProjectTrusted(
  directory: string,
  file = claudeProjectTrustFile(),
): boolean {
  const real = realDirectory(directory);
  return (
    real !== undefined && trustState(real, readTrustRecordFor([real], file)) === "trusted"
  );
}

/** Claude project configuration present in the directory itself. */
export function findClaudeProjectConfig(directory: string): string[] {
  // In the home directory `.claude` is the user's own configuration, which
  // the `user` source still loads.
  const ownConfigDir = isUserClaudeDirectory(join(directory, ".claude"));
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
  const record = readTrustRecordFor(directories.map(realDirectory), file);
  const states = directories.map((candidate) => {
    const real = realDirectory(candidate);
    return real === undefined ? "unconfirmed" : trustState(real, record);
  });
  const untrusted = directories.filter((_, index) => states[index] !== "trusted");
  if (untrusted.length === 0) {
    return {
      settingSources: [...TRUSTED_SETTING_SOURCES],
      trusted: true,
      state: "trusted",
      untrusted,
      toTrust: [],
      skipped: [],
    };
  }
  return {
    settingSources: [...UNTRUSTED_SETTING_SOURCES],
    trusted: false,
    state: states.includes("unconfirmed") ? "unconfirmed" : "changed",
    untrusted,
    toTrust: [
      ...new Set(
        untrusted.map((candidate) => {
          const real = realDirectory(candidate);
          return real === undefined ? candidate : directoryToApprove(real);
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

export interface ClaudeProjectReview {
  state: ClaudeTrustState;
  /** Nothing would be loaded from the untrusted directories. */
  empty: boolean;
  /** Stands for exactly what is listed here; an approval has to name it. */
  fingerprint: string;
  /** False when a file cannot be shown, so it cannot be approved either. */
  canTrust: boolean;
  /** The untrusted directories. */
  directories: Array<{
    path: string;
    /** What an approval is recorded for: for a worktree, its project. */
    project: string;
    files: Array<ClaudeConfigFile & { approved: boolean }>;
    /** Instructions, skills and so on, which are loaded with them. */
    other: string[];
  }>;
}

function reviewDirectories(
  directory: string,
  additionalDirectories: readonly string[],
  record: TrustRecord,
): ClaudeProjectReview {
  const states: ClaudeTrustState[] = [];
  const directories: ClaudeProjectReview["directories"] = [];
  const identity: unknown[] = [];
  for (const candidate of new Set([directory, ...additionalDirectories])) {
    const real = realDirectory(candidate);
    if (real === undefined) throw new Error(`${candidate} does not exist`);
    const state = trustState(real, record);
    if (state === "trusted") continue;
    states.push(state);
    const main = projectOfWorktree(real);
    const project = main ?? real;
    const config = readClaudeProjectConfig(real, mainCheckoutByLocation(real));
    const approved = approvedHashes(real, main, record);
    const listed = new Set(config.map(({ path }) => path));
    directories.push({
      path: real,
      project,
      files: config.map((file) => ({
        ...file,
        approved: file.hash !== undefined && approved.has(file.hash),
      })),
      other: findClaudeProjectConfig(real).filter(
        (name) => !listed.has(join(real, name)),
      ),
    });
    identity.push([real, project, config.map(({ path, hash }) => [path, hash ?? null])]);
  }
  return {
    state:
      states.length === 0
        ? "trusted"
        : states.includes("unconfirmed")
          ? "unconfirmed"
          : "changed",
    empty: directories.every(
      ({ files, other }) => files.length === 0 && other.length === 0,
    ),
    fingerprint: createHash("sha256").update(JSON.stringify(identity)).digest("hex"),
    canTrust: directories.every(({ files }) =>
      files.every(({ hash }) => hash !== undefined),
    ),
    directories,
  };
}

/** What the user has to see before trusting a session's directories. */
export function reviewClaudeProject(
  directory: string,
  additionalDirectories: readonly string[] = [],
): ClaudeProjectReview {
  return reviewDirectories(
    directory,
    additionalDirectories,
    readTrustRecordFor(
      [directory, ...additionalDirectories].map(realDirectory),
      claudeProjectTrustFile(),
    ),
  );
}

/**
 * Trust a session's directories as the user saw them in the review with this
 * fingerprint. Returns false, and records nothing, when they differ from it.
 */
export function trustReviewedClaudeProject(
  directory: string,
  additionalDirectories: readonly string[],
  fingerprint: string,
): boolean {
  const file = claudeProjectTrustFile();
  const record = readTrustRecord(file, true);
  const review = reviewDirectories(directory, additionalDirectories, record);
  if (review.fingerprint !== fingerprint) return false;
  for (const { path, project, files } of review.directories) {
    // Recorded for the project only if git confirms what was shown. The user
    // has just accepted the project, so git may run there.
    const target = project !== path && isListedWorktree(project, path) ? project : path;
    approve(record, target, files);
  }
  if (review.directories.length > 0) writeTrustRecord(file, record);
  return true;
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
    (settings.state === "changed"
      ? "Claude project settings were not loaded, because the folder's hooks, MCP servers or other settings changed since it was trusted.\n\n"
      : "Claude project settings were not loaded, because the session's folder is not trusted on the Bridge machine.\n\n") +
    `Not loaded:\n${found}\n\n` +
    "This session uses your user-level Claude settings only. A project's settings can run commands on the Bridge machine when a session starts (hooks, MCP servers), so review them first. " +
    "To load them, trust the folder in the app, or run this on the Bridge machine and start a new session:\n\n" +
    `${commands}\n\n` +
    "A folder whose trust prompt you accepted in Claude Code itself is trusted here too, until its hooks, MCP servers or other settings change."
  );
}
