import { describe, expect, it } from "vitest";
import {
  restoreAntigravityTranscript,
  trimAntigravityTranscript,
} from "./antigravity-transcript.js";
import type { SessionHistoryMessage } from "./sessions-index.js";

const prompt = (content: string): SessionHistoryMessage => ({ role: "user", content });
const reply = (text: string): SessionHistoryMessage => ({
  role: "assistant",
  content: [{ type: "text", text }],
});

describe("Antigravity transcript overflow", () => {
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
    const digest = trimAntigravityTranscript(live, undefined, 4);
    expect(live).toHaveLength(3);
    expect(restoreAntigravityTranscript(stored, live, digest!)).toEqual([
      ...stored.slice(0, 3), next, reply("second"), prompt("only in memory"),
    ]);
    for (const invalid of [
      [],
      [prompt("other"), ...stored.slice(1)],
      [start, reply("first"), prompt("different join")],
      [start, reply("missing or changed text"), next],
    ]) {
      expect(restoreAntigravityTranscript(invalid, live, digest!)).toEqual(live);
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
      digest = trimAntigravityTranscript(live, digest, 5_000);
    }
    expect(live.length).toBeLessThanOrEqual(5_000);
    expect(restoreAntigravityTranscript(stored, live, digest!)).toEqual(stored);
  });

  it("can restore a very long single turn, including an unflushed tail", () => {
    const stored = [prompt("start"), reply("one"), reply("two"), reply("three")];
    const live = [...stored, reply("still in progress")];
    const digest = trimAntigravityTranscript(live, undefined, 3);
    expect(restoreAntigravityTranscript(stored, live, digest!)).toEqual([
      ...stored, reply("still in progress"),
    ]);
  });
});
