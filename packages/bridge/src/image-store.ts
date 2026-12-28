import { createHash } from "node:crypto";
import { constants, lstat, open, readlink, realpath, stat } from "node:fs/promises";
import type { FileHandle } from "node:fs/promises";
import { homedir } from "node:os";
import { dirname, extname, isAbsolute, join, resolve } from "node:path";
import type { IncomingMessage, ServerResponse } from "node:http";
import sharp from "sharp";
import { isPathWithinAllowedDirectory } from "./path-utils.js";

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
// Tool output is untrusted text. The store keeps MAX_ENTRIES images, so a
// longer list of paths could not be shown anyway.
const MAX_PATHS_PER_TEXT = MAX_ENTRIES;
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

// The Bridge's own keys, tokens and settings. Only a project that lives in
// this directory (a bot workspace) has images to show from it.
function bridgeStateDir(): string {
  return join(homedir(), ".ccpocket");
}

const PNG_SIGNATURE = Buffer.from("89504e470d0a1a0a", "hex");

/**
 * Identify an allowed image type from the leading bytes of a file. A file
 * name is not evidence: tool output can name any file `something.png`.
 */
export function sniffImageMimeType(head: Buffer): string | null {
  if (head.subarray(0, 8).equals(PNG_SIGNATURE)) return "image/png";
  if (head.length >= 3 && head[0] === 0xff && head[1] === 0xd8 && head[2] === 0xff) {
    return "image/jpeg";
  }
  const tag = head.toString("latin1", 0, 12);
  if (tag.startsWith("GIF87a") || tag.startsWith("GIF89a")) return "image/gif";
  if (tag.length === 12 && tag.startsWith("RIFF") && tag.endsWith("WEBP")) {
    return "image/webp";
  }
  return null;
}

/** An image read from disk after the checks in `readImageFile`. */
export interface ImageFile {
  /** Resolved path the bytes were read from. */
  path: string;
  /** Type found in the content, which may differ from the file extension. */
  mimeType: string;
  buffer: Buffer;
}

/**
 * Where a path reported by a tool may point: as written, or relative to the
 * project root. Tool outputs sometimes return project-root-relative paths
 * with a leading slash (e.g. /images/foo.png); that reading is only for files
 * in the project, so `..` cannot take it elsewhere.
 */
function imagePathCandidates(filePath: string, projectPath?: string): string[] {
  if (!projectPath) return [resolve(filePath)];
  const inProject = resolve(projectPath, filePath.replace(/^\/+/, ""));
  const projectRelative = isPathWithinAllowedDirectory(inProject, projectPath)
    ? [inProject]
    : [];
  return isAbsolute(filePath)
    ? [resolve(filePath), ...projectRelative]
    : projectRelative;
}

/**
 * Device and inode: the same for a file or directory under every spelling of
 * its path (another letter case, or /System/Volumes/Data/... on macOS).
 */
interface FileId {
  dev: bigint;
  ino: bigint;
}

// Inode numbers can be larger than a JS number holds exactly.
const EXACT = { bigint: true } as const;

function sameFile(a: FileId, b: FileId): boolean {
  return a.dev === b.dev && a.ino === b.ino;
}

/** The directory a path leads to, or null when it leads to none. */
async function directoryId(path: string): Promise<FileId | null> {
  try {
    const info = await stat(path, EXACT);
    return info.isDirectory() ? info : null;
  } catch {
    return null;
  }
}

/**
 * A directory and each of its parents up to the root. The path must hold no
 * symlink; one that appears means the tree changed, and the caller gives up.
 */
async function directoryChain(directory: string): Promise<FileId[]> {
  const chain: FileId[] = [];
  for (let dir = directory; ; dir = dirname(dir)) {
    const info = await lstat(dir, EXACT);
    if (!info.isDirectory()) throw new Error(`Not a directory: ${dir}`);
    chain.push(info);
    if (dirname(dir) === dir) return chain;
  }
}

/**
 * Whether a path as written names `target`, or a directory inside it, on the
 * way to the file. A link among those directories counts by where it leads.
 */
async function passesThrough(path: string, target: FileId): Promise<boolean> {
  for (let dir = dirname(path); ; dir = dirname(dir)) {
    const info = await lstat(dir, EXACT);
    if (info.isSymbolicLink()) {
      const landing = await directoryChain(await realpath(dir));
      if (landing.some((id) => sameFile(id, target))) return true;
    } else if (sameFile(info, target)) {
      return true;
    }
    if (dirname(dir) === dir) return false;
  }
}

/**
 * A repository controls its own tree, including symlinked directories, so a
 * path that goes through the project must end at a file inside it. Files
 * outside the project (generated images, screenshots in a temp directory) are
 * accepted by absolute path, except from the Bridge's own state directory.
 * Directories are compared by identity, never by name. `openedPath` is where
 * the opened file is (see `locateOpenedFile`).
 */
