import { createHash } from "node:crypto";
import { constants, lstat, open, readFile, stat } from "node:fs/promises";
import { dirname, extname, isAbsolute, resolve } from "node:path";
import type { IncomingMessage, ServerResponse } from "node:http";
import sharp from "sharp";

export interface ImageRef {
  id: string;
  url: string;
  mimeType: string;
  thumbnailUrl?: string;
}

interface StoredImage {
  id: string;
  mimeType: string;
  buffer: Buffer;
  accessedAt: number;
  thumbnail?: StoredThumbnail;
  thumbnailPromise?: Promise<StoredThumbnail>;
}

interface StoredThumbnail {
  mimeType: string;
  buffer: Buffer;
}

// 360° panoramas from image models are often 10-30 MB.
const MAX_FILE_SIZE = 32 * 1024 * 1024; // 32MB
const MAX_ENTRIES = 100;
// Keeps a run of large images from holding gigabytes in memory.
const MAX_TOTAL_BYTES = 256 * 1024 * 1024;
const THUMBNAIL_MAX_DIMENSION = 768;
const THUMBNAIL_MIME_TYPE = "image/webp";

const MIME_TYPES: Record<string, string> = {
  ".png": "image/png",
  ".jpg": "image/jpeg",
  ".jpeg": "image/jpeg",
  ".gif": "image/gif",
  ".webp": "image/webp",
};

