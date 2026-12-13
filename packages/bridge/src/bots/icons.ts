import { createHash } from "node:crypto";
import { constants } from "node:fs";
import { open, readdir, realpath } from "node:fs/promises";
import { homedir } from "node:os";
import { isAbsolute, join, relative, resolve, sep } from "node:path";
import { CLOUD_PREFIX, cloudPets, cloudSheet } from "./cloud-pets.js";
import sharp from "sharp";
import { type BotIconInput, BotError, requireBot } from "./protocol.js";

const MAX_BYTES = 6 * 1024 * 1024;
const PET_ROOT = join(process.env.CODEX_HOME || join(homedir(), ".codex"), "pets");

async function readInside(dir: string, file: string, max: number): Promise<Buffer> {
  const actual = await realpath(resolve(dir, file));
  const rel = relative(dir, actual);
  requireBot(rel && !isAbsolute(rel) && rel !== ".." && !rel.startsWith(".." + sep));
  const f = await open(actual, constants.O_RDONLY | (constants.O_NOFOLLOW ?? 0) | constants.O_NONBLOCK);
  try {
    const stat = await f.stat();
    requireBot(stat.isFile() && stat.size > 0 && stat.size <= max);
    const bytes = Buffer.alloc(stat.size);
    const read = await f.read(bytes, 0, stat.size, 0);
    requireBot(read.bytesRead === stat.size);
    return bytes;
  } finally {
    await f.close();
  }
}

async function petManifest(root: string, petId: string) {
  requireBot(!/[\\/\0]/.test(petId) && petId !== "." && petId !== "..");
  const folder = join(await realpath(root), petId);
  requireBot(await realpath(folder) === folder);
  const manifest = JSON.parse((await readInside(folder, "pet.json", 64 * 1024)).toString("utf8"));
  requireBot(typeof manifest.spritesheetPath === "string");
  return {
    folder, file: manifest.spritesheetPath,
    name: typeof manifest.displayName === "string" ? manifest.displayName.slice(0, 80) : petId,
  };
}

export async function hostPets(root = PET_ROOT) {
  const entries = await readdir(root, { withFileTypes: true }).catch(() => []);
  const pets: Array<{ id: string; name: string; thumbnail?: string }> = [];
  for (const entry of entries) {
    if (!entry.isDirectory() || entry.name.length > 128) continue;
    try {
      const { name } = await petManifest(root, entry.name);
      const thumbnail = await petThumbnail(root, entry.name).catch(() => undefined);
      pets.push({ id: entry.name, name, ...(thumbnail ? { thumbnail } : {}) });
    } catch {
      // An incomplete pet shouldn't prevent picking another.
    }
  }
  return pets;
}

export async function botPets(root = PET_ROOT) {
  const [local, cloud] = await Promise.all([hostPets(root), cloudPets()]);
  const localNames = new Set(local.map(pet => pet.name));
  // A migrated local pet and a distinct cloud pet may have the same name.
  return [...cloud.map(pet => localNames.has(pet.name)
    ? { ...pet, name: "☁ " + pet.name } : pet), ...local];
}

async function petThumbnail(root: string, petId: string) {
  const pet = await petManifest(root, petId);
  const bytes = await readInside(pet.folder, pet.file, MAX_BYTES);
  const image = sharp(bytes, { limitInputPixels: 1536 * 2288, failOn: "warning" });
  const { width, height, format, hasAlpha, pages } = await image.metadata();
  requireBot((pages ?? 1) === 1 && (format === "png" || format === "webp") &&
    hasAlpha && width === 1536 && (height === 1872 || height === 2288));
  const frame = await image.extract({ left: 0, top: 0, width: 192, height: 208 })
    .resize(96, 104).webp().toBuffer();
  return frame.toString("base64");
}

export async function prepareIcon(input?: BotIconInput, root = PET_ROOT) {
  if (!input || input.kind === "default") return undefined;
  try {
    let bytes: Buffer;
    if (input.kind === "host" && input.petId.startsWith(CLOUD_PREFIX)) {
      bytes = await cloudSheet(input.petId, MAX_BYTES);
    } else if (input.kind === "host") {
      const pet = await petManifest(root, input.petId);
      bytes = await readInside(pet.folder, pet.file, MAX_BYTES);
    } else {
      bytes = Buffer.from(input.data, "base64");
      requireBot(bytes.toString("base64") === input.data);
    }
    requireBot(bytes.length > 0 && bytes.length <= MAX_BYTES);
    const image = sharp(bytes, { limitInputPixels: 24_000_000, failOn: "warning" });
    const { width, height, format, hasAlpha, pages } = await image.metadata();
    requireBot((pages ?? 1) === 1);
    const kind = input.kind === "image" ? "image" as const : "pet" as const;
    if (kind === "pet") {
      requireBot((format === "png" || format === "webp") && hasAlpha &&
        width === 1536 && (height === 1872 || height === 2288));
      // A header is not sufficient. Decode before replacing the current asset.
      requireBot(!(await image.stats()).isOpaque);
    } else {
      requireBot(["webp", "png", "jpeg"].includes(format) &&
        width > 0 && height > 0 && width <= 8192 && height <= 8192);
      bytes = await image.rotate().resize(512, 512, { fit: "cover", withoutEnlargement: true })
        .webp({ quality: 91 }).toBuffer();
    }
    const revision = createHash("sha256").update(kind).update(bytes).digest("hex");
    return { kind, revision, bytes };
  } catch {
    throw new BotError("invalid_icon");
  }
}
