import { describe, it, expect, beforeEach, afterEach, vi } from "vitest";
import { join } from "node:path";
import { mkdirSync, writeFileSync, rmSync, existsSync, realpathSync, readFileSync, symlinkSync, statSync, chmodSync } from "node:fs";
import { randomUUID } from "node:crypto";
import { tmpdir } from "node:os";
import { execFileSync } from "node:child_process";
import {
  parseGtrConfig,
  matchGlob,
  worktreesRoot,
  worktreePath,
  defaultBranch,
  createWorktree,
  listWorktrees,
  removeWorktree,
  worktreeExists,
  copyConfiguredFiles,
  getWorktreeConfig,
  listWorktreeIncludeFiles,
  copyWorktreeIncludeFiles,
} from "./worktree.js";

// ---- parseGtrConfig ----

describe("parseGtrConfig", () => {
  let tempDir: string;

  beforeEach(() => {
    tempDir = join(tmpdir(), `gtr-test-${randomUUID().slice(0, 8)}`);
    mkdirSync(tempDir, { recursive: true });
  });

  afterEach(() => {
    rmSync(tempDir, { recursive: true, force: true });
  });

  it("returns empty config when no .gtrconfig exists", () => {
    const config = parseGtrConfig(tempDir);
    expect(config.copy.include).toEqual([]);
    expect(config.copy.exclude).toEqual([]);
    expect(config.hook.postCreate).toEqual([]);
    expect(config.hook.preRemove).toEqual([]);
  });

  it("parses [copy] section with include/exclude patterns", () => {
    writeFileSync(
      join(tempDir, ".gtrconfig"),
      [
        "[copy]",
        "include = **/.env.example",
        "include = *.md",
        "exclude = **/.env",
        "includeDirs = node_modules",
        "excludeDirs = node_modules/.cache",
      ].join("\n"),
    );
    const config = parseGtrConfig(tempDir);
    expect(config.copy.include).toEqual(["**/.env.example", "*.md"]);
    expect(config.copy.exclude).toEqual(["**/.env"]);
    expect(config.copy.includeDirs).toEqual(["node_modules"]);
    expect(config.copy.excludeDirs).toEqual(["node_modules/.cache"]);
  });

  it("parses [hook] section with postCreate/preRemove commands", () => {
    writeFileSync(
      join(tempDir, ".gtrconfig"),
      [
        "[hook]",
        "postCreate = npm install",
        "postCreate = cp .env.example .env",
        "preRemove = rm -rf node_modules",
      ].join("\n"),
    );
    const config = parseGtrConfig(tempDir);
    expect(config.hook.postCreate).toEqual(["npm install", "cp .env.example .env"]);
    expect(config.hook.preRemove).toEqual(["rm -rf node_modules"]);
  });

  it("ignores comments and blank lines", () => {
    writeFileSync(
      join(tempDir, ".gtrconfig"),
      [
        "# This is a comment",
        "",
        "; Another comment",
        "[copy]",
        "include = *.md",
        "",
        "# Another comment",
      ].join("\n"),
    );
    const config = parseGtrConfig(tempDir);
    expect(config.copy.include).toEqual(["*.md"]);
  });

  it("parses multiple sections", () => {
    writeFileSync(
      join(tempDir, ".gtrconfig"),
      [
        "[copy]",
        "include = .env.example",
        "[hook]",
        "postCreate = echo hello",
      ].join("\n"),
    );
    const config = parseGtrConfig(tempDir);
    expect(config.copy.include).toEqual([".env.example"]);
    expect(config.hook.postCreate).toEqual(["echo hello"]);
  });

  it("parses [hooks] section (plural) for gtr CLI compatibility", () => {
    writeFileSync(
      join(tempDir, ".gtrconfig"),
      [
        "[hooks]",
        "postCreate = npm install",
        "preRemove = echo cleanup",
      ].join("\n"),
    );
    const config = parseGtrConfig(tempDir);
    expect(config.hook.postCreate).toEqual(["npm install"]);
    expect(config.hook.preRemove).toEqual(["echo cleanup"]);
  });

  it("ignores unknown sections and keys", () => {
    writeFileSync(
      join(tempDir, ".gtrconfig"),
      [
        "[unknown]",
        "foo = bar",
        "[copy]",
        "unknown_key = value",
        "include = *.md",
      ].join("\n"),
    );
    const config = parseGtrConfig(tempDir);
    expect(config.copy.include).toEqual(["*.md"]);
  });
});

