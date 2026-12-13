import { createHash, randomBytes } from "node:crypto";
import sharp from "sharp";
import { BotError, type BotFiles, requireBot } from "./protocol.js";

export type WorkerImages = NonNullable<BotFiles["images"]>;
export interface ImageSelection {
  images: WorkerImages;
  previews: string[];
  digest: string;
}

async function thumbnail(image: WorkerImages[number]): Promise<string> {
  try {
    const source = sharp(Buffer.from(image.base64, "base64"), { limitInputPixels: 64_000_000 });
    const { format } = await source.metadata();
    requireBot(image.mimeType === "image/" + format);
    const bytes = await source.rotate().resize(160, 160, { fit: "inside", withoutEnlargement: true })
      .webp({ quality: 80 }).toBuffer();
    return bytes.toString("base64");
  } catch {
    throw new BotError("invalid_worker_image");
  }
}

// A fresh capability set per user turn. No lookup in history, disk or other bots.
export class TurnImages {
  readonly ids: string[];
  private previews = new Map<string, Promise<string>>();

  constructor(private images: WorkerImages) {
    this.ids = images.map(() => randomBytes(8).toString("hex"));
  }

  async select(value: string): Promise<ImageSelection> {
    const ids = value.split(",").map(id => id.trim());
    requireBot(ids.length <= this.ids.length && new Set(ids).size === ids.length, "invalid_image_ids");
    const images = ids.map(id => {
      const image = this.images[this.ids.indexOf(id)];
      requireBot(image, "invalid_image_ids");
      return image;
    });
    const digest = createHash("sha256");
    const previews: string[] = [];
    for (const [i, image] of images.entries()) {
      digest.update(image.mimeType).update(":").update(image.base64).update(";");
      if (!this.previews.has(ids[i])) this.previews.set(ids[i], thumbnail(image));
      previews.push(await this.previews.get(ids[i])!);
    }
    return { images, previews, digest: digest.digest("hex") };
  }
}
