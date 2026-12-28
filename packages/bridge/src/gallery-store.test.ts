import {
  mkdir,
  mkdtemp,
  readFile,
  readdir,
  rm,
  symlink,
  truncate,
  writeFile,
} from "node:fs/promises";
import { existsSync, realpathSync, renameSync, symlinkSync, unlinkSync } from "node:fs";
import { join } from "node:path";
import { tmpdir } from "node:os";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

const { TEST_HOME, indexWrites, fsHooks } = vi.hoisted(() => ({
  TEST_HOME: `/tmp/ccpocket-gallery-test-home-${process.pid}`,
  indexWrites: { inFlight: 0, maxInFlight: 0, targets: [] as string[] },
  // Lets a test change the file system between two steps of one call.
  fsHooks: {
    before: null as ((call: "realpath" | "open", target: string) => void) | null,
  },
}));

vi.mock("node:fs/promises", async (importOriginal) => {
  const mod = await importOriginal<typeof import("node:fs/promises")>();
  const writeFile = (async (...args: Parameters<typeof mod.writeFile>) => {
    const target = String(args[0]);
    if (!target.includes(`${TEST_HOME}/.ccpocket/gallery/index.json`)) {
      return mod.writeFile(...args);
    }
    indexWrites.targets.push(target);
    indexWrites.inFlight += 1;
    indexWrites.maxInFlight = Math.max(
      indexWrites.maxInFlight,
      indexWrites.inFlight,
    );
    try {
      // Widen the race window so overlapping writes are observable.
      await new Promise((r) => setTimeout(r, 5));
      return await mod.writeFile(...args);
    } finally {
      indexWrites.inFlight -= 1;
    }
  }) as typeof mod.writeFile;
  const realpath = (async (...args: Parameters<typeof mod.realpath>) => {
    fsHooks.before?.("realpath", String(args[0]));
    return mod.realpath(...args);
  }) as typeof mod.realpath;
  const open = (async (...args: Parameters<typeof mod.open>) => {
    fsHooks.before?.("open", String(args[0]));
    return mod.open(...args);
  }) as typeof mod.open;
  return { ...mod, writeFile, realpath, open };
});

vi.mock("node:os", async (importOriginal) => {
  const mod = await importOriginal<typeof import("node:os")>();
  return {
    ...mod,
    homedir: () => TEST_HOME,
  };
});

import { GalleryStore } from "./gallery-store.js";

const PNG = Buffer.from("89504e470d0a1a0a", "hex");
const JPEG = Buffer.from("ffd8ffe000104a46494600", "hex");
const IMAGES_DIR = join(TEST_HOME, ".ccpocket", "gallery", "images");
const INDEX_FILE = join(TEST_HOME, ".ccpocket", "gallery", "index.json");
// macOS reaches every file on the data volume under this prefix as well.
const MACOS_ALIAS = "/System/Volumes/Data";
const HAS_MACOS_ALIAS =
  process.platform === "darwin" && existsSync(MACOS_ALIAS + realpathSync(tmpdir()));
const CASE_INSENSITIVE_VOLUME =
  process.platform !== "win32" &&
  tmpdir().toUpperCase() !== tmpdir() &&
  existsSync(tmpdir().toUpperCase());

