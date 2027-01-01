import { createHash } from "node:crypto";
import {
  chmodSync,
  closeSync,
  constants as fsConstants,
  fstatSync,
  lstatSync,
  mkdirSync,
  openSync,
  readFileSync,
  realpathSync,
  renameSync,
  statSync,
  writeFileSync,
} from "node:fs";
import { homedir } from "node:os";
import { basename, dirname, join, resolve } from "node:path";
import { BRIDGE_STABLE_PACKAGE_SPEC } from "./distribution.js";
import { readBrandEnv } from "./env.js";
import { isPathWithinAllowedDirectory } from "./path-utils.js";
import type { WorktreeConfig } from "./worktree.js";

/**
 * Approval of the shell commands in a project's `.gtrconfig` hooks.
 *
 * `.gtrconfig` arrives with the repository, so its `postCreate` and
 * `preRemove` commands run only after the person at the Bridge machine has
 * read and approved them with `sozoro-bridge trust-hooks`. The running Bridge
 * only reads approvals. A paired app, an agent, a bot or a resumed session can
 * create and remove worktrees, but none of them can make the hooks run.
 *
 * An approval covers one project directory and its whole worktree setup: the
 * hook commands, and the copy rules and `.worktreeinclude` patterns that
 * decide which files of the main checkout are in the worktree when the hooks
 * run. Any change to one of them needs a new approval. Approvals live outside
 * every repository, in a file only the Bridge's user can write. It is in the
 * Bridge's data directory, where no session may work, and an agent cannot
 * start a worker in a directory that contains it (see isBridgeDataPath and
 * holdsHookApprovals). The copy steps of worktree creation cannot write
 * outside the new worktree (see WorktreeWriter in worktree.ts).
 */

export type HookTrust = "approved" | "unapproved" | "changed";

interface HookApproval {
  configHash: string;
  approvedAt: string;
}

/**
 * `~/.ccpocket/worktree-hook-trust.json`.
 * `SOZORO_WORKTREE_HOOK_TRUST_FILE` overrides the path (tests, extra Bridges).
 */
export function hookTrustPath(
  env: NodeJS.ProcessEnv = process.env,
  home = homedir(),
): string {
  return (
    readBrandEnv("WORKTREE_HOOK_TRUST_FILE", env)?.trim() ||
    join(home, ".ccpocket", "worktree-hook-trust.json")
  );
}

/**
 * Hash of what the Bridge takes from `.gtrconfig` and `.worktreeinclude`, in
 * file order. The copy rules and include patterns are part of it: they put
 * files of the main checkout, uncommitted and git-ignored ones included, into
 * the new worktree before the hooks run there.
 */
export function hashConfig(config: WorktreeConfig): string {
  const { copy, hook, worktreeInclude } = config;
  return createHash("sha256")
    .update(
      JSON.stringify([
        hook.postCreate,
        hook.preRemove,
        copy.include,
        copy.exclude,
        copy.includeDirs,
        copy.excludeDirs,
        worktreeInclude,
      ]),
    )
    .digest("hex");
}

/**
 * [path] as the filesystem names it: symlinks resolved and, where names are
 * case-insensitive, in the stored letter case. The Bridge and `trust-hooks`
 * both name projects this way, so a directory has one approval however its
 * path was typed. Parts that do not exist are kept as given.
 */
export function canonicalPath(path: string): string {
  const resolved = resolve(path);
  try {
    return realpathSync.native(resolved);
  } catch {
    const parent = dirname(resolved);
    return parent === resolved ? resolved : join(canonicalPath(parent), basename(resolved));
  }
}

function unreliableFile(file: string): Error {
  return new Error(
    `${file} is not as trust-hooks writes it: a regular file with mode 0600 that belongs ` +
      "to the Bridge's user. Check it, then remove it or correct it",
  );
}

/**
 * Throws unless only the Bridge's user can put a file into [dir]: the user
 * owns it and nobody else may write to it. Not checked on Windows.
 */
function requirePrivateDirectory(dir: string): void {
  if (process.platform === "win32") return;
  const stat = statSync(dir);
  if (stat.uid !== process.getuid?.() || (stat.mode & 0o022) !== 0) {
    throw new Error(
      `${dir} must belong to the Bridge's user and be writable by nobody else (chmod go-w), ` +
        "or hook approvals in it do not count",
    );
  }
}

