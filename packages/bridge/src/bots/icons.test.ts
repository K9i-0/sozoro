import { mkdtempSync, mkdirSync, symlinkSync, writeFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import sharp from "sharp";
import { hostPets, prepareIcon } from "./icons.js";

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

  it("confines both manifest and image to the selected host pet after following links", async () => {
    const root = mkdtempSync(join(tmpdir(), "pets-test-"));
    try {
      const dir = join(root, "example");
      mkdirSync(dir);
      writeFileSync(join(dir, "pet.json"), JSON.stringify({ displayName: "Test", spritesheetPath: "image" }));
      writeFileSync(join(root, "sibling.png"), await sheet(1872).png().toBuffer());
      writeFileSync(join(dir, "image"), await sheet(2288, .5).png().toBuffer());
      const [pet] = await hostPets(root);
      expect(await sharp(Buffer.from(pet.thumbnail!, "base64")).metadata())
        .toMatchObject({ width: 96, height: 104 });
      rmSync(join(dir, "image"));
      symlinkSync(join(root, "sibling.png"), join(dir, "image"));
      expect(await hostPets(root)).toEqual([{ name: "Test", id: "example" }]);
      await expect(prepareIcon({ kind: "host", petId: "example" }, root)).rejects.toThrow("invalid_icon");
      await expect(prepareIcon({ kind: "host", petId: ".." }, root)).rejects.toThrow("invalid_icon");
    } finally {
      rmSync(root, { recursive: true, force: true });
    }
  });
});