// ---- getWorktreeConfig (.gtrconfig) ----

describe("getWorktreeConfig", () => {
  let tempDir: string;

  beforeEach(() => {
    tempDir = join(tmpdir(), `gtr-wt-cfg-${randomUUID().slice(0, 8)}`);
    mkdirSync(tempDir, { recursive: true });
  });

  afterEach(() => {
    rmSync(tempDir, { recursive: true, force: true });
  });

  it("reads .gtrconfig", () => {
    writeFileSync(
      join(tempDir, ".gtrconfig"),
      "[copy]\ninclude = old.txt\n[hooks]\npostCreate = echo old\n",
    );
    const config = getWorktreeConfig(tempDir);
    expect(config.copy.include).toEqual(["old.txt"]);
    expect(config.hook.postCreate).toEqual(["echo old"]);
  });

  it("returns empty config when .gtrconfig does not exist", () => {
    const config = getWorktreeConfig(tempDir);
    expect(config.copy.include).toEqual([]);
    expect(config.hook.postCreate).toEqual([]);
  });
});

// ---- matchGlob ----

describe("matchGlob", () => {
  it("matches exact file name", () => {
    expect(matchGlob("README.md", "README.md")).toBe(true);
    expect(matchGlob("README.md", "CHANGELOG.md")).toBe(false);
  });

  it("matches * wildcard (single segment)", () => {
    expect(matchGlob("*.md", "README.md")).toBe(true);
    expect(matchGlob("*.md", "docs/README.md")).toBe(false);
    expect(matchGlob("*.ts", "index.ts")).toBe(true);
  });

  it("matches ** wildcard (multi-segment)", () => {
    expect(matchGlob("**/.env.example", ".env.example")).toBe(true);
    expect(matchGlob("**/.env.example", "sub/.env.example")).toBe(true);
    expect(matchGlob("**/.env.example", "a/b/c/.env.example")).toBe(true);
  });

  it("matches ? wildcard (single character)", () => {
    expect(matchGlob("file?.txt", "file1.txt")).toBe(true);
    expect(matchGlob("file?.txt", "fileA.txt")).toBe(true);
    expect(matchGlob("file?.txt", "file12.txt")).toBe(false);
  });

  it("handles combined patterns", () => {
    expect(matchGlob("src/**/*.ts", "src/index.ts")).toBe(true);
    expect(matchGlob("src/**/*.ts", "src/utils/helper.ts")).toBe(true);
    expect(matchGlob("src/**/*.ts", "lib/index.ts")).toBe(false);
  });
});

// ---- Path computation ----

describe("worktreesRoot", () => {
  it("computes worktrees root directory", () => {
    expect(worktreesRoot("/Users/foo/projects/myapp")).toBe(
      "/Users/foo/projects/myapp-worktrees",
    );
  });
});

describe("worktreePath", () => {
  it("computes worktree path for simple branch", () => {
    expect(worktreePath("/Users/foo/projects/myapp", "feature-x")).toBe(
      "/Users/foo/projects/myapp-worktrees/feature-x",
    );
  });

  it("converts slashes in branch name to dashes", () => {
    expect(worktreePath("/Users/foo/projects/myapp", "ccpocket/abc123")).toBe(
      "/Users/foo/projects/myapp-worktrees/ccpocket-abc123",
    );
  });
});

describe("defaultBranch", () => {
  it("generates ccpocket/<sessionId> format", () => {
    expect(defaultBranch("abc12345")).toBe("ccpocket/abc12345");
  });
});

