import { existsSync, realpathSync } from "node:fs";
import { mkdir, mkdtemp, rm, symlink, truncate, writeFile } from "node:fs/promises";
import { join } from "node:path";
import { tmpdir } from "node:os";
import { describe, it, expect, vi } from "vitest";
import sharp from "sharp";
import { ImageStore, sniffImageMimeType } from "./image-store.js";

interface ImageResponse {
  statusCode: number;
  headers: Record<string, string | number>;
  body: Buffer;
}

function requestImage(store: ImageStore, url: string): Promise<ImageResponse> {
  return new Promise((resolve) => {
    let statusCode = 0;
    let headers: Record<string, string | number> = {};
    const response = {
      writeHead(
        nextStatusCode: number,
        nextHeaders: Record<string, string | number>,
      ) {
        statusCode = nextStatusCode;
        headers = nextHeaders;
      },
      end(body: Buffer | string = "") {
        resolve({
          statusCode,
          headers,
          body: Buffer.isBuffer(body) ? body : Buffer.from(body),
        });
      },
    };
    const handled = store.handleRequest(
      { url } as any,
      response as any,
    );
    expect(handled).toBe(true);
  });
}

describe("ImageStore.extractImagePaths", () => {
  let store: ImageStore;

  // Create fresh instance per test
  function extract(input: unknown): string[] {
    store = new ImageStore();
    return store.extractImagePaths(input);
  }

  // ---- Absolute path extraction ----

  it("extracts single absolute path", () => {
    expect(extract("File at /tmp/screenshot.png")).toEqual(["/tmp/screenshot.png"]);
  });

  it("extracts multiple absolute paths", () => {
    const text = "See /home/user/a.jpg and /tmp/b.png for details";
    expect(extract(text)).toEqual(["/home/user/a.jpg", "/tmp/b.png"]);
  });

  it("handles paths with underscores, dots, and hyphens", () => {
    expect(extract("Image: /path/to/my_file-2.test.jpeg")).toEqual([
      "/path/to/my_file-2.test.jpeg",
    ]);
  });

  it("handles deeply nested paths", () => {
    expect(extract("Result: /a/b/c/d/e/f.gif")).toEqual(["/a/b/c/d/e/f.gif"]);
  });

  it("does not report the tail of a relative path", () => {
    expect(extract("The icon lives at src/assets/logo.png")).toEqual([]);
  });

  it("does not treat punctuation inside relative paths as a token boundary", () => {
    expect(extract("The icon lives at src/c++/logo.png")).toEqual([]);
  });

  it("keeps the Windows drive prefix with the path", () => {
    expect(extract("Saved to C:/Users/alice/shot.png")).toEqual([
      "C:/Users/alice/shot.png",
    ]);
  });

  it("keeps non-ASCII directory names inside the path", () => {
    expect(extract("Saved to /Users/alice/写真/cat.png")).toEqual([
      "/Users/alice/写真/cat.png",
    ]);
  });

  it("finds a path glued to punctuation or non-ASCII prose", () => {
    expect(extract("<path>/tmp/a.png</path>")).toEqual(["/tmp/a.png"]);
    expect(extract("保存先：/tmp/b.png")).toEqual(["/tmp/b.png"]);
    expect(extract("画像は/tmp/c.png に保存しました")).toEqual(["/tmp/c.png"]);
    expect(extract("files: [/tmp/d.png]|/tmp/e.png;/tmp/f.png")).toEqual([
      "/tmp/d.png",
      "/tmp/e.png",
      "/tmp/f.png",
    ]);
  });

  it("finds a path that follows a newline inside structured content", () => {
    expect(
      extract([{ type: "text", text: "Saved:\n/tmp/shot.png\t/tmp/other.png" }]),
    ).toEqual(["/tmp/shot.png", "/tmp/other.png"]);
  });

  it("does not report the path part of a URL", () => {
    expect(extract("See https://example.com/img/remote.jpg")).toEqual([]);
  });

  // ---- Extension filtering ----

  it("extracts png files", () => {
    expect(extract("/tmp/test.png")).toEqual(["/tmp/test.png"]);
  });

  it("extracts jpg files", () => {
    expect(extract("/tmp/test.jpg")).toEqual(["/tmp/test.jpg"]);
  });

  it("extracts jpeg files", () => {
    expect(extract("/tmp/test.jpeg")).toEqual(["/tmp/test.jpeg"]);
  });

  it("extracts gif files", () => {
    expect(extract("/tmp/test.gif")).toEqual(["/tmp/test.gif"]);
  });

  it("extracts webp files", () => {
    expect(extract("/tmp/test.webp")).toEqual(["/tmp/test.webp"]);
  });

  it("does not extract non-image extensions", () => {
    expect(extract("/tmp/test.txt /tmp/data.json /tmp/app.ts")).toEqual([]);
  });

  // ---- URL exclusion ----

  it("excludes URL-like paths starting with //", () => {
    // The regex matches absolute paths; paths starting with // are filtered out
    expect(extract("//cdn.example.com/img/photo.png")).toEqual([]);
  });

  it("extracts local path but not URL from mixed content", () => {
    const text = "Local: /tmp/local.png, Remote: https://example.com/remote.jpg";
    const result = extract(text);
    expect(result).toContain("/tmp/local.png");
    // URL paths that look like absolute paths (e.g., /remote.jpg from URL) may be extracted
    // but //example.com paths would be filtered
  });

  // ---- Deduplication ----

  it("deduplicates identical paths", () => {
    const text = "/tmp/same.png appears at /tmp/same.png again";
    expect(extract(text)).toEqual(["/tmp/same.png"]);
  });

  it("keeps different paths even with same filename", () => {
    const text = "/a/photo.png and /b/photo.png";
    expect(extract(text)).toEqual(["/a/photo.png", "/b/photo.png"]);
  });

  // ---- Null / empty / edge cases ----

  it("returns empty array for empty string", () => {
    expect(extract("")).toEqual([]);
  });

  it("returns empty array for string with no paths", () => {
    expect(extract("No images here")).toEqual([]);
  });

  it("handles null input via JSON.stringify fallback", () => {
    expect(extract(null)).toEqual([]);
  });

  it("handles undefined input via JSON.stringify fallback", () => {
    expect(extract(undefined)).toEqual([]);
  });

  it("handles numeric input via JSON.stringify fallback", () => {
    expect(extract(42)).toEqual([]);
  });

  it("handles object input by JSON.stringifying it", () => {
    const obj = { file: "/tmp/photo.png" };
    expect(extract(obj)).toEqual(["/tmp/photo.png"]);
  });

  it("handles array input by JSON.stringifying it", () => {
    const arr = ["/tmp/a.jpg", "/tmp/b.png"];
    expect(extract(arr)).toEqual(["/tmp/a.jpg", "/tmp/b.png"]);
  });

  it("keeps at most 100 paths from one text", () => {
    const text = Array.from({ length: 250 }, (_, i) => `/tmp/shot-${i}.png`).join(" ");
    const paths = extract(text);
    expect(paths).toHaveLength(100);
    expect(paths[0]).toBe("/tmp/shot-0.png");
    expect(paths[99]).toBe("/tmp/shot-99.png");
  });
});