/**
 * Approvals by project path. Throws when the file cannot be relied on.
 *
 * Only a file as `trust-hooks` leaves it counts: a regular file, not a link,
 * that belongs to the Bridge's user with mode 0600, in a directory that user
 * owns and nobody else can write. A file that got there another way, copied
 * out of a checkout for instance, normally has another mode and is ignored.
 * This is a second barrier, not the first: with a umask of 077 every new file
 * has mode 0600. Windows has no such modes; there only the kind of file is
 * checked.
 */
function readApprovals(file: string): Record<string, HookApproval> {
  const refuse = (): never => {
    throw unreliableFile(file);
  };
  let content: string;
  let fd: number;
  try {
    // Never through a link: the checks below are made on the opened file.
    // Nor waiting for a writer, should the name be a pipe.
    const openFlags =
      process.platform === "win32"
        ? fsConstants.O_RDONLY
        : fsConstants.O_RDONLY |
          (fsConstants.O_NOFOLLOW ?? 0) |
          (fsConstants.O_NONBLOCK ?? 0);
    fd = openSync(file, openFlags);
  } catch (err) {
    const { code } = err as NodeJS.ErrnoException;
    if (code === "ENOENT") return {};
    if (code === "ELOOP" || code === "EMLINK") refuse();
    throw err;
  }
  try {
    const stat = fstatSync(fd);
    if (!stat.isFile() || lstatSync(file).isSymbolicLink()) refuse();
    if (
      process.platform !== "win32" &&
      (stat.uid !== process.getuid?.() || (stat.mode & 0o777) !== 0o600)
    ) {
      refuse();
    }
    requirePrivateDirectory(dirname(file));
    content = readFileSync(fd, "utf-8");
  } finally {
    closeSync(fd);
  }
  let parsed: { version?: unknown; projects?: unknown } | null;
  try {
    parsed = JSON.parse(content);
  } catch {
    parsed = null;
  }
  if (
    parsed === null ||
    parsed.version !== 1 ||
    typeof parsed.projects !== "object" ||
    parsed.projects === null
  ) {
    throw new Error(`${file} is not a hook approval file this Bridge can read`);
  }
  return parsed.projects as Record<string, HookApproval>;
}

function writeApprovals(file: string, projects: Record<string, HookApproval>): void {
  mkdirSync(dirname(file), { recursive: true, mode: 0o700 });
  // Nothing is recorded where the Bridge would not rely on it.
  requirePrivateDirectory(dirname(file));
  const tmp = `${file}.${process.pid}.tmp`;
  writeFileSync(tmp, `${JSON.stringify({ version: 1, projects }, null, 2)}\n`, {
    mode: 0o600,
  });
  // writeFileSync keeps the mode of an existing file; enforce it.
  chmodSync(tmp, 0o600);
  renameSync(tmp, file);
}

/**
 * Whether [config] is what was approved for the project in [projectPath],
 * the directory that holds the `.gtrconfig`. An unreadable approval file
 * approves nothing.
 */
export function hookTrust(
  projectPath: string,
  config: WorktreeConfig,
  file = hookTrustPath(),
): HookTrust {
  const project = canonicalPath(projectPath);
  let approval: HookApproval | undefined;
  try {
    const approvals = readApprovals(file);
    if (Object.hasOwn(approvals, project)) approval = approvals[project];
  } catch (err) {
    console.error(
      `[worktree] Ignoring hook approvals: ${err instanceof Error ? err.message : String(err)}`,
    );
    return "unapproved";
  }
  if (typeof approval?.configHash !== "string") return "unapproved";
  return approval.configHash === hashConfig(config) ? "approved" : "changed";
}

/** Record that the person at this machine approved [config] for [projectPath]. */
export function approveHooks(
  projectPath: string,
  config: WorktreeConfig,
  file = hookTrustPath(),
): void {
  writeApprovals(file, {
    ...readApprovals(file),
    [canonicalPath(projectPath)]: {
      configHash: hashConfig(config),
      approvedAt: new Date().toISOString(),
    },
  });
}