// Matches absolute paths ending with image extensions. The lookbehind rejects a
// match that starts in the middle of an ASCII token, so the tail of a relative
// path (`src/assets/logo.png`, `src/c++/logo.png`) is not reported as an
// absolute one. It is a denylist rather than a delimiter allowlist so a path
// glued to any other punctuation or to non-ASCII prose (`<path>/tmp/a.png`,
// `保存先：/tmp/a.png`, `画像は/tmp/a.png`) is still found. Non-ASCII letters
// stay inside the path instead of splitting it, and a Windows drive prefix is
// kept with the path it belongs to.
const IMAGE_PATH_RE =
  /(?<![A-Za-z0-9_.~+@%#$&*!?\\/-])(?:[A-Za-z]:)?\/[\p{L}\p{N}\p{M}._/-]+\.(?:png|jpe?g|gif|webp)/giu;

/**
 * Flatten a value into searchable text. Strings inside objects/arrays are
 * joined by newlines instead of JSON-encoded, so an escaped `\n` or `\t` in
 * front of a path does not read as part of a token.
 */
function searchableText(value: unknown): string {
  if (typeof value === "string") return value;
  if (Array.isArray(value)) return value.map(searchableText).join("\n");
  if (value && typeof value === "object") {
    return Object.values(value).map(searchableText).join("\n");
  }
  return "";
}

/** Extract local image file paths from text (ignores URLs). */
export function extractImagePathsFromText(text: unknown): string[] {
  const localPaths: string[] = [];
  for (const [path] of searchableText(text).matchAll(IMAGE_PATH_RE)) {
    // Filter out URLs (paths starting with //)
    if (path.startsWith("//")) continue;
    localPaths.push(path);
  }
  return [...new Set(localPaths)];
}

export class ImageStore {
  private store = new Map<string, StoredImage>();
  /**
   * Avoid decoding the same base64 payload again during repeated history
   * conversion. The final public id is still derived from decoded bytes so it
   * stays stable across Bridge restarts and file/base64 registration paths.
   */
  private base64Ids = new Map<string, string>();

  private cachedBase64Id(key: string): string | undefined {
    const id = this.base64Ids.get(key);
    if (!id) return undefined;
    this.base64Ids.delete(key);
    this.base64Ids.set(key, id);
    return id;
  }

  private rememberBase64Id(key: string, id: string): void {
    this.base64Ids.delete(key);
    this.base64Ids.set(key, id);
    while (this.base64Ids.size > MAX_ENTRIES) {
      const oldestKey = this.base64Ids.keys().next().value as
        | string
        | undefined;
      if (!oldestKey) break;
      this.base64Ids.delete(oldestKey);
    }
  }

  private imageId(buffer: Buffer, mimeType: string): string {
    return createHash("sha256")
      .update(mimeType.toLowerCase())
      .update("\0")
      .update(buffer)
      .digest("hex");
  }

  private imageRef(id: string, mimeType: string): ImageRef {
    return {
      id,
      url: `/images/${id}`,
      mimeType,
      thumbnailUrl: `/images/${id}?variant=thumbnail`,
    };
  }

  private touch(id: string): ImageRef | null {
    const existing = this.store.get(id);
    if (!existing) return null;
    existing.accessedAt = Date.now();
    return this.imageRef(id, existing.mimeType);
  }

  private storeBuffer(buffer: Buffer, mimeType: string): ImageRef {
    const id = this.imageId(buffer, mimeType);
    const existing = this.touch(id);
    if (existing) return existing;

    this.store.set(id, { id, mimeType, buffer, accessedAt: Date.now() });
    this.evictLRU();
    return this.imageRef(id, mimeType);
  }

  private async resolveReadablePath(filePath: string, projectPath?: string): Promise<string | null> {
    const candidates: string[] = [];
    if (projectPath) {
      if (isAbsolute(filePath)) {
        candidates.push(filePath);
        // Tool outputs sometimes return project-root-relative paths with a
        // leading slash (e.g. /images/foo.png). Try resolving against project.
        candidates.push(resolve(projectPath, filePath.replace(/^\/+/, "")));
      } else {
        candidates.push(resolve(projectPath, filePath));
        candidates.push(filePath);
      }
    } else {
      candidates.push(filePath);
    }

    for (const candidate of candidates) {
      try {
        const st = await stat(candidate);
        if (st.isFile() && st.size <= MAX_FILE_SIZE) return candidate;
      } catch {
        // Try next candidate.
      }
    }
    return null;
  }

  private totalBytes(): number {
    let total = 0;
    for (const image of this.store.values()) {
      total += image.buffer.length + (image.thumbnail?.buffer.length ?? 0);
    }
    return total;
  }

  /**
   * Evict least-recently-used entries while the store exceeds MAX_ENTRIES or
   * MAX_TOTAL_BYTES. The newest entry is always kept.
   */
  private evictLRU(): void {
    while (
      this.store.size > MAX_ENTRIES ||
      (this.store.size > 1 && this.totalBytes() > MAX_TOTAL_BYTES)
    ) {
      let oldestId: string | null = null;
      let oldestTime = Infinity;
      for (const [key, val] of this.store) {
        if (val.accessedAt < oldestTime) {
          oldestTime = val.accessedAt;
          oldestId = key;
        }
      }
      if (oldestId) this.store.delete(oldestId);
    }
  }

  /** Extract local image file paths from text (ignores URLs). */
  extractImagePaths(text: unknown): string[] {
    return extractImagePathsFromText(text);
  }

  /** Register an image from raw base64 data. Returns an ImageRef with a URL for HTTP access. */
  registerFromBase64(base64Data: string, mimeType: string): ImageRef | null {
    try {
      const base64Key = createHash("sha256")
        .update(mimeType.toLowerCase())
        .update("\0")
        .update(base64Data)
        .digest("hex");
      const knownId = this.cachedBase64Id(base64Key);
      if (knownId) {
        const existing = this.touch(knownId);
        if (existing) return existing;
        this.base64Ids.delete(base64Key);
      }

      const buffer = Buffer.from(base64Data, "base64");
      if (buffer.length > MAX_FILE_SIZE) {
        console.warn(`[image-store] Skipping base64 image (>32MB)`);
        return null;
      }

      const ref = this.storeBuffer(buffer, mimeType);
      this.rememberBase64Id(base64Key, ref.id);
      return ref;
    } catch (err) {
      console.warn(`[image-store] Failed to register base64 image:`, err);
      return null;
    }
  }

  /** Replay artifacts must stay in the original directory even on a later
   * page read. No project-relative fallback or symlink traversal. */
  async registerArtifactImages(paths: readonly string[], directory?: string): Promise<ImageRef[]> {
    const refs: ImageRef[] = [];
    if (!directory) return refs;
    for (const path of paths) {
      if (!isAbsolute(path) || dirname(resolve(path)) !== resolve(directory)) continue;
      const mimeType = MIME_TYPES[extname(path).toLowerCase()];
      if (!mimeType) continue;
      try {
        if (!(await lstat(directory)).isDirectory()) continue;
        const before = await lstat(path);
        if (!before.isFile() || before.size > MAX_FILE_SIZE) continue;
        const file = await open(path, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK);
        try {
          const current = await file.stat();
          if (!current.isFile() || current.size > MAX_FILE_SIZE ||
              current.ino !== before.ino || current.dev !== before.dev) continue;
          refs.push(this.storeBuffer(await file.readFile(), mimeType));
        } finally {
          await file.close();
        }
      } catch {
        // A missing or replaced artifact must never prevent text restoration.
      }
    }
    return refs;
  }

  /** Read files from disk and store them using content-addressed ids. */
  async registerImages(paths: string[], projectPath?: string): Promise<ImageRef[]> {
    const refs: ImageRef[] = [];
    for (const filePath of paths) {
      try {
        const resolvedPath = await this.resolveReadablePath(filePath, projectPath);
        if (!resolvedPath) {
          console.warn(`[image-store] Skipping ${filePath} (not file or >32MB)`);
          continue;
        }
        const ext = extname(resolvedPath).toLowerCase();
        const mimeType = MIME_TYPES[ext];
        if (!mimeType) continue;

        const buffer = await readFile(resolvedPath);
        refs.push(this.storeBuffer(buffer, mimeType));
      } catch (err) {
        console.warn(`[image-store] Failed to read ${filePath}:`, err);
      }
    }
    return refs;
  }

  /**
   * Handle HTTP request for image serving.
   * Returns true if the request was handled, false otherwise.
   */
  handleRequest(req: IncomingMessage, res: ServerResponse): boolean {
    const url = new URL(req.url ?? "", "http://localhost");
    const match = url.pathname.match(/^\/images\/([a-f0-9-]+)$/);
    if (!match) return false;

    const id = match[1];
    const entry = this.store.get(id);
    if (!entry) {
      res.writeHead(404, { "Content-Type": "text/plain" });
      res.end("Not Found");
      return true;
    }

    entry.accessedAt = Date.now();
    if (url.searchParams.get("variant") === "thumbnail") {
      void this.serveThumbnail(entry, res);
      return true;
    }

    this.serveBuffer(res, entry.buffer, entry.mimeType);
    return true;
  }

  private async serveThumbnail(
    entry: StoredImage,
    res: ServerResponse,
  ): Promise<void> {
    try {
      const thumbnail = await this.getOrCreateThumbnail(entry);
      this.serveBuffer(res, thumbnail.buffer, thumbnail.mimeType);
    } catch (err) {
      console.warn(`[image-store] Failed to create thumbnail:`, err);
      this.serveBuffer(res, entry.buffer, entry.mimeType);
    }
  }

  private async getOrCreateThumbnail(
    entry: StoredImage,
  ): Promise<StoredThumbnail> {
    if (entry.thumbnail) return entry.thumbnail;
    if (entry.thumbnailPromise) return entry.thumbnailPromise;

    entry.thumbnailPromise = sharp(entry.buffer)
      .rotate()
      .resize({
        width: THUMBNAIL_MAX_DIMENSION,
        height: THUMBNAIL_MAX_DIMENSION,
        fit: "inside",
        withoutEnlargement: true,
      })
      .webp({ quality: 75, effort: 2 })
      .toBuffer()
      .then((buffer) => {
        const thumbnail = { mimeType: THUMBNAIL_MIME_TYPE, buffer };
        entry.thumbnail = thumbnail;
        return thumbnail;
      })
      .finally(() => {
        entry.thumbnailPromise = undefined;
      });
    return entry.thumbnailPromise;
  }

  private serveBuffer(
    res: ServerResponse,
    buffer: Buffer,
    mimeType: string,
  ): void {
    if (res.destroyed) return;
    res.writeHead(200, {
      "Content-Type": mimeType,
      "Content-Length": buffer.length,
      "Cache-Control": "public, max-age=604800",
    });
    res.end(buffer);
  }
}