// ---- Integration tests (require git) ----

describe("createWorktree / listWorktrees / removeWorktree", () => {
  let projectDir: string;

  beforeEach(() => {
    const rawDir = join(tmpdir(), `wt-integ-${randomUUID().slice(0, 8)}`);
    mkdirSync(rawDir, { recursive: true });
    projectDir = realpathSync(rawDir);
    // Initialize a git repo with an initial commit
    execFileSync("git", ["init"], { cwd: projectDir });
    execFileSync("git", ["config", "user.email", "test@test.com"], { cwd: projectDir });
    execFileSync("git", ["config", "user.name", "Test"], { cwd: projectDir });
    writeFileSync(join(projectDir, "README.md"), "# Test");
    execFileSync("git", ["add", "."], { cwd: projectDir });
    execFileSync("git", ["commit", "-m", "initial"], { cwd: projectDir });
  });

  afterEach(() => {
    rmSync(projectDir, { recursive: true, force: true });
    // Also clean up the worktrees directory
    const wtRoot = worktreesRoot(projectDir);
    if (existsSync(wtRoot)) {
      rmSync(wtRoot, { recursive: true, force: true });
    }
  });

  it("creates a worktree with auto-generated branch", async () => {
    const wt = await createWorktree(projectDir, "test1234");
    expect(wt.branch).toBe("ccpocket/test1234");
    expect(wt.projectPath).toBe(projectDir);
    expect(existsSync(wt.worktreePath)).toBe(true);
    expect(existsSync(join(wt.worktreePath, "README.md"))).toBe(true);
    expect(wt.head).toBeTruthy();
  });

  it("creates a worktree with specified branch", async () => {
    const wt = await createWorktree(projectDir, "sess123", "feature/my-feature");
    expect(wt.branch).toBe("feature/my-feature");
    expect(existsSync(wt.worktreePath)).toBe(true);
  });

  it("checks out an existing local branch", async () => {
    execFileSync("git", ["branch", "existing"], { cwd: projectDir });
    const wt = await createWorktree(projectDir, "sess-existing", "existing");
    const head = execFileSync("git", ["branch", "--show-current"], {
      cwd: wt.worktreePath,
      encoding: "utf-8",
    }).trim();
    expect(head).toBe("existing");
  });

  it("creates a new branch when the name only matches a tag", async () => {
    execFileSync("git", ["tag", "v1"], { cwd: projectDir });
    const wt = await createWorktree(projectDir, "sess-tag", "v1");
    expect(wt.branch).toBe("v1");
    const head = execFileSync("git", ["branch", "--show-current"], {
      cwd: wt.worktreePath,
      encoding: "utf-8",
    }).trim();
    expect(head).toBe("v1");
  });

  it("lists created worktrees", async () => {
    await createWorktree(projectDir, "s1");
    await createWorktree(projectDir, "s2");
    const list = listWorktrees(projectDir);
    expect(list).toHaveLength(2);
    expect(list.map((w) => w.branch).sort()).toEqual(["ccpocket/s1", "ccpocket/s2"]);
  });

  it("ignores worktrees in a sibling directory that shares the prefix", async () => {
    const root = worktreesRoot(projectDir);
    const inside = await createWorktree(projectDir, "inside");
    // `<project>-worktrees-legacy/` starts with `<project>-worktrees`, but it
    // belongs to another checkout, not to this project's worktrees root.
    const siblingRoot = `${root}-legacy`;
    const outsidePath = join(siblingRoot, "legacy");
    try {
      execFileSync(
        "git",
        ["worktree", "add", "-b", "legacy-branch", outsidePath],
        { cwd: projectDir },
      );

      const list = listWorktrees(projectDir);

      expect(list.map((w) => w.worktreePath)).toEqual([inside.worktreePath]);
      expect(list.map((w) => w.branch)).toEqual(["ccpocket/inside"]);
    } finally {
      rmSync(siblingRoot, { recursive: true, force: true });
    }
  });

  it("removes a worktree", async () => {
    const wt = await createWorktree(projectDir, "rm-test");
    expect(existsSync(wt.worktreePath)).toBe(true);
    removeWorktree(projectDir, wt.worktreePath);
    expect(existsSync(wt.worktreePath)).toBe(false);
    expect(listWorktrees(projectDir)).toHaveLength(0);
  });

  it("copies files when .gtrconfig has copy patterns", async () => {
    // Create an untracked file matching the pattern
    writeFileSync(join(projectDir, ".env.example"), "DB_HOST=localhost");
    writeFileSync(
      join(projectDir, ".gtrconfig"),
      ["[copy]", "include = .env.example"].join("\n"),
    );

    const wt = await createWorktree(projectDir, "copy-test");
    expect(existsSync(join(wt.worktreePath, ".env.example"))).toBe(true);
  });

  it("returns empty list for non-git directory", () => {
    const nonGitDir = join(tmpdir(), `nongit-${randomUUID().slice(0, 8)}`);
    mkdirSync(nonGitDir, { recursive: true });
    expect(listWorktrees(nonGitDir)).toEqual([]);
    rmSync(nonGitDir, { recursive: true, force: true });
  });

  it("refuses option-like or directory-escaping branch names", async () => {
    for (const bad of ["-f", "--detach", "--lock", ".", ".."]) {
      await expect(createWorktree(projectDir, "sess-bad", bad)).rejects.toThrow(
        /Invalid branch name/,
      );
    }
    expect(listWorktrees(projectDir)).toEqual([]);
  });
});

