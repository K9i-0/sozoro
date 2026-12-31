import { createHash } from "node:crypto";
import type { ServerMessage } from "./parser.js";
import { imagePlaceholder, type SessionHistoryContentItem, type SessionHistoryMessage } from "./sessions-index.js";

/** What an ACP agent sent, live or as a replay, in the shape of a transcript row. */
export function acpTranscriptRow(
  msg: ServerMessage,
  replayImagePaths?: string[],
): SessionHistoryMessage | undefined {
  if (msg.type === "user_input") {
    return {
      role: "user",
      ...(msg.userMessageUuid ? { uuid: msg.userMessageUuid } : {}),
      ...(msg.timestamp ? { timestamp: msg.timestamp } : {}),
      ...(msg.isMeta ? { isMeta: true } : {}),
      ...(msg.imageCount ? { imageCount: msg.imageCount } : {}),
      ...(msg.images?.length ? { images: msg.images } : {}),
      ...(msg.attachments?.length ? { attachments: msg.attachments } : {}),
      content: msg.text,
    };
  }
  if (msg.type === "assistant") {
    const blocks: SessionHistoryContentItem[] = msg.message.content.map(
      (block) =>
        block.type === "text"
          ? { ...block }
          : block.type === "thinking"
            ? { type: "thinking", thinking: block.thinking }
            : {
                type: "tool_use",
                id: block.id,
                name: block.name,
                input: block.input,
              },
    );
    return {
      role: "assistant",
      uuid: msg.messageUuid ?? msg.message.id,
      content: blocks,
    };
  }
  if (msg.type === "tool_result") {
    return {
      role: "tool_result",
      toolUseId: msg.toolUseId,
      ...(replayImagePaths ? { imagePaths: replayImagePaths } : {}),
      ...(msg.toolName ? { toolName: msg.toolName } : {}),
      ...(msg.images?.length ? { images: msg.images } : {}),
      content: msg.content,
    };
  }
  if (msg.type === "context_compaction") {
    return {
      role: "compaction",
      ...(msg.id ? { uuid: msg.id } : {}),
      ...(msg.timestamp ? { timestamp: msg.timestamp } : {}),
      compaction: {
        ...(msg.trigger ? { trigger: msg.trigger } : {}),
        ...(msg.preTokens !== undefined ? { preTokens: msg.preTokens } : {}),
        ...(msg.postTokens !== undefined ? { postTokens: msg.postTokens } : {}),
        ...(msg.summary ? { summary: msg.summary } : {}),
      },
      content: "",
    };
  }
  return undefined;
}

// Stored rows can differ from live ones: Antigravity's disk log groups a
// parallel batch into one planner row, whereas ACP replays individual calls
// interleaved with their results. Only user and assistant utterances form a
// common, ordered cursor across those formats.
function utterance(row: SessionHistoryMessage): string | undefined {
  if (row.role === "user" && typeof row.content === "string") {
    // Sent with only an image: empty when live, a placeholder when stored.
    if (!row.content.trim() || row.content === imagePlaceholder(1)) return undefined;
    return "user:" + row.content;
  }
  if (row.role === "assistant" && Array.isArray(row.content)) {
    const text = row.content.find((block) => block.type === "text")?.text?.trim();
    if (text) return "assistant:" + text;
  }
  return undefined;
}

function isSameToolRow(a: SessionHistoryMessage, b: SessionHistoryMessage): boolean {
  if (a.role !== b.role) return false;
  if (a.role === "tool_result") return !!a.toolUseId && a.toolUseId === b.toolUseId;
  const callId = (row: SessionHistoryMessage) =>
    Array.isArray(row.content)
      ? row.content.find((block) => block.type === "tool_use")?.id
      : undefined;
  return callId(a) !== undefined && callId(a) === callId(b);
}

function toolCallIds(row: SessionHistoryMessage): string[] {
  if (!Array.isArray(row.content)) return [];
  return row.content.flatMap((block) => (block.type === "tool_use" && block.id ? [block.id] : []));
}

function advanceDigest(digest: string, text: string): string {
  return createHash("sha256").update(digest).update(text).digest("hex");
}

/** Keep a bounded live tail and a constant-size fingerprint of evicted text. */
export function trimAcpTranscript(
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
export function restoreAcpTranscript(
  stored: SessionHistoryMessage[],
  retained: SessionHistoryMessage[],
  evictedDigest: string,
): SessionHistoryMessage[] {
  if (!retained.length) return stored;
  const anchor = retained.findIndex((row) => utterance(row) !== undefined);
  let digest = "";
  // The rows between the last evicted utterance and the one after it.
  let end = 0;
  let next = stored.length;
  for (let i = 0; i < stored.length; i++) {
    const text = utterance(stored[i]);
    if (text === undefined) continue;
    if (digest === evictedDigest) {
      // Without an utterance to compare, this one came after the live rows.
      if (anchor >= 0 && text !== utterance(retained[anchor])) return retained;
      next = i;
      break;
    }
    digest = advanceDigest(digest, text);
    end = i + 1;
  }
  if (digest !== evictedDigest || !end) return retained;
  // Inside an exceptionally long tool batch only a tool id can tell where to
  // join. Stop at the last evicted utterance if the ids differ.
  const between = stored.slice(end, next);
  const join = anchor === 0
    ? between.length
    : between.findIndex((row) => isSameToolRow(row, retained[0]));
  const prefix = stored.slice(0, end + Math.max(join, 0));
  // Stored batches can span the join, even in rows without text.
  const liveIds = new Set(retained.flatMap(toolCallIds));
  const restored = prefix.flatMap((row): SessionHistoryMessage[] => {
    if (!Array.isArray(row.content) || !liveIds.size) return [row];
    const content = row.content.filter(
      (block) => block.type !== "tool_use" || !block.id || !liveIds.has(block.id),
    );
    if (content.length === row.content.length) return [row];
    return content.length ? [{ ...row, content }] : [];
  });
  return [...restored, ...retained];
}
