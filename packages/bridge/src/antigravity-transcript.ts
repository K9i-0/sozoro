import { createHash } from "node:crypto";
import { lstatSync } from "node:fs";
import { readFile } from "node:fs/promises";
import { dirname, join, resolve } from "node:path";
import { isDeepStrictEqual } from "node:util";
import {
  extractGeneratedImagePaths,
  formatAntigravityImageGenerationResult,
} from "./antigravity-images.js";
import {
  antigravitySubagentDir,
  listSubagentFileIds,
  readSubagentDescriptor,
  readSubagentReport,
} from "./antigravity-subagents.js";
import type { AssistantContent, AssistantToolUseContent, ServerMessage } from "./parser.js";
import type { SessionHistoryMessage } from "./sessions-index.js";
import type { AntigravityCompactionRecord } from "./antigravity-store.js";

type LogMessage = Pick<SessionHistoryMessage, "uuid" | "timestamp"> & (
  | { role: "user"; content: string }
  | { role: "assistant"; content: AssistantContent[] }
  | { role: "tool_result"; toolUseId: string; toolName: string; content: string; imagePaths: string[] }
  | {
      role: "compaction";
      compaction: { trigger: "auto"; summary?: string };
      content: "";
      nextTool?: AssistantToolUseContent;
    }
);

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

/** The user's own words in a stored `USER_INPUT` entry, without the wrapper agy adds. */
export function storedUserInputText(content: string): string {
  const match = /<USER_REQUEST>\n?([\s\S]*?)\n?<\/USER_REQUEST>/.exec(content);
  return match ? (match[1] ?? "") : content;
}

// The disk log groups a parallel batch into one planner row, whereas ACP
// replays individual calls interleaved with their results. Only user and
// assistant utterances form a common, ordered cursor across those formats.
function utterance(row: SessionHistoryMessage): string | undefined {
  if (row.role === "user" && typeof row.content === "string") {
    return "user:" + row.content;
  }
  if (row.role === "assistant" && Array.isArray(row.content)) {
    const text = row.content.find((block) => block.type === "text")?.text?.trim();
    if (text) return "assistant:" + text;
  }
  return undefined;
}

function advanceDigest(digest: string, text: string): string {
  return createHash("sha256").update(digest).update(text).digest("hex");
}

/** Keep a bounded live tail and a constant-size fingerprint of evicted text. */
export function trimAntigravityTranscript(
  rows: SessionHistoryMessage[],
  digest: string | undefined,
  limit: number,
): string | undefined {
  if (rows.length <= limit) return digest;
  // Prefer a clean page join, without evicting a whole long turn at once.
  const overflow = rows.length - limit;
  let cut: number | undefined;
  const lookahead = Math.min(rows.length, overflow + 250);
  for (let i = overflow; i < lookahead; i++) {
    if (rows[i].role === "user") {
      cut = i;
      break;
    }
    if (cut === undefined && utterance(rows[i]) !== undefined) cut = i;
  }
  digest ??= "";
  for (const row of rows.splice(0, cut ?? overflow)) {
    const text = utterance(row);
    if (text !== undefined) digest = advanceDigest(digest, text);
  }
  return digest;
}

/** Restore the prefix only if all evicted utterances and the join agree. */
export function restoreAntigravityTranscript(
  stored: SessionHistoryMessage[],
  retained: SessionHistoryMessage[],
  evictedDigest: string,
): SessionHistoryMessage[] {
  if (!retained.length) return stored;
  const anchor = retained.findIndex((row) => utterance(row) !== undefined);
  let digest = "";
  let end = 0;
  for (let i = 0; i < stored.length; i++) {
    const text = utterance(stored[i]);
    if (text === undefined) continue;
    if (digest === evictedDigest) {
      if (anchor < 0 || text !== utterance(retained[anchor])) return retained;
      // A join inside an exceptionally long tool batch is ambiguous. Keep
      // the in-memory tools and stop at the last verified utterance instead.
      if (anchor === 0) end = i;
      break;
    }
    digest = advanceDigest(digest, text);
    end = i + 1;
  }
  if (digest !== evictedDigest || !end) return retained;
  return [...stored.slice(0, end), ...retained];
}

