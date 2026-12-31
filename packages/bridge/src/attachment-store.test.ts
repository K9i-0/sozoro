import { mkdirSync, mkdtempSync, existsSync, readdirSync, realpathSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import {
  appendAttachmentBlock,
  ATTACHMENT_RETENTION_MS,
  AttachmentCapacityError,
  AttachmentStore,
  attachmentBlockOf,
  claudeReadRule,
  isAttachmentId,
  keepAttachmentBlock,
  readsOnlyAttachments,
  withoutAttachmentBlock,
  withoutAttachmentBlocks,
} from "./attachment-store.js";

const HOUR = 60 * 60_000;

describe("AttachmentStore", () => {
  let root: string;
  let now: number;
  let store: AttachmentStore;

  beforeEach(() => {
    root = realpathSync(mkdtempSync(join(tmpdir(), "attachments-")));
    now = Date.parse("2026-12-31T00:00:00Z");
    store = new AttachmentStore({ root, now: () => now });
  });
  afterEach(() => rmSync(root, { recursive: true, force: true }));

  async function add(folder: string, name = "report.xlsx", content = "data") {
    const upload = await store.prepare(folder, content.length);
    writeFileSync(join(upload.directory, name), content);
    return upload;
  }

  it("resolves an upload in the folder of its own conversation only", async () => {
    const folder = store.newFolder();
    const { id, directory, expiresAt } = await add(folder);
    expect(isAttachmentId(id)).toBe(true);
    expect(await store.resolve(folder, id)).toEqual({
      id, name: "report.xlsx", path: join(directory, "report.xlsx"), size: 4, expiresAt,
    });
    expect(await store.resolve(store.newFolder(), id)).toBeUndefined();
    expect(await store.resolve(folder, "../../etc")).toBeUndefined();
    expect(() => store.folderPath("..")).toThrow();
  });

  it("does not resolve an upload that has not finished, or a link", async () => {
    const folder = store.newFolder();
    const { id, directory } = await store.prepare(folder, 1);
    writeFileSync(join(directory, ".ccpocket-upload-1.part"), "");
    symlinkSync("/etc/hosts", join(directory, "hosts"));
    expect(await store.resolve(folder, id)).toBeUndefined();
  });

  it("removes files after 30 days, then the folder and its conversations", async () => {
    const folder = store.newFolder();
    const old = await add(folder);
    await store.bind("claude", "conversation", folder);
    now += ATTACHMENT_RETENTION_MS - 1;
    const recent = await add(folder);
    expect(await store.resolve(folder, old.id)).toBeDefined();

    now += 1;
    expect(await store.resolve(folder, old.id)).toBeUndefined();
    await store.prune();
    expect(existsSync(old.directory)).toBe(false);
    expect(existsSync(recent.directory)).toBe(true);
    expect(store.folderFor("claude", "conversation")).toBe(folder);

    now += ATTACHMENT_RETENTION_MS;
    await store.prune();
    expect(existsSync(join(root, folder))).toBe(false);
    expect(store.folderFor("claude", "conversation")).toBeUndefined();
    expect(readdirSync(join(root, ".sessions"))).toEqual([]);
  });

  it("clears uploads that never finished after a day and leaves other files alone", async () => {
    const folder = store.newFolder();
    const { directory } = await store.prepare(folder, 1);
    writeFileSync(join(root, "note.txt"), "not ours");
    now += 23 * HOUR;
    await store.prune();
    expect(existsSync(directory)).toBe(true);
    now += HOUR;
    await store.prune();
    expect(existsSync(directory)).toBe(false);
    expect(existsSync(join(root, "note.txt"))).toBe(true);
  });

  it("refuses a file over the total limit instead of removing older ones", async () => {
    store = new AttachmentStore({ root, now: () => now, maxTotalBytes: 10 });
    const { directory } = await add(store.newFolder(), "a", "123456");
    await expect(store.prepare(store.newFolder(), 5)).rejects.toBeInstanceOf(AttachmentCapacityError);
    await expect(store.prepare(store.newFolder(), 4)).resolves.toBeDefined();
    expect(existsSync(directory)).toBe(true);
  });

  it("remembers the folder per agent and conversation, once it has files", async () => {
    const folder = store.newFolder();
    await store.bind("codex", "thread", folder);
    expect(store.folderFor("codex", "thread")).toBeUndefined();
    await add(folder);
    await store.bind("codex", "thread", folder);
    const restarted = new AttachmentStore({ root });
    expect(restarted.folderFor("codex", "thread")).toBe(folder);
    expect(restarted.folderFor("claude", "thread")).toBeUndefined();
  });
});

describe("attachment block", () => {
  const file = {
    id: "x", name: "売上 (1).csv", path: "/h/.ccpocket/attachments/f/x/売上 (1).csv",
    size: 12, expiresAt: "2027-01-30T00:00:00.000Z",
  };

  it("goes to the end of the message and comes off again", () => {
    const text = appendAttachmentBlock("Summarize\nthis", [file]);
    expect(text).toMatch(/^Summarize\nthis\n\n\[sozoro attachments\]\n/);
    expect(text).toContain(`\n- ${file.path} (12 bytes, kept until ${file.expiresAt})`);
    expect(withoutAttachmentBlock(text)).toBe("Summarize\nthis");
    expect(appendAttachmentBlock("Hi", [])).toBe("Hi");
    expect(attachmentBlockOf("Hi")).toBe("");
  });

  it("names the files when the message has no text", () => {
    expect(withoutAttachmentBlock(appendAttachmentBlock("", [file]))).toBe("売上 (1).csv");
  });

  it("comes off a shortened preview", () => {
    const text = appendAttachmentBlock("Hi", [file]);
    expect(withoutAttachmentBlock(text.replace(/\s+/g, " "))).toBe("Hi");
    expect(withoutAttachmentBlock(text.slice(0, 100))).toBe("Hi");
    expect(withoutAttachmentBlocks({ sessionId: "s", firstPrompt: text, summary: "Done" })).toEqual({
      sessionId: "s", firstPrompt: "Hi", summary: "Done",
    });
  });

  it("does not hold up the Bridge on a text full of spaces", () => {
    const text = `a${" ".repeat(100_000)}b`;
    const start = performance.now();
    expect(withoutAttachmentBlock(text)).toBe(text);
    expect(performance.now() - start).toBeLessThan(500);
  });

  it("stays when the user edits the text", () => {
    const text = appendAttachmentBlock("Old", [file]);
    expect(keepAttachmentBlock("New", text)).toBe(appendAttachmentBlock("New", [file]));
    expect(keepAttachmentBlock("New", appendAttachmentBlock("", [file])))
      .toBe(appendAttachmentBlock("New", [file]));
    expect(keepAttachmentBlock("New", "Old")).toBe("New");
  });
});

describe("read access", () => {
  let base: string;
  let own: string;
  beforeEach(() => {
    base = realpathSync(mkdtempSync(join(tmpdir(), "attachment-access-")));
    own = join(base, "aa");
    mkdirSync(join(own, "1"), { recursive: true });
    mkdirSync(join(base, "aab"));
    writeFileSync(join(own, "1", "a.txt"), "a");
    writeFileSync(join(base, "aab", "b.txt"), "b");
    writeFileSync(join(base, "key"), "secret");
    symlinkSync(join(base, "key"), join(own, "1", "link"));
  });
  afterEach(() => rmSync(base, { recursive: true, force: true }));

  const asks = (path: string, kind = "read", locations: string[] = []) =>
    readsOnlyAttachments(own, [kind], {
      rawInput: { path },
      locations: locations.map((location) => ({ path: location })),
    }, base);

  it("covers the folder of the conversation, for reading only", () => {
    expect(asks(join(own, "1", "a.txt"))).toBe(true);
    expect(asks(own, "search")).toBe(true);
    expect(asks(join(own, "1", "a.txt"), "edit")).toBe(false);
    expect(asks(join(own, "1", "a.txt"), "execute")).toBe(false);
  });

  it("leaves out everything else", () => {
    expect(asks(join(base, "aab", "b.txt"))).toBe(false);
    expect(asks(`${own}/../key`)).toBe(false);
    expect(asks(join(own, "1", "link"))).toBe(false);
    expect(asks(join(own, "missing"))).toBe(false);
    expect(asks("a.txt")).toBe(false);
    expect(asks(join(own, "1", "a.txt"), "read", [join(base, "key")])).toBe(false);
    expect(readsOnlyAttachments(undefined, ["read"], { rawInput: { path: join(own, "1", "a.txt") } }, base)).toBe(false);
  });

  it("checks every path of the input, also in a list or in another notation", () => {
    const file = join(own, "1", "a.txt");
    const reads = (rawInput: unknown) => readsOnlyAttachments(own, ["read"], { rawInput }, base);
    expect(reads({ paths: [file] })).toBe(true);
    expect(reads({ path: file, paths: [join(base, "key")] })).toBe(false);
    expect(reads({ path: file, options: { files: [{ path: join(base, "key") }] } })).toBe(false);
    for (const other of ["~/key", "../key", "src/../../key", "file:///etc/hosts", "key", "."]) {
      expect(reads({ path: file, other })).toBe(false);
    }
    expect(reads({ path: file, pattern: "**/*.txt" })).toBe(true);
  });

  it("writes the Claude Code rule for a path", () => {
    expect(claudeReadRule("/Users/a/.ccpocket/attachments/f", "darwin"))
      .toBe("Read(//Users/a/.ccpocket/attachments/f/**)");
    expect(claudeReadRule("C:\\Users\\a\\f", "win32")).toBe("Read(//c/Users/a/f/**)");
  });
});
