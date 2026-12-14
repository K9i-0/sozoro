import { createHash, randomUUID } from "node:crypto";
import { lstatSync, mkdirSync, readFileSync, rmSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import sharp from "sharp";
import { z } from "zod";
import { atomicWrite, botDirectory } from "./store.js";
import { CodexProcess } from "../codex-process.js";
import { requireBot } from "./protocol.js";

export const MAX_BYTES = 6 * 1024 * 1024;

export async function validatePet(bytes: Buffer) {
  const image = sharp(bytes, { limitInputPixels: 1536 * 2288, failOn: "warning" });
  const { width, height, format, hasAlpha, pages } = await image.metadata();
  requireBot((pages ?? 1) === 1 && (format === "png" || format === "webp") &&
    hasAlpha && width === 1536 && (height === 1872 || height === 2288));
  // Decode before caching or replacing the current asset.
  requireBot(!(await image.stats()).isOpaque);
}

const CLOUD_PREFIX = "pets/";
const validId = (id: unknown): id is string =>
  typeof id === "string" && /^pet_[a-zA-Z0-9_-]+$/.test(id) && id.length <= 128 - CLOUD_PREFIX.length;

type Reader = Awaited<ReturnType<CodexProcess["startPetReader"]>>;
type Call = (tool: Parameters<Reader>[0], args: Record<string, unknown>) => ReturnType<Reader>;

const LIST_TTL = 60_000;
const SHEET_TTL = 24 * 60 * 60_000;
const hash = (value: string) => createHash("sha256").update(value).digest("hex");
const catalog = z.array(z.object({
  id: z.string().refine(id => id.startsWith(CLOUD_PREFIX) && validId(id.slice(CLOUD_PREFIX.length))),
  name: z.string().max(80),
}));

function cached(path: string, max: number) {
  try {
    const stat = lstatSync(path);
    if (stat.isFile() && stat.size > 0 && stat.size <= max) {
      return { bytes: readFileSync(path), mtime: stat.mtimeMs, age: Date.now() - stat.mtimeMs };
    }
  } catch { /* Missing or unreadable cache. */ }
}

function save(dir: string, file: string, data: Buffer | string) {
  try {
    mkdirSync(dir, { recursive: true, mode: 0o700 });
    atomicWrite(join(dir, file), data);
  } catch { /* A read-only cache must not prevent online use. */ }
}

let readers = 0;
const catalogs = new Map<string, ReturnType<typeof listCustomPets>>();
const sheets = new Map<string, Promise<{ bytes: Buffer; thumbnail?: string }>>();
const salt = randomUUID();
const scopeFor = (dir: string) => hash(salt + dir);
const fresh = (age: number) => age >= 0 && age < SHEET_TTL;
let previews = 0;
const waiting = new Set<() => void>();

async function acquirePreview() {
  if (previews < 2) {
    previews++;
    return;
  }
  requireBot(waiting.size < 6);
  await new Promise<void>((resolve, reject) => {
    const resume = () => {
      clearTimeout(timer);
      resolve();
    };
    const timer = setTimeout(() => {
      waiting.delete(resume);
      reject(new Error("Pets busy"));
    }, 4000);
    waiting.add(resume);
  });
}

function share<T>(pending: Map<string, Promise<T>>, key: string, load: () => Promise<T>) {
  const active = pending.get(key);
  if (active) return active;
  const task = load().finally(() => pending.delete(key));
  pending.set(key, task);
  return task;
}

async function withAccount<T>(root: string, read: (dir: string, call: Call) => Promise<T>): Promise<T> {
  // Resolve the account before sharing any cached or in-flight result.
  requireBot(readers < 3);
  const proc = new CodexProcess();
  const deadline = Date.now() + 10_000;
  const remaining = () => {
    const ms = deadline - Date.now();
    if (ms <= 0) throw new Error("Pets timed out");
    return ms;
  };
  readers++;
  try {
    await proc.initializeOnly(homedir(), remaining(), true);
    const account = await proc.readPetAccount(remaining());
    const dir = join(root, "pet-cache", hash(JSON.stringify(account)));
    let reader: Reader | undefined;
    return await read(dir, async (tool, args) => {
      reader ??= await proc.startPetReader(remaining());
      return reader(tool, args, remaining());
    });
  } finally {
    readers--;
    proc.stop();
  }
}

export async function listCustomPets(call: Call) {
  const pets = new Map<string, string>();
  const seen = new Set<string>();
  let cursor: string | undefined;
  do {
    const page = await call("pets.list_pets", { limit: 20, cursor });
    requireBot(Array.isArray(page.pets));
    for (const pet of page.pets) {
      if (pet?.is_custom === true && validId(pet.id) && typeof pet.name === "string") {
        pets.set(CLOUD_PREFIX + pet.id, pet.name.slice(0, 80));
      }
    }
    if (page.cursor == null) break;
    requireBot(typeof page.cursor === "string" && page.cursor.length > 0 && !seen.has(page.cursor));
    cursor = page.cursor;
    seen.add(page.cursor);
  } while (true);
  return Array.from(pets, ([id, name]) => ({ id, name }));
}

function readCatalog(dir: string) {
  const file = cached(join(dir, "list.json"), 2 * 1024 * 1024);
  if (!file) return;
  try {
    return { pets: catalog.parse(JSON.parse(file.bytes.toString())), age: file.age };
  } catch { /* Refetch a damaged index. */ }
}

function getCatalog(dir: string, call: Call) {
  return share(catalogs, dir, () => refreshCatalog(dir, call));
}

async function refreshCatalog(dir: string, call: Call) {
  const old = readCatalog(dir);
  if (old && old.age >= 0 && old.age < LIST_TTL) return old.pets;
  try {
    const pets = await listCustomPets(call);
    save(dir, "list.json", JSON.stringify(pets));
    const current = new Set(pets.map(p => p.id));
    for (const { id } of old?.pets ?? []) {
      if (!current.has(id)) {
        for (const file of [hash(id), hash(id) + ".webp"]) {
          try { rmSync(join(dir, file), { force: true }); } catch { /* Best effort. */ }
        }
      }
    }
    return pets;
  } catch (error) {
    if (old) return old.pets;
    throw error;
  }
}

function cachedFrame(path: string) {
  const frame = cached(path + ".webp", 64 * 1024);
  if (!frame || frame.bytes.toString("ascii", 8, 12) !== "WEBP" ||
      frame.bytes.readUInt32LE(4) + 8 !== frame.bytes.length) return;
  try {
    const sheet = lstatSync(path);
    if (!sheet.isFile() || sheet.size <= 0 || sheet.size > MAX_BYTES ||
        sheet.mtimeMs > frame.mtime) return;
    return { thumbnail: frame.bytes.toString("base64"), stale: !fresh(Date.now() - sheet.mtimeMs) };
  } catch { return; }
}

export async function botPets(root = botDirectory()) {
  return withAccount(root, async (dir, call) => {
    const pets = await getCatalog(dir, call);
    const scope = scopeFor(dir);
    return pets.map(pet => {
      const frame = cachedFrame(join(dir, hash(pet.id)));
      return { ...pet, scope, thumbnail: frame?.thumbnail, pending: !frame || frame.stale };
    });
  }).catch(() => []);
}

async function artwork(dir: string, file: string, bytes: Buffer, downloaded: boolean) {
  let thumbnail = downloaded ? undefined : cachedFrame(join(dir, file))?.thumbnail;
  let frame: Buffer | undefined;
  if (!thumbnail) {
    try {
      frame = await sharp(bytes, { limitInputPixels: 1536 * 2288 })
        .extract({ left: 0, top: 0, width: 192, height: 208 })
        .resize(96, 104).webp().toBuffer();
      thumbnail = frame.toString("base64");
    } catch { /* A thumbnail failure must not block selection. */ }
  }
  // Check membership after all asynchronous work, before writing either file.
  const latest = readCatalog(dir);
  requireBot(!latest || latest.pets.some(p => hash(p.id) === file));
  if (downloaded) save(dir, file, bytes);
  if (frame) save(dir, file + ".webp", frame);
  return { bytes, thumbnail };
}

export async function downloadSheet(link: string, max: number) {
  const url = new URL(link);
  requireBot(url.protocol === "https:" && url.hostname.endsWith(".oaiusercontent.com") &&
    !url.port && !url.username && !url.password);
  const response = await fetch(url, { redirect: "error", signal: AbortSignal.timeout(6500) });
  const body = response.body;
  requireBot(body);
  const reader = body.getReader();
  const chunks: Buffer[] = [];
  let size = 0;
  try {
    requireBot(response.ok && Number(response.headers.get("content-length")) <= max);
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      size += value.byteLength;
      requireBot(size <= max);
      chunks.push(Buffer.from(value));
    }
    requireBot(size > 0);
    return Buffer.concat(chunks, size);
  } finally {
    await reader.cancel().catch(() => {});
  }
}