type DescribeStoredToolCall = (
  name: string,
  args: Record<string, unknown>,
  cwd?: string,
) => { toolName: string; input: Record<string, unknown> };

/** A replayed call has a prompt and a role but lacks the launch receipt. */
export type AntigravityReplayImages = Map<string, { role: string; path: string }>;

/** The display log is supplemental. Never read or modify agy's internal database. */
export async function readAntigravityLog(
  profileDir: string,
  sessionId: string,
  describeStoredToolCall: DescribeStoredToolCall,
  cwd?: string,
  mode: "transcript" | "replay" = "transcript",
): Promise<{ messages: LogMessage[]; images: AntigravityReplayImages }> {
  const images: AntigravityReplayImages = new Map();
  if (!sessionId || sessionId === "." || sessionId === ".." || /[\\/]/.test(sessionId)) {
    return { messages: [], images };
  }
  const replay = mode === "replay";
  const dir = join(profileDir, "brain", sessionId, ".system_generated", "logs");
  for (const file of ["transcript_full.jsonl", "transcript.jsonl"]) {
    let raw: string;
    try {
      raw = await readFile(join(dir, file), "utf8");
    } catch {
      continue;
    }
    if (replay && !raw.includes('"CHECKPOINT"') && !raw.includes("image-generator")) {
      continue;
    }
    const messages = parseLog(raw, describeStoredToolCall, cwd, replay);
    if (messages.length) {
      restoreGeneratedImages(messages, profileDir, sessionId, replay ? images : undefined);
      // Keep the original ACP events after compaction. Only the validated
      // report lookup is needed there, including in uncompacted sessions.
      if (replay) {
        while (messages.length && messages.at(-1)?.role !== "compaction") messages.pop();
      }
      return { messages, images };
    }
  }
  return { messages: [], images };
}

