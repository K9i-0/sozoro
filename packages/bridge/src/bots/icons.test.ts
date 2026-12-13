import { describe, expect, it } from "vitest";
import sharp from "sharp";
import { prepareIcon } from "./icons.js";

const sheet = (height: number, alpha = 0) => sharp({
  create: { width: 1536, height, channels: 4, background: { r: 30, g: 120, b: 200, alpha } },
});

describe("bot artwork", () => {
  it.each([1872, 2288])("preserves an entire transparent %i sheet exactly", async height => {
    const bytes = await (height === 1872 ? sheet(height).png() : sheet(height).webp()).toBuffer();
    const result = await prepareIcon({ kind: "pet", data: bytes.toString("base64") });
    expect(result?.kind).toBe("pet");
    expect(result?.bytes.equals(bytes)).toBe(true);
  });

  it("rejects an opaque sheet and malformed images, and resizes a photo", async () => {
    const data = (await sheet(1872, 1).png().toBuffer()).toString("base64");
    await expect(prepareIcon({ kind: "pet", data })).rejects.toThrow("invalid_icon");
    await expect(prepareIcon({ kind: "image", data: "not an image" })).rejects.toThrow("invalid_icon");
    const result = await prepareIcon({ kind: "image", data });
    expect(await sharp(result!.bytes).metadata()).toMatchObject({ width: 512, height: 512, format: "webp" });
  });

  it.each(["example", "..", "pets/../file"])("rejects local host ID %s", async petId => {
    await expect(prepareIcon({ kind: "host", petId })).rejects.toThrow("invalid_icon");
  });
});
