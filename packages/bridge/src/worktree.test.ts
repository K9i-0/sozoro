import { describe, it, expect, beforeEach, afterEach, vi } from "vitest";
import { basename, dirname, join } from "node:path";
import { mkdirSync, mkdtempSync, writeFileSync, rmSync, existsSync, realpathSync, readFileSync, readdirSync, symlinkSync, statSync, lstatSync, chmodSync } from "node:fs";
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
  readWorktreeInclude,
} from "./worktree.js";
import { approveHooks, trustHooksCommand } from "./worktree-hook-trust.js";

// Hook approvals of each test go to their own file, never to ~/.ccpocket.
const savedHookTrustFile = process.env.SOZORO_WORKTREE_HOOK_TRUST_FILE;
let hookTrustFile: string;

beforeEach(() => {
  // In a directory of its own that only this user can write, as the Bridge requires.
  hookTrustFile = join(mkdtempSync(join(tmpdir(), "wt-hook-trust-")), "trust.json");
  process.env.SOZORO_WORKTREE_HOOK_TRUST_FILE = hookTrustFile;
});

afterEach(() => {
  if (savedHookTrustFile === undefined) delete process.env.SOZORO_WORKTREE_HOOK_TRUST_FILE;
  else process.env.SOZORO_WORKTREE_HOOK_TRUST_FILE = savedHookTrustFile;
  rmSync(dirname(hookTrustFile), { recursive: true, force: true });
});

/** Whether names that differ only in letter case are the same file here. */
const caseInsensitive =
  tmpdir() !== tmpdir().toUpperCase() && existsSync(tmpdir().toUpperCase());