describe("worktreeExists", () => {
  it("returns true for existing directory", () => {
    const dir = join(tmpdir(), `exists-${randomUUID().slice(0, 8)}`);
    mkdirSync(dir, { recursive: true });
    expect(worktreeExists(dir)).toBe(true);
    rmSync(dir, { recursive: true, force: true });
  });

  it("returns false for non-existing directory", () => {
    expect(worktreeExists("/nonexistent/path/12345")).toBe(false);
  });
});

// ---- copyConfiguredFiles ----

describe("copyConfiguredFiles", () => {
  let srcDir: string;
  let destDir: string;

  beforeEach(() => {
    const rawSrc = join(tmpdir(), `cf-src-${randomUUID().slice(0, 8)}`);
    const rawDest = join(tmpdir(), `cf-dest-${randomUUID().slice(0, 8)}`);
    mkdirSync(rawSrc, { recursive: true });
    mkdirSync(rawDest, { recursive: true });
    srcDir = realpathSync(rawSrc);
    destDir = realpathSync(rawDest);
  });

  afterEach(() => {
    rmSync(srcDir, { recursive: true, force: true });
    rmSync(destDir, { recursive: true, force: true });
  });

  it("copies files matching include patterns with nested paths", () => {
    mkdirSync(join(srcDir, "sub", "dir"), { recursive: true });
    writeFileSync(join(srcDir, "sub", "dir", ".env.example"), "SECRET=abc");

    const config = parseGtrConfig(srcDir);
    config.copy.include = ["**/.env.example"];

    copyConfiguredFiles(srcDir, destDir, config);

    expect(existsSync(join(destDir, "sub", "dir", ".env.example"))).toBe(true);
    expect(readFileSync(join(destDir, "sub", "dir", ".env.example"), "utf-8")).toBe("SECRET=abc");
  });

  it("excludes files matching exclude patterns", () => {
    writeFileSync(join(srcDir, "other.txt"), "keep");
    writeFileSync(join(srcDir, "secret.txt"), "hidden");

    const config = parseGtrConfig(srcDir);
    config.copy.include = ["*.txt"];
    config.copy.exclude = ["secret.txt"];

    copyConfiguredFiles(srcDir, destDir, config);

    expect(existsSync(join(destDir, "other.txt"))).toBe(true);
    expect(existsSync(join(destDir, "secret.txt"))).toBe(false);
  });

  it("copies directories matching includeDirs", () => {
    mkdirSync(join(srcDir, "vendor"), { recursive: true });
    writeFileSync(join(srcDir, "vendor", "lib.js"), "module.exports = {};\n");
    writeFileSync(join(srcDir, "vendor", "data.json"), "{}");

    const config = parseGtrConfig(srcDir);
    config.copy.includeDirs = ["vendor"];

    copyConfiguredFiles(srcDir, destDir, config);

    expect(existsSync(join(destDir, "vendor", "lib.js"))).toBe(true);
    expect(existsSync(join(destDir, "vendor", "data.json"))).toBe(true);
  });

  it("excludes directories matching excludeDirs", () => {
    mkdirSync(join(srcDir, "vendor"), { recursive: true });
    writeFileSync(join(srcDir, "vendor", "lib.js"), "ok");
    mkdirSync(join(srcDir, "cache"), { recursive: true });
    writeFileSync(join(srcDir, "cache", "tmp.dat"), "cached");

    const config = parseGtrConfig(srcDir);
    config.copy.includeDirs = ["*"];
    config.copy.excludeDirs = ["cache"];

    copyConfiguredFiles(srcDir, destDir, config);

    expect(existsSync(join(destDir, "vendor", "lib.js"))).toBe(true);
    expect(existsSync(join(destDir, "cache"))).toBe(false);
  });
});

