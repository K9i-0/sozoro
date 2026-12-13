import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { tmpdir } from "node:os";
import { afterEach, describe, expect, it, vi } from "vitest";
import sharp from "sharp";
import { CodexProcess } from "../codex-process.js";
import { cloudSheet, downloadSheet, listCustomPets } from "./cloud-pets.js";
import { botPets, prepareIcon } from "./icons.js";

const link = "https://example.oaiusercontent.com/sheet";
const pet = { id: "pet_1", is_custom: true, name: "New" };
function mockProcess() {
  vi.spyOn(CodexProcess.prototype, "initializeOnly").mockResolvedValue();
  const stop = vi.spyOn(CodexProcess.prototype, "stop").mockImplementation(() => {});
  const call = vi.fn();
  const start = vi.spyOn(CodexProcess.prototype, "startPetReader").mockResolvedValue(call);
  return { start, call, stop };
}

afterEach(() => {
  vi.restoreAllMocks();
  vi.unstubAllGlobals();
});

describe("Codex Pets", () => {
  it("pages by cursor, skips built-ins, and handles repeated IDs and cursors", async () => {
    const call = vi.fn()
      .mockResolvedValueOnce({ pets: [pet, { ...pet, id: "pet_2", is_custom: false }], cursor: "next" })
      .mockResolvedValueOnce({ pets: [pet, { ...pet, id: "pet_3" }, { ...pet, id: "../bad" }], cursor: "next" });
    expect(await listCustomPets(call)).toEqual([
      { id: "pets/pet_1", name: "New" }, { id: "pets/pet_3", name: "New" },
    ]);
    expect(call).toHaveBeenLastCalledWith("pets.list_pets", { limit: 20, cursor: "next" });
  });

  it("falls back on unavailable MCP and refreshes on reopening", async () => {
    const { call, stop } = mockProcess();
    call.mockRejectedValueOnce(new Error("unsupported")).mockResolvedValueOnce({ pets: [pet] });
    const root = mkdtempSync(join(tmpdir(), "local-pets-"));
    try {
      mkdirSync(join(root, "example"));
      writeFileSync(join(root, "example", "pet.json"),
        JSON.stringify({ displayName: pet.name, spritesheetPath: "missing.webp" }));
      const local = await botPets(root);
      expect(local).toEqual([{ id: "example", name: "New" }]);
      expect(await botPets(root)).toEqual([{ id: "pets/pet_1", name: "☁ New" }, ...local]);
      expect(stop).toHaveBeenCalledTimes(2);
    } finally {
      rmSync(root, { recursive: true, force: true });
    }
  });

  it("previews only the selected sheet, retaining the existing icon validation", async () => {
    const { call } = mockProcess();
    const bytes = await sharp({ create: { width: 1536, height: 2288, channels: 4,
      background: { r: 10, g: 20, b: 30, alpha: 0.5 } } }).png().toBuffer();
    const fetch = vi.fn().mockResolvedValueOnce(new Response(new Uint8Array(bytes)))
      .mockResolvedValueOnce(new Response("invalid"));
    vi.stubGlobal("fetch", fetch);
    call.mockResolvedValue({ pet_id: pet.id, spritesheet_url: link });
    const input = { kind: "host", petId: "pets/pet_1" } as const;
    expect((await prepareIcon(input))?.bytes).toEqual(bytes);
    expect(call).toHaveBeenCalledWith("pets.get_pet_download_link", { pet_id: pet.id }, expect.any(Number));
    expect(fetch).toHaveBeenCalledWith(new URL(link), expect.objectContaining({ redirect: "error" }));
    await expect(prepareIcon(input)).rejects.toThrow("invalid_icon");
    call.mockResolvedValue({ pet_id: "pet_other", spritesheet_url: link });
    await expect(prepareIcon(input)).rejects.toThrow("invalid_icon");
    expect(fetch).toHaveBeenCalledTimes(2);
  });

  it("bounds concurrent readers and releases slots after errors", async () => {
    const { call, start } = mockProcess();
    call.mockRejectedValue(new Error("offline"));
    const work = ["1", "1", "2", "3"].map(id => cloudSheet("pets/pet_" + id, 100));
    await Promise.allSettled(work);
    expect(start).toHaveBeenCalledTimes(2);
    await expect(cloudSheet("pets/pet_3", 100)).rejects.toThrow("offline");
    expect(start).toHaveBeenCalledTimes(3);
  });

  it("refuses untrusted links and bounds streamed data without a length header", async () => {
    const fetch = vi.fn().mockResolvedValue(new Response("123456"));
    vi.stubGlobal("fetch", fetch);
    for (const url of ["http://a.oaiusercontent.com", "https://notoaiusercontent.com", "https://localhost"]) {
      await expect(downloadSheet(url, 5)).rejects.toThrow();
    }
    expect(fetch).not.toHaveBeenCalled();
    await expect(downloadSheet(link, 5)).rejects.toThrow();
  });
});
