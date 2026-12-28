import { exec, execFileSync, execSync, spawnSync } from "node:child_process";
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
  cpSync,
  readdirSync,
  statSync,
  realpathSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join, dirname, basename, relative, resolve, sep } from "node:path";
import { isPathWithinAllowedDirectory } from "./path-utils.js";
import { assertBranchName } from "./git-operations.js";
import { closeStdin, fillWorktreeByCloning, git, worktreeCloneEnabled } from "./worktree-clone.js";

const execAsync = promisify(exec);

// ---- Types ----

export interface WorktreeInfo {
  worktreePath: string;
  branch: string;
  projectPath: string;
  head?: string;
  /**
   * Setup steps that failed after `git worktree add` succeeded (file copy,
   * postCreate hooks). The worktree is still usable; the session shows these
   * in its chat so the user does not miss a half-prepared checkout.
   */
  setupErrors?: string[];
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

/** Copy files from source to destination based on .gtrconfig patterns. */
export function copyConfiguredFiles(
  projectPath: string,
  destPath: string,
  config: GtrConfig,
): void {
  const { include, exclude, includeDirs, excludeDirs } = config.copy;

  // Copy individual files matching include/exclude patterns
  if (include.length > 0) {
    const allFiles = walkFiles(projectPath);
    for (const file of allFiles) {
      const included = include.some((pat) => matchGlob(pat, file));
      const excluded = exclude.some((pat) => matchGlob(pat, file));
      if (included && !excluded) {
        const srcFile = join(projectPath, file);
        const destFile = join(destPath, file);
        mkdirSync(dirname(destFile), { recursive: true });
        cpSync(srcFile, destFile, { force: true });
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
          const srcDir = join(projectPath, entry.name);
          const destDir = join(destPath, entry.name);
          cpSync(srcDir, destDir, { recursive: true, force: true });
        }
      }
    } catch { /* skip if project directory can't be listed */ }
  }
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
 * Relative paths in [projectPath] that match an include file and are ignored
 * by git. Git does the matching, so negation, anchoring and `**` follow
 * gitignore rules, and tracked or merely untracked files are never listed,
 * matching Claude Code and Codex.
 *
 * Directories git ignores as a whole (node_modules, build output) are not
 * searched file by file: such a directory is copied when a pattern matches
 * the directory itself, or searched when a pattern names a path inside it.
 * An unanchored pattern such as `.env` therefore does not reach
 * `node_modules/x/.env`. Searching them all took seconds on large projects.
 */
export function listWorktreeIncludeFiles(projectPath: string): string[] {
  const paths = new Set<string>();
  const includeFiles = WORKTREE_INCLUDE_FILES
    .map((name) => join(projectPath, name))
    .filter((file) => existsSync(file));
  if (includeFiles.length === 0) return [];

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

  for (const includeFile of includeFiles) {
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
  return [...paths].sort();
}

/**
 * Copy the files listed by [listWorktreeIncludeFiles] into [destPath].
 * Existing files are kept and source symlinks are skipped, as in Claude Code
 * and Codex. Returns a message for each failure instead of throwing.
 */
export function copyWorktreeIncludeFiles(
  projectPath: string,
  destPath: string,
): string[] {
  const errors: string[] = [];
  let files: string[];
  try {
    files = listWorktreeIncludeFiles(projectPath);
  } catch (err) {
    return [`Could not read .worktreeinclude: ${errorText(err)}`];
  }
  for (const file of files) {
    const srcFile = join(projectPath, file);
    const destFile = join(destPath, file);
    try {
      if (!lstatSync(srcFile).isFile()) continue;
      mkdirSync(dirname(destFile), { recursive: true });
      copyFileSync(srcFile, destFile, fsConstants.COPYFILE_EXCL);
    } catch (err) {
      if ((err as NodeJS.ErrnoException).code === "EEXIST") continue;
      errors.push(`Could not copy ${file}: ${errorText(err)}`);
    }
  }
  return errors;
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

// ---- Config Resolution ----

/** Resolve worktree configuration from .gtrconfig. */
export function getWorktreeConfig(projectPath: string): GtrConfig {
  return parseGtrConfig(projectPath);
}

// ---- Core Worktree Operations ----

/** Resolve a project path, following symlinks to get the real path. */
function resolveProject(projectPath: string): string {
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
  // existing files), so .gtrconfig wins when both list the same file.
  let config: GtrConfig = {
    copy: { include: [], exclude: [], includeDirs: [], excludeDirs: [] },
    hook: { postCreate: [], preRemove: [] },
  };
  try {
    config = getWorktreeConfig(resolvedProject);
    copyConfiguredFiles(resolvedProject, wtPath, config);
  } catch (err) {
    setupErrors.push(`Could not apply .gtrconfig: ${errorText(err)}`);
  }
  setupErrors.push(...copyWorktreeIncludeFiles(resolvedProject, wtPath));

  // Run postCreate hooks
  for (const cmd of config.hook.postCreate) {
    try {
      const hook = execAsync(cmd, { cwd: wtPath, encoding: "utf-8" });
      closeStdin(hook.child);
      await hook;
    } catch (err) {
      setupErrors.push(`postCreate hook failed: ${cmd}\n${hookFailureText(err)}`);
    }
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
  };
}

/** Remove a git worktree. */
export function removeWorktree(projectPath: string, wtPath: string): void {
  const resolvedProject = resolveProject(projectPath);

  // Run preRemove hooks
  const config = getWorktreeConfig(resolvedProject);
  for (const cmd of config.hook.preRemove) {
    try {
      execSync(cmd, { cwd: wtPath, encoding: "utf-8", stdio: "pipe" });
    } catch (err) {
      console.error("[worktree] preRemove hook failed: " + cmd, err);
    }
  }

  execFileSync("git", ["worktree", "remove", "--force", "--", wtPath], {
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