// The immediate result of invoke_subagent is a receipt, not the generated
// image. Join it to the actual report by conversation id, even when parallel
// calls finish out of order or a report arrives after the checkpoint.
function restoreGeneratedImages(
  rows: LogMessage[],
  profileDir: string,
  sessionId: string,
  replayImages?: AntigravityReplayImages,
): void {
  const dir = antigravitySubagentDir(profileDir, sessionId);
  if (!dir) return;
  const prompts = new Map<string, string>();
  const promptCounts = new Map<string, number>();
  const pending = new Map<string, Extract<LogMessage, { role: "tool_result" }>>();
  for (const row of rows) {
    if (row.role === "assistant") {
      for (const block of row.content) {
        if (block.type !== "tool_use" || block.name !== "ImageGeneration") continue;
        const prompt = block.input.revisedPrompt;
        prompts.set(block.id, typeof prompt === "string" ? prompt : "");
        if (replayImages && typeof prompt === "string" && prompt) {
          promptCounts.set(prompt, (promptCounts.get(prompt) ?? 0) + 1);
        }
      }
    } else if (row.role === "tool_result" && prompts.has(row.toolUseId)) {
      const sender = /Created the following subagent:\s*\{\s*"conversationId":\s*"([\w-]+)"/
        .exec(row.content)?.[1];
      if (sender) pending.set(sender, row);
    }
  }
  if (!pending.size) return;
  const ownDir = resolve(dir, "..");
  const reports = listSubagentFileIds(dir, "messages")
    .map((id) => readSubagentReport(dir, id))
    .filter((report) => report !== undefined)
    .sort((a, b) => a.time.localeCompare(b.time));
  for (const report of reports) {
    const result = pending.get(report.sender);
    if (!result) continue;
    // As with live reports, only the first artifact in this conversation's
    // own folder is a preview. Never resolve links or paths in other projects.
    const [image] = extractGeneratedImagePaths(report.content, "", (path) => {
      if (dirname(path) !== ownDir) return false;
      try {
        return lstatSync(path).isFile();
      } catch {
        return false;
      }
    });
    if (!image) continue;
    const prompt = prompts.get(result.toolUseId) ?? "";
    result.content = formatAntigravityImageGenerationResult("completed", prompt, [image]);
    result.imagePaths = [image];
    if (replayImages && promptCounts.get(prompt) === 1) {
      const descriptor = readSubagentDescriptor(dir, report.sender);
      if (
        descriptor?.conversationId === report.sender &&
        descriptor.typeName.toLowerCase() === "image-generator" && descriptor.role
      ) {
        replayImages.set(prompt, { role: descriptor.role, path: image });
      }
    }
    pending.delete(report.sender);
    if (!pending.size) break;
  }
}

function parseTool(
  call: unknown,
  fallbackId: string,
  describe: DescribeStoredToolCall,
  cwd?: string,
): AssistantToolUseContent | undefined {
  if (!isRecord(call) || typeof call.name !== "string" || !call.name) return undefined;
  const id = typeof call.id === "string" && call.id ? call.id : fallbackId;
  const args = [call.args, call.arguments, call.input].find(isRecord) ?? {};
  const { toolName, input } = describe(call.name, args, cwd);
  return { type: "tool_use", id, name: toolName, input };
}

function parseLog(
  raw: string,
  describeStoredToolCall: DescribeStoredToolCall,
  cwd: string | undefined,
  replay: boolean,
): LogMessage[] {
  const messages: LogMessage[] = [];
  const lines = raw.split("\n");
  let end = lines.length;
  if (replay) {
    // Validate the entire prefix before replacing anything returned by ACP.
    while (end > 0 && !/"type"\s*:\s*"CHECKPOINT"/.test(lines[end - 1])) end--;
  }
  const limit = replay && raw.includes("image-generator") ? lines.length : end;
  let batch: { calls: AssistantToolUseContent[]; results: LogMessage[]; next: number } | undefined;
  let expectedStep = 0;
  let afterCheckpoint = 0;
  let marker: Extract<LogMessage, { role: "compaction" }> | undefined;
  for (let i = 0; i < limit; i++) {
    const inPrefix = replay && i < end;
    const line = lines[i];
    if (!line.trim()) continue;
    // The tail may contain thousands of tool outputs. Only the launcher
    // batches and their consecutive receipts can supply an image preview.
    if (replay && !inPrefix && !batch && !line.includes("image-generator")) continue;
    let parsed: unknown;
    try {
      parsed = JSON.parse(line);
    } catch {
      if (inPrefix) return [];
      batch = undefined;
      continue;
    }
    if (!isRecord(parsed)) {
      if (inPrefix) return [];
      batch = undefined;
      continue;
    }
    if (inPrefix && parsed.step_index !== expectedStep) return [];
    expectedStep++;
    const type = typeof parsed.type === "string" ? parsed.type : "";
    if (replay && i === end - 1 && type !== "CHECKPOINT") return [];
    const timestamp =
      typeof parsed.created_at === "string" ? parsed.created_at : undefined;
    const stepIndex =
      typeof parsed.step_index === "number" ? parsed.step_index : undefined;
    const uuid =
      stepIndex !== undefined ? `antigravity:log:${stepIndex}` : undefined;

    // agy records a batch of calls followed by exactly one GENERIC step
    // per call in the same order, without IDs. Never pair a partial batch,
    // an unrelated step or a gap with the next available tool.
    if (batch && type === "GENERIC" && stepIndex === batch.next) {
      const call = batch.calls[batch.results.length];
      batch.results.push({
        role: "tool_result",
        toolUseId: call.id,
        toolName: call.name,
        // Stored output can mention unrelated files. Only validated artifacts
        // from a matching image-generator report are attachable.
        imagePaths: [],
        ...(timestamp ? { timestamp } : {}),
        content: typeof parsed.content === "string" ? parsed.content : "",
      });
      batch.next++;
      if (batch.results.length === batch.calls.length) {
        messages.push(...batch.results.filter((result) => result.content !== ""));
        batch = undefined;
      }
      continue;
    }
    batch = undefined;

    if (type === "USER_INPUT") {
      const content =
        typeof parsed.content === "string" ? storedUserInputText(parsed.content) : "";
      if (!content.trim()) continue;
      messages.push({
        role: "user",
        ...(uuid ? { uuid } : {}),
        ...(timestamp ? { timestamp } : {}),
        content,
      });
      continue;
    }

    if (type === "PLANNER_RESPONSE") {
      const blocks: AssistantContent[] = [];
      if (typeof parsed.thinking === "string" && parsed.thinking.trim()) {
        blocks.push({ type: "thinking", thinking: parsed.thinking });
      }
      if (typeof parsed.content === "string" && parsed.content.trim()) {
        blocks.push({ type: "text", text: parsed.content });
      }
      if (Array.isArray(parsed.tool_calls)) {
        for (const call of parsed.tool_calls) {
          const tool = parseTool(
            call, `agy-call-${messages.length}-${blocks.length}`, describeStoredToolCall, cwd,
          );
          if (tool) blocks.push(tool);
        }
      }
      if (blocks.length === 0) continue;
      const calls = blocks.filter((block) => block.type === "tool_use");
      if (
        stepIndex !== undefined && calls.length &&
        Array.isArray(parsed.tool_calls) && calls.length === parsed.tool_calls.length
      ) {
        batch = { calls, results: [], next: stepIndex + 1 };
      }
      messages.push({
        role: "assistant",
        ...(uuid ? { uuid } : {}),
        ...(timestamp ? { timestamp } : {}),
        content: blocks,
      });
      continue;
    }

    if (type === "CHECKPOINT") {
      afterCheckpoint = expectedStep;
      // agy can surround the summary with instructions for resuming the
      // model and copies of recent messages. They aren't additional turns.
      const body = typeof parsed.content === "string" ? parsed.content : "";
      const summary = (/<summary>([\s\S]*?)<\/summary>/.exec(body)?.[1] ?? body).trim();
      marker = {
        role: "compaction",
        ...(uuid ? { uuid } : {}),
        ...(timestamp ? { timestamp } : {}),
        compaction: {
          trigger: "auto",
          ...(summary ? { summary } : {}),
        },
        content: "",
      };
      messages.push(marker);
    }
  }
  if (replay && end > 0) {
    if (!marker) return [];
    // A tool can be the first event *after* compaction. Look ahead only
    // far enough to identify that event, never append the log's live tail.
    for (let i = end; i < lines.length; i++) {
      if (!lines[i].trim()) continue;
      let next: unknown;
      try {
        next = JSON.parse(lines[i]);
      } catch {
        break;
      }
      if (!isRecord(next) || next.step_index !== afterCheckpoint++) break;
      if (next.type === "SYSTEM_MESSAGE") continue;
      if (
        next.type === "PLANNER_RESPONSE" &&
        !(typeof next.content === "string" && next.content.trim()) &&
        !(typeof next.thinking === "string" && next.thinking.trim()) &&
        Array.isArray(next.tool_calls)
      ) {
        marker.nextTool = parseTool(next.tool_calls[0], "", describeStoredToolCall, cwd);
      }
      break;
    }
  }
  return messages;
}

/**
 * agy 1.5.30 replays just the user/assistant text before the last checkpoint.
 * Match that prefix in order, including repeated prompts. If ACP is richer,
 * the log is stale, or the replay ends early, forward ACP unchanged.
 */
export class AntigravityReplayPrefix {
  private readonly pending: ServerMessage[] = [];
  private readonly expected: Array<
    { role: "user"; text: string } | { role: "assistant"; text: string; id: string }
  > = [];
  private cursor = 0;
  private readonly restored: ServerMessage[] = [];
  private userTurns = 0;
  private nextTool?: AssistantToolUseContent;

  constructor(history: LogMessage[], recorded: AntigravityCompactionRecord[]) {
    const markers = [...recorded];
    for (const row of history) {
      switch (row.role) {
        case "user":
          this.expected.push({ role: "user", text: row.content });
          this.restored.push({
            type: "user_input",
            text: row.content,
            timestamp: row.timestamp,
            userMessageUuid: `antigravity:replay:${++this.userTurns}`,
          });
          break;
        case "assistant": {
          const text = row.content.find((block) => block.type === "text")?.text.trim();
          // A validated checkpoint prefix always has contiguous step indices.
          const id = row.uuid ?? `antigravity:log:${this.restored.length}`;
          if (text) this.expected.push({ role: "assistant", text, id });
          this.restored.push({
            type: "assistant",
            message: {
              id,
              role: "assistant",
              content: row.content,
              model: "antigravity",
            },
          });
          break;
        }
        case "tool_result":
          this.restored.push({
            type: "tool_result",
            toolUseId: row.toolUseId,
            toolName: row.toolName,
            content: row.content,
            skipGallery: true,
            replayImagePaths: row.imagePaths,
          });
          break;
        case "compaction": {
          this.nextTool = row.nextTool;
          const index = markers.findIndex((m) => m.afterUserTurns === this.userTurns);
          const marker = index < 0 ? undefined : markers.splice(index, 1)[0];
          this.restored.push({
            type: "context_compaction",
            provider: "antigravity",
            id: marker?.id ?? row.uuid,
            timestamp: row.timestamp ?? marker?.timestamp,
            trigger: marker?.trigger ?? row.compaction.trigger,
            preTokens: marker?.preTokens,
            postTokens: marker?.postTokens,
            summary: marker?.summary ?? row.compaction.summary,
          });
          break;
        }
      }
    }
  }

  private get matched(): boolean {
    return this.cursor > 0 && this.cursor === this.expected.length;
  }

  private isAfterCheckpoint(message: ServerMessage): boolean {
    if (message.type === "user_input") return true;
    if (message.type !== "assistant") return false;
    const tool = message.message.content.find((block) => block.type === "tool_use");
    if (!tool) return true;
    const next = this.nextTool;
    if (!next || tool.name !== next.name) return false;
    if (next.id) return tool.id === next.id;
    // Current agy logs usually have no call id. A matching name alone
    // cannot disambiguate a repeated tool from an unabridged ACP replay.
    const sameCall = (block: AssistantContent) =>
      block.type === "tool_use" && block.name === next.name &&
      isDeepStrictEqual(block.input, next.input);
    return Object.keys(next.input).length > 0 && sameCall(tool) &&
      !this.restored.some((row) =>
        row.type === "assistant" && row.message.content.some(sameCall),
      );
  }

  /** Hold one message past the last text: ACP might replay its tools too. */
  accept(message: ServerMessage): { messages: ServerMessage[]; throughTurn?: number } | null {
    this.pending.push(message);
    if (message.type === "context_compaction") return null;
    if (this.matched) {
      if (this.isAfterCheckpoint(message)) {
        return { messages: [...this.restored, message], throughTurn: this.userTurns };
      }
      return { messages: this.pending };
    }

    const expected = this.expected[this.cursor];
    if (expected?.role === "user" && message.type === "user_input") {
      if (message.text !== expected.text) return { messages: this.pending };
    } else if (expected?.role === "assistant" && message.type === "assistant") {
      const { id, content } = message.message;
      const step = /^antigravity:step-(\d+)$/.exec(id)?.[1];
      if (
        (step && expected.id !== `antigravity:log:${step}`) ||
        content.length !== 1 ||
        content[0].type !== "text" ||
        content[0].text !== expected.text
      ) return { messages: this.pending };
    } else {
      return { messages: this.pending };
    }
    this.cursor++;
    return null;
  }

  finish(): ServerMessage[] {
    return this.matched ? this.restored : this.pending;
  }
}
