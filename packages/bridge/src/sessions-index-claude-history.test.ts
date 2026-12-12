import { describe, it, expect, afterEach, beforeEach } from "vitest";
import { mkdtempSync, mkdirSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { tmpdir } from "node:os";
import {
  getSessionHistory,
  scanJsonlDir,
  getClaudeSessionName,
  getAllRecentSessions,
} from "./sessions-index.js";

const PROJECT = "/tmp/hp-project";
function useTempHome(): { dir: () => string } {
  const oldHome = process.env.HOME;
  let tempHome = "";
  beforeEach(() => {
    tempHome = mkdtempSync(join(tmpdir(), "claude-history-"));
    process.env.HOME = tempHome;
    mkdirSync(join(tempHome, ".claude", "projects", "-tmp-hp-project"), { recursive: true });
  });
  afterEach(() => {
    process.env.HOME = oldHome;
    rmSync(tempHome, { recursive: true, force: true });
  });
  return { dir: () => join(tempHome, ".claude", "projects", "-tmp-hp-project") };
}
const userLine = (sid: string, text: string, ts: string) =>
  JSON.stringify({ type: "user", uuid: `u-${text}`, sessionId: sid, cwd: PROJECT, gitBranch: "main", timestamp: ts, message: { role: "user", content: text } });
const assistantLine = (sid: string, text: string, ts: string) =>
  JSON.stringify({ type: "assistant", uuid: `a-${text.slice(0, 12)}`, sessionId: sid, timestamp: ts, message: { role: "assistant", content: [{ type: "text", text }] } });
// Row shapes copied (keys only) from local Claude Code transcripts written through the SDK.
const row = (o: Record<string, unknown>) => JSON.stringify({ isSidechain: false, sessionId: "s1", ...o });
const queued = (uuid: string, parent: string, attachment: Record<string, unknown>) =>
  row({ type: "attachment", uuid, parentUuid: parent, timestamp: "2026-12-01T00:00:05.000Z",
    attachment: { type: "queued_command", commandMode: "prompt", rowSource: "local", hostsOwnTurn: true, ...attachment } });

describe("Claude queued prompts in history", () => {
  const home = useTempHome();

  it("returns a prompt sent mid-turn as a user message where Claude read it", async () => {
    writeFileSync(join(home.dir(), "s1.jsonl"), [
      row({ type: "user", uuid: "u1", parentUuid: null, timestamp: "2026-12-01T00:00:00.000Z", message: { role: "user", content: "first prompt" } }),
      row({ type: "assistant", uuid: "a1", parentUuid: "u1", timestamp: "2026-12-01T00:00:01.000Z", message: { role: "assistant", content: [{ type: "tool_use", id: "t1", name: "Bash", input: { command: "ls" } }] } }),
      row({ type: "user", uuid: "u2", parentUuid: "a1", timestamp: "2026-12-01T00:00:04.000Z", message: { role: "user", content: [{ type: "tool_result", tool_use_id: "t1", content: "ok" }] } }),
      queued("q1", "u2", { prompt: [{ type: "text", text: "steered follow-up" }], source_uuid: "src-1", delivery_id: "d1" }),
      JSON.stringify({ type: "queue-operation", operation: "remove", sessionId: "s1", content: "steered follow-up", reason: "absorbed_mid_turn", commandUuid: "src-1", deliveryId: "d1" }),
      // Not human prompts: must stay out of the visible prompts.
      queued("q2", "q1", { prompt: "<task-notification>\n<task-id>x</task-id>\n</task-notification>", commandMode: "task-notification", origin: { kind: "task-notification" } }),
      queued("q3", "q2", { prompt: [{ type: "text", text: "peer text" }], isMeta: true, origin: { kind: "peer" } }),
      row({ type: "assistant", uuid: "a2", parentUuid: "q3", timestamp: "2026-12-01T00:00:09.000Z", message: { role: "assistant", content: [{ type: "text", text: "done" }] } }),
    ].join("\n") + "\n");

    const history = await getSessionHistory("s1");
    const visible = history
      .filter((m) => m.role === "user" && !m.isMeta)
      .map((m) => m.content.map((c) => ("text" in c ? c.text : "")).join(""))
      .filter((t) => t.length > 0);
    expect(visible).toEqual(["first prompt", "steered follow-up"]);
    // Order: the steered prompt sits before the final assistant answer.
    const texts = history.map((m) => m.content.map((c) => ("text" in c ? c.text : c.type)).join(""));
    expect(texts.indexOf("steered follow-up")).toBeLessThan(texts.indexOf("done"));
  });
});
describe("Claude custom titles with escapes", () => {
  const home = useTempHome();
  const title = 'Fix "login" bug \\ path é';
  it("returns a name with quotes and a backslash verbatim", async () => {
    writeFileSync(join(home.dir(), "s1.jsonl"), [
      userLine("s1", "hello", "2026-12-01T00:00:00.000Z"),
      assistantLine("s1", "hi", "2026-12-01T00:00:01.000Z"),
      JSON.stringify({ type: "custom-title", customTitle: title, sessionId: "s1" }),
    ].join("\n") + "\n");
    expect.soft((await scanJsonlDir(home.dir()))[0].name).toBe(title);
    expect.soft(await getClaudeSessionName(PROJECT, "s1")).toBe(title);
  });
  it("control: plain name", async () => {
    writeFileSync(join(home.dir(), "s1.jsonl"), [
      userLine("s1", "hello", "2026-12-01T00:00:00.000Z"),
      JSON.stringify({ type: "custom-title", customTitle: "plain", sessionId: "s1" }),
    ].join("\n") + "\n");
    expect(await getClaudeSessionName(PROJECT, "s1")).toBe("plain");
  });
});

describe("Claude metadata beyond the 8KB tail", () => {
  const home = useTempHome();
  const filler = (sid: string, n: number, tag: string) =>
    Array.from({ length: n }, (_, i) =>
      assistantLine(sid, `${tag}${i}:${"x".repeat(1024)}`, "2026-12-01T00:10:00.000Z"));
  const writeTitled = (after: number, title = "My name") =>
    writeFileSync(join(home.dir(), "s1.jsonl"), [
      userLine("s1", "hello", "2026-12-01T00:00:00.000Z"),
      ...filler("s1", 20, "h"), // pushes the title past the 16KB head
      JSON.stringify({ type: "custom-title", customTitle: title, sessionId: "s1" }),
      ...filler("s1", after, "t"),
      JSON.stringify({ type: "ai-title", aiTitle: "Claude title", sessionId: "s1" }),
    ].join("\n") + "\n");

  it("keeps the user's name when its line is 20KB from the end", async () => {
    writeTitled(20);
    expect((await scanJsonlDir(home.dir()))[0]?.name).toBe("My name");
    expect(await getClaudeSessionName(PROJECT, "s1")).toBe("My name");
    expect(await scanJsonlDir(home.dir(), { namedOnly: true })).toHaveLength(1);
    const recent = await getAllRecentSessions({ namedOnly: true, provider: "claude" } as never);
    expect(recent.sessions.map((s) => s.sessionId)).toEqual(["s1"]);
  });

  it("honours a title cleared 20KB from the end over a head title", async () => {
    writeFileSync(join(home.dir(), "s1.jsonl"), [
      userLine("s1", "hello", "2026-12-01T00:00:00.000Z"),
      JSON.stringify({ type: "custom-title", customTitle: "Old name", sessionId: "s1" }),
      ...filler("s1", 20, "h"),
      JSON.stringify({ type: "custom-title", customTitle: "", sessionId: "s1" }),
      ...filler("s1", 20, "t"),
    ].join("\n") + "\n");
    expect((await scanJsonlDir(home.dir()))[0]?.name).toBeUndefined();
    expect(await getClaudeSessionName(PROJECT, "s1")).toBeUndefined();
  });

  const T0 = "2026-12-01T00:00:00.000Z";
  const T1 = "2026-12-01T01:00:00.000Z";
  const T2 = "2026-12-01T02:00:00.000Z";
  const padding = (sid: string) =>
    Array.from({ length: 20 }, (_, i) => JSON.stringify({
      type: "attachment", sessionId: sid, timestamp: T1,
      attachment: { type: "environment", pad: `${i}${"p".repeat(1024)}` },
    }));

  it("dates the session by its last message when that row is 20KB long", async () => {
    writeFileSync(join(home.dir(), "s1.jsonl"), [
      userLine("s1", "hello", T0),
      assistantLine("s1", "short", T0),
      ...padding("s1"),
      userLine("s1", "later", T2),
      assistantLine("s1", "y".repeat(20000), T2),
      JSON.stringify({ type: "last-prompt", lastPrompt: "later", sessionId: "s1" }),
      JSON.stringify({ type: "ai-title", aiTitle: "t", sessionId: "s1" }),
    ].join("\n") + "\n");
    expect((await scanJsonlDir(home.dir()))[0].modified).toBe(T2);
    const recent = await getAllRecentSessions({ provider: "claude" } as never);
    expect(recent.sessions[0].modified).toBe(T2);
  });

  it("prefers the last message row over newer non-message rows", async () => {
    writeFileSync(join(home.dir(), "s1.jsonl"), [
      userLine("s1", "hello", T0),
      assistantLine("s1", "short", T0),
      ...padding("s1"),
      ...padding("s1").map((line) => line.replace(T1, T2)),
    ].join("\n") + "\n");
    expect((await scanJsonlDir(home.dir()))[0].modified).toBe(T0);
  });

  it("falls back to the newest timestamped row when no message is in the wide tail", async () => {
    writeFileSync(join(home.dir(), "s1.jsonl"), [
      userLine("s1", "hello", T0),
      assistantLine("s1", "short", T0),
      ...Array.from({ length: 7 }, () => padding("s1")).flat(),
      ...padding("s1").map((line) => line.replace(T1, T2)),
    ].join("\n") + "\n");
    expect((await scanJsonlDir(home.dir()))[0].modified).toBe(T2);
  });
});

describe("Claude sessions-index entries", () => {
  const home = useTempHome();

  it("drops entries whose transcript was deleted and finds moved ones", async () => {
    const entry = (sessionId: string, fullPath: string) => ({
      sessionId, fullPath, firstPrompt: `${sessionId} prompt`,
      created: "2026-12-01T00:00:00.000Z", modified: "2026-12-01T00:00:00.000Z",
      gitBranch: "main", projectPath: PROJECT, isSidechain: false,
    });
    writeFileSync(join(home.dir(), "sessions-index.json"), JSON.stringify({
      version: 1,
      entries: [
        entry("alive", join(home.dir(), "alive.jsonl")),
        entry("moved", "/nonexistent/old-project/moved.jsonl"),
        entry("ghost", join(home.dir(), "ghost.jsonl")),
      ],
    }));
    for (const sid of ["alive", "moved"]) {
      writeFileSync(join(home.dir(), `${sid}.jsonl`), userLine(sid, `${sid} prompt`, "2026-12-01T00:00:00.000Z") + "\n");
    }

    const recent = await getAllRecentSessions({ provider: "claude" } as never);
    expect(recent.sessions.map((s) => s.sessionId).sort()).toEqual(["alive", "moved"]);
  });
});