// ---- createWorktree - hooks ----

// On macOS the files are cloned from the main checkout by default. Both
// ways must give the same clean checkout of HEAD.
describe.each([
  { mode: "default", clone: undefined },
  { mode: "plain checkout", clone: "0" },
])("createWorktree - checkout contents ($mode)", ({ clone }) => {
  let projectDir: string;
  const savedClone = process.env.BRIDGE_WORKTREE_CLONE;
  const git = (args: string[], cwd = projectDir) =>
    execFileSync("git", args, { cwd, encoding: "utf-8" });

  beforeEach(() => {
    if (clone === undefined) delete process.env.BRIDGE_WORKTREE_CLONE;
    else process.env.BRIDGE_WORKTREE_CLONE = clone;
    const rawDir = join(tmpdir(), `wt-fill-${randomUUID().slice(0, 8)}`);
    mkdirSync(rawDir, { recursive: true });
    projectDir = realpathSync(rawDir);
    git(["init"]);
    git(["config", "user.email", "test@test.com"]);
    git(["config", "user.name", "Test"]);
    mkdirSync(join(projectDir, "deep", "dir with space"), { recursive: true });
    writeFileSync(join(projectDir, "README.md"), "# Test");
    writeFileSync(join(projectDir, "deep", "dir with space", "ファイル.txt"), "nested");
    writeFileSync(join(projectDir, "run.sh"), "#!/bin/sh\necho hi\n");
    chmodSync(join(projectDir, "run.sh"), 0o755);
    writeFileSync(join(projectDir, "edited.txt"), "committed");
    writeFileSync(join(projectDir, "staged.txt"), "committed");
    symlinkSync("README.md", join(projectDir, "link.md"));
    git(["add", "."]);
    git(["commit", "-m", "initial"]);
    // Uncommitted work in the main checkout must not reach the worktree.
    writeFileSync(join(projectDir, "edited.txt"), "edited");
    writeFileSync(join(projectDir, "staged.txt"), "staged");
    git(["add", "staged.txt"]);
    writeFileSync(join(projectDir, "untracked.txt"), "untracked");
  });

  afterEach(() => {
    if (savedClone === undefined) delete process.env.BRIDGE_WORKTREE_CLONE;
    else process.env.BRIDGE_WORKTREE_CLONE = savedClone;
    rmSync(projectDir, { recursive: true, force: true });
    rmSync(worktreesRoot(projectDir), { recursive: true, force: true });
  });

  it("checks out HEAD cleanly", async () => {
    const log = vi.spyOn(console, "log");
    const wt = await createWorktree(projectDir, "fill");
    // A failed clone silently falls back to a checkout. Catch that here.
    const cloned = log.mock.calls.some(([line]) => String(line).startsWith("[worktree] Cloned"));
    log.mockRestore();
    expect(cloned).toBe(process.platform === "darwin" && clone === undefined);
    const path = wt.worktreePath;
    expect(git(["status", "--porcelain"], path)).toBe("");
    expect(readFileSync(join(path, "deep", "dir with space", "ファイル.txt"), "utf-8")).toBe("nested");
    expect(readFileSync(join(path, "edited.txt"), "utf-8")).toBe("committed");
    expect(readFileSync(join(path, "staged.txt"), "utf-8")).toBe("committed");
    expect(existsSync(join(path, "untracked.txt"))).toBe(false);
    expect(statSync(join(path, "run.sh")).mode & 0o111).not.toBe(0);
    expect(readFileSync(join(path, "link.md"), "utf-8")).toBe("# Test");
    expect(git(["rev-parse", "HEAD"], path)).toBe(git(["rev-parse", "HEAD"]));
  });

  it("checks out the whole repository for a project in a subdirectory", async () => {
    const subdir = join(projectDir, "deep");
    const wt = await createWorktree(subdir, "fill-sub");
    try {
      expect(git(["status", "--porcelain"], wt.worktreePath)).toBe("");
      expect(readFileSync(join(wt.worktreePath, "README.md"), "utf-8")).toBe("# Test");
      expect(readFileSync(join(wt.worktreePath, "deep", "dir with space", "ファイル.txt"), "utf-8")).toBe("nested");
    } finally {
      rmSync(worktreesRoot(subdir), { recursive: true, force: true });
    }
  });

  it("does not leave hooks waiting for input", async () => {
    writeFileSync(join(projectDir, ".gtrconfig"), ["[hook]", "postCreate = cat"].join("\n"));
    const wt = await createWorktree(projectDir, "fill-stdin");
    expect(wt.setupErrors).toBeUndefined();
  }, 10_000);
});

