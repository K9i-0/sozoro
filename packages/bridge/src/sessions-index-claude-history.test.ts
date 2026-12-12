import { describe, it, expect, afterEach, beforeEach } from "vitest";
import { mkdtempSync, mkdirSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { tmpdir } from "node:os";
import {
  getSessionHistory,
  scanJsonlDir,
  getClaudeSessionName,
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
