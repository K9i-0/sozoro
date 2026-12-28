import { exec, execFileSync, spawnSync } from "node:child_process";
import { promisify } from "node:util";
import {
  constants as fsConstants,
  copyFileSync,
  mkdtempSync,
  rmSync,
  existsSync,
  lstatSync,
  readFileSync,
  mkdirSync,
  readdirSync,
  readlinkSync,
  renameSync,
  statSync,
  symlinkSync,
  realpathSync,
  writeFileSync,
  type Dirent,
} from "node:fs";
import { tmpdir } from "node:os";
import { join, dirname, basename, isAbsolute, normalize, relative, resolve, sep } from "node:path";
import { isPathWithinAllowedDirectory } from "./path-utils.js";
import { assertBranchName } from "./git-operations.js";
import { closeStdin, fillWorktreeByCloning, git, worktreeCloneEnabled } from "./worktree-clone.js";
import {
  bridgeDataPathError,
  canonicalPath,
  hookTrust,
  hooksNotApprovedText,
  isBridgeDataPath,
  printableHook,
} from "./worktree-hook-trust.js";

const execAsync = promisify(exec);

// ---- Types ----

export interface WorktreeInfo {
  worktreePath: string;
  branch: string;
  projectPath: string;
  head?: string;
  /**
   * Setup steps that failed or were skipped after `git worktree add`
   * succeeded (file copy, postCreate hooks). The worktree is still usable; the
   * session shows these in its chat so the user does not miss a half-prepared
   * checkout.
   */
  setupErrors?: string[];
  /** The postCreate hooks that ran. The session shows these in its chat too. */
  setupNotices?: string[];
}

export interface GtrConfig {
  copy: {
    include: string[];
    exclude: string[];
    includeDirs: string[];
    excludeDirs: string[];
  };
  hook: {
    postCreate: string[];
    preRemove: string[];
  };
}

/** Everything a project says about setting up its new worktrees. */
export interface WorktreeConfig extends GtrConfig {
  /** The patterns of `.worktreeinclude`, in file order. */
  worktreeInclude: string[];
}

// ---- .gtrconfig Parser ----

/** Parse a .gtrconfig file (gitconfig format) from the given directory. */
export function parseGtrConfig(projectPath: string): GtrConfig {
  const config: GtrConfig = {
    copy: { include: [], exclude: [], includeDirs: [], excludeDirs: [] },
    hook: { postCreate: [], preRemove: [] },
  };

  const configPath = join(projectPath, ".gtrconfig");
  if (!existsSync(configPath)) return config;

  const content = readFileSync(configPath, "utf-8");
  let currentSection = "";

  for (const rawLine of content.split("\n")) {
    const line = rawLine.trim();
    if (line === "" || line.startsWith("#") || line.startsWith(";")) continue;

    // Section header: [copy], [hook], etc.
    const sectionMatch = line.match(/^\[(\w+)\]$/);
    if (sectionMatch) {
      currentSection = sectionMatch[1].toLowerCase();
      continue;
    }

    // Key = value
    const kvMatch = line.match(/^(\w+)\s*=\s*(.+)$/);
    if (!kvMatch) continue;

    const key = kvMatch[1].toLowerCase();
    const value = kvMatch[2].trim();

    if (currentSection === "copy") {
      switch (key) {
        case "include": config.copy.include.push(value); break;
        case "exclude": config.copy.exclude.push(value); break;
        case "includedirs": config.copy.includeDirs.push(value); break;
        case "excludedirs": config.copy.excludeDirs.push(value); break;
      }
    } else if (currentSection === "hook" || currentSection === "hooks") {
      switch (key) {
        case "postcreate": config.hook.postCreate.push(value); break;
        case "preremove": config.hook.preRemove.push(value); break;
      }
    }
  }

  return config;
}

// ---- Glob Matching ----

const REGEX_SPECIAL = /[\\.+^$()|[\]]/g;

/**
 * Simple glob pattern matcher supporting:
 * - `*` matches any characters except `/`
 * - `**` or `*` followed by `*` matches any path segments (including none)
 * - `?` matches a single character except `/`
 */