describe("sniffImageMimeType", () => {
  it("recognizes the allowed image types by their signature", () => {
    expect(sniffImageMimeType(Buffer.from("89504e470d0a1a0a", "hex"))).toBe("image/png");
    expect(sniffImageMimeType(Buffer.from("ffd8ffe0", "hex"))).toBe("image/jpeg");
    expect(sniffImageMimeType(Buffer.from("GIF87a"))).toBe("image/gif");
    expect(sniffImageMimeType(Buffer.from("GIF89a"))).toBe("image/gif");
    expect(sniffImageMimeType(Buffer.from("RIFF\x24\x00\x00\x00WEBPVP8 ", "latin1"))).toBe(
      "image/webp",
    );
  });

  it("returns null for anything else", () => {
    expect(sniffImageMimeType(Buffer.alloc(0))).toBeNull();
    expect(sniffImageMimeType(Buffer.from("89504e47", "hex"))).toBeNull();
    expect(sniffImageMimeType(Buffer.from("-----BEGIN OPENSSH PRIVATE KEY-----"))).toBeNull();
    expect(sniffImageMimeType(Buffer.from("RIFF\x24\x00\x00\x00WAVEfmt ", "latin1"))).toBeNull();
    expect(sniffImageMimeType(Buffer.from("<svg xmlns='http://www.w3.org/2000/svg'/>"))).toBeNull();
  });
});

