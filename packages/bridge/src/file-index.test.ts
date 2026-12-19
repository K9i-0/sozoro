import { afterEach, describe, expect, it, vi } from "vitest";
import { execFileSync } from "node:child_process";
import { createHash, randomUUID } from "node:crypto";
import { mkdirSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
  ProjectFileIndexStore,
  computeFileIndexRevision,
  diffSortedFileLists,
  listVisibleProjectFiles,
} from "./file-index.js";

const tempDirs: string[] = [];

function createTempDir(prefix: string): string {
  const dir = join(tmpdir(), `${prefix}-${randomUUID().slice(0, 8)}`);
  mkdirSync(dir, { recursive: true });
  tempDirs.push(dir);
  return dir;
}

function createTempRepo(): string {
  const repo = createTempDir("file-index-repo");
  execFileSync("git", ["init"], { cwd: repo });
  execFileSync("git", ["config", "user.email", "test@test.com"], { cwd: repo });
  execFileSync("git", ["config", "user.name", "Test"], { cwd: repo });
  execFileSync("git", ["config", "commit.gpgsign", "false"], { cwd: repo });
  writeFileSync(join(repo, "initial.txt"), "initial\n");
  execFileSync("git", ["add", "initial.txt"], { cwd: repo });
  execFileSync("git", ["commit", "-m", "initial"], { cwd: repo });
  return repo;
}

function addGitlink(repo: string, path: string): void {
  const head = execFileSync("git", ["rev-parse", "HEAD"], {
    cwd: repo,
    encoding: "utf-8",
  }).trim();
  execFileSync(
    "git",
    ["update-index", "--add", "--cacheinfo", `160000,${head},${path}`],
    { cwd: repo },
  );
}

afterEach(() => {
  while (tempDirs.length > 0) {
    const dir = tempDirs.pop()!;
    rmSync(dir, { recursive: true, force: true });
  }
});

describe("computeFileIndexRevision", () => {
  it("hashes the truncation flag and NUL-separated paths into a 24-char hex prefix", () => {
    const expected = createHash("sha256")
      .update("0\na.ts\0b/c.ts", "utf8")
      .digest("hex")
      .slice(0, 24);

    expect(computeFileIndexRevision(["a.ts", "b/c.ts"], false)).toBe(expected);
  });

  it("changes the revision when the truncation flag differs", () => {
    const fullRev = computeFileIndexRevision(["a.ts"], false);
    const truncatedRev = computeFileIndexRevision(["a.ts"], true);

    expect(truncatedRev).not.toBe(fullRev);
    expect(truncatedRev).toMatch(/^[0-9a-f]{24}$/);
  });
});

describe("diffSortedFileLists", () => {
  it("computes added and removed paths in sorted order", () => {
    expect(
      diffSortedFileLists(
        ["a.ts", "b.ts", "d.ts", "f.ts"],
        ["a.ts", "c.ts", "d.ts", "e.ts", "g.ts"],
      ),
    ).toEqual({
      added: ["c.ts", "e.ts", "g.ts"],
      removed: ["b.ts", "f.ts"],
    });
  });

  it("treats renames as a removal and an addition", () => {
    expect(
      diffSortedFileLists(["old.ts", "same.ts"], ["new.ts", "same.ts"]),
    ).toEqual({
      added: ["new.ts"],
      removed: ["old.ts"],
    });
  });

  it("handles empty and identical lists", () => {
    expect(diffSortedFileLists([], ["a.ts", "b.ts"])).toEqual({
      added: ["a.ts", "b.ts"],
      removed: [],
    });
    expect(diffSortedFileLists(["a.ts", "b.ts"], [])).toEqual({
      added: [],
      removed: ["a.ts", "b.ts"],
    });
    expect(diffSortedFileLists(["a.ts"], ["a.ts"])).toEqual({
      added: [],
      removed: [],
    });
  });
});