async function isAllowedImageLocation(
  path: string,
  openedPath: string,
  projectPath?: string,
): Promise<boolean> {
  const parents = await directoryChain(dirname(openedPath));
  const isInside = (directory: FileId | null) =>
    directory !== null && parents.some((parent) => sameFile(parent, directory));
  const project = projectPath ? await directoryId(projectPath) : null;
  if (isInside(project)) return true;
  if (project && (await passesThrough(path, project))) return false;
  return !isInside(await directoryId(bridgeStateDir()));
}

// macOS can refuse a symlink in any component of the path. The flag is not in
// fs.constants and cannot be combined with O_NOFOLLOW. Other POSIX systems
// refuse a symlink in the last component only; Windows open() does not accept
// O_NOFOLLOW/O_NONBLOCK bitflags and relies on lstat + post-open verification.
const O_NOFOLLOW_ANY = 0x20000000;
const IMAGE_OPEN_FLAGS =
  process.platform === "win32"
    ? constants.O_RDONLY
    : constants.O_RDONLY |
      constants.O_NONBLOCK |
      (process.platform === "darwin" ? O_NOFOLLOW_ANY : constants.O_NOFOLLOW);

/**
 * Where the opened file is, as a path without symlinks, or null when that
 * cannot be established. A directory of `canonicalPath` can be replaced by a
 * link between resolving the path and opening it, so the resolved path alone
 * does not say which file was opened.
 */
async function locateOpenedFile(
  file: FileHandle,
  opened: FileId,
  path: string,
  canonicalPath: string,
): Promise<string | null> {
  // The open refused every symlink, so the file is where the path says.
  if (process.platform === "darwin") return canonicalPath;
  if (process.platform === "linux") {
    // The kernel reports the location of an open file.
    try {
      const reported = await readlink(`/proc/self/fd/${file.fd}`);
      if (sameFile(await lstat(reported, EXACT), opened)) return reported;
    } catch {
      // No /proc: use the check below.
    }
  }
  // Best effort elsewhere: the path must still lead to the opened file. A
  // directory swapped away and back in between goes unnoticed.
  const current = await lstat(canonicalPath, EXACT);
  return sameFile(current, opened) && (await realpath(path)) === canonicalPath
    ? canonicalPath
    : null;
}

async function readImageCandidate(
  path: string,
  projectPath?: string,
): Promise<ImageFile | null> {
  if (!MIME_TYPES[extname(path).toLowerCase()]) return null;
  let file: FileHandle | undefined;
  try {
    // The name itself must be a regular file, not a symlink. lstat says so on
    // every platform; the open flags and the inode comparison catch a name
    // that is replaced after this check. They say nothing about the
    // directories above it, which `locateOpenedFile` deals with.
    const before = await lstat(path, EXACT);
    if (!before.isFile() || Number(before.size) > MAX_FILE_SIZE) return null;
    const canonicalPath = await realpath(path);
    file = await open(canonicalPath, IMAGE_OPEN_FLAGS);
    const opened = await file.stat(EXACT);
    if (!opened.isFile() || Number(opened.size) > MAX_FILE_SIZE ||
        !sameFile(opened, before)) return null;
    // The location is decided for the file that is open, after opening it.
    const openedPath = await locateOpenedFile(file, opened, path, canonicalPath);
    if (!openedPath) return null;
    if (!(await isAllowedImageLocation(path, openedPath, projectPath))) return null;
    // The type check and every later use share these bytes.
    const buffer = await file.readFile();
    if (buffer.length > MAX_FILE_SIZE) return null;
    const mimeType = sniffImageMimeType(buffer);
    return mimeType ? { path, mimeType, buffer } : null;
  } catch {
    return null;
  } finally {
    await file?.close().catch(() => {});
  }
}

/**
 * Read an image named by tool output or a client. Returns null unless the
 * path is a regular file (not a symlink) of at most 32MB, in an allowed
 * location, whose content starts with a PNG, JPEG, GIF or WebP signature.
 */
export async function readImageFile(
  filePath: string,
  projectPath?: string,
): Promise<ImageFile | null> {
  for (const candidate of imagePathCandidates(filePath, projectPath)) {
    const image = await readImageCandidate(candidate, projectPath);
    if (image) return image;
  }
  return null;
}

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
  return [...new Set(localPaths)].slice(0, MAX_PATHS_PER_TEXT);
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
        const openFlags =
          process.platform === "win32"
            ? constants.O_RDONLY
            : constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK;
        const file = await open(path, openFlags);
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
        const image = await readImageFile(filePath, projectPath);
        if (!image) {
          console.warn(`[image-store] Skipping ${filePath} (not an image file or >32MB)`);
          continue;
        }
        refs.push(this.storeBuffer(image.buffer, image.mimeType));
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
    if (!req.url || req.url.startsWith("//")) return false;
    let url: URL;
    try {
      url = new URL(req.url, "http://localhost");
    } catch {
      return false;
    }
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
