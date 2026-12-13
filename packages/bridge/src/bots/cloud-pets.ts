import { createHash } from "node:crypto";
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
      return { bytes: readFileSync(path), age: Date.now() - stat.mtimeMs };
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
const sheets = new Map<string, Promise<Buffer>>();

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
        try { rmSync(join(dir, hash(id)), { force: true }); } catch { /* Best effort. */ }
      }
    }
    return pets;
  } catch (error) {
    if (old) return old.pets;
    throw error;
  }
}

export async function botPets(root = botDirectory()) {
  return withAccount(root, async (dir, call) => {
    const pets = await getCatalog(dir, call);
    const result = [];
    for (const pet of pets) {
      const file = cached(join(dir, hash(pet.id)), MAX_BYTES);
      let thumbnail: string | undefined;
      if (file) {
        try {
          const frame = await sharp(file.bytes, { limitInputPixels: 1536 * 2288 })
            .extract({ left: 0, top: 0, width: 192, height: 208 })
            .resize(96, 104).webp().toBuffer();
          thumbnail = frame.toString("base64");
        } catch { /* Ignore corrupt artwork. */ }
      }
      result.push({ ...pet, thumbnail });
    }
    return result;
  }).catch(() => []);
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

export async function cloudSheet(hostId: string, root = botDirectory()) {
  const id = hostId.slice(CLOUD_PREFIX.length);
  requireBot(hostId.startsWith(CLOUD_PREFIX) && validId(id));
  const file = hash(hostId);
  return withAccount(root, (dir, call) => share(sheets, join(dir, file), async () => {
    const pets = await getCatalog(dir, call);
    requireBot(pets.some(p => p.id === hostId));
    let old = cached(join(dir, file), MAX_BYTES);
    if (old) {
      try { await validatePet(old.bytes); } catch { old = undefined; }
      if (old && old.age >= 0 && old.age < SHEET_TTL) return old.bytes;
    }
    let bytes: Buffer;
    try {
      const data = await call("pets.get_pet_download_link", { pet_id: id });
      requireBot(data.pet_id === id && typeof data.spritesheet_url === "string");
      bytes = await downloadSheet(data.spritesheet_url, MAX_BYTES);
      await validatePet(bytes);
    } catch (error) {
      if (old) return old.bytes;
      throw error;
    }
    // A newer catalog may have removed this pet during the download.
    const latest = readCatalog(dir);
    requireBot(!latest || latest.pets.some(p => p.id === hostId));
    save(dir, file, bytes);
    return bytes;
  }));
}