describe("GalleryStore.addImage", () => {
  let root: string;

  beforeEach(async () => {
    await rm(TEST_HOME, { recursive: true, force: true });
    await mkdir(TEST_HOME, { recursive: true });
    root = await mkdtemp(join(tmpdir(), "ccpocket-gallery-project-"));
  });

  afterEach(async () => {
    fsHooks.before = null;
    await rm(TEST_HOME, { recursive: true, force: true });
    await rm(root, { recursive: true, force: true });
  });

  async function newStore(): Promise<GalleryStore> {
    const store = new GalleryStore();
    await store.init();
    return store;
  }

  it("resolves leading-slash project-relative paths", async () => {
    const root = await mkdtemp(join(tmpdir(), "ccpocket-gallery-project-"));
    try {
      const imageDir = join(root, "images");
      const imagePath = join(imageDir, "screenshots.png");
      await mkdir(imageDir, { recursive: true });
      await writeFile(imagePath, Buffer.from("89504e470d0a1a0a", "hex"));

      const store = new GalleryStore();
      await store.init();

      const meta = await store.addImage("/images/screenshots.png", root, "session-1");
      expect(meta).not.toBeNull();
      expect(meta?.sourcePath).toBe(imagePath);
      expect(meta?.mimeType).toBe("image/png");
    } finally {
      await rm(root, { recursive: true, force: true });
    }
  });

  it("adds an image outside the project by absolute path", async () => {
    const outside = await mkdtemp(join(tmpdir(), "ccpocket-gallery-outside-"));
    try {
      const shot = join(outside, "shot.png");
      await writeFile(shot, PNG);
      const store = await newStore();

      const meta = await store.addImage(shot, root, "session-1");

      expect(meta?.sourcePath).toBe(shot);
      expect(await readdir(IMAGES_DIR)).toEqual([meta?.filename]);
    } finally {
      await rm(outside, { recursive: true, force: true });
    }
  });

  it.skipIf(process.platform === "win32")(
    "does not copy the target of a symlink named like an image",
    async () => {
      const secret = join(TEST_HOME, "secret-key");
      await writeFile(secret, "not for the gallery");
      await mkdir(join(root, "assets"));
      await symlink(secret, join(root, "assets", "logo.png"));
      // A link to a real image is refused too: the name proves nothing.
      await writeFile(join(root, "real.png"), PNG);
      await symlink(join(root, "real.png"), join(root, "alias.png"));
      const store = await newStore();

      expect(await store.addImage("/assets/logo.png", root, "s")).toBeNull();
      expect(await store.addImage(join(root, "assets", "logo.png"), root, "s")).toBeNull();
      expect(await store.addImage("/alias.png", root, "s")).toBeNull();
      expect(await readdir(IMAGES_DIR)).toEqual([]);
      expect(store.list()).toEqual([]);
    },
  );

  it("rejects a file whose content is not an image", async () => {
    await writeFile(join(root, "notes.png"), "plain text in a file named .png");
    await writeFile(join(root, "empty.png"), "");
    const store = await newStore();

    expect(await store.addImage("/notes.png", root, "s")).toBeNull();
    expect(await store.addImage("/empty.png", root, "s")).toBeNull();
    expect(await readdir(IMAGES_DIR)).toEqual([]);
  });

  it("takes the stored type from the content, not the file name", async () => {
    await writeFile(join(root, "photo.png"), JPEG);
    const store = await newStore();

    const meta = await store.addImage("/photo.png", root, "s");

    expect(meta?.mimeType).toBe("image/jpeg");
    expect(meta?.filename).toMatch(/\.jpg$/);
    expect(await readFile(join(IMAGES_DIR, meta!.filename))).toEqual(JPEG);
  });

  it("rejects a file over the size limit", async () => {
    const big = join(root, "big.png");
    await writeFile(big, PNG);
    await truncate(big, 32 * 1024 * 1024 + 1);
    const store = await newStore();

    expect(await store.addImage("/big.png", root, "s")).toBeNull();
    expect(await readdir(IMAGES_DIR)).toEqual([]);
  });

  it("keeps a project-relative path inside the project", async () => {
    const outside = await mkdtemp(join(tmpdir(), "ccpocket-gallery-outside-"));
    try {
      await writeFile(join(outside, "private.png"), PNG);
      const project = join(root, "repo");
      await mkdir(project);
      await writeFile(join(root, "sibling.png"), PNG);
      const store = await newStore();

      // `..` must not turn the project-relative reading into any other path,
      // even when the Bridge's working directory happens to be the project.
      const prevCwd = process.cwd();
      process.chdir(project);
      try {
        expect(await store.addImage("/../sibling.png", project, "s")).toBeNull();
        expect(await store.addImage("../sibling.png", project, "s")).toBeNull();
      } finally {
        process.chdir(prevCwd);
      }
      if (process.platform !== "win32") {
        // A repository can ship a symlinked directory.
        await symlink(outside, join(project, "pics"));
        expect(await store.addImage("/pics/private.png", project, "s")).toBeNull();
        expect(
          await store.addImage(join(project, "pics", "private.png"), project, "s"),
        ).toBeNull();
      }
      expect(await readdir(IMAGES_DIR)).toEqual([]);
    } finally {
      await rm(outside, { recursive: true, force: true });
    }
  });

  it("does not copy from the Bridge state directory unless the project is inside it", async () => {
    const stateImage = join(TEST_HOME, ".ccpocket", "other.png");
    const workspace = join(TEST_HOME, ".ccpocket", "bots", "bot-1", "workspace");
    await mkdir(workspace, { recursive: true });
    await writeFile(stateImage, PNG);
    await writeFile(join(workspace, "chart.png"), PNG);
    const store = await newStore();

    expect(await store.addImage(stateImage, root, "s")).toBeNull();
    expect(await store.addImage("/chart.png", workspace, "s")).not.toBeNull();
  });

  it.skipIf(!HAS_MACOS_ALIAS)(
    "applies the location rules to the /System/Volumes/Data spelling of a path",
    async () => {
      const outside = await mkdtemp(join(tmpdir(), "ccpocket-gallery-outside-"));
      try {
        const alias = (path: string) => MACOS_ALIAS + realpathSync(path);
        const stateImage = join(TEST_HOME, ".ccpocket", "other.png");
        const store = await newStore();
        await writeFile(stateImage, PNG);
        await writeFile(join(outside, "private.png"), PNG);
        await writeFile(join(root, "inside.png"), JPEG);
        await symlink(outside, join(root, "pics"));

        expect(
          await store.addImage(join(alias(root), "pics", "private.png"), root, "s"),
        ).toBeNull();
        expect(await store.addImage(alias(stateImage), root, "s")).toBeNull();
        // The same spelling of a file that really is in the project is fine.
        const inside = await store.addImage(join(alias(root), "inside.png"), root, "s");
        expect(await readdir(IMAGES_DIR)).toEqual([inside?.filename]);
      } finally {
        await rm(outside, { recursive: true, force: true });
      }
    },
  );

  it.skipIf(!CASE_INSENSITIVE_VOLUME)(
    "applies the location rules to a path spelled in another letter case",
    async () => {
      const outside = await mkdtemp(join(tmpdir(), "ccpocket-gallery-outside-"));
      try {
        const stateImage = join(TEST_HOME, ".ccpocket", "other.png");
        const store = await newStore();
        await writeFile(stateImage, PNG);
        await writeFile(join(outside, "private.png"), PNG);
        await writeFile(join(root, "inside.png"), JPEG);
        await symlink(outside, join(root, "pics"));

        expect(
          await store.addImage(join(root.toUpperCase(), "pics", "private.png"), root, "s"),
        ).toBeNull();
        expect(await store.addImage(stateImage.toUpperCase(), root, "s")).toBeNull();
        const inside = await store.addImage(join(root.toUpperCase(), "inside.png"), root, "s");
        expect(await readdir(IMAGES_DIR)).toEqual([inside?.filename]);
      } finally {
        await rm(outside, { recursive: true, force: true });
      }
    },
  );

  it.skipIf(process.platform === "win32")(
    "does not store a file reached through a directory that was swapped for a link",
    async () => {
      const outside = await mkdtemp(join(tmpdir(), "ccpocket-gallery-outside-"));
      try {
        const dir = join(root, "d");
        const parked = join(root, "d.real");
        await mkdir(parked);
        await writeFile(join(parked, "x.png"), PNG);
        await writeFile(join(outside, "x.png"), JPEG);
        symlinkSync(outside, dir);
        const store = await newStore();

        // The link is in place when the path is first looked at, the real
        // directory while the path is resolved, and the link again for the open.
        let step = 0;
        fsHooks.before = (call, target) => {
          if (step === 0 && call === "realpath" && target === join(dir, "x.png")) {
            step = 1;
            unlinkSync(dir);
            renameSync(parked, dir);
          } else if (step === 1 && call === "open" && target.endsWith(join("d", "x.png"))) {
            step = 2;
            renameSync(dir, parked);
            symlinkSync(outside, dir);
          }
        };

        expect(await store.addImage("/d/x.png", root, "s")).toBeNull();
        expect(step).toBe(2);
        expect(await readdir(IMAGES_DIR)).toEqual([]);
      } finally {
        await rm(outside, { recursive: true, force: true });
      }
    },
  );

  it("stores one copy of an image per project and session", async () => {
    await writeFile(join(root, "shot.png"), PNG);
    await writeFile(join(root, "same-bytes.png"), PNG);
    const store = await newStore();

    const first = await store.addImage("/shot.png", root, "session-1");
    for (const spelling of [
      "/./shot.png",
      "/x/../shot.png",
      join(root, "shot.png"),
      "/same-bytes.png",
    ]) {
      expect(await store.addImage(spelling, root, "session-1")).toEqual(first);
    }
    expect(await readdir(IMAGES_DIR)).toEqual([first?.filename]);

    // Another session or project still gets its own entry.
    const other = await store.addImage("/shot.png", root, "session-2");
    expect(other?.id).not.toBe(first?.id);
    expect(store.list()).toHaveLength(2);
    expect(await readdir(IMAGES_DIR)).toHaveLength(2);

    // The check survives a restart because the hash is in the index.
    const reloaded = await newStore();
    expect(await reloaded.addImage("/shot.png", root, "session-1")).toEqual(first);
    expect(await readdir(IMAGES_DIR)).toHaveLength(2);
  });
});

