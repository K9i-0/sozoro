import { mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { afterEach, beforeEach, expect, it, vi } from "vitest";
import { scanPastTokenUsage } from "./token-usage-import.js";

let dir: string;
beforeEach(async () => {
  dir = await mkdtemp(join(tmpdir(), "token-import-"));
  vi.stubEnv("CLAUDE_CONFIG_DIR", join(dir, "claude"));
  vi.stubEnv("CODEX_HOME", join(dir, "codex"));
});
afterEach(async () => {
  vi.unstubAllEnvs();
  await rm(dir, { recursive: true, force: true });
});

const log = async (path: string, lines: unknown[]) => {
  const file = join(dir, path);
  await mkdir(dirname(file), { recursive: true });
  // The last line is cut off, as when a CLI is stopped.
  await writeFile(file, `${lines.map((line) => JSON.stringify(line)).join("\n")}\n{"usage" "token_count"`);
};
const scan = async () => {
  const found: unknown[] = [];
  await scanPastTokenUsage(new Date("2026-12-31T00:00:00Z"), (provider, at, record) =>
    found.push([provider, at.toISOString().slice(0, 10), record]));
  return found;
};

it("finds nothing without logs", async () => {
  expect(await scan()).toEqual([]);
});

it("counts each Claude message once, only those of the Agent SDK", async () => {
  const line = (id: string, day: number, output: number, entrypoint = "sdk-ts") => ({
    type: "assistant", entrypoint, timestamp: `2026-12-${day}T01:00:00Z`,
    message: {
      id, model: "claude-haiku-4-5-20251001",
      usage: {
        input_tokens: 1_000, cache_read_input_tokens: 10_000, cache_creation_input_tokens: 2_000,
        cache_creation: { ephemeral_1h_input_tokens: 2_000 }, output_tokens: output,
      },
    },
  });
  // Longer than a chunk.
  const text = { type: "user", text: "\"usage\"".repeat(200_000) };
  await log("claude/projects/p/a.jsonl", [text, line("a", 29, 1), line("a", 29, 100), line("cli", 29, 1, "cli")]);
  await log("claude/projects/p/a/subagents/b.jsonl", [line("a", 29, 100), line("b", 30, 100), line("new", 31, 1)]);
  const record = {
    model: "claude-haiku-4-5", inputTokens: 3_000, cachedInputTokens: 10_000, outputTokens: 100,
    // 1 / 0.1 / 5 USD, and 2 to keep it cached for an hour.
    usd: expect.closeTo((1_000 + 10_000 * 0.1 + 2_000 * 2 + 100 * 5) / 1e6, 9),
  };
  expect(await scan()).toEqual([["claude", "2026-12-29", record], ["claude", "2026-12-30", record]]);
});

it("counts each request of the Codex threads the Bridge started", async () => {
  const usage = (n: number) => ({ total_tokens: n, input_tokens: n });
  const count = (day: number, total: number, last: number) => ({
    type: "event_msg", timestamp: `2026-12-${day}T01:00:00Z`,
    payload: { type: "token_count", info: { total_token_usage: usage(total), last_token_usage: usage(last) } },
  });
  const lines = (originator: string) => [
    { type: "session_meta", payload: { originator } },
    { type: "turn_context", payload: { model: "gpt-6.2-sol" } },
    { type: "event_msg", payload: { type: "token_count", info: null } },
    count(29, 100, 100), count(29, 100, 100), count(30, 300, 200), count(31, 900, 600),
  ];
  await log("codex/sessions/2026/12/29/a.jsonl", lines("ccpocket_bridge"));
  await log("codex/sessions/2026/12/29/b.jsonl", lines("codex_exec"));
  const record = (n: number) =>
    ({ model: "gpt-6.2-sol", inputTokens: n, cachedInputTokens: 0, outputTokens: 0, usd: expect.closeTo(n * 2 / 1e6, 9) });
  expect(await scan()).toEqual([["codex", "2026-12-29", record(100)], ["codex", "2026-12-30", record(200)]]);
});