export function matchGlob(pattern: string, filePath: string): boolean {
  let regex = "";
  let i = 0;
  while (i < pattern.length) {
    if (pattern[i] === "*" && pattern[i + 1] === "*") {
      if (pattern[i + 2] === "/") {
        // zero or more directory segments
        regex += "(.*/)?";
        i += 3;
      } else {
        // match everything
        regex += ".*";
        i += 2;
      }
    } else if (pattern[i] === "*") {
      regex += "[^/]*";
      i++;
    } else if (pattern[i] === "?") {
      regex += "[^/]";
      i++;
    } else {
      regex += pattern[i].replace(REGEX_SPECIAL, "\\$&");
      i++;
    }
  }
  return new RegExp("^" + regex + "$").test(filePath);
}

// ---- Worktree Path Computation ----

/** Compute the worktrees root directory for a project. */
export function worktreesRoot(projectPath: string): string {
  return join(dirname(projectPath), basename(projectPath) + "-worktrees");
}

/** Compute the full worktree path for a branch. Slashes in branch names are converted to dashes for the directory name. */
export function worktreePath(projectPath: string, branch: string): string {
  const dirName = branch.replace(/\//g, "-");
  return join(worktreesRoot(projectPath), dirName);
}

/** Generate a default branch name for a session. */
export function defaultBranch(sessionId: string): string {
  return "ccpocket/" + sessionId;
}

// ---- File Copy ----

/** Walk a directory recursively and return relative file paths. */
function walkFiles(dir: string, baseDir?: string): string[] {
  const base = baseDir ?? dir;
  const results: string[] = [];
  try {
    for (const entry of readdirSync(dir, { withFileTypes: true })) {
      const fullPath = join(dir, entry.name);
      if (entry.isDirectory()) {
        results.push(...walkFiles(fullPath, base));
      } else {
        results.push(relative(base, fullPath));
      }
    }
  } catch { /* skip unreadable directories */ }
  return results;
}

function lstatIfExists(path: string) {
  try {
    return lstatSync(path);
  } catch (err) {
    if ((err as NodeJS.ErrnoException).code === "ENOENT") return undefined;
    throw err;
  }
}

/**
 * Copies files into a new worktree and nowhere else.
 *
 * A worktree is a checkout of repository content. A directory on the way to
 * a file, or the file's own name, can be a symlink there, and a copy that
 * followed it would write wherever the repository pointed: into the Bridge's
 * data directory, for one. So every directory is looked at with lstat on the
 * way down, a symlink is followed only to a directory that is still inside
 * the worktree, and a file is never opened for writing: it is created under a
 * name that does not exist, and an existing file is replaced by renaming over
 * it. A symlink where the file should go is refused.
 *
 * Both copy steps run without yielding, so no other Bridge code runs between
 * a check here and the write that follows it.
 */
class WorktreeWriter {
  private readonly root: string;
  /** The real directory of each relative directory seen; undefined when refused. */
  private readonly directories = new Map<string, string | undefined>();

  constructor(worktreePath: string) {
    this.root = realpathSync.native(worktreePath);
  }

  /**
   * The real directory in the worktree for [relDir], created when missing.
   * Undefined when the path leaves the worktree or is not a directory.
   */
  private directory(relDir: string): string | undefined {
    if (relDir === ".") return this.root;
    if (this.directories.has(relDir)) return this.directories.get(relDir);
    let real: string | undefined;
    const parent = this.directory(dirname(relDir));
    if (parent !== undefined) {
      const path = join(parent, basename(relDir));
      try {
        const stat = lstatIfExists(path);
        if (stat === undefined) {
          mkdirSync(path);
          real = path;
        } else if (stat.isDirectory()) {
          real = path;
        } else if (stat.isSymbolicLink()) {
          const target = realpathSync.native(path);
          if (statSync(target).isDirectory() && isPathWithinAllowedDirectory(target, this.root)) {
            real = target;
          }
        }
      } catch { /* unusable; the caller reports it */ }
    }
    this.directories.set(relDir, real);
    return real;
  }

  /** Why nothing goes into [relDir], naming the part of the path that is refused. */
  private refusal(relDir: string): string {
    let refused = relDir;
    while (dirname(refused) !== "." && this.directory(dirname(refused)) === undefined) {
      refused = dirname(refused);
    }
    return `Did not copy into ${refused}: in the new worktree that is a symlink out of the worktree, or not a directory.`;
  }

  /**
   * Copies the file or symlink [src] to [relPath] in the worktree. An existing
   * file is replaced when [replace] is set and kept otherwise. Returns why
   * nothing was copied, when that needs reporting.
   */
  copy(src: string, relPath: string, replace: boolean): string | undefined {
    const rel = normalize(relPath);
    if (isAbsolute(rel) || rel === ".." || rel.startsWith(`..${sep}`)) {
      return `Did not copy ${relPath}: it is not a path inside the worktree.`;
    }
    const dir = this.directory(dirname(rel));
    if (dir === undefined) return this.refusal(dirname(rel));
    const dest = join(dir, basename(rel));
    try {
      const source = lstatSync(src);
      if (!source.isFile() && !source.isSymbolicLink()) return undefined;
      const create = (path: string): void => {
        if (source.isSymbolicLink()) {
          // As cpSync does: a link to what the source link points at.
          symlinkSync(resolve(dirname(src), readlinkSync(src)), path);
        } else {
          // Exclusive, so a link that appears at this name is never opened.
          copyFileSync(src, path, fsConstants.COPYFILE_EXCL);
        }
      };
      const existing = lstatIfExists(dest);
      if (existing === undefined) {
        create(dest);
        return undefined;
      }
      if (!replace) return undefined;
      if (existing.isSymbolicLink()) return `Did not copy ${relPath}: in the new worktree it is a symlink.`;
      if (existing.isDirectory()) return `Did not copy ${relPath}: in the new worktree it is a directory.`;
      // rename() replaces the name itself and follows nothing.
      const temporary = `${dest}.sozoro-copy-${process.pid}`;
      create(temporary);
      try {
        renameSync(temporary, dest);
      } catch (err) {
        rmSync(temporary, { force: true });
        throw err;
      }
    } catch (err) {
      // Something took the name meanwhile: an existing file, to be kept.
      if (!replace && (err as NodeJS.ErrnoException).code === "EEXIST") return undefined;
      return `Could not copy ${relPath}: ${errorText(err)}`;
    }
    return undefined;
  }

  /**
   * Copies the directory [srcDir] to the top-level directory [name] of the
   * worktree, merging into what is there. Returns what was not copied.
   */
  copyTree(srcDir: string, name: string): string[] {
    if (lstatIfExists(join(this.root, name))?.isSymbolicLink()) {
      return [`Did not copy the directory ${name}: in the new worktree it is a symlink.`];
    }
    const problems: string[] = [];
    const walk = (dir: string, rel: string): void => {
      if (this.directory(rel) === undefined) {
        problems.push(this.refusal(rel));
        return;
      }
      let entries: Dirent[];
      try {
        entries = readdirSync(dir, { withFileTypes: true });
      } catch (err) {
        problems.push(`Could not copy ${rel}: ${errorText(err)}`);
        return;
      }
      for (const entry of entries) {
        if (entry.isDirectory()) {
          walk(join(dir, entry.name), join(rel, entry.name));
        } else {
          const problem = this.copy(join(dir, entry.name), join(rel, entry.name), true);
          if (problem) problems.push(problem);
        }
      }
    };
    walk(srcDir, name);
    return problems;
  }
}

/**
 * Copy files from the project into the new worktree at [destPath] based on
 * .gtrconfig patterns. Returns a message for each file or directory that was
 * not copied instead of throwing.
 */
export function copyConfiguredFiles(
  projectPath: string,
  destPath: string,
  config: GtrConfig,
): string[] {
  const { include, exclude, includeDirs, excludeDirs } = config.copy;
  const problems: string[] = [];
  const writer = new WorktreeWriter(destPath);

  // Copy individual files matching include/exclude patterns
  if (include.length > 0) {
    const allFiles = walkFiles(projectPath);
    for (const file of allFiles) {
      const included = include.some((pat) => matchGlob(pat, file));
      const excluded = exclude.some((pat) => matchGlob(pat, file));
      if (included && !excluded) {
        const problem = writer.copy(join(projectPath, file), file, true);
        if (problem) problems.push(problem);
      }
    }
  }

  // Copy entire directories matching includeDirs/excludeDirs
  if (includeDirs.length > 0) {
    try {
      const entries = readdirSync(projectPath, { withFileTypes: true });
      for (const entry of entries) {
        if (!entry.isDirectory()) continue;
        const included = includeDirs.some((pat) => matchGlob(pat, entry.name));
        const excluded = excludeDirs.some((pat) => matchGlob(pat, entry.name));
        if (included && !excluded) {
          problems.push(...writer.copyTree(join(projectPath, entry.name), entry.name));
        }
      }
    } catch { /* skip if project directory can't be listed */ }
  }
  // One refused directory answers for every file below it.
  return [...new Set(problems)];
}

// ---- .worktreeinclude ----

/**
 * Files listing gitignored paths to copy into a new worktree, in gitignore
 * syntax. Claude Code and the Codex app read `.worktreeinclude`, so one file
 * serves every provider. Antigravity documents no local equivalent as of agy
 * 1.6.1 (its `.agents/environment.json` is for remote agents). Add a name here
 * if a tool introduces its own list with the same semantics.
 */
export const WORKTREE_INCLUDE_FILES = [".worktreeinclude"] as const;

const GIT_LIST_MAX_BUFFER = 64 * 1024 * 1024;

/** NUL-separated git output as a list. */
function gitList(args: string[], cwd: string, input?: string): string[] {
  const result = spawnSync("git", args, {
    cwd,
    input,
    encoding: "utf-8",
    maxBuffer: GIT_LIST_MAX_BUFFER,
  });
  if (result.error) throw result.error;
  // check-ignore exits 1 when nothing matched.
  if (result.status === 1 && args[0] === "check-ignore") return [];
  if (result.status !== 0) {
    throw new Error(`git ${args[0]} failed: ${result.stderr.trim()}`);
  }
  return result.stdout.split("\0").filter(Boolean);
}

/**
 * Which of [paths] the patterns in [includeFile] match, by gitignore rules.
 * The check runs in an empty repository whose only exclude list is the
 * include file, so the project's own .gitignore files play no part. A
 * trailing `/` marks a path as a directory.
 */
function matchIncludePatterns(includeFile: string, paths: string[]): Set<string> {
  if (paths.length === 0) return new Set();
  const probe = mkdtempSync(join(tmpdir(), "sozoro-worktreeinclude-"));
  try {
    execFileSync("git", ["init", "-q"], { cwd: probe, stdio: "ignore" });
    copyFileSync(includeFile, join(probe, ".git", "info", "exclude"));
    return new Set(
      gitList(["check-ignore", "--no-index", "-z", "--stdin"], probe, paths.join("\0") + "\0"),
    );
  } finally {
    rmSync(probe, { recursive: true, force: true });
  }
}

/** Leading literal path of each positive pattern, e.g. `config/` for `/config/*.json`. */
function patternPrefixes(includeFile: string): string[] {
  const prefixes: string[] = [];
  for (const raw of readFileSync(includeFile, "utf-8").split(/\r?\n/)) {
    const line = raw.trim();
    if (!line || line.startsWith("#") || line.startsWith("!")) continue;
    const literal = line.replace(/^\//, "").split(/[*?[]/)[0];
    if (literal.includes("/")) prefixes.push(literal);
  }
  return prefixes;
}

// Pathspecs go on the command line; stay well under the Windows limit.
const MAX_PRUNE_ARGS_LENGTH = 24_000;

/**
 * The patterns of the project's include files, in file order, without the
 * blank lines and comments git skips. They are read once per worktree: the
 * same list is matched, checked against the approval and shown for approval.
 */
export function readWorktreeInclude(projectPath: string): string[] {
  return WORKTREE_INCLUDE_FILES.flatMap((name) => {
    const file = join(projectPath, name);
    if (!existsSync(file)) return [];
    return readFileSync(file, "utf-8")
      .split(/\r?\n/)
      .filter((line) => line.trim() !== "" && !line.startsWith("#"));
  });
}

/**
 * Relative paths in [projectPath] that match the include [patterns] and are
 * ignored by git. Git does the matching, so negation, anchoring and `**` follow
 * gitignore rules, and tracked or merely untracked files are never listed,
 * matching Claude Code and Codex.
 *
 * Directories git ignores as a whole (node_modules, build output) are not
 * searched file by file: such a directory is copied when a pattern matches
 * the directory itself, or searched when a pattern names a path inside it.
 * An unanchored pattern such as `.env` therefore does not reach
 * `node_modules/x/.env`. Searching them all took seconds on large projects.
 */
export function listWorktreeIncludeFiles(
  projectPath: string,
  patterns = readWorktreeInclude(projectPath),
): string[] {
  const paths = new Set<string>();
  if (patterns.length === 0) return [];
  // Git reads the patterns from a private copy, not from the project again.
  const snapshot = mkdtempSync(join(tmpdir(), "sozoro-worktreeinclude-"));
  try {
    const includeFile = join(snapshot, "patterns");
    writeFileSync(includeFile, `${patterns.join("\n")}\n`);
    collectWorktreeIncludeFiles(projectPath, includeFile, paths);
  } finally {
    rmSync(snapshot, { recursive: true, force: true });
  }
  return [...paths].sort();
}

function collectWorktreeIncludeFiles(
  projectPath: string,
  includeFile: string,
  paths: Set<string>,
): void {

  // `--directory` also folds an untracked folder that merely holds ignored
  // files; keep only folders an ignore rule matches themselves.
  const collapsedDirs = gitList(
    ["ls-files", "-z", "--others", "--ignored", "--exclude-standard", "--directory"],
    projectPath,
  ).filter((entry) => entry.endsWith("/"));
  const ignoredDirs = collapsedDirs.length === 0 ? [] : gitList(
    ["check-ignore", "-z", "--stdin"],
    projectPath,
    collapsedDirs.join("\0") + "\0",
  );

  {
    const wholeDirs = matchIncludePatterns(includeFile, ignoredDirs);
    const prefixes = patternPrefixes(includeFile);
    const pruned = ignoredDirs.filter(
      (dir) => !prefixes.some((prefix) => prefix.startsWith(dir)),
    );
    const pruneArgs = pruned.map((dir) => `:(exclude,literal)${dir.slice(0, -1)}`);
    const pruneLength = pruneArgs.reduce((sum, arg) => sum + arg.length + 1, 0);

    const matched = gitList(
      [
        "ls-files", "-z", "--others", "--ignored", `--exclude-from=${includeFile}`,
        ...(pruneLength <= MAX_PRUNE_ARGS_LENGTH ? ["--", ".", ...pruneArgs] : []),
      ],
      projectPath,
    );
    if (matched.length > 0) {
      for (const path of gitList(
        ["check-ignore", "-z", "--stdin"],
        projectPath,
        matched.join("\0") + "\0",
      )) {
        paths.add(path);
      }
    }
    for (const dir of wholeDirs) {
      for (const file of walkFiles(join(projectPath, dir))) {
        paths.add(dir + file.split(sep).join("/"));
      }
    }
  }
}

/**
 * Copy the files listed by [listWorktreeIncludeFiles] into the new worktree
 * at [destPath]. Existing files are kept and source symlinks are skipped, as
 * in Claude Code and Codex. Returns a message for each failure instead of
 * throwing.
 */
export function copyWorktreeIncludeFiles(
  projectPath: string,
  destPath: string,
  patterns?: string[],
): string[] {
  const errors: string[] = [];
  let files: string[];
  try {
    files = listWorktreeIncludeFiles(projectPath, patterns ?? readWorktreeInclude(projectPath));
  } catch (err) {
    return [`Could not read .worktreeinclude: ${errorText(err)}`];
  }
  let writer: WorktreeWriter | undefined;
  for (const file of files) {
    const srcFile = join(projectPath, file);
    try {
      if (!lstatSync(srcFile).isFile()) continue;
      writer ??= new WorktreeWriter(destPath);
    } catch (err) {
      errors.push(`Could not copy ${file}: ${errorText(err)}`);
      continue;
    }
    const problem = writer.copy(srcFile, file, false);
    if (problem) errors.push(problem);
  }
  // One refused directory answers for every file below it.
  return [...new Set(errors)];
}

function errorText(err: unknown): string {
  return err instanceof Error ? err.message : String(err);
}

/** The command's own error output, trimmed for a chat message. */
function hookFailureText(err: unknown): string {
  const stderr = (err as { stderr?: unknown }).stderr;
  const detail =
    typeof stderr === "string" && stderr.trim() ? stderr.trim() : errorText(err);
  return detail.length > 1000 ? `…${detail.slice(-1000)}` : detail;
}

/** A preRemove hook that runs longer is stopped, so a removal always ends. */
const PRE_REMOVE_HOOK_TIMEOUT_MS = 120_000;

/** Runs an approved hook command in [cwd] without blocking the Bridge. */
async function runHook(cmd: string, cwd: string, timeout?: number): Promise<void> {
  const hook = execAsync(cmd, {
    cwd,
    encoding: "utf-8",
    // SIGKILL, because a hook that ignores SIGTERM would never end.
    ...(timeout ? { timeout, killSignal: "SIGKILL" as const } : {}),
  });
  closeStdin(hook.child);
  await hook;
}

/** Whether two paths name the same file, whichever way each is spelled. */
function isSamePath(a: string, b: string): boolean {
  return relative(canonicalPath(a), canonicalPath(b)) === "";
}

// ---- Config Resolution ----

/** Resolve worktree configuration from .gtrconfig and .worktreeinclude. */
export function getWorktreeConfig(projectPath: string): WorktreeConfig {
  return { ...parseGtrConfig(projectPath), worktreeInclude: readWorktreeInclude(projectPath) };
}

// ---- Core Worktree Operations ----

/** Resolve a project path, following symlinks to get the real path. */
export function resolveProject(projectPath: string): string {
  return realpathSync(resolve(projectPath));
}

/**
 * The main checkout when `path` is the top of a linked worktree, or undefined.
 * A worktree created from there would otherwise nest beside the linked one.
 */
export async function mainCheckoutOf(path: string): Promise<string | undefined> {
  const resolved = resolveProject(path);
  let lines: string[];
  try {
    const { stdout } = await git(
      ["rev-parse", "--path-format=absolute", "--show-toplevel", "--git-dir", "--git-common-dir"],
      resolved,
    );
    lines = stdout.trim().split("\n");
  } catch {
    return undefined;
  }
  const [top, gitDir, commonDir] = lines;
  if (!commonDir || gitDir === commonDir || basename(commonDir) !== ".git") return undefined;
  return realpathSync(top) === resolved ? dirname(commonDir) : undefined;
}

/** Create a git worktree for a session. */
export async function createWorktree(
  projectPath: string,
  sessionId: string,
  branch?: string,
): Promise<WorktreeInfo> {
  // Every git call is asynchronous: checking out a large repository takes
  // minutes, and the Bridge must keep serving other sessions meanwhile.
  const resolvedProject = resolveProject(projectPath);
  if (isBridgeDataPath(resolvedProject)) throw new Error(bridgeDataPathError(resolvedProject));
  const branchName = branch || defaultBranch(sessionId);
  assertBranchName(branchName);
  const wtRoot = worktreesRoot(resolvedProject);
  const wtPath = worktreePath(resolvedProject, branchName);
  if (!isUnderWorktreesRoot(wtPath, wtRoot)) {
    throw new Error(`Invalid branch name: ${branchName}`);
  }

  // Ensure the worktrees root directory exists
  mkdirSync(wtRoot, { recursive: true });

  // Check if a local branch already exists. Only refs/heads counts: a tag,
  // SHA or remote ref with the same name would be checked out detached.
  let branchExists = false;
  try {
    await git(["show-ref", "--verify", "--quiet", `refs/heads/${branchName}`], resolvedProject);
    branchExists = true;
  } catch { /* branch does not exist */ }

  // Create worktree
  if (branchExists) {
    await git(["worktree", "add", wtPath, branchName], resolvedProject);
  } else if (worktreeCloneEnabled()) {
    // A new branch starts at the main checkout's HEAD, so its unchanged
    // files can be cloned instead of written again.
    await git(["worktree", "add", "--no-checkout", "-b", branchName, wtPath], resolvedProject);
    let filled = false;
    try {
      filled = await fillWorktreeByCloning(resolvedProject, wtPath);
    } catch (err) {
      console.error(`[worktree] Cloning into ${wtPath} failed, checking out instead: ${errorText(err)}`);
    }
    if (!filled) await git(["reset", "--hard", "--quiet", "HEAD"], wtPath);
  } else {
    await git(["worktree", "add", "-b", branchName, wtPath], resolvedProject);
  }

  // The worktree exists from here on. Later steps report failures instead of
  // throwing, so the session still runs in the worktree, not the main checkout.
  const setupErrors: string[] = [];

  // Copy files: .gtrconfig first (overwrites), then .worktreeinclude (keeps
  // existing files), so .gtrconfig wins when both list the same file. The
  // project's setup is read once here; what is copied, what is checked
  // against the approval and what runs all come from this one reading.
  const config: WorktreeConfig = {
    copy: { include: [], exclude: [], includeDirs: [], excludeDirs: [] },
    hook: { postCreate: [], preRemove: [] },
    worktreeInclude: [],
  };
  try {
    Object.assign(config, parseGtrConfig(resolvedProject));
  } catch (err) {
    setupErrors.push(`Could not apply .gtrconfig: ${errorText(err)}`);
  }
  try {
    config.worktreeInclude = readWorktreeInclude(resolvedProject);
  } catch (err) {
    setupErrors.push(`Could not read .worktreeinclude: ${errorText(err)}`);
  }

  // The postCreate hooks come with the repository, so they run only while the
  // whole setup, copy rules and include patterns with it, is the one approved
  // on this machine; this path never approves any, whoever asked for the
  // worktree. That is settled here, before anything is copied: no file the
  // copy steps write can count as an approval for this worktree. Nothing
  // from the reading above to the last copy below yields.
  const { postCreate } = config.hook;
  const trust = postCreate.length > 0 ? hookTrust(resolvedProject, config) : "approved";

  try {
    setupErrors.push(...copyConfiguredFiles(resolvedProject, wtPath, config));
  } catch (err) {
    setupErrors.push(`Could not apply .gtrconfig: ${errorText(err)}`);
  }
  setupErrors.push(...copyWorktreeIncludeFiles(resolvedProject, wtPath, config.worktreeInclude));

  const setupNotices: string[] = [];
  if (trust !== "approved") {
    setupErrors.push(
      `Skipped ${postCreate.length} postCreate hook(s). ` +
        `${hooksNotApprovedText(trust, resolvedProject)}\nSkipped:\n` +
        postCreate.map((cmd) => `  ${printableHook(cmd)}`).join("\n"),
    );
  } else {
    for (const cmd of postCreate) {
      try {
        await runHook(cmd, wtPath);
        setupNotices.push(`Ran postCreate hook: ${printableHook(cmd)}`);
      } catch (err) {
        setupErrors.push(`postCreate hook failed: ${cmd}\n${hookFailureText(err)}`);
      }
    }
  }
  for (const notice of setupNotices) {
    console.log(`[worktree] ${notice} (in ${wtPath})`);
  }
  for (const error of setupErrors) {
    console.error(`[worktree] ${error}`);
  }

  // Get HEAD commit
  let head: string | undefined;
  try {
    head = (await git(["rev-parse", "HEAD"], wtPath)).stdout.trim();
  } catch { /* ignore */ }

  return {
    worktreePath: wtPath,
    branch: branchName,
    projectPath: resolvedProject,
    head,
    ...(setupErrors.length > 0 ? { setupErrors } : {}),
    ...(setupNotices.length > 0 ? { setupNotices } : {}),
  };
}

/**
 * Remove a git worktree of [projectPath]. Nothing runs and nothing is removed
 * unless [wtPath] is one of the worktrees listWorktrees() reports, and the
 * project's preRemove hooks, if any, are the ones approved on this machine.
 */
export async function removeWorktree(
  projectPath: string,
  wtPath: string,
  hookTimeoutMs = PRE_REMOVE_HOOK_TIMEOUT_MS,
): Promise<void> {
  const resolvedProject = resolveProject(projectPath);

  const worktree = listWorktrees(resolvedProject).find((wt) =>
    isSamePath(wt.worktreePath, wtPath),
  );
  if (!worktree) {
    throw new Error(`${wtPath} is not a worktree of ${resolvedProject}`);
  }

  // Run preRemove hooks. A hook cannot run once the worktree is gone, so the
  // worktree stays until the person at this machine has approved the hooks.
  const config = getWorktreeConfig(resolvedProject);
  const { preRemove } = config.hook;
  const trust = preRemove.length > 0 ? hookTrust(resolvedProject, config) : "approved";
  if (trust !== "approved") {
    const message =
      `Worktree not removed: ${preRemove.length} preRemove hook(s) did not run. ` +
      `${hooksNotApprovedText(trust, resolvedProject)}\nThen remove the worktree again.`;
    console.error(`[worktree] ${message}`);
    throw new Error(message);
  }
  for (const cmd of preRemove) {
    try {
      await runHook(cmd, worktree.worktreePath, hookTimeoutMs);
      console.log(
        `[worktree] Ran preRemove hook: ${printableHook(cmd)} (in ${worktree.worktreePath})`,
      );
    } catch (err) {
      const reason = (err as { killed?: boolean }).killed
        ? `stopped after ${hookTimeoutMs} ms`
        : hookFailureText(err);
      console.error(`[worktree] preRemove hook failed: ${cmd}\n${reason}`);
    }
  }

  execFileSync("git", ["worktree", "remove", "--force", "--", worktree.worktreePath], {
    cwd: resolvedProject,
    encoding: "utf-8",
  });
}

/**
 * Whether [worktreePath] is a directory inside [root], not merely a path that
 * shares its prefix. A plain `startsWith` would also accept the sibling
 * directory `<project>-worktrees-legacy/` as part of `<project>-worktrees/`.
 *
 * Git prints worktree paths with forward slashes and its own drive-letter
 * casing, so the comparison goes through the platform-aware path helper.
 */
function isUnderWorktreesRoot(worktreePath: string, root: string): boolean {
  return (
    isPathWithinAllowedDirectory(worktreePath, root) &&
    relative(root, worktreePath) !== ""
  );
}

/** List worktrees for a project (only those under <project>-worktrees/). */
export function listWorktrees(projectPath: string): WorktreeInfo[] {
  const resolvedProject = resolveProject(projectPath);
  const wtRoot = worktreesRoot(resolvedProject);

  let output: string;
  try {
    output = execFileSync("git", ["worktree", "list", "--porcelain"], {
      cwd: resolvedProject,
      encoding: "utf-8",
    });
  } catch {
    return [];
  }

  const worktrees: WorktreeInfo[] = [];
  let currentPath = "";
  let currentHead = "";
  let currentBranch = "";

  for (const line of output.split("\n")) {
    if (line.startsWith("worktree ")) {
      currentPath = line.slice("worktree ".length);
    } else if (line.startsWith("HEAD ")) {
      currentHead = line.slice("HEAD ".length);
    } else if (line.startsWith("branch ")) {
      // branch refs/heads/feature/x -> feature/x
      currentBranch = line.slice("branch ".length).replace(/^refs\/heads\//, "");
    } else if (line === "") {
      // End of entry
      if (currentPath && isUnderWorktreesRoot(currentPath, wtRoot)) {
        worktrees.push({
          worktreePath: currentPath,
          branch: currentBranch,
          projectPath: resolvedProject,
          head: currentHead || undefined,
        });
      }
      currentPath = "";
      currentHead = "";
      currentBranch = "";
    }
  }

  return worktrees;
}

/** Get the current branch of the main repo. */
export function getMainBranch(projectPath: string): string {
  const resolvedProject = resolveProject(projectPath);
  try {
    return execFileSync("git", ["branch", "--show-current"], {
      cwd: resolvedProject,
      encoding: "utf-8",
    }).trim();
  } catch {
    return "";
  }
}

/** Check if a worktree path exists on disk. */
export function worktreeExists(wtPath: string): boolean {
  return existsSync(wtPath);
}