describe("GalleryStore.init", () => {
  beforeEach(async () => {
    await rm(TEST_HOME, { recursive: true, force: true });
    await mkdir(IMAGES_DIR, { recursive: true });
  });

  afterEach(async () => {
    await rm(TEST_HOME, { recursive: true, force: true });
  });

  it("removes copies made by older versions that are not images", async () => {
    const entry = (id: string, filename: string, sourcePath: string) => ({
      id,
      filename,
      mimeType: "image/png",
      projectPath: "/project",
      sourcePath,
      addedAt: "2026-01-01T00:00:00.000Z",
      sizeBytes: 8,
    });
    await writeFile(join(IMAGES_DIR, "leak.png"), "api-key-material");
    await writeFile(join(IMAGES_DIR, "image.png"), PNG);
    await writeFile(join(IMAGES_DIR, "upload.png"), "not an image either");
    await writeFile(
      INDEX_FILE,
      JSON.stringify([
        entry("leak", "leak.png", "/project/assets/logo.png"),
        entry("image", "image.png", "/project/shot.png"),
        entry("upload", "upload.png", "base64_upload"),
        entry("missing", "missing.png", "/project/gone.png"),
      ]),
    );
    const warning = vi.spyOn(console, "warn").mockImplementation(() => {});

    try {
      const store = new GalleryStore();
      await store.init();

      expect(store.list().map((image) => image.id).sort()).toEqual([
        "image",
        "missing",
        "upload",
      ]);
      expect((await readdir(IMAGES_DIR)).sort()).toEqual(["image.png", "upload.png"]);
      const saved = JSON.parse(await readFile(INDEX_FILE, "utf-8")) as Array<{ id: string }>;
      expect(saved.map((meta) => meta.id)).not.toContain("leak");
    } finally {
      warning.mockRestore();
    }
  });
});