describe("createWorktree - hooks", () => {
  let projectDir: string;

  beforeEach(() => {
    const rawDir = join(tmpdir(), `wt-hook-${randomUUID().slice(0, 8)}`);
    mkdirSync(rawDir, { recursive: true });
    projectDir = realpathSync(rawDir);
    execFileSync("git", ["init"], { cwd: projectDir });
    execFileSync("git", ["config", "user.email", "test@test.com"], { cwd: projectDir });
    execFileSync("git", ["config", "user.name", "Test"], { cwd: projectDir });
    writeFileSync(join(projectDir, "README.md"), "# Test");
    execFileSync("git", ["add", "."], { cwd: projectDir });
    execFileSync("git", ["commit", "-m", "initial"], { cwd: projectDir });
  });

  afterEach(() => {
    rmSync(projectDir, { recursive: true, force: true });
    const wtRoot = worktreesRoot(projectDir);
    if (existsSync(wtRoot)) {
      rmSync(wtRoot, { recursive: true, force: true });
    }
  });

  it("runs postCreate hooks in worktree directory", async () => {
    writeFileSync(
      join(projectDir, ".gtrconfig"),
      ["[hook]", "postCreate = touch hook-ran.txt"].join("\n"),
    );

    const wt = await createWorktree(projectDir, "hook-post");
    expect(existsSync(join(wt.worktreePath, "hook-ran.txt"))).toBe(true);
  });

  it("runs preRemove hooks before removal", async () => {
    writeFileSync(
      join(projectDir, ".gtrconfig"),
      [
        "[hook]",
        "postCreate = touch marker.txt",
        "preRemove = cp marker.txt ../preremove-ran.txt",
      ].join("\n"),
    );

    const wt = await createWorktree(projectDir, "hook-pre");
    expect(existsSync(join(wt.worktreePath, "marker.txt"))).toBe(true);

    removeWorktree(projectDir, wt.worktreePath);

    const wtRoot = worktreesRoot(projectDir);
    expect(existsSync(join(wtRoot, "preremove-ran.txt"))).toBe(true);
  });

  it("continues if postCreate hook fails", async () => {
    writeFileSync(
      join(projectDir, ".gtrconfig"),
      ["[hook]", "postCreate = false"].join("\n"),
    );

    const wt = await createWorktree(projectDir, "hook-fail");
    expect(existsSync(wt.worktreePath)).toBe(true);
    expect(existsSync(join(wt.worktreePath, "README.md"))).toBe(true);
  });
});