describe("listVisibleProjectFiles", () => {
  it("returns tracked and untracked files sorted in deterministic code-unit order", async () => {
    const repo = createTempRepo();
    writeFileSync(join(repo, "Z.txt"), "z\n");
    writeFileSync(join(repo, "a.txt"), "a\n");
    writeFileSync(join(repo, "B.txt"), "b\n");
    execFileSync("git", ["add", "Z.txt"], { cwd: repo });

    const result = await listVisibleProjectFiles(repo, {
      maxEntries: 20,
      maxBytes: 4096,
    });

    expect(result).toEqual({
      files: ["B.txt", "Z.txt", "a.txt", "initial.txt"],
      truncated: false,
      totalFiles: 4,
    });
  });

  it("preserves trailing slashes on submodules", async () => {
    const repo = createTempRepo();
    addGitlink(repo, "vendor/sub");

    const result = await listVisibleProjectFiles(repo, {
      maxEntries: 20,
      maxBytes: 4096,
    });

    expect(result).toEqual({
      files: ["initial.txt", "vendor/sub/"],
      truncated: false,
      totalFiles: 2,
    });
  });

  it("falls back to filesystem walk for non-git directories and skips excluded dirs", async () => {
    const dir = createTempDir("file-index-fs");
    mkdirSync(join(dir, "src"), { recursive: true });
    mkdirSync(join(dir, "node_modules", "pkg"), { recursive: true });
    mkdirSync(join(dir, "dist"), { recursive: true });
    writeFileSync(join(dir, "src", "main.ts"), "export {};\n");
    writeFileSync(join(dir, "B.md"), "b\n");
    writeFileSync(join(dir, "a.md"), "a\n");
    writeFileSync(join(dir, "node_modules", "pkg", "index.js"), "ignored\n");
    writeFileSync(join(dir, "dist", "bundle.js"), "ignored\n");

    const result = await listVisibleProjectFiles(dir, {
      maxEntries: 20,
      maxBytes: 4096,
    });

    expect(result).toEqual({
      files: ["B.md", "a.md", "src/main.ts"],
      truncated: false,
      totalFiles: 3,
    });
  });

  it("marks exact entry limits as not truncated and truncates past maxEntries", async () => {
    const repo = createTempRepo();
    writeFileSync(join(repo, "a.txt"), "a\n");
    writeFileSync(join(repo, "b.txt"), "b\n");

    const exact = await listVisibleProjectFiles(repo, {
      maxEntries: 3,
      maxBytes: 4096,
    });
    expect(exact).toEqual({
      files: ["a.txt", "b.txt", "initial.txt"],
      truncated: false,
      totalFiles: 3,
    });

    const truncated = await listVisibleProjectFiles(repo, {
      maxEntries: 2,
      maxBytes: 4096,
    });
    expect(truncated.files).toHaveLength(2);
    expect(truncated.truncated).toBe(true);
    expect(truncated.totalFiles).toBeUndefined();
  });

  it("truncates when serialized entry bytes exceed maxBytes", async () => {
    const dir = createTempDir("file-index-bytes");
    writeFileSync(join(dir, "alpha.txt"), "1\n");
    writeFileSync(join(dir, "bravo.txt"), "2\n");
    writeFileSync(join(dir, "charlie.txt"), "3\n");

    const maxBytes =
      Buffer.byteLength(JSON.stringify("alpha.txt"), "utf8") +
      1 +
      Buffer.byteLength(JSON.stringify("bravo.txt"), "utf8");
    const result = await listVisibleProjectFiles(dir, {
      maxEntries: 10,
      maxBytes,
    });

    expect(result).toEqual({
      files: ["alpha.txt", "bravo.txt"],
      truncated: true,
    });
    expect(result.totalFiles).toBeUndefined();
  });
});

