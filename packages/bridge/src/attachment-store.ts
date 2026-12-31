import { createHash, randomBytes } from "node:crypto";
import { existsSync, mkdirSync, readFileSync, realpathSync } from "node:fs";
import {
  lstat,
  mkdir,
  readdir,
  readFile,
  rename,
  rm,
  rmdir,
  unlink,
  writeFile,
} from "node:fs/promises";
import { homedir } from "node:os";
import { basename, dirname, isAbsolute, join, relative, resolve, sep } from "node:path";
import type { Provider } from "./parser.js";
import { UPLOAD_STAGING_PREFIX } from "./upload-store.js";

/**
 * Files attached to a chat, kept outside the project:
 * `~/.ccpocket/attachments/<folder>/<attachment id>/<file name>`.
 *
 * A folder belongs to one line of conversation: a resume, a fork, a rewind and
 * a handoff go on using it, since their history names files in it. The agent
 * of the conversation may read this folder and nothing else of `~/.ccpocket`.
 * See docs/chat-file-attachments.md.
 */

export const ATTACHMENT_RETENTION_MS = 30 * 24 * 60 * 60_000;
export const MAX_FILE_ATTACHMENTS = 10;
const DEFAULT_MAX_TOTAL_BYTES = 5 * 1024 * 1024 * 1024;
/** An upload that never finished leaves its directory empty. */
const ABANDONED_UPLOAD_MS = 24 * 60 * 60_000;
const BINDINGS_DIR = ".sessions";

const FOLDER_PATTERN = /^[a-f0-9]{16}$/;
/** Creation time in base 36, then the random part. */
const ATTACHMENT_ID_PATTERN = /^([a-z0-9]{8,9})-[a-f0-9]{24}$/;

export interface StoredAttachment {
  id: string;
  name: string;
  path: string;
  size: number;
  expiresAt: string;
}

export class AttachmentCapacityError extends Error {}

export function isAttachmentId(value: unknown): value is string {
  return typeof value === "string" && ATTACHMENT_ID_PATTERN.test(value);
}

function createdAt(id: string): number | undefined {
  const time = ATTACHMENT_ID_PATTERN.exec(id)?.[1];
  return time === undefined ? undefined : Number.parseInt(time, 36);
}

function maxTotalBytesFromEnv(): number {
  const mb = Number(process.env.BRIDGE_ATTACHMENTS_MAX_TOTAL_MB);
  return Number.isFinite(mb) && mb > 0 ? mb * 1024 * 1024 : DEFAULT_MAX_TOTAL_BYTES;
}

export class AttachmentStore {
  private readonly rootPath: string;
  private readonly maxTotalBytes: number;
  private readonly now: () => number;

  constructor(options: { root?: string; maxTotalBytes?: number; now?: () => number } = {}) {
    this.rootPath = options.root ?? join(homedir(), ".ccpocket", "attachments");
    this.maxTotalBytes = options.maxTotalBytes ?? maxTotalBytesFromEnv();
    this.now = options.now ?? Date.now;
  }

  newFolder(): string {
    return randomBytes(8).toString("hex");
  }

  /**
   * Absolute path of a folder, with links resolved: permission rules and the
   * paths given to the agent have to agree. The folder itself is created with
   * the first upload.
   */
  folderPath(folder: string): string {
    if (!FOLDER_PATTERN.test(folder)) throw new Error("Invalid attachment folder");
    return join(this.canonicalRoot(), folder);
  }

  private canonicalRoot(): string {
    try {
      mkdirSync(this.rootPath, { recursive: true, mode: 0o700 });
      return realpathSync(this.rootPath);
    } catch {
      return resolve(this.rootPath);
    }
  }

  // ---- Which conversation uses which folder ----

  private bindingPath(provider: Provider, providerSessionId: string): string {
    const key = createHash("sha256").update(`${provider}:${providerSessionId}`).digest("hex");
    return join(this.rootPath, BINDINGS_DIR, key.slice(0, 40));
  }

  /** The folder a stored conversation has used before. */
  folderFor(provider: Provider, providerSessionId: string): string | undefined {
    try {
      const folder = readFileSync(this.bindingPath(provider, providerSessionId), "utf8").trim();
      return FOLDER_PATTERN.test(folder) ? folder : undefined;
    } catch {
      return undefined;
    }
  }

