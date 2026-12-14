import { createHash } from "node:crypto";
import { cloudSheet, MAX_BYTES, validatePet } from "./cloud-pets.js";
import sharp from "sharp";
import { type BotIconInput, BotError, requireBot } from "./protocol.js";

export async function prepareIcon(input?: BotIconInput, root?: string) {
  if (!input || input.kind === "default") return undefined;
  try {
    let bytes: Buffer;
    if (input.kind === "host") {
      bytes = await cloudSheet(input.petId, root, input.scope);
    } else {
      bytes = Buffer.from(input.data, "base64");
      requireBot(bytes.toString("base64") === input.data);
    }
    requireBot(bytes.length > 0 && bytes.length <= MAX_BYTES);
    const kind = input.kind === "image" ? "image" as const : "pet" as const;
    if (input.kind === "pet") await validatePet(bytes);
    if (input.kind === "image") {
      const image = sharp(bytes, { limitInputPixels: 24_000_000, failOn: "warning" });
      const { width, height, format, pages } = await image.metadata();
      requireBot((pages ?? 1) === 1);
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