// ---- createWorktree - edge cases ----

describe("createWorktree - edge cases", () => {
  let projectDir: string;

  beforeEach(() => {
    const rawDir = join(tmpdir(), `wt-edge-${randomUUID().slice(0, 8)}`);
    mkdirSync(rawDir, { recursive: true });
    projectDir = realpathSync(rawDir);
    execFileSync("git", ["init"], { cwd: projectDir });
    execFileSync("git", ["config", "user.email", "test@test.com"], { cwd: projectDir });
    execFileSync("git", ["config", "user.name", "Test"], { cwd: projectDir });
    writeFileSync(join(projectDir, "README.md"), "# Test");
    execFileSync("git", ["add", "."], { cwd: projectDir });
    execFileSync("git", ["commit", "-m", "initial"], { cwd: projectDir });
  });

  afterEach(() => {
    rmSync(projectDir, { recursive: true, force: true });
    const wtRoot = worktreesRoot(projectDir);
    if (existsSync(wtRoot)) {
      rmSync(wtRoot, { recursive: true, force: true });
    }
  });

  it("creates worktree when branch already exists from previous worktree", async () => {
    const wt1 = await createWorktree(projectDir, "reuse-branch");
    const branchName = wt1.branch;
    removeWorktree(projectDir, wt1.worktreePath);

    const wt2 = await createWorktree(projectDir, "reuse-branch");
    expect(wt2.branch).toBe(branchName);
    expect(existsSync(wt2.worktreePath)).toBe(true);
    expect(existsSync(join(wt2.worktreePath, "README.md"))).toBe(true);
  });

  it("multiple worktrees have independent file systems", async () => {
    const wt1 = await createWorktree(projectDir, "indep1");
    const wt2 = await createWorktree(projectDir, "indep2");

    writeFileSync(join(wt1.worktreePath, "only-in-wt1.txt"), "hello");

    expect(existsSync(join(wt1.worktreePath, "only-in-wt1.txt"))).toBe(true);
    expect(existsSync(join(wt2.worktreePath, "only-in-wt1.txt"))).toBe(false);
  });

  it("worktree HEAD matches project HEAD on creation", async () => {
    const projectHead = execFileSync("git", ["rev-parse", "HEAD"], {
      cwd: projectDir,
      encoding: "utf-8",
    }).trim();

    const wt = await createWorktree(projectDir, "head-check");
    expect(wt.head).toBe(projectHead);
  });

  it("listWorktrees includes head commit for each worktree", async () => {
    await createWorktree(projectDir, "list-head1");
    await createWorktree(projectDir, "list-head2");

    const list = listWorktrees(projectDir);
    expect(list).toHaveLength(2);
    for (const wt of list) {
      expect(wt.head).toBeTruthy();
      expect(typeof wt.head).toBe("string");
      expect(wt.head).toMatch(/^[0-9a-f]{40}$/);
    }
  });
});

// ---- .worktreeinclude ----