describe("ProjectFileIndexStore", () => {
  it("returns full, unchanged, and delta sync results for small changes", async () => {
    const dir = createTempDir("file-index-store");
    let files = ["a.ts", "b.ts", "c.ts", "d.ts", "e.ts"];
    let now = 0;
    const store = new ProjectFileIndexStore({
      maxEntries: 100,
      maxBytes: 4096,
      ttlMs: 1_000,
      now: () => now,
      listFiles: async () => ({
        files: [...files],
        truncated: false,
        totalFiles: files.length,
      }),
    });

    const full = await store.sync(dir);
    expect(full).toEqual({
      mode: "full",
      revision: computeFileIndexRevision(files, false),
      files,
      totalFiles: 5,
      truncated: false,
    });

    const unchanged = await store.sync(dir, full.revision);
    expect(unchanged).toEqual({
      mode: "unchanged",
      revision: full.revision,
      totalFiles: 5,
      truncated: false,
    });

    // Rename b.ts -> b2.ts (2 changes, 2 * 2 = 4 < 5).
    now = 2_000;
    files = ["a.ts", "b2.ts", "c.ts", "d.ts", "e.ts"];
    const delta = await store.sync(dir, full.revision);
    expect(delta).toEqual({
      mode: "delta",
      revision: computeFileIndexRevision(files, false),
      added: ["b2.ts"],
      removed: ["b.ts"],
      totalFiles: 5,
      truncated: false,
    });
  });

  it("retains recent revisions in history and falls back to full after eviction", async () => {
    const dir = createTempDir("file-index-history");
    let files = Array.from({ length: 10 }, (_, i) => `f${i}.ts`);
    let now = 0;
    const store = new ProjectFileIndexStore({
      maxEntries: 100,
      maxBytes: 4096,
      ttlMs: 0,
      maxHistoryPerProject: 3,
      now: () => now,
      listFiles: async () => ({
        files: [...files],
        truncated: false,
        totalFiles: files.length,
      }),
    });

    const r0 = await store.sync(dir);
    now += 10;
    files = [...files, "g1.ts"];
    const r1 = await store.sync(dir);
    now += 10;
    files = [...files, "g2.ts"];
    const r2 = await store.sync(dir);

    // r0 is still in the 3-entry ring [r0, r1, r2].
    const deltaFromR0 = await store.sync(dir, r0.revision);
    expect(deltaFromR0).toEqual({
      mode: "delta",
      revision: r2.revision,
      added: ["g1.ts", "g2.ts"],
      removed: [],
      totalFiles: 12,
      truncated: false,
    });

    // Adding r3 evicts r0.
    now += 10;
    files = [...files, "g3.ts"];
    const r3 = await store.sync(dir);
    const evicted = await store.sync(dir, r0.revision);
    expect(evicted).toEqual({
      mode: "full",
      revision: r3.revision,
      files,
      totalFiles: 13,
      truncated: false,
    });

    // r1 is still retained.
    const fromR1 = await store.sync(dir, r1.revision);
    expect(fromR1).toEqual({
      mode: "delta",
      revision: r3.revision,
      added: ["g2.ts", "g3.ts"],
      removed: [],
      totalFiles: 13,
      truncated: false,
    });
  });

  it("falls back to full when changes exceed deltaMaxChanges or half the list", async () => {
    const dir = createTempDir("file-index-large-diff");
    let files = ["a.ts", "b.ts", "c.ts", "d.ts", "e.ts", "f.ts"];
    let now = 0;
    const store = new ProjectFileIndexStore({
      maxEntries: 100,
      maxBytes: 4096,
      ttlMs: 0,
      deltaMaxChanges: 1,
      now: () => now,
      listFiles: async () => ({
        files: [...files],
        truncated: false,
        totalFiles: files.length,
      }),
    });

    const r0 = await store.sync(dir);
    now += 10;
    files = ["a.ts", "b.ts", "c.ts", "d.ts", "e.ts", "f.ts", "g.ts", "h.ts"];
    const overDeltaMax = await store.sync(dir, r0.revision);
    expect(overDeltaMax.mode).toBe("full");

    const ratioStore = new ProjectFileIndexStore({
      maxEntries: 100,
      maxBytes: 4096,
      ttlMs: 0,
      deltaMaxChanges: 100,
      now: () => now,
      listFiles: async () => ({
        files: [...files],
        truncated: false,
        totalFiles: files.length,
      }),
    });
    files = ["a.ts", "b.ts"];
    const base = await ratioStore.sync(dir);
    now += 10;
    // 1 removal + 1 addition = 2 changes, 2 * 2 >= 2 -> full.
    files = ["a.ts", "c.ts"];
    const overRatio = await ratioStore.sync(dir, base.revision);
    expect(overRatio.mode).toBe("full");
  });

  it("reuses snapshots within ttlMs and rescans after expiry", async () => {
    const dir = createTempDir("file-index-ttl");
    let now = 100;
    const listFiles = vi.fn(async () => ({
      files: ["a.ts"],
      truncated: false,
      totalFiles: 1,
    }));
    const store = new ProjectFileIndexStore({
      maxEntries: 100,
      maxBytes: 4096,
      ttlMs: 1_500,
      now: () => now,
      listFiles,
    });

    await store.sync(dir);
    now = 1_599;
    await store.sync(dir);
    expect(listFiles).toHaveBeenCalledTimes(1);

    now = 1_600;
    await store.sync(dir);
    expect(listFiles).toHaveBeenCalledTimes(2);
  });

  it("coalesces concurrent rescans across symlink aliases of the same project", async () => {
    const dir = createTempDir("file-index-coalesce");
    const alias = join(createTempDir("file-index-alias-parent"), "link");
    symlinkSync(dir, alias, "dir");

    let finish!: () => void;
    const gate = new Promise<void>((resolve) => {
      finish = resolve;
    });
    const listFiles = vi.fn(async () => {
      await gate;
      return {
        files: ["a.ts", "b.ts"],
        truncated: false,
        totalFiles: 2,
      };
    });
    const store = new ProjectFileIndexStore({
      maxEntries: 100,
      maxBytes: 4096,
      ttlMs: 0,
      listFiles,
    });

    const p1 = store.sync(dir);
    const p2 = store.sync(alias);
    // Allow both realpath() calls to settle before releasing the scan.
    await new Promise((resolve) => setTimeout(resolve, 10));
    finish();

    const [r1, r2] = await Promise.all([p1, p2]);
    expect(listFiles).toHaveBeenCalledTimes(1);
    expect(r1).toEqual(r2);
  });

  it("evicts the least recently used project past maxCachedProjects", async () => {
    const dirA = createTempDir("file-index-lru-a");
    const dirB = createTempDir("file-index-lru-b");
    const dirC = createTempDir("file-index-lru-c");
    const state = new Map<string, string[]>([
      [dirA, ["a1.ts", "a2.ts", "a3.ts", "a4.ts"]],
      [dirB, ["b1.ts", "b2.ts", "b3.ts", "b4.ts"]],
      [dirC, ["c1.ts", "c2.ts", "c3.ts", "c4.ts"]],
    ]);
    const store = new ProjectFileIndexStore({
      maxEntries: 100,
      maxBytes: 4096,
      ttlMs: 0,
      maxCachedProjects: 2,
      listFiles: async (projectPath) => {
        const entry = [...state.entries()].find(([key]) =>
          projectPath.endsWith(key.split("/").pop()!),
        );
        const files = entry ? [...entry[1]] : [];
        return { files, truncated: false, totalFiles: files.length };
      },
    });

    const a0 = await store.sync(dirA);
    const b0 = await store.sync(dirB);
    // Touch A so B becomes the least recently used entry.
    await store.sync(dirA, a0.revision);
    // Inserting C evicts B while retaining A.
    await store.sync(dirC);

    state.set(dirA, ["a1.ts", "a2.ts", "a3.ts", "a4.ts", "a5.ts"]);
    state.set(dirB, ["b1.ts", "b2.ts", "b3.ts", "b4.ts", "b5.ts"]);

    const a1 = await store.sync(dirA, a0.revision);
    expect(a1.mode).toBe("delta");

    const b1 = await store.sync(dirB, b0.revision);
    expect(b1.mode).toBe("full");
  });
});