async function loadPet(hostId: string, root: string, scope?: string) {
  const id = hostId.slice(CLOUD_PREFIX.length);
  requireBot(hostId.startsWith(CLOUD_PREFIX) && validId(id));
  const file = hash(hostId);
  return withAccount(root, (dir, call) => {
    requireBot(scope === undefined || scope === scopeFor(dir));
    return share(sheets, join(dir, file), async () => {
      const pets = await getCatalog(dir, call);
      requireBot(pets.some(p => p.id === hostId));
      let old = cached(join(dir, file), MAX_BYTES);
      if (old) {
        try { await validatePet(old.bytes); } catch { old = undefined; }
        if (old && fresh(old.age)) return artwork(dir, file, old.bytes, false);
      }
      let bytes: Buffer;
      try {
        const data = await call("pets.get_pet_download_link", { pet_id: id });
        requireBot(data.pet_id === id && typeof data.spritesheet_url === "string");
        bytes = await downloadSheet(data.spritesheet_url, MAX_BYTES);
        await validatePet(bytes);
      } catch (error) {
        if (old) return artwork(dir, file, old.bytes, false);
        throw error;
      }
      return artwork(dir, file, bytes, true);
    });
  });
}

export async function cloudSheet(hostId: string, root = botDirectory(), scope?: string) {
  return (await loadPet(hostId, root, scope)).bytes;
}

export async function petThumbnail(hostId: string, scope: string, root = botDirectory()) {
  // Reserve a reader for interactive selection even with multiple pickers.
  await acquirePreview();
  try {
    const { thumbnail } = await loadPet(hostId, root, scope);
    return { thumbnail };
  } finally {
    const next = waiting.values().next().value;
    if (next) {
      waiting.delete(next);
      next();
    } else previews--;
  }
}
