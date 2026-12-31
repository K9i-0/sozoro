import { createReadStream } from "node:fs";
import { readdir } from "node:fs/promises";
import { homedir } from "node:os";
import { join } from "node:path";
import { CodexUsageTracker } from "./codex-usage.js";
import { estimateCostUsd } from "./model-pricing.js";
import type { TokenUsageRecord } from "./token-usage-store.js";

type Json = Record<string, unknown>;
type OnUsed = (provider: string, at: Date, record: TokenUsageRecord) => void;

const count = (value: unknown): number =>
  typeof value === "number" && Number.isFinite(value) && value > 0 ? value : 0;

async function logFiles(dir: string): Promise<string[]> {
  const names = await readdir(dir, { recursive: true }).catch(() => []);
  return names.filter((name) => name.endsWith(".jsonl")).map((name) => join(dir, name));
}

/** Lines that contain a marker, and the first. Reads in chunks: logs reach gigabytes. */
async function* linesWith(file: string, markers: string[]): AsyncGenerator<Json> {
  let rest: Buffer[] = [];
  let first = true;
  const parse = (line: Buffer): Json | undefined => {
    if (!first && !markers.some((marker) => line.includes(marker))) return undefined;
    first = false;
    try {
      return JSON.parse(line.toString("utf-8")) as Json;
    } catch {
      return undefined;
    }
  };
  for await (const chunk of createReadStream(file, { highWaterMark: 1 << 20 }) as AsyncIterable<Buffer>) {
    let start = 0;
    for (let end; (end = chunk.indexOf(10, start)) !== -1; start = end + 1) {
      const part = chunk.subarray(start, end);
      const value = parse(rest.length > 0 ? Buffer.concat([...rest, part]) : part);
      rest = [];
      if (value) yield value;
    }
    rest.push(chunk.subarray(start));
  }
  const value = parse(Buffer.concat(rest));
  if (value) yield value;
}

/** Sessions of the Agent SDK, which is how the Bridge runs Claude. */
async function scanClaude(dir: string, before: Date, onUsed: OnUsed): Promise<void> {
  // A message is logged once per block, and again in a fork. The last has the final counts.
  const messages = new Map<string, { at: Date; model: string; usage: Json }>();
  for (const file of await logFiles(dir)) {
    try {
      for await (const line of linesWith(file, ['"usage"'])) {
        const message = line.message as Json | undefined;
        if (line.type !== "assistant" || line.entrypoint !== "sdk-ts") continue;
        if (typeof message?.id !== "string" || !message.usage) continue;
        const at = new Date(String(line.timestamp));
        if (!(at < before)) continue;
        messages.set(message.id, { at, model: typeof message.model === "string" ? message.model : "", usage: message.usage as Json });
      }
    } catch {
      // Removed or unreadable: the others still count.
    }
  }
  for (const { at, model: datedModel, usage } of messages.values()) {
    const model = datedModel.replace(/-\d{8}$/, "");
    const input = count(usage.input_tokens);
    const cachedInput = count(usage.cache_read_input_tokens);
    const cacheWrite = count(usage.cache_creation_input_tokens);
    const output = count(usage.output_tokens);
    if (input + cachedInput + cacheWrite + output === 0) continue;
    const hour = count((usage.cache_creation as Json | undefined)?.ephemeral_1h_input_tokens);
    onUsed("claude", at, {
      model: model || undefined,
      inputTokens: input + cacheWrite,
      cachedInputTokens: cachedInput,
      outputTokens: output,
      usd: estimateCostUsd(
        model,
        { input, cachedInput, cacheWrite, cacheWrite1h: Math.min(hour, cacheWrite), output },
        { fast: usage.speed === "fast" },
      ),
    });
  }
}

const camelTokens = (raw: unknown) => {
  const tokens = (raw ?? {}) as Json;
  return {
    totalTokens: tokens.total_tokens,
    inputTokens: tokens.input_tokens,
    cachedInputTokens: tokens.cached_input_tokens,
    cacheWriteInputTokens: tokens.cache_write_input_tokens,
    outputTokens: tokens.output_tokens,
  };
};

/** Threads the Bridge started, sub-agents included: they have files of their own. */
async function scanCodex(dir: string, before: Date, onUsed: OnUsed): Promise<void> {
  for (const file of await logFiles(dir)) {
    let isFirst = true;
    let model: string | undefined;
    let tracker: CodexUsageTracker | undefined;
    let at = before;
    try {
      for await (const line of linesWith(file, ['"turn_context"', '"token_count"'])) {
        const payload = line.payload as Json | undefined;
        if (isFirst) {
          isFirst = false;
          if (payload?.originator !== "ccpocket_bridge") break;
          continue;
        }
        if (line.type === "turn_context" && typeof payload?.model === "string") model = payload.model;
        const info = payload?.info as Json | undefined;
        if (payload?.type !== "token_count" || !info) continue;
        at = new Date(String(line.timestamp));
        if (!(at < before)) break;
        const total = camelTokens(info.total_token_usage);
        const last = camelTokens(info.last_token_usage);
        // Counts from another file, if the first total is more than one request.
        tracker ??= new CodexUsageTracker(total.totalTokens !== last.totalTokens, (record) =>
          onUsed("codex", at, record));
        tracker.update({ tokenUsage: { total, last } }, model, false);
      }
    } catch {
      // As above.
    }
  }
}

/**
 * Usage from before the Bridge recorded it, from the logs the CLIs keep: for
 * about a month by default. Their format is not documented, so this runs once
 * and is not what the totals rely on. Antigravity and Copilot keep none that
 * can be read.
 */
export async function scanPastTokenUsage(before: Date, onUsed: OnUsed): Promise<void> {
  const claude = process.env.CLAUDE_CONFIG_DIR?.trim() || join(homedir(), ".claude");
  const codex = process.env.CODEX_HOME?.trim() || join(homedir(), ".codex");
  await scanClaude(join(claude, "projects"), before, onUsed);
  await scanCodex(join(codex, "sessions"), before, onUsed);
  await scanCodex(join(codex, "archived_sessions"), before, onUsed);
}