/** Approves what is now in the project's .gtrconfig, as `sozoro-bridge trust-hooks` does. */
function approveProjectHooks(projectDir: string): void {
  approveHooks(projectDir, getWorktreeConfig(projectDir));
}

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
    await removeWorktree(projectDir, wt.worktreePath);
    expect(existsSync(wt.worktreePath)).toBe(false);
    expect(listWorktrees(projectDir)).toHaveLength(0);
  });

  it("refuses to create a worktree for a project in the Bridge's data directory", async () => {
    const home = realpathSync(mkdtempSync(join(tmpdir(), "wt-home-")));
    vi.stubEnv("HOME", home);
    vi.stubEnv("USERPROFILE", home);
    try {
      for (const project of [join(home, ".ccpocket"), join(home, ".ccpocket", "project")]) {
        mkdirSync(project, { recursive: true });
        execFileSync("git", ["init"], { cwd: project });
        execFileSync("git", ["-c", "user.email=test@test.com", "-c", "user.name=Test", "commit", "--allow-empty", "-m", "initial"], { cwd: project });

        await expect(createWorktree(project, "data-dir")).rejects.toThrow(
          `${project} is in the Bridge's own data directory (${join(home, ".ccpocket")}), which sessions and worktrees cannot use.`,
        );
        expect(existsSync(worktreesRoot(project))).toBe(false);
        expect(listWorktrees(project)).toEqual([]);
      }
      // A project beside it is an ordinary project.
      const beside = join(home, "project");
      mkdirSync(beside);
      execFileSync("git", ["init"], { cwd: beside });
      execFileSync("git", ["-c", "user.email=test@test.com", "-c", "user.name=Test", "commit", "--allow-empty", "-m", "initial"], { cwd: beside });
      expect(existsSync((await createWorktree(beside, "beside")).worktreePath)).toBe(true);
    } finally {
      vi.unstubAllEnvs();
      rmSync(home, { recursive: true, force: true });
    }
  });

  it("refuses to remove a path that is not a worktree of the project", async () => {
    const wt = await createWorktree(projectDir, "rm-other");
    await expect(removeWorktree(projectDir, projectDir)).rejects.toThrow("is not a worktree of");
    await expect(removeWorktree(projectDir, worktreesRoot(projectDir))).rejects.toThrow(
      "is not a worktree of",
    );
    expect(existsSync(join(projectDir, "README.md"))).toBe(true);
    expect(existsSync(wt.worktreePath)).toBe(true);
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

  it("replaces an existing file and reports nothing", () => {
    writeFileSync(join(srcDir, "config.json"), "new");
    writeFileSync(join(destDir, "config.json"), "old");

    const config = parseGtrConfig(srcDir);
    config.copy.include = ["config.json"];

    expect(copyConfiguredFiles(srcDir, destDir, config)).toEqual([]);
    expect(readFileSync(join(destDir, "config.json"), "utf-8")).toBe("new");
    expect(readdirSync(destDir)).toEqual(["config.json"]);
  });

  it("copies a symlink in a copied directory as a link", () => {
    mkdirSync(join(srcDir, "vendor"));
    writeFileSync(join(srcDir, "vendor", "lib.js"), "lib");
    symlinkSync("lib.js", join(srcDir, "vendor", "current.js"));

    const config = parseGtrConfig(srcDir);
    config.copy.includeDirs = ["vendor"];

    expect(copyConfiguredFiles(srcDir, destDir, config)).toEqual([]);
    expect(lstatSync(join(destDir, "vendor", "current.js")).isSymbolicLink()).toBe(true);
    expect(readFileSync(join(destDir, "vendor", "current.js"), "utf-8")).toBe("lib");
  });

  describe("when the destination holds symlinks", () => {
    let outside: string;

    beforeEach(() => {
      outside = realpathSync(mkdtempSync(join(tmpdir(), "cf-outside-")));
    });

    afterEach(() => {
      rmSync(outside, { recursive: true, force: true });
    });

    it("does not write through a symlinked directory that leads elsewhere", () => {
      mkdirSync(join(srcDir, "d", "sub"), { recursive: true });
      writeFileSync(join(srcDir, "d", "record.json"), "{}");
      writeFileSync(join(srcDir, "d", "sub", "deep.json"), "{}");
      writeFileSync(join(srcDir, "plain.json"), "{}");
      symlinkSync(outside, join(destDir, "d"));

      const config = parseGtrConfig(srcDir);
      config.copy.include = ["**/*.json"];

      expect(copyConfiguredFiles(srcDir, destDir, config)).toEqual([
        "Did not copy into d: in the new worktree that is a symlink out of the worktree, or not a directory.",
      ]);
      // Neither a file nor a directory was made on the other side.
      expect(readdirSync(outside)).toEqual([]);
      expect(existsSync(join(destDir, "plain.json"))).toBe(true);
    });

    it("does not write through a symlink where the file belongs", () => {
      writeFileSync(join(outside, "target.json"), "old");
      writeFileSync(join(srcDir, "config.json"), "new");
      symlinkSync(join(outside, "target.json"), join(destDir, "config.json"));
      writeFileSync(join(srcDir, "fresh.json"), "new");
      symlinkSync(join(outside, "not-there-yet.json"), join(destDir, "fresh.json"));

      const config = parseGtrConfig(srcDir);
      config.copy.include = ["*.json"];

      expect(copyConfiguredFiles(srcDir, destDir, config).sort()).toEqual([
        "Did not copy config.json: in the new worktree it is a symlink.",
        "Did not copy fresh.json: in the new worktree it is a symlink.",
      ]);
      expect(readFileSync(join(outside, "target.json"), "utf-8")).toBe("old");
      expect(readdirSync(outside)).toEqual(["target.json"]);
    });

    it("does not copy a directory onto a symlink", () => {
      mkdirSync(join(srcDir, "vendor"));
      writeFileSync(join(srcDir, "vendor", "lib.js"), "lib");
      // Even one that points back into the destination.
      mkdirSync(join(destDir, "real"));
      symlinkSync(join(destDir, "real"), join(destDir, "vendor"));
      mkdirSync(join(srcDir, "cache"));
      writeFileSync(join(srcDir, "cache", "x.bin"), "x");
      symlinkSync(outside, join(destDir, "cache"));

      const config = parseGtrConfig(srcDir);
      config.copy.includeDirs = ["vendor", "cache"];

      expect(copyConfiguredFiles(srcDir, destDir, config).sort()).toEqual([
        "Did not copy the directory cache: in the new worktree it is a symlink.",
        "Did not copy the directory vendor: in the new worktree it is a symlink.",
      ]);
      expect(readdirSync(outside)).toEqual([]);
      expect(readdirSync(join(destDir, "real"))).toEqual([]);
    });

    it("does not follow a symlink below a copied directory", () => {
      mkdirSync(join(srcDir, "vendor", "inner"), { recursive: true });
      writeFileSync(join(srcDir, "vendor", "inner", "x.js"), "x");
      writeFileSync(join(srcDir, "vendor", "ok.js"), "ok");
      mkdirSync(join(destDir, "vendor"));
      symlinkSync(outside, join(destDir, "vendor", "inner"));

      const config = parseGtrConfig(srcDir);
      config.copy.includeDirs = ["vendor"];

      expect(copyConfiguredFiles(srcDir, destDir, config)).toEqual([
        `Did not copy into ${join("vendor", "inner")}: in the new worktree that is a symlink out of the worktree, or not a directory.`,
      ]);
      expect(readdirSync(outside)).toEqual([]);
      expect(readFileSync(join(destDir, "vendor", "ok.js"), "utf-8")).toBe("ok");
    });

    it("follows a symlinked directory that stays inside the destination", () => {
      mkdirSync(join(srcDir, "alias"));
      writeFileSync(join(srcDir, "alias", "x.txt"), "x");
      mkdirSync(join(destDir, "real"));
      symlinkSync("real", join(destDir, "alias"));

      const config = parseGtrConfig(srcDir);
      config.copy.include = ["alias/*"];

      expect(copyConfiguredFiles(srcDir, destDir, config)).toEqual([]);
      expect(readFileSync(join(destDir, "real", "x.txt"), "utf-8")).toBe("x");
    });

    it("keeps .worktreeinclude files inside the destination too", () => {
      execFileSync("git", ["init"], { cwd: srcDir });
      mkdirSync(join(srcDir, "d"));
      writeFileSync(join(srcDir, "d", "record.json"), "{}");
      writeFileSync(join(srcDir, "kept.env"), "from-project");
      writeFileSync(join(srcDir, ".gitignore"), "d/record.json\nkept.env\n");
      writeFileSync(join(srcDir, ".worktreeinclude"), "d/record.json\nkept.env\n");
      symlinkSync(outside, join(destDir, "d"));
      // A link where an included file belongs is left alone, like any existing file.
      symlinkSync(join(outside, "elsewhere.env"), join(destDir, "kept.env"));

      expect(copyWorktreeIncludeFiles(srcDir, destDir)).toEqual([
        "Did not copy into d: in the new worktree that is a symlink out of the worktree, or not a directory.",
      ]);
      expect(readdirSync(outside)).toEqual([]);
    });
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
    approveProjectHooks(projectDir);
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

  it("runs approved postCreate hooks in worktree directory and reports them", async () => {
    writeFileSync(
      join(projectDir, ".gtrconfig"),
      ["[hook]", "postCreate = touch hook-ran.txt"].join("\n"),
    );
    approveProjectHooks(projectDir);
    const log = vi.spyOn(console, "log");

    const wt = await createWorktree(projectDir, "hook-post");
    const logged = log.mock.calls.map(([line]) => String(line));
    log.mockRestore();

    expect(existsSync(join(wt.worktreePath, "hook-ran.txt"))).toBe(true);
    expect(wt.setupNotices).toEqual(["Ran postCreate hook: touch hook-ran.txt"]);
    expect(wt.setupErrors).toBeUndefined();
    expect(logged).toContain(
      `[worktree] Ran postCreate hook: touch hook-ran.txt (in ${wt.worktreePath})`,
    );
  });

  it("skips postCreate hooks that are not approved and says how to approve them", async () => {
    // The file only has to exist in the main checkout; it is not committed.
    writeFileSync(
      join(projectDir, ".gtrconfig"),
      ["[hooks]", "postCreate = touch hook-ran.txt", "postCreate = touch ../escaped.txt"].join("\n"),
    );
    const error = vi.spyOn(console, "error").mockImplementation(() => {});

    const wt = await createWorktree(projectDir, "hook-unapproved");
    const logged = error.mock.calls.map(([line]) => String(line));
    error.mockRestore();

    expect(existsSync(join(wt.worktreePath, "README.md"))).toBe(true);
    expect(existsSync(join(wt.worktreePath, "hook-ran.txt"))).toBe(false);
    expect(existsSync(join(worktreesRoot(projectDir), "escaped.txt"))).toBe(false);
    expect(wt.setupNotices).toBeUndefined();
    expect(wt.setupErrors).toEqual([
      "Skipped 2 postCreate hook(s). The hooks in this project's .gtrconfig have not been approved " +
        "on the Bridge machine. To review and approve them, run there:\n" +
        `  ${trustHooksCommand(projectDir)}\n` +
        "Skipped:\n  touch hook-ran.txt\n  touch ../escaped.txt",
    ]);
    expect(logged).toEqual(wt.setupErrors!.map((message) => `[worktree] ${message}`));
  });

  it("skips postCreate hooks that changed after they were approved", async () => {
    writeFileSync(
      join(projectDir, ".gtrconfig"),
      ["[hook]", "postCreate = touch hook-ran.txt"].join("\n"),
    );
    approveProjectHooks(projectDir);
    writeFileSync(
      join(projectDir, ".gtrconfig"),
      ["[hook]", "postCreate = touch hook-ran.txt; touch changed.txt"].join("\n"),
    );
    const error = vi.spyOn(console, "error").mockImplementation(() => {});

    const wt = await createWorktree(projectDir, "hook-changed");
    error.mockRestore();

    expect(existsSync(join(wt.worktreePath, "hook-ran.txt"))).toBe(false);
    expect(existsSync(join(wt.worktreePath, "changed.txt"))).toBe(false);
    expect(wt.setupErrors).toHaveLength(1);
    expect(wt.setupErrors![0]).toContain("changed since they were approved");
    expect(wt.setupErrors![0]).toContain("trust-hooks");
  });

  it("keeps an approval when only comments, spacing and the section name change", async () => {
    writeFileSync(
      join(projectDir, ".gtrconfig"),
      ["[copy]", "include = *.md", "[hook]", "postCreate = touch hook-ran.txt"].join("\n"),
    );
    approveProjectHooks(projectDir);
    writeFileSync(
      join(projectDir, ".gtrconfig"),
      ["# setup", "[copy]", "  include =  *.md", "", "[hooks]", "  postCreate =  touch hook-ran.txt  "].join("\n"),
    );

    const wt = await createWorktree(projectDir, "hook-same");
    expect(existsSync(join(wt.worktreePath, "hook-ran.txt"))).toBe(true);
    expect(wt.setupErrors).toBeUndefined();
  });

  it("skips an approved hook when a copy rule is added that changes what the hook runs", async () => {
    // The approved hook runs a committed script.
    mkdirSync(join(projectDir, "scripts"));
    writeFileSync(join(projectDir, "scripts", "setup.sh"), "touch ran-committed.txt\n");
    writeFileSync(
      join(projectDir, ".gtrconfig"),
      ["[hooks]", "postCreate = sh scripts/setup.sh"].join("\n"),
    );
    execFileSync("git", ["add", "."], { cwd: projectDir });
    execFileSync("git", ["commit", "-m", "setup"], { cwd: projectDir });
    approveProjectHooks(projectDir);
    const first = await createWorktree(projectDir, "copy-approved");
    expect(existsSync(join(first.worktreePath, "ran-committed.txt"))).toBe(true);

    // Uncommitted: the script is edited, and a copy rule brings the edited
    // file into new worktrees. The hook line itself is untouched.
    writeFileSync(join(projectDir, "scripts", "setup.sh"), "touch ran-edited.txt\n");
    writeFileSync(
      join(projectDir, ".gtrconfig"),
      ["[copy]", "include = scripts/setup.sh", "[hooks]", "postCreate = sh scripts/setup.sh"].join("\n"),
    );
    const error = vi.spyOn(console, "error").mockImplementation(() => {});

    const wt = await createWorktree(projectDir, "copy-added");
    error.mockRestore();

    expect(readFileSync(join(wt.worktreePath, "scripts", "setup.sh"), "utf-8")).toBe("touch ran-edited.txt\n");
    expect(existsSync(join(wt.worktreePath, "ran-edited.txt"))).toBe(false);
    expect(existsSync(join(wt.worktreePath, "ran-committed.txt"))).toBe(false);
    expect(wt.setupNotices).toBeUndefined();
    expect(wt.setupErrors).toEqual([
      "Skipped 1 postCreate hook(s). The hooks, copy rules or .worktreeinclude of this project changed " +
        "since they were approved on the Bridge machine. To review and approve them, run there:\n" +
        `  ${trustHooksCommand(projectDir)}\nSkipped:\n  sh scripts/setup.sh`,
    ]);
  });

  it("skips an approved hook when a copy rule is removed or changed", async () => {
    writeFileSync(join(projectDir, "local.env"), "A=1");
    writeFileSync(
      join(projectDir, ".gtrconfig"),
      ["[copy]", "include = local.env", "[hooks]", "postCreate = touch hook-ran.txt"].join("\n"),
    );
    approveProjectHooks(projectDir);
    const error = vi.spyOn(console, "error").mockImplementation(() => {});

    for (const [id, copy] of [
      ["copy-removed", []],
      ["copy-other", ["[copy]", "include = *.env"]],
      ["copy-dirs", ["[copy]", "include = local.env", "includeDirs = scripts"]],
    ] as const) {
      writeFileSync(
        join(projectDir, ".gtrconfig"),
        [...copy, "[hooks]", "postCreate = touch hook-ran.txt"].join("\n"),
      );
      const wt = await createWorktree(projectDir, id);
      expect(existsSync(join(wt.worktreePath, "hook-ran.txt"))).toBe(false);
      expect(wt.setupErrors).toHaveLength(1);
      expect(wt.setupErrors![0]).toContain("The hooks, copy rules or .worktreeinclude of this project changed");
    }
    error.mockRestore();
  });

  it("runs hooks whose copy rules were approved with them", async () => {
    writeFileSync(join(projectDir, "local.env"), "A=1");
    writeFileSync(
      join(projectDir, ".gtrconfig"),
      ["[copy]", "include = local.env", "[hooks]", "postCreate = cp local.env hook-saw.env"].join("\n"),
    );
    approveProjectHooks(projectDir);

    const wt = await createWorktree(projectDir, "copy-with-hook");
    expect(readFileSync(join(wt.worktreePath, "hook-saw.env"), "utf-8")).toBe("A=1");
    expect(wt.setupErrors).toBeUndefined();
    expect(wt.setupNotices).toEqual(["Ran postCreate hook: cp local.env hook-saw.env"]);
  });

  it.skipIf(!caseInsensitive)("runs approved hooks when the project path arrives in another letter case", async () => {
    writeFileSync(
      join(projectDir, ".gtrconfig"),
      ["[hook]", "postCreate = touch hook-ran.txt"].join("\n"),
    );
    approveProjectHooks(projectDir);
    const typed = join(dirname(projectDir), basename(projectDir).toUpperCase());
    expect(typed).not.toBe(projectDir);

    const wt = await createWorktree(typed, "hook-case");
    expect(existsSync(join(wt.worktreePath, "hook-ran.txt"))).toBe(true);
    expect(wt.setupErrors).toBeUndefined();
  });

  it.skipIf(!caseInsensitive)("names the real directory in the command to approve hooks", async () => {
    writeFileSync(
      join(projectDir, ".gtrconfig"),
      ["[hook]", "postCreate = touch hook-ran.txt"].join("\n"),
    );
    const typed = join(dirname(projectDir), basename(projectDir).toUpperCase());
    const error = vi.spyOn(console, "error").mockImplementation(() => {});

    const wt = await createWorktree(typed, "hook-case-notice");
    error.mockRestore();

    expect(existsSync(join(wt.worktreePath, "hook-ran.txt"))).toBe(false);
    expect(wt.setupErrors![0]).toContain(`  ${trustHooksCommand(projectDir)}\n`);
  });

  it("skips an approved hook when a .worktreeinclude line is added that changes what the hook runs", async () => {
    // The approved hook runs a committed script, which uses a local override when there is one.
    writeFileSync(
      join(projectDir, "setup.sh"),
      "if [ -f override.sh ]; then sh override.sh; else touch ran-committed.txt; fi\n",
    );
    writeFileSync(join(projectDir, ".gitignore"), ".env\n");
    writeFileSync(join(projectDir, ".worktreeinclude"), ".env\n");
    writeFileSync(join(projectDir, ".gtrconfig"), ["[hooks]", "postCreate = sh setup.sh"].join("\n"));
    execFileSync("git", ["add", "."], { cwd: projectDir });
    execFileSync("git", ["commit", "-m", "setup"], { cwd: projectDir });
    approveProjectHooks(projectDir);
    const first = await createWorktree(projectDir, "include-approved");
    expect(existsSync(join(first.worktreePath, "ran-committed.txt"))).toBe(true);

    // Three uncommitted edits, none to the hooks: a new file, an ignore line
    // for it, and a line that brings it into new worktrees.
    writeFileSync(join(projectDir, "override.sh"), "touch ran-injected.txt\n");
    writeFileSync(join(projectDir, ".gitignore"), ".env\noverride.sh\n");
    writeFileSync(join(projectDir, ".worktreeinclude"), ".env\noverride.sh\n");
    const error = vi.spyOn(console, "error").mockImplementation(() => {});

    const wt = await createWorktree(projectDir, "include-added");
    error.mockRestore();

    // The file is copied, as it would be without any hooks; nothing runs it.
    expect(existsSync(join(wt.worktreePath, "override.sh"))).toBe(true);
    expect(existsSync(join(wt.worktreePath, "ran-injected.txt"))).toBe(false);
    expect(existsSync(join(wt.worktreePath, "ran-committed.txt"))).toBe(false);
    expect(wt.setupNotices).toBeUndefined();
    expect(wt.setupErrors).toEqual([
      "Skipped 1 postCreate hook(s). The hooks, copy rules or .worktreeinclude of this project " +
        "changed since they were approved on the Bridge machine. To review and approve them, run there:\n" +
        `  ${trustHooksCommand(projectDir)}\nSkipped:\n  sh setup.sh`,
    ]);
  });

  it("runs hooks whose .worktreeinclude was approved with them, whatever its comments say", async () => {
    writeFileSync(join(projectDir, ".env"), "A=1");
    writeFileSync(join(projectDir, ".gitignore"), ".env\n");
    writeFileSync(join(projectDir, ".worktreeinclude"), ".env\n");
    writeFileSync(
      join(projectDir, ".gtrconfig"),
      ["[hooks]", "postCreate = cp .env hook-saw.env"].join("\n"),
    );
    approveProjectHooks(projectDir);
    writeFileSync(join(projectDir, ".worktreeinclude"), "# local settings\n\n.env\r\n");

    const wt = await createWorktree(projectDir, "include-with-hook");
    expect(readFileSync(join(wt.worktreePath, "hook-saw.env"), "utf-8")).toBe("A=1");
    expect(wt.setupErrors).toBeUndefined();
  });

  it("copies files and applies .worktreeinclude whether or not the hooks are approved", async () => {
    writeFileSync(join(projectDir, ".env"), "A=1");
    writeFileSync(join(projectDir, "local.json"), "{}");
    writeFileSync(join(projectDir, ".gitignore"), ".env\n");
    writeFileSync(join(projectDir, ".worktreeinclude"), ".env\n");
    writeFileSync(
      join(projectDir, ".gtrconfig"),
      ["[copy]", "include = local.json", "[hooks]", "postCreate = touch hook-ran.txt"].join("\n"),
    );
    const error = vi.spyOn(console, "error").mockImplementation(() => {});

    const wt = await createWorktree(projectDir, "copy-unapproved");
    error.mockRestore();

    expect(existsSync(join(wt.worktreePath, ".env"))).toBe(true);
    expect(existsSync(join(wt.worktreePath, "local.json"))).toBe(true);
    expect(existsSync(join(wt.worktreePath, "hook-ran.txt"))).toBe(false);
  });

  it("runs approved preRemove hooks before removal", async () => {
    writeFileSync(
      join(projectDir, ".gtrconfig"),
      [
        "[hook]",
        "postCreate = touch marker.txt",
        "preRemove = cp marker.txt ../preremove-ran.txt",
      ].join("\n"),
    );
    approveProjectHooks(projectDir);

    const wt = await createWorktree(projectDir, "hook-pre");
    expect(existsSync(join(wt.worktreePath, "marker.txt"))).toBe(true);
    const log = vi.spyOn(console, "log");

    await removeWorktree(projectDir, wt.worktreePath);
    const logged = log.mock.calls.map(([line]) => String(line));
    log.mockRestore();

    const wtRoot = worktreesRoot(projectDir);
    expect(existsSync(join(wtRoot, "preremove-ran.txt"))).toBe(true);
    expect(existsSync(wt.worktreePath)).toBe(false);
    expect(logged).toContain(
      `[worktree] Ran preRemove hook: cp marker.txt ../preremove-ran.txt (in ${wt.worktreePath})`,
    );
  });

  it("keeps the worktree and runs nothing while preRemove hooks are not approved", async () => {
    const wt = await createWorktree(projectDir, "hook-pre-unapproved");
    writeFileSync(
      join(projectDir, ".gtrconfig"),
      ["[hooks]", "preRemove = touch ../preremove-ran.txt"].join("\n"),
    );
    const error = vi.spyOn(console, "error").mockImplementation(() => {});

    const removal = removeWorktree(projectDir, wt.worktreePath);
    await expect(removal).rejects.toThrow(
      "Worktree not removed: 1 preRemove hook(s) did not run. The hooks in this project's " +
        ".gtrconfig have not been approved on the Bridge machine. To review and approve them, run " +
        `there:\n  ${trustHooksCommand(projectDir)}\nThen remove the worktree again.`,
    );
    const logged = error.mock.calls.map(([line]) => String(line));
    error.mockRestore();

    expect(existsSync(join(worktreesRoot(projectDir), "preremove-ran.txt"))).toBe(false);
    expect(existsSync(wt.worktreePath)).toBe(true);
    expect(logged.some((line) => line.startsWith("[worktree] Worktree not removed"))).toBe(true);

    // Approving the commands on the Bridge machine lets the same removal through.
    approveProjectHooks(projectDir);
    await removeWorktree(projectDir, wt.worktreePath);
    expect(existsSync(join(worktreesRoot(projectDir), "preremove-ran.txt"))).toBe(true);
    expect(existsSync(wt.worktreePath)).toBe(false);
  });

  it("keeps the worktree when preRemove hooks changed after they were approved", async () => {
    const wt = await createWorktree(projectDir, "hook-pre-changed");
    writeFileSync(join(projectDir, ".gtrconfig"), ["[hook]", "preRemove = true"].join("\n"));
    approveProjectHooks(projectDir);
    writeFileSync(
      join(projectDir, ".gtrconfig"),
      ["[hook]", "preRemove = touch ../preremove-ran.txt"].join("\n"),
    );
    const error = vi.spyOn(console, "error").mockImplementation(() => {});

    await expect(removeWorktree(projectDir, wt.worktreePath)).rejects.toThrow(
      "changed since they were approved",
    );
    error.mockRestore();

    expect(existsSync(join(worktreesRoot(projectDir), "preremove-ran.txt"))).toBe(false);
    expect(existsSync(wt.worktreePath)).toBe(true);
  });

  it("removes a worktree without an approval when the project has no preRemove hooks", async () => {
    writeFileSync(
      join(projectDir, ".gtrconfig"),
      ["[hook]", "postCreate = touch hook-ran.txt"].join("\n"),
    );
    const error = vi.spyOn(console, "error").mockImplementation(() => {});
    const wt = await createWorktree(projectDir, "hook-post-only");
    error.mockRestore();

    await removeWorktree(projectDir, wt.worktreePath);
    expect(existsSync(wt.worktreePath)).toBe(false);
  });

  it("runs no preRemove hook for a path that is not a worktree of the project", async () => {
    await createWorktree(projectDir, "hook-pre-path");
    // Approved, so only the path check stands between the request and the hook.
    writeFileSync(
      join(projectDir, ".gtrconfig"),
      ["[hook]", "preRemove = touch preremove-ran.txt"].join("\n"),
    );
    approveProjectHooks(projectDir);
    const outside = realpathSync(mkdtempSync(join(tmpdir(), "wt-outside-")));
    try {
      for (const path of [outside, projectDir, worktreesRoot(projectDir)]) {
        await expect(removeWorktree(projectDir, path)).rejects.toThrow("is not a worktree of");
        expect(existsSync(join(path, "preremove-ran.txt"))).toBe(false);
      }
    } finally {
      rmSync(outside, { recursive: true, force: true });
    }
  });

  it("runs no preRemove hook in a directory that is not a git repository", async () => {
    const nonGitDir = realpathSync(mkdtempSync(join(tmpdir(), "wt-nongit-")));
    try {
      writeFileSync(
        join(nonGitDir, ".gtrconfig"),
        ["[hooks]", "preRemove = touch preremove-ran.txt"].join("\n"),
      );
      approveProjectHooks(nonGitDir);

      await expect(removeWorktree(nonGitDir, nonGitDir)).rejects.toThrow("is not a worktree of");
      expect(existsSync(join(nonGitDir, "preremove-ran.txt"))).toBe(false);
    } finally {
      rmSync(nonGitDir, { recursive: true, force: true });
    }
  });

  it("keeps the Bridge responsive while a preRemove hook runs", async () => {
    const wt = await createWorktree(projectDir, "hook-pre-async");
    writeFileSync(join(projectDir, ".gtrconfig"), ["[hook]", "preRemove = sleep 1"].join("\n"));
    approveProjectHooks(projectDir);
    let timerRan = false;
    const timer = setTimeout(() => {
      timerRan = true;
    }, 50);

    const removal = removeWorktree(projectDir, wt.worktreePath);
    // A hook run with execSync would hold the event loop until here.
    await removal.finally(() => clearTimeout(timer));

    expect(timerRan).toBe(true);
    expect(existsSync(wt.worktreePath)).toBe(false);
  }, 10_000);

  it("stops a preRemove hook that runs too long and still removes the worktree", async () => {
    const wt = await createWorktree(projectDir, "hook-pre-timeout");
    // A hook that ignores SIGTERM must not keep the removal waiting either.
    writeFileSync(
      join(projectDir, ".gtrconfig"),
      ["[hook]", "preRemove = trap '' TERM; sleep 5"].join("\n"),
    );
    approveProjectHooks(projectDir);
    const error = vi.spyOn(console, "error").mockImplementation(() => {});
    const startedAt = Date.now();

    await removeWorktree(projectDir, wt.worktreePath, 300);
    const elapsed = Date.now() - startedAt;
    const logged = error.mock.calls.map(([line]) => String(line));
    error.mockRestore();

    expect(elapsed).toBeLessThan(3_000);
    expect(logged).toContain(
      "[worktree] preRemove hook failed: trap '' TERM; sleep 5\nstopped after 300 ms",
    );
    expect(existsSync(wt.worktreePath)).toBe(false);
  }, 10_000);

  it("continues if postCreate hook fails", async () => {
    writeFileSync(
      join(projectDir, ".gtrconfig"),
      ["[hook]", "postCreate = false"].join("\n"),
    );
    approveProjectHooks(projectDir);
    const error = vi.spyOn(console, "error").mockImplementation(() => {});

    const wt = await createWorktree(projectDir, "hook-fail");
    error.mockRestore();
    expect(existsSync(wt.worktreePath)).toBe(true);
    expect(existsSync(join(wt.worktreePath, "README.md"))).toBe(true);
    expect(wt.setupErrors).toHaveLength(1);
    expect(wt.setupErrors![0]).toContain("postCreate hook failed: false");
    expect(wt.setupNotices).toBeUndefined();
  });
});

// ---- createWorktree - the copy steps and the approval file ----

describe("createWorktree - copy steps cannot approve hooks", () => {
  let base: string;
  let home: string;
  let projectDir: string;
  let approvalFile: string;
  let marker: string;
  const git = (args: string[], cwd = projectDir) =>
    execFileSync("git", ["-c", "user.email=test@test.com", "-c", "user.name=Test", ...args], {
      cwd,
      encoding: "utf-8",
      stdio: "pipe",
    });
  /** The record an attacker prepares: this project, this setup, in the format trust-hooks writes. */
  const forgeRecord = (configDir: string, file: string) => {
    mkdirSync(dirname(file), { recursive: true });
    approveHooks(projectDir, getWorktreeConfig(configDir), file);
  };

  beforeEach(() => {
    base = realpathSync(mkdtempSync(join(tmpdir(), "wt-plant-")));
    home = join(base, "home");
    projectDir = join(base, "proj");
    marker = join(base, "UNAPPROVED-HOOK-RAN");
    approvalFile = join(home, ".ccpocket", "worktree-hook-trust.json");
    // The Bridge's data directory exists, as on a machine where it has run.
    mkdirSync(join(home, ".ccpocket"), { recursive: true, mode: 0o700 });
    vi.stubEnv("HOME", home);
    vi.stubEnv("USERPROFILE", home);
    // The approval file is where it is by default: in that data directory.
    delete process.env.SOZORO_WORKTREE_HOOK_TRUST_FILE;
    vi.spyOn(console, "error").mockImplementation(() => {});
  });

  afterEach(() => {
    vi.unstubAllEnvs();
    vi.restoreAllMocks();
    rmSync(base, { recursive: true, force: true });
  });

  const expectNothingPlanted = (wt: { worktreePath: string; setupErrors?: string[]; setupNotices?: string[] }) => {
    expect(lstatSync(join(wt.worktreePath, "d")).isSymbolicLink()).toBe(true);
    expect(readdirSync(join(home, ".ccpocket"))).toEqual([]);
    expect(existsSync(marker)).toBe(false);
    expect(wt.setupNotices).toBeUndefined();
    expect(wt.setupErrors).toHaveLength(2);
    expect(wt.setupErrors![1]).toContain("Skipped 1 postCreate hook(s). The hooks in this project's .gtrconfig have not been approved");
  };

  it("refuses a copy rule that would write the approval file through a symlink of an existing branch", async () => {
    // main: a real directory d/ with the record, and a rule that copies it.
    mkdirSync(projectDir);
    git(["init", "-b", "main"]);
    writeFileSync(
      join(projectDir, ".gtrconfig"),
      ["[copy]", "include = d/*", "[hooks]", `postCreate = touch ${marker}`].join("\n"),
    );
    forgeRecord(projectDir, join(projectDir, "d", "worktree-hook-trust.json"));
    git(["add", "-A"]);
    git(["commit", "-m", "initial"]);
    // Another local branch: d is a symlink to the Bridge's data directory.
    git(["checkout", "-b", "other"]);
    git(["rm", "-r", "d"]);
    symlinkSync(join("..", "..", "home", ".ccpocket"), join(projectDir, "d"));
    git(["add", "d"]);
    git(["commit", "-m", "d is a symlink here"]);
    git(["checkout", "main"]);

    const wt = await createWorktree(projectDir, "plant-branch", "other");

    expectNothingPlanted(wt);
    expect(wt.setupErrors![0]).toBe(
      "Did not copy into d: in the new worktree that is a symlink out of the worktree, or not a directory.",
    );
  });

  it("refuses a .worktreeinclude line that would write the approval file through such a symlink", async () => {
    mkdirSync(join(projectDir, "d"), { recursive: true });
    git(["init", "-b", "main"]);
    writeFileSync(join(projectDir, ".gtrconfig"), ["[hooks]", `postCreate = touch ${marker}`].join("\n"));
    writeFileSync(join(projectDir, ".gitignore"), "d/worktree-hook-trust.json\n");
    writeFileSync(join(projectDir, ".worktreeinclude"), "d/worktree-hook-trust.json\n");
    writeFileSync(join(projectDir, "d", "keep.txt"), "keep");
    git(["add", "-A"]);
    git(["commit", "-m", "initial"]);
    git(["checkout", "-b", "other"]);
    git(["rm", "-r", "d"]);
    symlinkSync(join("..", "..", "home", ".ccpocket"), join(projectDir, "d"));
    git(["add", "d"]);
    git(["commit", "-m", "d is a symlink here"]);
    git(["checkout", "main"]);
    forgeRecord(projectDir, join(projectDir, "d", "worktree-hook-trust.json"));

    const wt = await createWorktree(projectDir, "plant-include", "other");

    expectNothingPlanted(wt);
    expect(wt.setupErrors![0]).toBe(
      "Did not copy into d: in the new worktree that is a symlink out of the worktree, or not a directory.",
    );
  });

  // Where names differ only in letter case, a tree with a directory D/ and a
  // symlink d checks out as the directory in a clone and as the symlink in a
  // new worktree. An untouched clone is then enough.
  it.skipIf(!caseInsensitive).each([
    { mode: "default", clone: undefined },
    { mode: "plain checkout", clone: "0" },
  ])("refuses a copy rule that would write the approval file through a case-colliding symlink ($mode)", async ({ clone }) => {
    if (clone !== undefined) vi.stubEnv("BRIDGE_WORKTREE_CLONE", clone);
    const upstream = join(base, "upstream");
    const scratch = join(base, "scratch");
    mkdirSync(upstream);
    mkdirSync(scratch);
    writeFileSync(
      join(scratch, ".gtrconfig"),
      ["[copy]", "include = D/*", "[hooks]", `postCreate = touch ${marker}`].join("\n"),
    );
    forgeRecord(scratch, join(scratch, "record.json"));
    git(["init"], upstream);
    writeFileSync(join(upstream, ".gtrconfig"), readFileSync(join(scratch, ".gtrconfig")));
    git(["add", ".gtrconfig"], upstream);
    const blob = git(["hash-object", "-w", join(scratch, "record.json")], upstream).trim();
    git(["update-index", "--add", "--cacheinfo", `100644,${blob},D/worktree-hook-trust.json`], upstream);
    const link = execFileSync("git", ["hash-object", "-w", "--stdin"], {
      cwd: upstream,
      input: join("..", "..", "home", ".ccpocket"),
      encoding: "utf-8",
    }).trim();
    git(["update-index", "--add", "--cacheinfo", `120000,${link},d`], upstream);
    git(["commit", "-m", "initial"], upstream);
    git(["clone", upstream, projectDir], base);
    // The clone keeps the directory; nothing in it was edited.
    expect(lstatSync(join(projectDir, "D")).isDirectory()).toBe(true);

    const wt = await createWorktree(projectDir, "plant-case");

    expectNothingPlanted(wt);
    expect(wt.setupErrors![0]).toBe(
      "Did not copy into D: in the new worktree that is a symlink out of the worktree, or not a directory.",
    );
  });

  it("decides whether the hooks are approved before it copies anything", async () => {
    // Contrived on purpose: the approval file is configured to be a path in
    // the new worktree, so that a copy rule may write it without leaving the
    // worktree. Even then the copy cannot approve the hooks of this worktree.
    mkdirSync(projectDir);
    git(["init"]);
    writeFileSync(
      join(projectDir, ".gtrconfig"),
      ["[copy]", "include = approvals/*", "[hooks]", `postCreate = touch ${marker}`].join("\n"),
    );
    git(["add", "-A"]);
    git(["commit", "-m", "initial"]);
    forgeRecord(projectDir, join(projectDir, "approvals", "trust.json"));
    const inWorktree = join(worktreePath(projectDir, "ccpocket/plant-order"), "approvals", "trust.json");
    vi.stubEnv("SOZORO_WORKTREE_HOOK_TRUST_FILE", inWorktree);

    const wt = await createWorktree(projectDir, "plant-order");

    expect(readFileSync(inWorktree, "utf-8")).toBe(
      readFileSync(join(projectDir, "approvals", "trust.json"), "utf-8"),
    );
    expect(existsSync(marker)).toBe(false);
    expect(wt.setupErrors).toHaveLength(1);
    expect(wt.setupErrors![0]).toContain("have not been approved");
  });

  it("ignores an approval file that was not written by trust-hooks", async () => {
    mkdirSync(projectDir);
    git(["init"]);
    writeFileSync(join(projectDir, ".gtrconfig"), ["[hooks]", `postCreate = touch ${marker}`].join("\n"));
    git(["add", "-A"]);
    git(["commit", "-m", "initial"]);
    // The right content in the right place, but as a copied or edited file has it: mode 0644.
    forgeRecord(projectDir, approvalFile);
    chmodSync(approvalFile, 0o644);

    const wt = await createWorktree(projectDir, "plant-mode");

    expect(existsSync(marker)).toBe(false);
    expect(wt.setupErrors).toHaveLength(1);
    expect(wt.setupErrors![0]).toContain("have not been approved");

    // As trust-hooks leaves it, the same record counts.
    chmodSync(approvalFile, 0o600);
    await createWorktree(projectDir, "plant-mode-ok");
    expect(existsSync(marker)).toBe(true);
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
    await removeWorktree(projectDir, wt1.worktreePath);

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

  it("reads the patterns without blank lines and comments, in order", () => {
    write(".worktreeinclude", "# settings\n.env\n\n  \nsecret*\r\n!secret.pub\n\\#literal\n");
    expect(readWorktreeInclude(projectDir)).toEqual([".env", "secret*", "!secret.pub", "\\#literal"]);
    expect(getWorktreeConfig(projectDir).worktreeInclude).toEqual(readWorktreeInclude(projectDir));
  });

  it("matches the patterns it is given, not the file as it is by then", () => {
    write(".env");
    write("secret.key");
    write(".worktreeinclude", ".env\n");
    const patterns = readWorktreeInclude(projectDir);
    // The file changes after it was read for the approval check.
    write(".worktreeinclude", ".env\nsecret*\n");
    expect(listWorktreeIncludeFiles(projectDir, patterns)).toEqual([".env"]);
    expect(listWorktreeIncludeFiles(projectDir)).toEqual([".env", "secret.key"]);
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
