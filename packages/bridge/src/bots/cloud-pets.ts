import { homedir } from "node:os";
import { CodexProcess } from "../codex-process.js";
import { requireBot } from "./protocol.js";

// A slash cannot occur in a local directory name. Never treat this as a path.
export const CLOUD_PREFIX = "pets/";
const validId = (id: unknown): id is string =>
  typeof id === "string" && /^pet_[a-zA-Z0-9_-]+$/.test(id) && id.length <= 128 - CLOUD_PREFIX.length;

type Reader = Awaited<ReturnType<CodexProcess["startPetReader"]>>;
type Call = (tool: Parameters<Reader>[0], args: Record<string, unknown>) => ReturnType<Reader>;

async function withReader<T>(read: (call: Call) => Promise<T>): Promise<T> {
  const proc = new CodexProcess();
  // Leave time for the image and preview response within the client's 20s deadline.
  const deadline = Date.now() + 10_000;
  const remaining = () => {
    const ms = deadline - Date.now();
    if (ms <= 0) throw new Error("Pets timed out");
    return ms;
  };
  try {
    await proc.initializeOnly(homedir(), remaining(), true);
    const call = await proc.startPetReader(remaining());
    return await read((tool, args) => call(tool, args, remaining()));
  } finally {
    proc.stop();
  }
}

export async function listCustomPets(call: Call) {
  const pets = new Map<string, string>();
  const seen = new Set<string>();
  let cursor: string | undefined;
  do {
    const page = await call("pets.list_pets", { limit: 20, cursor });
    if (!Array.isArray(page.pets)) break;
    for (const pet of page.pets) {
      if (pet?.is_custom === true && validId(pet.id) && typeof pet.name === "string") {
        pets.set(CLOUD_PREFIX + pet.id, pet.name.slice(0, 80));
      }
    }
    if (typeof page.cursor !== "string" || !page.cursor || seen.has(page.cursor)) break;
    cursor = page.cursor;
    seen.add(cursor);
  } while (true);
  return Array.from(pets, ([id, name]) => ({ id, name }));
}

let listing: ReturnType<typeof listCustomPets> | undefined;
export function cloudPets() {
  // Share concurrent lookups only. Reopening the picker must see newly created pets.
  return listing ??= withReader(listCustomPets).catch(() => []).finally(() => { listing = undefined; });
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

const downloads = new Map<string, Promise<Buffer>>();

export async function cloudSheet(hostId: string, max: number) {
  const id = hostId.slice(CLOUD_PREFIX.length);
  requireBot(hostId.startsWith(CLOUD_PREFIX) && validId(id));
  const key = max + ":" + id;
  const pending = downloads.get(key);
  if (pending) return pending;
  requireBot(downloads.size < 2);
  const download = fetchPet(id, max).finally(() => downloads.delete(key));
  downloads.set(key, download);
  return download;
}

async function fetchPet(id: string, max: number) {
  const data = await withReader(call => call("pets.get_pet_download_link", { pet_id: id }));
  requireBot(data.pet_id === id && typeof data.spritesheet_url === "string");
  return downloadSheet(data.spritesheet_url, max);
}
