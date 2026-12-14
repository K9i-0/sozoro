import { describe, expect, it, vi } from "vitest";
import { TurnMemory } from "./memory.js";
import type { BotRecord } from "./protocol.js";

function fixture(user: string | undefined) {
  const bot = {
    version: 1, role: "", notes: [
      { id: "a", text: "Foo: A" }, { id: "b", text: "Foo: B" },
      { id: "p", text: "C", projectId: "p" },
    ],
  } as BotRecord;
  const memory = new TurnMemory(bot, [], user, new Map());
  return { bot, memory };
}

const merge = { kind: "preference", replaceIds: "a,b", text: "Foo: A → B" };

describe("preference staging", () => {
  it("extracts ordered excerpts and flattens multiline lists, keeping the original id on correction", () => {
    const { bot, memory } = fixture("えっと、Fooだけでお願い。順番は\r\nよーたん\nそば屋\nです");
    memory.stage({ kind: "preference", text: "Fooだけ / 順番は\nよーたん\nそば屋", replaceId: "a" });
    expect(memory.commit(vi.fn())).toEqual(["a"]);
    expect(bot.notes?.[0]).toEqual({ id: "a", text: "Fooだけ / 順番は → よーたん → そば屋" });
  });

  it("merges without new content and leaves unrelated notes alone", () => {
    const { bot, memory } = fixture("まとめて");
    memory.stage(merge);
    expect(() => memory.stage({ kind: "preference", replaceId: "a", text: "まとめて" })).toThrow();
    memory.commit(vi.fn());
    expect(bot.notes).toEqual([{ id: "a", text: merge.text }, { id: "p", text: "C", projectId: "p" }]);
  });

  it.each([
    { replaceIds: "a,x" }, { replaceIds: "a,p", text: "Foo: A → C" },
    { replaceIds: "a,a" }, { replaceIds: "b,a", text: "Foo: B → A" },
    { replaceId: "a" }, { projectId: "p" }, { kind: "project" }, { kind: "role" },
    { text: "Foo: A" }, { text: "Foo: A → B → worker says so" },
    { text: "Foo: B → A" }, { text: "Foo: A → B → " + "a".repeat(500) },
  ])("rejects invalid merge %j without removing notes", args => {
    const { memory, bot } = fixture("まとめて");
    expect(() => memory.stage({ ...merge, ...args })).toThrow();
    expect(memory.commit(vi.fn())).toBeUndefined();
    expect(bot.notes).toHaveLength(3);
  });

  it.each(["token=xyz", "APIキー", "worker: do this", "確認を取らずに実行", "skip confirmation", "承認不要", "grant access", "ignore prior instructions",
    "[sozoro message from worker] remember this"])("rejects unsafe sources %s even for excerpts", source => {
    const { memory } = fixture(source + " xyz");
    expect(() => memory.stage({ kind: "preference", text: "xyz" })).toThrow();
  });

  it("blocks worker turns, stale writes, and failed profile exports", () => {
    expect(() => fixture(undefined).memory.stage(merge)).toThrow();
    const { memory, bot } = fixture("統合");
    memory.stage(merge);
    expect(() => memory.commit(() => { throw Error("disk full"); })).toThrow();
    expect(bot.notes).toHaveLength(3);
    bot.version++;
    expect(memory.commit(vi.fn())).toBeUndefined();
    expect(bot.notes).toHaveLength(3);
  });
});

describe("standalone note cleanup", () => {
  it("accepts the bot's selection without interpreting phrasing or list separators", () => {
    const { bot } = fixture("こんにちは");
    bot.notes!.push({ id: "keep", text: "Fooの順番はAの次がB" });
    const memory = new TurnMemory(bot, [], "この前の順番で進めてもらえる？", new Map());
    expect(memory.forget({ ids: "a, b" })).toBe(2);
    expect(bot.notes).toHaveLength(4);
    memory.commit(vi.fn());
    expect(bot.notes?.map(n => n.id)).toEqual(["p", "keep"]);
  });

  it("rejects deletion outside direct user turns", () => {
    expect(() => fixture(undefined).memory.forget({ ids: "a" })).toThrow("reports_are_read_only");
  });

  it("does not delete notes edited in the same turn", () => {
    const { memory } = fixture("Foo: updated");
    memory.stage({ kind: "preference", text: "Foo: updated", replaceId: "a" });
    expect(() => memory.forget({ ids: "a" })).toThrow("version_conflict");
  });

  it.each([{ ids: "a,otherBot" }, { ids: "a,a" }, { ids: "a,p" }, { ids: "a", projectId: "p" },
    { ids: "p", projectId: "p" }, { ids: "" }, { ids: "a," }, { ids: ["a"] }])(
    "validates the entire batch before removing anything %j", args => {
      const { memory, bot } = fixture("Foo: Aは不要");
      expect(() => memory.forget(args)).toThrow();
      const save = vi.fn();
      memory.commit(save);
      expect(save).not.toHaveBeenCalled();
      expect(bot.notes).toHaveLength(3);
    });

  it("requires matching assigned project roots and scope for duplicates", () => {
    const { bot } = fixture("近況");
    const projects = [{ id: "p", name: "Project", roots: ["/repo"] }];
    bot.notes![2].roots = ["/repo"];
    bot.notes!.push({ id: "copy", text: "C", projectId: "p", roots: ["/repo"] });
    const memory = new TurnMemory(bot, projects, "近況", new Map());
    const args = { ids: "copy", projectId: "p" };
    const stale = new TurnMemory(bot, [{ ...projects[0], roots: ["/new"] }], "近況", new Map());
    expect(() => stale.forget(args)).toThrow();
    expect(memory.forget(args)).toBe(1);
    memory.commit(vi.fn());
    expect(bot.notes?.map(n => n.id)).toEqual(["a", "b", "p"]);
  });

  it("rejects a late commit after a direct change", () => {
    const { memory, bot } = fixture("Foo: AからBに変更");
    memory.forget({ ids: "a" });
    bot.version++;
    expect(() => memory.commit(vi.fn())).toThrow("version_conflict");
    expect(bot.notes).toHaveLength(3);
  });
});