  /**
   * Remembers the folder of a conversation for its next resume. A folder
   * nothing was uploaded to is not worth remembering.
   */
  async bind(provider: Provider, providerSessionId: string, folder: string): Promise<void> {
    if (!existsSync(join(this.rootPath, folder))) return;
    if (this.folderFor(provider, providerSessionId) === folder) return;
    const path = this.bindingPath(provider, providerSessionId);
    await mkdir(dirname(path), { recursive: true, mode: 0o700 });
    const temporary = `${path}.${randomBytes(4).toString("hex")}.tmp`;
    await writeFile(temporary, folder, { mode: 0o600 });
    await rename(temporary, path);
  }

  // ---- Files ----

  /** Makes the directory for one upload. */
  async prepare(
    folder: string,
    sizeBytes: number,
  ): Promise<{ id: string; directory: string; expiresAt: string }> {
    await this.prune();
    if ((await this.totalBytes()) + sizeBytes > this.maxTotalBytes) {
      throw new AttachmentCapacityError(
        `The attachments on the Bridge machine have reached their limit of ${Math.round(this.maxTotalBytes / (1024 * 1024))} MB. ` +
          `Files are removed after 30 days; to make room now, delete folders in ${this.rootPath}.`,
      );
    }
    const now = this.now();
    const id = `${now.toString(36)}-${randomBytes(12).toString("hex")}`;
    const directory = join(this.folderPath(folder), id);
    await mkdir(directory, { recursive: true, mode: 0o700 });
    return { id, directory, expiresAt: this.expiresAt(now) };
  }

  private expiresAt(created: number): string {
    return new Date(created + ATTACHMENT_RETENTION_MS).toISOString();
  }

  /** The file behind an id the client got for its upload, unless it is gone. */
  async resolve(folder: string, id: string): Promise<StoredAttachment | undefined> {
    const created = createdAt(id);
    if (created === undefined || created + ATTACHMENT_RETENTION_MS <= this.now()) return undefined;
    const directory = join(this.folderPath(folder), id);
    for (const name of await readdir(directory).catch(() => [])) {
      if (name.startsWith(UPLOAD_STAGING_PREFIX)) continue;
      const path = join(directory, name);
      const info = await lstat(path).catch(() => undefined);
      if (!info?.isFile()) continue;
      return { id, name, path, size: info.size, expiresAt: this.expiresAt(created) };
    }
    return undefined;
  }

  private async folders(): Promise<string[]> {
    const names = await readdir(this.rootPath).catch(() => []);
    return names.filter((name) => FOLDER_PATTERN.test(name));
  }

  private async totalBytes(): Promise<number> {
    let total = 0;
    for (const folder of await this.folders()) {
      for (const id of await readdir(join(this.rootPath, folder)).catch(() => [])) {
        for (const name of await readdir(join(this.rootPath, folder, id)).catch(() => [])) {
          const info = await lstat(join(this.rootPath, folder, id, name)).catch(() => undefined);
          total += info?.isFile() ? info.size : 0;
        }
      }
    }
    return total;
  }

  /** Removes what is older than 30 days, and the folders that leaves empty. */
  async prune(): Promise<void> {
    const now = this.now();
    for (const folder of await this.folders()) {
      const path = join(this.rootPath, folder);
      const ids = await readdir(path).catch(() => undefined);
      if (!ids) continue;
      let kept = 0;
      for (const id of ids) {
        const created = createdAt(id);
        const age = created === undefined ? undefined : now - created;
        const expired =
          age !== undefined &&
          (age >= ATTACHMENT_RETENTION_MS ||
            (age >= ABANDONED_UPLOAD_MS && !(await this.resolve(folder, id))));
        if (expired) await rm(join(path, id), { recursive: true, force: true }).catch(() => {});
        else kept += 1;
      }
      // Not recursive: an upload may have started meanwhile.
      if (kept === 0) await rmdir(path).catch(() => {});
    }
    const bindings = join(this.rootPath, BINDINGS_DIR);
    for (const name of await readdir(bindings).catch(() => [])) {
      const path = join(bindings, name);
      const folder = (await readFile(path, "utf8").catch(() => "")).trim();
      if (FOLDER_PATTERN.test(folder) && !existsSync(join(this.rootPath, folder))) {
        await unlink(path).catch(() => {});
      }
    }
  }
}

// ---- What the agent is told ----

/** The app shows this block as a list of files. Change both sides together. */
export const ATTACHMENT_MARKER = "[sozoro attachments]";
const ATTACHMENT_NOTE =
  "The user attached the files below. They are outside the project and read-only; open them with your own tools.";