describe(".worktreeinclude", () => {
  let projectDir: string;

  const write = (rel: string, content = rel) => {
    mkdirSync(join(projectDir, rel, ".."), { recursive: true });
    writeFileSync(join(projectDir, rel), content);
  };

  beforeEach(() => {
    const rawDir = join(tmpdir(), `wt-include-${randomUUID().slice(0, 8)}`);
    mkdirSync(rawDir, { recursive: true });
    projectDir = realpathSync(rawDir);
    execFileSync("git", ["init"], { cwd: projectDir });
    execFileSync("git", ["config", "user.email", "test@test.com"], { cwd: projectDir });
    execFileSync("git", ["config", "user.name", "Test"], { cwd: projectDir });
    write(".gitignore", ".env\nsecret*\nlink.env\nlocal.sh\nnode_modules/\nbuild/\nprivate/\n");
    write("tracked.env", "tracked");
    execFileSync("git", ["add", "."], { cwd: projectDir });
    execFileSync("git", ["commit", "-m", "initial"], { cwd: projectDir });
  });

  afterEach(() => {
    rmSync(projectDir, { recursive: true, force: true });
    rmSync(worktreesRoot(projectDir), { recursive: true, force: true });
  });

  it("does nothing without the file", async () => {
    write(".env");
    expect(listWorktreeIncludeFiles(projectDir)).toEqual([]);
    const wt = await createWorktree(projectDir, "no-include");
    expect(existsSync(join(wt.worktreePath, ".env"))).toBe(false);
    expect(wt.setupErrors).toBeUndefined();
  });

  it("lists only ignored files, with gitignore matching", () => {
    write(".env");
    write("packages/app/.env");
    write("secret.key");
    write("secret.pub");
    write("untracked.txt");
    write(".worktreeinclude", ".env\nsecret*\n!secret.pub\ntracked.env\nuntracked.txt\n");
    expect(listWorktreeIncludeFiles(projectDir)).toEqual([
      ".env",
      "packages/app/.env",
      "secret.key",
    ]);
  });

  it("does not search ignored directories unless a pattern points there", () => {
    write("node_modules/pkg/.env");
    write("build/out/config.json");
    write("build/out/other.json");
    write("private/a.key");
    write("private/nested/b.key");
    write(".worktreeinclude", ".env\nbuild/out/config.json\nprivate/\n");
    expect(listWorktreeIncludeFiles(projectDir)).toEqual([
      "build/out/config.json",
      "private/a.key",
      "private/nested/b.key",
    ]);
  });

  it("copies files into a new worktree, keeping modes", async () => {
    write(".env", "KEY=1");
    write("packages/app/.env", "KEY=2");
    write("local.sh", "#!/bin/sh");
    chmodSync(join(projectDir, "local.sh"), 0o755);
    write(".worktreeinclude", ".env\nlocal.sh\n");
    const wt = await createWorktree(projectDir, "include-copy");
    expect(readFileSync(join(wt.worktreePath, ".env"), "utf-8")).toBe("KEY=1");
    expect(readFileSync(join(wt.worktreePath, "packages/app/.env"), "utf-8")).toBe("KEY=2");
    expect(statSync(join(wt.worktreePath, "local.sh")).mode & 0o777).toBe(0o755);
    expect(wt.setupErrors).toBeUndefined();
  });

  it("skips symlinks and keeps existing files", () => {
    write("real.txt", "real");
    symlinkSync(join(projectDir, "real.txt"), join(projectDir, "link.env"));
    write(".env", "from-project");
    write(".worktreeinclude", ".env\nlink.env\n");
    const dest = join(projectDir, "..", `wt-include-dest-${randomUUID().slice(0, 8)}`);
    mkdirSync(dest);
    writeFileSync(join(dest, ".env"), "already-there");
    try {
      expect(copyWorktreeIncludeFiles(projectDir, dest)).toEqual([]);
      expect(existsSync(join(dest, "link.env"))).toBe(false);
      expect(readFileSync(join(dest, ".env"), "utf-8")).toBe("already-there");
    } finally {
      rmSync(dest, { recursive: true, force: true });
    }
  });

  it("reports copy failures without failing the worktree", async () => {
    write(".env");
    write(".worktreeinclude", ".env\n");
    chmodSync(join(projectDir, ".env"), 0o000);
    try {
      const wt = await createWorktree(projectDir, "include-fail");
      expect(existsSync(join(wt.worktreePath, "tracked.env"))).toBe(true);
      expect(wt.setupErrors).toEqual([expect.stringContaining("Could not copy .env")]);
    } finally {
      chmodSync(join(projectDir, ".env"), 0o644);
    }
  });
});
