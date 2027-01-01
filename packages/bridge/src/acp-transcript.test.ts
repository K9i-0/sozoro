import { describe, expect, it } from "vitest";
import {
  restoreAcpTranscript,
  trimAcpTranscript,
} from "./acp-transcript.js";
import type { SessionHistoryMessage } from "./sessions-index.js";

const prompt = (content: string): SessionHistoryMessage => ({ role: "user", content });
const reply = (text: string): SessionHistoryMessage => ({
  role: "assistant",
  content: [{ type: "text", text }],
});

describe("ACP transcript overflow", () => {
  it.each([1, 2, 3, 4, 5, 6])("restores earlier messages around those sent with only an image (limit %i)", (limit) => {
    const chat = (image: string) =>
      [prompt("one"), reply("first"), prompt(image), prompt(image), reply("a house"), prompt("two"), reply("second")];
    const live = chat("");
    const digest = trimAcpTranscript(live, undefined, limit);
    const restored = restoreAcpTranscript(chat("[Image attached]"), live, digest!);
    expect(restored.map((row) => row.content || "[Image attached]")).toEqual(
      chat("[Image attached]").map((row) => row.content),
    );
  });

  it("keeps only evicted calls in grouped rows before a retained result", () => {
    const calls = (...ids: string[]): SessionHistoryMessage => ({
      role: "assistant",
      content: ids.map((id) => ({ type: "tool_use", id, name: "Read", input: {} })),
    });
    const start = prompt("start");
    const result: SessionHistoryMessage = { role: "tool_result", toolUseId: "a", content: "ok" };
    const whole = [start, calls("a"), result, calls("b"), calls("c")];
    const live = [...whole];
    const digest = trimAcpTranscript(live, undefined, 3);
    const stored = [start, calls("a", "b"), calls("c"), result];
    expect(restoreAcpTranscript(stored, live, digest!)).toEqual(whole);
  });

  it("joins repeated prompts by ordered utterances even when disk and ACP group tools differently", () => {
    const tool = { type: "tool_use", id: "one", name: "Read", input: {} };
    const result: SessionHistoryMessage = { role: "tool_result", toolUseId: "one", content: "ok" };
    const start = prompt("again");
    const next = prompt("again");
    const live = [
      start,
      reply("first"),
      { role: "assistant", content: [tool] } satisfies SessionHistoryMessage,
      result,
      next,
      reply("second"),
      prompt("only in memory"),
    ];
    const stored: SessionHistoryMessage[] = [
      start,
      { role: "assistant", content: [{ type: "text", text: "first" }, tool] },
      result,
      next,
      reply("outdated"),
    ];
    const digest = trimAcpTranscript(live, undefined, 4);
    expect(live).toHaveLength(3);
    expect(restoreAcpTranscript(stored, live, digest!)).toEqual([
      ...stored.slice(0, 3), next, reply("second"), prompt("only in memory"),
    ]);
    for (const invalid of [
      [],
      [prompt("other"), ...stored.slice(1)],
      [start, reply("first"), prompt("different join")],
      [start, reply("missing or changed text"), next],
    ]) {
      expect(restoreAcpTranscript(invalid, live, digest!)).toEqual(live);
    }
  });

  it("retains more than 5,000 messages across successive evictions without growing the live array", () => {
    const stored = Array.from({ length: 6_000 }, (_, n) =>
      n % 2 === 0 ? prompt("again") : reply("answer " + n),
    );
    const live: SessionHistoryMessage[] = [];
    let digest: string | undefined;
    for (const message of stored) {
      live.push(message);
      digest = trimAcpTranscript(live, digest, 5_000);
    }
    expect(live.length).toBeLessThanOrEqual(5_000);
    expect(restoreAcpTranscript(stored, live, digest!)).toEqual(stored);
  });

  it("joins inside a tool batch longer than the lookahead by its ids", () => {
    const tools = Array.from({ length: 400 }, (_, n): SessionHistoryMessage[] => [
      { role: "assistant", content: [{ type: "tool_use", id: `t${n}`, name: "Read", input: {} }] },
      { role: "tool_result", toolUseId: `t${n}`, content: "ok" },
    ]).flat();
    const whole = [prompt("start"), ...tools, reply("done")];
    // Also while the batch is still the last thing that happened.
    for (const [stored, limit] of [[whole, 500], [whole, 501], [whole.slice(0, -1), 500]] as const) {
      const live = [...stored];
      const digest = trimAcpTranscript(live, undefined, limit);
      expect(restoreAcpTranscript([...stored], live, digest!)).toEqual(stored);
      // Without a common id nothing is shown twice, and the live rows stay.
      const renamed = stored.map((row) => ({ ...row, toolUseId: undefined, content: row.role === "assistant" && row !== whole.at(-1) ? [] : row.content }));
      expect(restoreAcpTranscript(renamed, live, digest!)).toEqual([stored[0], ...live]);
    }
    // The answer was stored after the live rows had been copied.
    const live = whole.slice(0, -1);
    const digest = trimAcpTranscript(live, undefined, 500);
    expect(restoreAcpTranscript(whole, live, digest!)).toEqual(whole.slice(0, -1));
  });

  it("shows a call once that is stored in one row with the text before it", () => {
    const text = { type: "text", text: "Checking" };
    const call = (id: string) => ({ type: "tool_use", id, name: "Read", input: {} });
    const live = [
      { role: "user", content: "start" },
      { role: "assistant", content: [text] },
      ...Array.from({ length: 300 }, (_, i) => [
        { role: "assistant", content: [call(`t${i}`)] },
        { role: "tool_result", toolUseId: `t${i}`, content: "ok" },
      ]).flat(),
    ] as SessionHistoryMessage[];
    const [start, , , ...rest] = live;
    const stored = [
      start,
      { role: "assistant", content: [text, call("t0")] },
      ...rest,
      { role: "assistant", content: [{ type: "text", text: "Done" }] },
    ] as SessionHistoryMessage[];
    const whole = [...live];
    const digest = trimAcpTranscript(live, undefined, 600);
    expect(live[0]).toEqual(whole[2]);
    expect(restoreAcpTranscript(stored, live, digest!)).toEqual(whole);
  });

  it("can restore a very long single turn, including an unflushed tail", () => {
    const stored = [prompt("start"), reply("one"), reply("two"), reply("three")];
    const live = [...stored, reply("still in progress")];
    const digest = trimAcpTranscript(live, undefined, 3);
    expect(restoreAcpTranscript(stored, live, digest!)).toEqual([
      ...stored, reply("still in progress"),
    ]);
  });
});