const BLOCK_START = `${ATTACHMENT_MARKER}\n`;
const PREVIEW_BLOCK = /\[sozoro attachments\]\s+The user attached the files below\./;

/** Adds the paths of the attached files to the end of a message. */
export function appendAttachmentBlock(text: string, files: readonly StoredAttachment[]): string {
  if (files.length === 0) return text;
  const block = [
    ATTACHMENT_MARKER,
    ATTACHMENT_NOTE,
    ...files.map((file) => `- ${file.path} (${file.size} bytes, kept until ${file.expiresAt})`),
  ].join("\n");
  return text ? `${text}\n\n${block}` : block;
}

/** The block of a message, with the blank line before it, or "". */
export function attachmentBlockOf(text: string): string {
  if (text.startsWith(BLOCK_START)) return text;
  const start = text.lastIndexOf(`\n\n${BLOCK_START}`);
  return start < 0 ? "" : text.slice(start);
}

/** [text] with the files of [previous], for a message the user has edited. */
export function keepAttachmentBlock(text: string, previous: string): string {
  if (attachmentBlockOf(text)) return text;
  const block = attachmentBlockOf(previous).trimStart();
  return block ? `${text}\n\n${block}` : text;
}

/**
 * The message as the user wrote it, or the names of the files if that is all
 * there is. For previews, so it also takes a text with collapsed whitespace
 * or a cut off end.
 */
export function withoutAttachmentBlock(text: string): string {
  const start = text.search(PREVIEW_BLOCK);
  if (start < 0) return text;
  const written = text.slice(0, start).trimEnd();
  if (written) return written;
  const names = [...text.matchAll(/- (\S.*?) \(\d+ bytes, kept until /g)].map((m) => basename(m[1]!));
  return names.join(", ");
}

/** A stored conversation as the session list shows it. */
export function withoutAttachmentBlocks(session: unknown): unknown {
  const shown = { ...(session as Record<string, unknown>) };
  for (const key of ["firstPrompt", "lastPrompt", "summary"]) {
    if (typeof shown[key] === "string") shown[key] = withoutAttachmentBlock(shown[key]);
  }
  return shown;
}

// ---- What the agent may read ----

/** Claude Code permission rule for reading, not editing, a directory. */
export function claudeReadRule(directory: string, platform = process.platform): string {
  // `//` starts an absolute path. A drive letter is written as a directory.
  const path =
    platform === "win32"
      ? `/${directory.replace(/^([A-Za-z]):/, (_, drive: string) => drive.toLowerCase()).replace(/\\/g, "/")}`
      : directory;
  return `Read(/${path}/**)`;
}

/**
 * Whether an ACP permission request is about reading files in [directory] and
 * nothing else. Every path it names counts. Links are resolved, so that one in
 * the folder does not open what it points to.
 *
 * Each of [kinds] has to be a read. Copilot takes the kind of a call from the
 * name of the tool, so that `read_file` of any MCP server is a "read"; only the
 * request then says "other".
 */
export function readsOnlyAttachments(
  directory: string | undefined,
  kinds: readonly string[],
  toolCall: Record<string, unknown>,
  cwd: string,
): boolean {
  if (!directory || !kinds.every((kind) => kind === "read" || kind === "search")) return false;
  const values = [
    ...stringsIn(toolCall.rawInput),
    ...(Array.isArray(toolCall.locations)
      ? toolCall.locations.flatMap((location) => stringsIn((location as { path?: unknown } | null)?.path))
      : []),
  ];
  // Written in a way that is not checked here, so the user decides.
  if (values.some((value) => /^(~|file:)|(^|[\\/])\.\.([\\/]|$)/i.test(value))) return false;
  // A text that names nothing in the project is not a path, but a pattern say.
  const paths = values
    .filter((value) => isAbsolute(value) || (value && existsSync(resolve(cwd, value))))
    .map((value) => resolve(cwd, value));
  return paths.length > 0 && paths.every((path) => isInside(directory, path));
}

/** Every string in a tool input, however deep: some tools take a list of paths. */
function stringsIn(value: unknown): string[] {
  if (typeof value === "string") return [value];
  if (typeof value !== "object" || value === null) return [];
  return Object.values(value).flatMap(stringsIn);
}

function isInside(directory: string, path: string): boolean {
  try {
    const inside = relative(directory, realpathSync(path));
    return inside !== ".." && !inside.startsWith(`..${sep}`) && !isAbsolute(inside);
  } catch {
    return false;
  }
}