describe("GalleryStore index persistence", () => {
  beforeEach(async () => {
    await rm(TEST_HOME, { recursive: true, force: true });
    await mkdir(TEST_HOME, { recursive: true });
    indexWrites.inFlight = 0;
    indexWrites.maxInFlight = 0;
    indexWrites.targets = [];
  });

  afterEach(async () => {
    await rm(TEST_HOME, { recursive: true, force: true });
  });

  it("serializes concurrent index saves and writes atomically", async () => {
    const root = await mkdtemp(join(tmpdir(), "ccpocket-gallery-project-"));
    try {
      const count = 8;
      for (let i = 0; i < count; i++) {
        // Distinct bytes: identical images in one project share an entry.
        await writeFile(
          join(root, `shot-${i}.png`),
          Buffer.from(`89504e470d0a1a0a0${i}`, "hex"),
        );
      }

      const store = new GalleryStore();
      await store.init();
      const metas = await Promise.all(
        Array.from({ length: count }, (_, i) =>
          store.addImage(join(root, `shot-${i}.png`), root),
        ),
      );
      expect(metas.every((m) => m !== null)).toBe(true);

      expect(indexWrites.maxInFlight).toBe(1);
      const indexFile = join(TEST_HOME, ".ccpocket", "gallery", "index.json");
      // Never truncate the live index in place; write a temp file and rename.
      expect(indexWrites.targets).not.toContain(indexFile);

      const parsed = JSON.parse(await readFile(indexFile, "utf-8")) as unknown[];
      expect(parsed).toHaveLength(count);

      const reloaded = new GalleryStore();
      await reloaded.init();
      expect(reloaded.list()).toHaveLength(count);
    } finally {
      await rm(root, { recursive: true, force: true });
    }
  });
});
