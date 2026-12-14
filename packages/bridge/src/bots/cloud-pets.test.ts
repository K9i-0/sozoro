import { mkdtempSync, readdirSync, rmSync, utimesSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { tmpdir } from "node:os";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import sharp from "sharp";
import { CodexProcess } from "../codex-process.js";
import { botPets, downloadSheet, listCustomPets, petThumbnail } from "./cloud-pets.js";
import { prepareIcon } from "./icons.js";

const link = "https://example.oaiusercontent.com/sheet";
const pet = { id: "pet_1", is_custom: true, name: "New" };
const input = { kind: "host", petId: "pets/pet_1" } as const;
const account = { user: "user", workspace: "one" };
let root: string;

function mockProcess() {
  vi.spyOn(CodexProcess.prototype, "initializeOnly").mockResolvedValue();
  const identity = vi.spyOn(CodexProcess.prototype, "readPetAccount").mockResolvedValue(account);
  const stop = vi.spyOn(CodexProcess.prototype, "stop").mockImplementation(() => {});
  const call = vi.fn(async (tool: string): Promise<Record<string, unknown>> =>
    tool === "pets.list_pets" ? { pets: [pet] } : { pet_id: pet.id, spritesheet_url: link });
  const start = vi.spyOn(CodexProcess.prototype, "startPetReader").mockResolvedValue(call);
  return { start, call, stop, identity };
}

function cacheDir() {
  const cache = join(root, "pet-cache");
  return join(cache, readdirSync(cache)[0]);
}

async function sheet() {
  const bytes = await sharp({ create: { width: 1536, height: 2288, channels: 4,
    background: { r: 10, g: 20, b: 30, alpha: 0.5 } } }).png().toBuffer();
  const fetch = vi.fn(async () => new Response(new Uint8Array(bytes)));
  vi.stubGlobal("fetch", fetch);
  return { bytes, fetch };
}

beforeEach(() => { root = mkdtempSync(join(tmpdir(), "bridge-pet-test-")); });
afterEach(() => {
  vi.restoreAllMocks();
  vi.unstubAllGlobals();
  rmSync(root, { recursive: true, force: true });
});

describe("Codex Pets", () => {
  it("pages by cursor, skips built-ins, and handles repeated IDs and invalid IDs", async () => {
    const call = vi.fn()
      .mockResolvedValueOnce({ pets: [pet, { ...pet, id: "pet_2", is_custom: false }], cursor: "next" })
      .mockResolvedValueOnce({ pets: [pet, { ...pet, id: "pet_3" }, { ...pet, id: "../bad" }], cursor: null });
    expect(await listCustomPets(call)).toEqual([
      { id: "pets/pet_1", name: "New" }, { id: "pets/pet_3", name: "New" },
    ]);
    expect(call).toHaveBeenLastCalledWith("pets.list_pets", { limit: 20, cursor: "next" });
  });

  it("lists before downloading, shares selection and queues concurrent pickers", async () => {
    const { identity } = mockProcess();
    const { fetch } = await sheet();
    const [row] = await botPets(root);
    expect(row.pending).toBe(true);
    expect(fetch).not.toHaveBeenCalled();
    const preview = () => petThumbnail(row.id, row.scope, root);
    const [a, b, c, selected] = await Promise.all([
      preview(), preview(), preview(), prepareIcon({ ...input, scope: row.scope }, root),
    ]);
    expect(fetch).toHaveBeenCalledTimes(1);
    expect(a).toEqual(b);
    expect(a).toEqual(c);
    expect(Object.keys(a)).toEqual(["thumbnail"]);
    expect(await sharp(Buffer.from(a.thumbnail!, "base64")).metadata())
      .toMatchObject({ width: 96, height: 104, format: "webp" });
    expect(selected?.kind).toBe("pet");
    expect((await botPets(root))[0]).toMatchObject({ pending: false, thumbnail: a.thumbnail });
    identity.mockResolvedValue({ ...account, workspace: "other" });
    await expect(preview()).rejects.toThrow();
    await expect(prepareIcon({ ...input, scope: row.scope }, root)).rejects.toThrow();
    expect(fetch).toHaveBeenCalledTimes(1);
  });

  it("rebuilds missing frames locally, then refreshes expired artwork", async () => {
    mockProcess();
    const { fetch } = await sheet();
    const [row] = await botPets(root);
    const preview = () => petThumbnail(row.id, row.scope, root);
    const first = await preview();
    const dir = cacheDir();
    const frame = readdirSync(dir).find(name => name.endsWith(".webp"))!;
    rmSync(join(dir, frame));
    expect((await botPets(root))[0].pending).toBe(true);
    expect(await preview()).toEqual(first);
    expect(fetch).toHaveBeenCalledTimes(1);
    utimesSync(join(dir, frame.slice(0, -5)), 1, 1);
    expect((await botPets(root))[0]).toMatchObject({ pending: true, thumbnail: first.thumbnail });
    const changed = await sharp({ create: { width: 1536, height: 1872, channels: 4,
      background: { r: 230, g: 0, b: 0, alpha: 0.5 } } }).png().toBuffer();
    fetch.mockResolvedValueOnce(new Response(new Uint8Array(changed)));
    const updated = await preview();
    expect(updated.thumbnail).not.toEqual(first.thumbnail);
    expect((await botPets(root))[0]).toMatchObject({ pending: false, thumbnail: updated.thumbnail });
  });

  it("uses the list cache, keeps complete results on pagination failure, and retires deleted sheets", async () => {
    const { call, start } = mockProcess();
    await sheet();
    const [first] = await botPets(root);
    expect(first).toMatchObject({ name: "New", id: input.petId });
    await prepareIcon(input, root);
    const [again] = await botPets(root);
    expect(await sharp(Buffer.from(again.thumbnail!, "base64")).metadata())
      .toMatchObject({ width: 96, height: 104 });
    expect(start).toHaveBeenCalledTimes(2);
    const dir = cacheDir();
    utimesSync(join(dir, "list.json"), 1, 1);
    call.mockResolvedValue({ pets: [], cursor: "loop" });
    expect(await botPets(root)).toEqual([again]);
    call.mockResolvedValue({ pets: [], cursor: null });
    expect(await botPets(root)).toEqual([]);
    expect(readdirSync(dir)).toEqual(["list.json"]);
    await expect(prepareIcon(input, root)).rejects.toThrow("invalid_icon");
  });

  it("previews cached sheets offline, even after expiry, only for the verified account", async () => {
    const { identity, start, call } = mockProcess();
    const { bytes, fetch } = await sheet();
    expect((await prepareIcon(input, root))?.bytes).toEqual(bytes);
    expect(call).toHaveBeenCalledWith("pets.get_pet_download_link", { pet_id: pet.id }, expect.any(Number));
    expect(fetch).toHaveBeenCalledWith(new URL(link), expect.objectContaining({ redirect: "error" }));
    start.mockRejectedValue(new Error("offline"));
    expect((await prepareIcon(input, root))?.bytes).toEqual(bytes);
    expect(start).toHaveBeenCalledTimes(1);
    for (const name of readdirSync(cacheDir())) utimesSync(join(cacheDir(), name), 1, 1);
    expect((await prepareIcon(input, root))?.bytes).toEqual(bytes);
    expect(await botPets(root)).toHaveLength(1);
    for (const other of [{ ...account, user: "other" }, { ...account, workspace: "two" }]) {
      identity.mockResolvedValue(other);
      expect(await botPets(root)).toEqual([]);
      await expect(prepareIcon(input, root)).rejects.toThrow("invalid_icon");
    }
    identity.mockRejectedValue(new Error("signed out"));
    expect(await botPets(root)).toEqual([]);
    await expect(prepareIcon(input, root)).rejects.toThrow("invalid_icon");
  });

  it("rejects mismatched links, repairs damaged files and never caches invalid sheets", async () => {
    const { call } = mockProcess();
    const { fetch, bytes } = await sheet();
    await botPets(root);
    call.mockResolvedValueOnce({ pet_id: "pet_other", spritesheet_url: link });
    await expect(prepareIcon(input, root)).rejects.toThrow("invalid_icon");
    expect(fetch).not.toHaveBeenCalled();
    fetch.mockResolvedValueOnce(new Response("invalid"));
    await expect(prepareIcon(input, root)).rejects.toThrow("invalid_icon");
    expect(readdirSync(cacheDir())).toEqual(["list.json"]);
    await prepareIcon(input, root);
    for (const name of readdirSync(cacheDir())) writeFileSync(join(cacheDir(), name), "broken");
    expect((await prepareIcon(input, root))?.bytes).toEqual(bytes);
    expect(fetch).toHaveBeenCalledTimes(3);
  });

  it("shares a catalog refresh across list and preview and discards a deleted pet mid-download", async () => {
    const { call } = mockProcess();
    const { fetch, bytes } = await sheet();
    let removed = false;
    fetch.mockImplementationOnce(async () => {
      utimesSync(join(cacheDir(), "list.json"), 1, 1);
      call.mockResolvedValue({ pets: [] });
      removed = (await botPets(root)).length === 0;
      return new Response(new Uint8Array(bytes));
    });
    const [initial] = await Promise.all([
      botPets(root),
      expect(prepareIcon(input, root)).rejects.toThrow("invalid_icon"),
    ]);
    expect(initial).toHaveLength(1);
    expect(removed).toBe(true);
    expect(call.mock.calls.map(([tool]) => tool)).toEqual([
      "pets.list_pets", "pets.get_pet_download_link", "pets.list_pets",
    ]);
    expect(readdirSync(cacheDir())).toEqual(["list.json"]);
  });

  it("shares concurrent downloads and bounds Codex processes", async () => {
    const { stop } = mockProcess();
    const { fetch } = await sheet();
    const work = Array.from({ length: 4 }, () => prepareIcon(input, root));
    const results = await Promise.allSettled(work);
    expect(results.filter(r => r.status === "fulfilled")).toHaveLength(3);
    expect(stop).toHaveBeenCalledTimes(3);
    expect(fetch).toHaveBeenCalledTimes(1);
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