describe("ImageStore.registerImages", () => {
  it("rechecks the conversation directory and links on every artifact read", async () => {
    const root = await mkdtemp(join(tmpdir(), "ccpocket-history-images-"));
    try {
      const dir = join(root, "conversation");
      await mkdir(dir);
      const path = join(dir, "artifact.png");
      const other = join(root, "other.png");
      await writeFile(path, "original");
      await writeFile(other, "other");
      const store = new ImageStore();
      expect(await store.registerArtifactImages([path, other], dir)).toHaveLength(1);
      await rm(path);
      expect(await store.registerArtifactImages([path], dir)).toEqual([]);
      if (process.platform !== "win32") {
        await symlink(other, path);
        expect(await store.registerArtifactImages([path], dir)).toEqual([]);
      }
    } finally {
      await rm(root, { recursive: true, force: true });
    }
  });

  it("resolves leading-slash project-relative paths with projectPath", async () => {
    const root = await mkdtemp(join(tmpdir(), "ccpocket-image-store-"));
    try {
      const imageDir = join(root, "images");
      const imagePath = join(imageDir, "screenshots.png");
      await mkdir(imageDir, { recursive: true });
      await writeFile(imagePath, Buffer.from("89504e470d0a1a0a", "hex"));

      const store = new ImageStore();
      const refs = await store.registerImages(["/images/screenshots.png"], root);

      expect(refs).toHaveLength(1);
      expect(refs[0]).toMatchObject({ mimeType: "image/png" });
    } finally {
      await rm(root, { recursive: true, force: true });
    }
  });

  it("reuses the same content-addressed ref for identical files", async () => {
    const root = await mkdtemp(join(tmpdir(), "ccpocket-image-store-"));
    try {
      const firstPath = join(root, "first.png");
      const secondPath = join(root, "second.png");
      const contents = Buffer.from("89504e470d0a1a0a", "hex");
      await writeFile(firstPath, contents);
      await writeFile(secondPath, contents);

      const store = new ImageStore();
      const refs = await store.registerImages([firstPath, secondPath]);

      expect(refs).toHaveLength(2);
      expect(refs[0]).toEqual(refs[1]);
      expect(refs[0].id).toMatch(/^[a-f0-9]{64}$/);
    } finally {
      await rm(root, { recursive: true, force: true });
    }
  });

  it("registers an image outside the project by absolute path", async () => {
    const root = await mkdtemp(join(tmpdir(), "ccpocket-image-store-"));
    try {
      const project = join(root, "project");
      await mkdir(project);
      const shot = join(root, "shot.png");
      await writeFile(shot, Buffer.from("89504e470d0a1a0a", "hex"));

      const refs = await new ImageStore().registerImages([shot], project);

      expect(refs).toHaveLength(1);
    } finally {
      await rm(root, { recursive: true, force: true });
    }
  });

  it.skipIf(process.platform === "win32")(
    "does not read the target of a symlink named like an image",
    async () => {
      const root = await mkdtemp(join(tmpdir(), "ccpocket-image-store-"));
      const warning = vi.spyOn(console, "warn").mockImplementation(() => {});
      try {
        const project = join(root, "project");
        await mkdir(join(project, "assets"), { recursive: true });
        await writeFile(join(root, "secret-key"), "not for the image store");
        await symlink(join(root, "secret-key"), join(project, "assets", "logo.png"));
        await writeFile(join(project, "real.png"), Buffer.from("89504e470d0a1a0a", "hex"));
        await symlink(join(project, "real.png"), join(project, "alias.png"));

        const store = new ImageStore();
        const refs = await store.registerImages(
          ["/assets/logo.png", join(project, "assets", "logo.png"), "/alias.png"],
          project,
        );

        expect(refs).toEqual([]);
      } finally {
        warning.mockRestore();
        await rm(root, { recursive: true, force: true });
      }
    },
  );

  it("rejects non-image content and takes the type from the content", async () => {
    const root = await mkdtemp(join(tmpdir(), "ccpocket-image-store-"));
    const warning = vi.spyOn(console, "warn").mockImplementation(() => {});
    try {
      const jpeg = Buffer.from("ffd8ffe000104a46494600", "hex");
      await writeFile(join(root, "notes.png"), "plain text in a file named .png");
      await writeFile(join(root, "photo.png"), jpeg);

      const store = new ImageStore();
      const refs = await store.registerImages(["/notes.png", "/photo.png"], root);

      expect(refs).toHaveLength(1);
      expect(refs[0].mimeType).toBe("image/jpeg");
      const served = await requestImage(store, refs[0].url);
      expect(served.headers["Content-Type"]).toBe("image/jpeg");
      expect(served.body).toEqual(jpeg);
    } finally {
      warning.mockRestore();
      await rm(root, { recursive: true, force: true });
    }
  });

  it("rejects a file over the size limit", async () => {
    const root = await mkdtemp(join(tmpdir(), "ccpocket-image-store-"));
    const warning = vi.spyOn(console, "warn").mockImplementation(() => {});
    try {
      const big = join(root, "big.png");
      await writeFile(big, Buffer.from("89504e470d0a1a0a", "hex"));
      await truncate(big, 32 * 1024 * 1024 + 1);

      expect(await new ImageStore().registerImages([big], root)).toEqual([]);
    } finally {
      warning.mockRestore();
      await rm(root, { recursive: true, force: true });
    }
  });

  it("keeps a project-relative path inside the project", async () => {
    const root = await mkdtemp(join(tmpdir(), "ccpocket-image-store-"));
    const warning = vi.spyOn(console, "warn").mockImplementation(() => {});
    try {
      const project = join(root, "project");
      const outside = join(root, "outside");
      await mkdir(project);
      await mkdir(outside);
      await writeFile(join(outside, "private.png"), Buffer.from("89504e470d0a1a0a", "hex"));
      const paths = ["/../outside/private.png", "../outside/private.png"];
      if (process.platform !== "win32") {
        // A repository can ship a symlinked directory.
        await symlink(outside, join(project, "pics"));
        paths.push("/pics/private.png", join(project, "pics", "private.png"));
      }

      const prevCwd = process.cwd();
      process.chdir(project);
      try {
        expect(await new ImageStore().registerImages(paths, project)).toEqual([]);
      } finally {
        process.chdir(prevCwd);
      }
    } finally {
      warning.mockRestore();
      await rm(root, { recursive: true, force: true });
    }
  });

  it.skipIf(process.platform === "win32")(
    "recognizes the project under another spelling of its path",
    async () => {
      const root = await mkdtemp(join(tmpdir(), "ccpocket-image-store-"));
      const warning = vi.spyOn(console, "warn").mockImplementation(() => {});
      try {
        const project = join(root, "project");
        const outside = join(root, "outside");
        await mkdir(project);
        await mkdir(outside);
        await writeFile(join(outside, "private.png"), Buffer.from("89504e470d0a1a0a", "hex"));
        await writeFile(join(project, "inside.png"), Buffer.from("89504e470d0a1a0a", "hex"));
        await symlink(outside, join(project, "pics"));
        // Other names for the project directory: a link to it, and where the
        // platform has them the macOS data volume prefix and, on a
        // case-insensitive volume, another letter case.
        await symlink(project, join(root, "other-name"));
        const spellings = [
          join(root, "other-name"),
          "/System/Volumes/Data" + realpathSync(project),
          project.toUpperCase(),
        ].filter((spelling) => spelling !== project && existsSync(spelling));
        expect(spellings).toContain(join(root, "other-name"));

        const store = new ImageStore();
        for (const spelling of spellings) {
          expect(
            await store.registerImages([join(spelling, "pics", "private.png")], project),
          ).toEqual([]);
          expect(
            await store.registerImages([join(spelling, "inside.png")], project),
          ).toHaveLength(1);
        }
      } finally {
        warning.mockRestore();
        await rm(root, { recursive: true, force: true });
      }
    },
  );
});

