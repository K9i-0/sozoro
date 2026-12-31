import { appendFileSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { getClaudeSubagentHistory } from "./sessions-index.js";

const SESSION = "11111111-2222-4333-8444-555555555555";

describe("getClaudeSubagentHistory", () => {
  let home = "";
  let dir = "";

  beforeEach(() => {
    home = mkdtempSync(join(tmpdir(), "claude-subagents-"));
    vi.stubEnv("HOME", home);
    vi.stubEnv("USERPROFILE", home);
    vi.stubEnv("CLAUDE_CONFIG_DIR", join(home, ".claude"));
    const project = join(home, ".claude", "projects", "-tmp-project");
    dir = join(project, SESSION, "subagents");
    mkdirSync(dir, { recursive: true });
    writeFileSync(join(project, `${SESSION}.jsonl`), JSON.stringify({
      type: "user", uuid: "m1", parentUuid: null, sessionId: SESSION, message: { role: "user", content: "go" },
    }) + "\n");
  });

  afterEach(() => {
    vi.unstubAllEnvs();
    rmSync(home, { recursive: true, force: true });
  });

  function write(agentId: string, toolUseId: string, text: string): void {
    const row = (uuid: string, parentUuid: string | null, type: string, content: unknown) =>
      JSON.stringify({
        type, uuid, parentUuid, isSidechain: true, agentId, sessionId: SESSION,
        timestamp: "2026-12-01T00:00:00.000Z", message: { role: type, content },
      });
    writeFileSync(join(dir, `agent-${agentId}.jsonl`), [
      row("u1", null, "user", "Look around"),
      row("a1", "u1", "assistant", [{ type: "tool_use", id: "t1", name: "Bash", input: { command: "ls" } }]),
      row("u2", "a1", "user", [
        { type: "tool_result", tool_use_id: "t1", content: [{ type: "text", text: "a.js" }, { type: "text", text: "b.js" }] },
        { type: "text", text: "<task-notification>done</task-notification>" },
      ]),
      row("a2", "u2", "assistant", [{ type: "thinking", thinking: "hm", signature: "x" }, { type: "text", text }]),
    ].join("\n") + "\n");
    writeFileSync(join(dir, `agent-${agentId}.meta.json`), JSON.stringify({ agentType: "Explore", toolUseId }));
  }

  it("reads the conversation with its tool results", async () => {
    write("abc1", "toolu_1", "Two files");
    const rows = await getClaudeSubagentHistory(SESSION, { agentId: "abc1" });
    expect(rows).toEqual([
      expect.objectContaining({ role: "user", uuid: "u1", content: [{ type: "text", text: "Look around" }] }),
      expect.objectContaining({ role: "assistant", content: [expect.objectContaining({ type: "tool_use", id: "t1" })] }),
      expect.objectContaining({ role: "tool_result", toolUseId: "t1", content: "a.js\nb.js" }),
      expect.objectContaining({ role: "user", isMeta: true }),
      expect.objectContaining({ role: "assistant", uuid: "a2", content: [{ type: "text", text: "Two files" }] }),
    ]);
  });

  it("marks injected context, which the SDK flags under another name", async () => {
    write("abc1", "toolu_1", "Done");
    appendFileSync(join(dir, "agent-abc1.jsonl"), JSON.stringify({
      type: "user", uuid: "u3", parentUuid: "a2", isSidechain: true, isMeta: true, agentId: "abc1",
      sessionId: SESSION, message: { role: "user", content: "Some injected context" },
    }) + "\n");
    const rows = await getClaudeSubagentHistory(SESSION, { agentId: "abc1" });
    expect(rows?.at(-1)).toMatchObject({ uuid: "u3", isMeta: true });
    expect(rows?.[0]).not.toHaveProperty("isMeta");
  });

  it("finds the sub-agent a tool call started", async () => {
    write("abc1", "toolu_1", "First");
    write("abc2", "toolu_2", "Second");
    writeFileSync(join(dir, "agent-abc3.meta.json"), "{");
    const rows = await getClaudeSubagentHistory(SESSION, { toolUseId: "toolu_2" });
    expect(rows?.at(-1)?.content).toEqual([{ type: "text", text: "Second" }]);
  });

  it("knows nothing about others, and does not leave the folder", async () => {
    write("abc1", "toolu_1", "First");
    for (const ref of [{ agentId: "abc9" }, { toolUseId: "toolu_9" }, { agentId: "../subagents/agent-abc1" }, {}]) {
      expect(await getClaudeSubagentHistory(SESSION, ref)).toBeUndefined();
    }
  });
});