/** Forget the approval for [projectPath]. Returns false when there was none. */
export function revokeHooks(projectPath: string, file = hookTrustPath()): boolean {
  const project = canonicalPath(projectPath);
  const approvals = readApprovals(file);
  if (!Object.hasOwn(approvals, project)) return false;
  delete approvals[project];
  writeApprovals(file, approvals);
  return true;
}

// ---- Keeping approvals out of reach of agent sessions ----

/** The Bridge's own data directory: its keys, settings and hook approvals. */
export function bridgeDataDir(home = homedir()): string {
  return join(home, ".ccpocket");
}

/** Device and inode of the directory at [path], or undefined when there is none. */
function directoryId(path: string): string | undefined {
  try {
    const stat = statSync(path, { bigint: true });
    // Some filesystems report no inode; such a directory has no identity.
    return stat.isDirectory() && stat.ino !== 0n ? `${stat.dev}:${stat.ino}` : undefined;
  } catch {
    return undefined;
  }
}

/**
 * Whether [path] is the directory [dir] or inside it, whatever either is
 * called. Names are compared first. A directory can also have a second name
 * that realpath leaves alone (on macOS, `/System/Volumes/Data/Users/...` for
 * `/Users/...`), so the directories from [path] upwards are compared with
 * [dir] by device and inode as well.
 */
export function isWithinDirectory(path: string, dir: string): boolean {
  if (isPathWithinAllowedDirectory(canonicalPath(path), canonicalPath(dir))) return true;
  const id = directoryId(dir);
  if (id === undefined) return false;
  for (let current = resolve(path); ; current = dirname(current)) {
    if (directoryId(current) === id) return true;
    if (dirname(current) === current) return false;
  }
}

/**
 * Whether [path] is the Bridge's data directory or inside it. No session,
 * worker or worktree is rooted there: an agent edits the files of its working
 * directory without asking, and these are for the person at this machine to
 * change.
 */
export function isBridgeDataPath(path: string, dataDir = bridgeDataDir()): boolean {
  return isWithinDirectory(path, dataDir);
}

/** What a session, worker or worktree is told when it is refused that place. */
export function bridgeDataPathError(path: string): string {
  return `${path} is in the Bridge's own data directory (${bridgeDataDir()}), which sessions and worktrees cannot use.`;
}

/**
 * Whether the approval file is in [path], so that a session working there
 * could write it: its own directory, the home directory, and above.
 */
export function holdsHookApprovals(path: string, file = hookTrustPath()): boolean {
  return isWithinDirectory(file, path);
}

/**
 * A hook command as text that shows every character. Control and
 * direction-changing characters are escaped, so a command cannot hide part of
 * itself on the terminal or in the chat where it is reviewed.
 */
export function printableHook(command: string): string {
  return command.replace(
    /[\u0000-\u001f\u007f-\u009f\u200b-\u200f\u2028-\u202e\u2066-\u2069\ufeff]/g,
    (char) => `\\u{${char.codePointAt(0)!.toString(16)}}`,
  );
}

function shellQuote(
  value: string,
  platform: NodeJS.Platform = process.platform,
): string {
  if (platform === "win32") {
    // PowerShell single-quoted string: prevents `$()` / `$env:` expansion.
    return `'${value.replaceAll("'", "''")}'`;
  }
  return /^[\w@%+=:,./-]+$/.test(value) ? value : `'${value.replace(/'/g, `'\\''`)}'`;
}

/** The command that shows the hooks of [projectPath] and approves them. */
export function trustHooksCommand(
  projectPath: string,
  platform: NodeJS.Platform = process.platform,
): string {
  return printableHook(
    `npx --yes ${BRIDGE_STABLE_PACKAGE_SPEC} trust-hooks ${shellQuote(projectPath, platform)}`,
  );
}

/** Why the hooks of [projectPath] did not run and how to approve them. */
export function hooksNotApprovedText(
  trust: Exclude<HookTrust, "approved">,
  projectPath: string,
): string {
  const reason =
    trust === "changed"
      ? "The hooks, copy rules or .worktreeinclude of this project changed since they were approved"
      : "The hooks in this project's .gtrconfig have not been approved";
  return (
    `${reason} on the Bridge machine. To review and approve them, run there:\n` +
    `  ${trustHooksCommand(canonicalPath(projectPath))}`
  );
}