describe("ImageStore.registerFromBase64", () => {
  it("reuses the same ref for repeated base64 history images", () => {
    const store = new ImageStore();
    const data = Buffer.from("same generated image").toString("base64");

    const first = store.registerFromBase64(data, "image/png");
    const second = store.registerFromBase64(data, "image/png");

    expect(first).not.toBeNull();
    expect(second).toEqual(first);
    expect(first?.id).toMatch(/^[a-f0-9]{64}$/);
  });

  it("keeps mime types distinct for identical bytes", () => {
    const store = new ImageStore();
    const data = Buffer.from("same bytes").toString("base64");

    const png = store.registerFromBase64(data, "image/png");
    const webp = store.registerFromBase64(data, "image/webp");

    expect(png?.id).not.toBe(webp?.id);
  });

  it("bounds the base64 dedupe index to the image store capacity", () => {
    const store = new ImageStore();

    for (let index = 0; index < 125; index++) {
      store.registerFromBase64(
        Buffer.from(`generated image ${index}`).toString("base64"),
        "image/png",
      );
    }

    expect((store as any).base64Ids.size).toBe(100);
  });
});

describe("ImageStore.handleRequest", () => {
  it("serves a cached WebP thumbnail without changing the original URL", async () => {
    const source = await sharp({
      create: {
        width: 1600,
        height: 900,
        channels: 4,
        background: { r: 30, g: 120, b: 220, alpha: 1 },
      },
    })
      .png()
      .toBuffer();
    const store = new ImageStore();
    const ref = store.registerFromBase64(
      source.toString("base64"),
      "image/png",
    );
    expect(ref).not.toBeNull();

    const original = await requestImage(store, ref!.url);
    expect(ref!.thumbnailUrl).toBe(`${ref!.url}?variant=thumbnail`);
    const [thumbnail, concurrentThumbnail] = await Promise.all([
      requestImage(store, ref!.thumbnailUrl!),
      requestImage(store, ref!.thumbnailUrl!),
    ]);
    const cachedThumbnail = await requestImage(store, ref!.thumbnailUrl!);
    const metadata = await sharp(thumbnail.body).metadata();

    expect(original.statusCode).toBe(200);
    expect(original.headers["Content-Type"]).toBe("image/png");
    expect(original.body).toEqual(source);
    expect(thumbnail.statusCode).toBe(200);
    expect(thumbnail.headers["Content-Type"]).toBe("image/webp");
    expect(thumbnail.body.length).toBeLessThan(original.body.length);
    expect(metadata.width).toBe(768);
    expect(metadata.height).toBe(432);
    expect(concurrentThumbnail.body).toBe(thumbnail.body);
    expect(cachedThumbnail.body).toEqual(thumbnail.body);
  });

  it("falls back to the original when thumbnail conversion fails", async () => {
    const source = Buffer.from("not actually a png");
    const store = new ImageStore();
    const ref = store.registerFromBase64(
      source.toString("base64"),
      "image/png",
    );
    const warning = vi.spyOn(console, "warn").mockImplementation(() => {});

    try {
      const response = await requestImage(store, ref!.thumbnailUrl!);

      expect(response.statusCode).toBe(200);
      expect(response.headers["Content-Type"]).toBe("image/png");
      expect(response.body).toEqual(source);
      expect(warning).toHaveBeenCalledOnce();
    } finally {
      warning.mockRestore();
    }
  });
});
