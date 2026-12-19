import { execFile, type ChildProcess } from "node:child_process";
import { mkdir, stat } from "node:fs/promises";
import { dirname, join } from "node:path";
import { promisify } from "node:util";

const execFileAsync = promisify(execFile);

/** Large repositories list tens of thousands of paths. */
const GIT_MAX_BUFFER = 256 * 1024 * 1024;
/** Files per `cp` call, kept well below the argument length limit. */
const CLONE_BATCH_SIZE = 200;
const CLONE_CONCURRENCY = 8;

/**
 * Closes a child's stdin, as execSync did, so a hook that reads it cannot
 * wait forever. A child that already exited makes the write fail with EPIPE;
 * that is harmless, but unhandled it would crash the Bridge.
 */
export function closeStdin(child: ChildProcess, input?: string): void {
  child.stdin?.on("error", () => {});
  child.stdin?.end(input);
}

export function git(args: string[], cwd: string, input?: string) {
  const child = execFileAsync("git", args, {
    cwd,
    encoding: "utf-8",
    maxBuffer: GIT_MAX_BUFFER,
  });
  closeStdin(child.child, input);
  return child;
}

function nulList(output: string): string[] {
  return output.split("\0").filter(Boolean);
}

/**
 * Whether new worktrees fill their files by cloning the main checkout.
 * macOS only: `cp -c` uses clonefile(2), which shares blocks on APFS.
 * Set BRIDGE_WORKTREE_CLONE=0 to always use a plain checkout.
 */
export function worktreeCloneEnabled(): boolean {
  return process.platform === "darwin" && process.env.BRIDGE_WORKTREE_CLONE !== "0";
}

/**
 * Regular files of the main checkout that match [commit]. Their working
 * copies equal the commit's blobs, so a clone is the same as a checkout.
 * Paths are relative to [topLevel].
 */
async function cloneableFiles(topLevel: string, commit: string): Promise<string[]> {
  // Read-only: never take the index lock while other sessions commit here.
  const [{ stdout: staged }, { stdout: changed }] = await Promise.all([
    git(["--no-optional-locks", "ls-files", "-z", "--stage"], topLevel),
    git(["--no-optional-locks", "diff", "--name-only", "-z", "--no-renames", commit], topLevel),
  ]);
  const differs = new Set(nulList(changed));
  const files: string[] = [];
  for (const entry of nulList(staged)) {
    // "<mode> <object> <stage>\t<path>": stage 0 regular files only, so
    // symlinks, submodules and conflicts come from the checkout below.
    const tab = entry.indexOf("\t");
    const [mode, , stage] = entry.slice(0, tab).split(" ");
    const path = entry.slice(tab + 1);
    if (stage !== "0" || (mode !== "100644" && mode !== "100755")) continue;
    if (!differs.has(path)) files.push(path);
  }
  return files;
}

/** Copies files with `cp -c`, grouped by directory. Returns failed batches. */
async function cloneFiles(topLevel: string, wtPath: string, files: string[]): Promise<number> {
  const byDir = new Map<string, string[]>();
  for (const file of files) {
    const dir = dirname(file);
    const list = byDir.get(dir);
    if (list) list.push(file);
    else byDir.set(dir, [file]);
  }
  const batches: Array<[string, string[]]> = [];
  for (const [dir, list] of byDir) {
    for (let i = 0; i < list.length; i += CLONE_BATCH_SIZE) {
      batches.push([dir, list.slice(i, i + CLONE_BATCH_SIZE)]);
    }
  }
  let next = 0;
  let failed = 0;
  const worker = async () => {
    while (next < batches.length) {
      const [dir, list] = batches[next++];
      const dest = join(wtPath, dir);
      try {
        await mkdir(dest, { recursive: true });
        // -p keeps the executable bit. A file that cannot be cloned stays
        // missing and is checked out by `checkout-index` below.
        const copy = execFileAsync(
          "/bin/cp",
          ["-c", "-p", ...list.map((file) => join(topLevel, file)), `${dest}/`],
          { maxBuffer: GIT_MAX_BUFFER },
        );
        closeStdin(copy.child);
        await copy;
      } catch {
        failed++;
      }
    }
  };
  await Promise.all(Array.from({ length: CLONE_CONCURRENCY }, worker));
  return failed;
}

/**
 * Fills a `--no-checkout` worktree. Unchanged tracked files are cloned from
 * the main checkout, the rest is checked out, and the index is rebuilt so the
 * worktree is clean at HEAD, as after a normal `git worktree add`.
 *
 * Returns false without touching the worktree when cloning cannot help, for
 * example when the worktree is on another volume.
 */
export async function fillWorktreeByCloning(projectPath: string, wtPath: string): Promise<boolean> {
  // The project may be a subdirectory. The worktree holds the whole repository.
  const topLevel = (await git(["rev-parse", "--show-toplevel"], projectPath)).stdout.trim();
  const [source, target] = await Promise.all([stat(topLevel), stat(wtPath)]);
  // clonefile(2) works only within one volume.
  if (source.dev !== target.dev) return false;

  const startedAt = Date.now();
  // The worktree's own commit: the main checkout's HEAD may move meanwhile.
  const commit = (await git(["rev-parse", "HEAD"], wtPath)).stdout.trim();
  const files = await cloneableFiles(topLevel, commit);
  const failedBatches = await cloneFiles(topLevel, wtPath, files);
  await git(["read-tree", "HEAD"], wtPath);
  // Records the stat data of the cloned files. This hashes them once, and
  // exits non-zero while files are missing.
  await git(["update-index", "-q", "--refresh"], wtPath).catch(() => undefined);
  // Writes what was not cloned (symlinks, files changed in the main checkout,
  // failed batches) and restores anything that changed while it was cloned,
  // so the worktree starts clean at HEAD.
  const { stdout: differs } = await git(["diff", "--name-only", "-z", "--no-renames"], wtPath);
  if (differs) {
    await git(["checkout-index", "--force", "-u", "-z", "--stdin"], wtPath, differs);
  }
  // `git worktree add` runs post-checkout (Git LFS uses it). Match that.
  await git(
    ["hook", "run", "--ignore-missing", "post-checkout", "--", "0".repeat(commit.length), commit, "1"],
    wtPath,
  ).catch(() => undefined);
  console.log(
    `[worktree] Cloned ${files.length} files into ${wtPath} in ${Date.now() - startedAt}ms` +
      (failedBatches ? ` (${failedBatches} batches checked out instead)` : ""),
  );
  return true;
}
