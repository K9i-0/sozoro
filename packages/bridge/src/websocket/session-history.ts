import { WebSocket } from "ws";
import {
  MAX_HISTORY_PER_SESSION,
  type HistoryEntry,
  type SessionInfo,
} from "../session.js";
import { CodexProcess, CodexRpcError, codexStubbedItemIds } from "../codex-process.js";
import { CopilotProcess } from "../copilot-process.js";
import { restoreAcpTranscript } from "../acp-transcript.js";
import { AntigravityProcess } from "../antigravity-process.js";
import { generatedImageResultPaths } from "../antigravity-images.js";
import { readAntigravityTranscriptFile } from "../antigravity-sessions.js";
import { readCopilotTranscript } from "../copilot-sessions.js";
import type { AssistantContent, ServerMessage, SubagentRef } from "../parser.js";
import {
  getClaudeSubagentHistory,
  getCodexSessionHistory,
  getSessionHistory,
  codexThreadToSessionHistory,
  type SessionHistoryMessage,
  extractMessageImages,
  imagePlaceholder,
} from "../sessions-index.js";
import type { ImageRef } from "../image-store.js";
import {
  assistantTextBlocks,
  hasMarkdownImages,
  type AssistantImageRef,
} from "../markdown-images.js";
import { countCodexHistoryUserTurns } from "./shared.js";
import type { BridgeWebSocketServer } from "../websocket.js";
import {
  sendCodexCurrentSettings,
  sendBackgroundTasksState,
  sendCodexGoalState,
} from "./session-state.js";

/**
 * The restored messages for this client: the newest ones only when it loads
 * older ones itself.
 */
export async function splitPastHistoryMessages(
  server: BridgeWebSocketServer,
  ws: WebSocket,
  session: SessionInfo,
): Promise<{
  pastMessages: unknown[];
  historyMessages: ServerMessage[];
  olderHistoryAvailable: boolean;
}> {
  const { rows, dropped } = newestHistoryRows(
    server,
    ws,
    session.pastMessages ?? [],
  );
  return {
    ...(await server.preparePastHistoryMessages(session, rows, dropped)),
    olderHistoryAvailable: dropped > 0,
  };
}

/**
 * The newest rows when the client asked for a `historyWindow`, else all.
 * None of them is before index `from`.
 */
function newestHistoryRows<T>(
  server: BridgeWebSocketServer,
  ws: WebSocket,
  rows: readonly T[],
  from = 0,
): { rows: readonly T[]; dropped: number } {
  const limit = server.clientHistoryWindows.get(ws);
  if (limit === undefined) return { rows, dropped: 0 };
  const dropped = Math.max(from, rows.length - limit);
  return { rows: dropped > 0 ? rows.slice(dropped) : rows, dropped };
}

/**
 * A Codex thread keeps only the beginning of tool output from before its
 * latest compaction. A transcript page has all of it, so a client that loads
 * pages starts at the compaction.
 */
function newestCodexEntries(
  server: BridgeWebSocketServer,
  ws: WebSocket,
  entries: readonly HistoryEntry[],
): { rows: readonly HistoryEntry[]; dropped: number } {
  const compaction = entries
    .map((entry) => entry.message.type)
    .lastIndexOf("context_compaction");
  return newestHistoryRows(server, ws, entries, Math.max(0, compaction));
}

/**
 * Full provider transcript for the read-only transcript screen. Unlike the
 * live history window it is not trimmed, and it keeps compaction markers.
 * The caller owns the array: later messages are not added to it.
 */
export async function sessionTranscriptMessages(
  server: BridgeWebSocketServer,
  session: SessionInfo,
): Promise<SessionHistoryMessage[]> {
  if (session.provider === "codex") {
    const threadId = codexThreadIdForSession(session);
    if (!threadId) return [];
    if (session.codexInitialHistoryPending) {
      return (session.pastMessages ?? []) as SessionHistoryMessage[];
    }
    return getCodexThreadHistoryFromRpc(
        server,
      threadId,
      session.projectPath,
      session.process instanceof CodexProcess ? session.process : undefined,
    );
  }
  if (session.provider === "antigravity") {
    const live = session.acpTranscript?.slice() ?? [];
    if (!session.claudeSessionId || (live.length && session.acpEvictedDigest === undefined)) {
      return live;
    }
    return withStoredTranscript(session, readAntigravityTranscriptFile(session.claudeSessionId, {
      cwd: session.projectPath,
    }));
  }
  if (session.provider === "copilot") {
    // A resumed session has replayed everything, a new one has seen it all.
    if (!session.claudeSessionId || session.acpEvictedDigest === undefined) {
      return session.acpTranscript?.slice() ?? [];
    }
    return withStoredTranscript(session, readCopilotTranscript(
      session.claudeSessionId,
      session.worktreePath ?? session.projectPath,
    ));
  }
  // The legacy field holds the provider's own ID. An adapter without a
  // transcript reader must never use it to look up another CLI's history.
  if (session.provider !== "claude" || !session.claudeSessionId) return [];
  return getSessionHistory(session.claudeSessionId);
}

/** The session has no such sub-agent, or does not know it yet. */
export class SubagentNotFoundError extends Error {
  constructor() {
    super("Sub-agent not found");
  }
}

async function subagentTranscriptMessages(
  session: SessionInfo,
  ref: SubagentRef,
): Promise<SessionHistoryMessage[]> {
  let messages: SessionHistoryMessage[] | undefined;
  if (session.process instanceof CopilotProcess) {
    messages = session.process.subagentTranscript(ref);
  } else if (session.provider === "claude" && session.claudeSessionId) {
    messages = await getClaudeSubagentHistory(session.claudeSessionId, ref);
  }
  if (!messages) throw new SubagentNotFoundError();
  return messages;
}

function codexParentThreadId(thread: Record<string, unknown>): string | undefined {
  if (typeof thread.parentThreadId === "string") return thread.parentThreadId;
  // Codex versions that only name the parent in the source of the thread.
  const source = thread.source as
    | { subAgent?: { thread_spawn?: { parent_thread_id?: unknown } } }
    | undefined;
  const parent = source?.subAgent?.thread_spawn?.parent_thread_id;
  return typeof parent === "string" ? parent : undefined;
}

/** Sub-agents can start others, but not without end. */
const MAX_SUBAGENT_DEPTH = 10;

/**
 * A Codex sub-agent is a thread of its own. Only one that this session or one
 * of its sub-agents started is read: any other thread is a different session.
 */
async function codexSubagentThreadId(
  process: CodexProcess,
  ownThreadId: string,
  ref: SubagentRef,
): Promise<string> {
  let id: string | undefined = ref.agentId;
  for (let depth = 0; id && depth < MAX_SUBAGENT_DEPTH; depth++) {
    const thread = await process.readThread(id, false).catch((err: unknown) => {
      // Codex answers so for an id it does not know.
      if (err instanceof CodexRpcError) throw new SubagentNotFoundError();
      throw err;
    });
    id = codexParentThreadId(thread);
    if (id === ownThreadId) return ref.agentId as string;
  }
  throw new SubagentNotFoundError();
}

/** Puts the stored rows in front of those the live transcript still holds. */
async function withStoredTranscript(
  session: SessionInfo,
  reading: Promise<SessionHistoryMessage[]>,
): Promise<SessionHistoryMessage[]> {
  // The process can append or trim rows while the stored ones are being read.
  const retained = session.acpTranscript?.slice() ?? [];
  const digest = session.acpEvictedDigest;
  const stored = await reading;
  return digest === undefined
    ? stored
    : restoreAcpTranscript(stored, retained, digest);
}

/**
 * Read one transcript page. Codex history keeps only a prefix of tool output
 * before the latest compaction, so the page's tool items are read again in
 * full. Row indexes do not depend on output length, so the page's rows must
 * match in both reads; otherwise the thread changed in between.
 */
export async function sessionTranscriptPage(
  server: BridgeWebSocketServer,
  session: SessionInfo,
  range: TranscriptRange,
  subagent?: SubagentRef,
): Promise<TranscriptPage> {
  const own = session.process instanceof CodexProcess ? session.process : undefined;
  if (!subagent || session.provider !== "codex" || (own && own.isRunning !== false)) {
    return readTranscriptPage(server, session, range, own, subagent);
  }
  // The session outlives its process, and its sub-agents stay readable.
  const active = server.getActiveCodexProcess();
  const process = active ?? (await server.createStandaloneCodexProcess(session.projectPath));
  try {
    return await readTranscriptPage(server, session, range, process, subagent);
  } finally {
    if (!active) process.stop();
  }
}

type TranscriptRange = (
  roles: SessionHistoryMessage["role"][],
) => { start: number; end: number };

interface TranscriptPage {
  messages: SessionHistoryMessage[];
  start: number;
  end: number;
  total: number;
}

async function readTranscriptPage(
  server: BridgeWebSocketServer,
  session: SessionInfo,
  range: TranscriptRange,
  codexProcess: CodexProcess | undefined,
  subagent?: SubagentRef,
): Promise<TranscriptPage> {
  let threadId = session.provider === "codex"
    ? codexThreadIdForSession(session)
    : undefined;
  if (threadId && subagent && codexProcess) {
    threadId = await codexSubagentThreadId(codexProcess, threadId, subagent);
  }
  let transcript: SessionHistoryMessage[];
  let stubbed: ReadonlySet<string> | undefined;
  if (threadId && (subagent || !session.codexInitialHistoryPending)) {
    ({ messages: transcript, stubbedItemIds: stubbed } =
      await readCodexThreadHistoryFromRpc(
        server,
        threadId,
        session.projectPath,
        codexProcess,
      ));
  } else if (subagent) {
    transcript = await subagentTranscriptMessages(session, subagent);
  } else {
    transcript = await sessionTranscriptMessages(server, session);
  }
  const { start, end } = range(transcript.map((message) => message.role));
  let messages = transcript.slice(start, end);
  const fullItemIds = threadId
    ? codexToolItemIds(messages, stubbed)
    : new Set<string>();
  if (threadId && fullItemIds.size > 0) {
    const full = await readCodexThreadHistoryFromRpc(
      server,
      threadId,
      session.projectPath,
      codexProcess,
      fullItemIds,
    );
    // A running turn may append rows between the reads; only the page itself
    // has to line up.
    const fullPage = full.messages.slice(start, end);
    const key = (message: SessionHistoryMessage) =>
      `${message.role}\u0000${message.uuid ?? ""}\u0000${message.toolUseId ?? ""}`;
    if (
      fullPage.length !== messages.length ||
      fullPage.some((message, index) => key(message) !== key(messages[index]))
    ) {
      throw new Error("Codex history changed while reading; retry");
    }
    messages = fullPage;
  }
  return { messages, start, end, total: transcript.length };
}

function codexToolItemIds(
  messages: SessionHistoryMessage[],
  stubbed: ReadonlySet<string> | undefined,
): Set<string> {
  const ids = new Set<string>();
  const add = (id: unknown) => {
    if (typeof id === "string" && (!stubbed || stubbed.has(id))) ids.add(id);
  };
  for (const message of messages) {
    add(message.toolUseId);
    if (Array.isArray(message.content)) {
      for (const item of message.content) {
        if (item.type === "tool_use") add(item.id);
      }
    }
  }
  return ids;
}

export function codexThreadIdForSession(session: SessionInfo): string | undefined {
  if (session.provider !== "codex") return undefined;
  if (session.claudeSessionId) return session.claudeSessionId;
  if (session.process instanceof CodexProcess) {
    return session.process.sessionId ?? undefined;
  }
  return undefined;
}

export function applyCodexCanonicalHistoryBaseline(
  server: BridgeWebSocketServer,
  session: SessionInfo,
  history: SessionHistoryMessage[],
  canonicalEntries: HistoryEntry[],
): void {
  const orderedRevision = session.codexOrderedHistoryRevision ?? 0;
  const orderedEntries = session.codexOrderedHistoryEntries ?? [];
  const liveEntries: HistoryEntry[] = [
    ...orderedEntries,
    ...session.historyEntries.filter((entry) => entry.seq > orderedRevision),
  ].map((entry) => ({
    seq: entry.seq,
    message: entry.message,
  }));
  const latestUserInput = session.codexLatestUserInput;
  const latestUserKeys = latestUserInput
    ? server.codexHistoryMessageIdentityKeys(latestUserInput)
    : [];
  if (
    latestUserInput &&
    !liveEntries.some(
      (entry) =>
        entry.message === latestUserInput ||
        (entry.message.type === "user_input" &&
          server.codexHistoryMessageIdentityKeys(entry.message).some((key) =>
            latestUserKeys.includes(key),
          )),
    )
  ) {
    const historySeq = (latestUserInput as Record<string, unknown>)
      .historySeq;
    const latestSeq = typeof historySeq === "number" ? historySeq : 0;
    const latestEntry: HistoryEntry = {
      seq: latestSeq,
      message: latestUserInput,
    };
    // Insert chronologically (or right after the previous ordered window) so
    // the latest user input does not jump canonicalCursor past earlier turns
    // still sitting in codexOrderedHistoryEntries.
    const insertAt =
      latestSeq > 0
        ? liveEntries.findIndex((entry) => entry.seq > latestSeq)
        : orderedEntries.length;
    if (insertAt === -1) {
      liveEntries.push(latestEntry);
    } else {
      liveEntries.splice(insertAt, 0, latestEntry);
    }
  }
  // Codex does not preserve the app's send id. Carry it across a verified
  // match even if the canonical order places a steer before its live tools.
  const localInputs = new Map<string, Extract<ServerMessage, { type: "user_input" }>>();
  for (const { message } of liveEntries) {
    if (message.type === "user_input" && message.userMessageUuid && message.clientMessageId) {
      localInputs.set(message.userMessageUuid, message);
    }
  }
  const canonicalUserUuids = new Set<string>();
  for (const entry of canonicalEntries) {
    const message = entry.message;
    if (message.type === "user_input" && message.userMessageUuid) {
      canonicalUserUuids.add(message.userMessageUuid);
      const local = localInputs.get(message.userMessageUuid);
      // The thread has a placeholder for the text of a message with only images.
      const sameText = local && (local.text === message.text ||
        (!local.text.trim() && !!local.imageCount && message.text === imagePlaceholder(local.imageCount)));
      if (!message.clientMessageId && sameText) {
        entry.message = { ...message, clientMessageId: local.clientMessageId };
      }
    }
  }

  seedCodexCanonicalUserTurnUuidMap(session, history);

  const merged: Array<{ message: ServerMessage; retained: boolean }> = [];
  const seenCanonicalIdKeys = new Set<string>();
  let canonicalCursor = 0;
  let hasCanonicalAnchor = false;
  let canMatchAssistantContent = false;
  const appendCanonicalUntil = (endExclusive: number): void => {
    while (canonicalCursor < endExclusive) {
      const message = canonicalEntries[canonicalCursor].message;
      merged.push({ message, retained: false });
      for (const key of server.codexHistoryMessageIdentityKeys(message)) {
        if (isCanonicalIdIdentityKey(key)) {
          seenCanonicalIdKeys.add(key);
        }
      }
      canonicalCursor += 1;
      hasCanonicalAnchor = true;
      if (message.type === "user_input") {
        canMatchAssistantContent = true;
      }
    }
  };

  for (let liveIndex = 0; liveIndex < liveEntries.length; liveIndex++) {
    const liveEntry = liveEntries[liveIndex];
    const matchIndex = findCodexCanonicalMatchIndex(
        server,
      canonicalEntries,
      liveEntry.message,
      canonicalCursor,
      canMatchAssistantContent,
    );
    if (matchIndex === -1) {
      // A canonical copy may already sit behind the cursor (e.g. input steered
      // into a running turn ahead of a tool call, or entries retained from an
      // earlier snapshot window). Never re-insert an entity with an explicit
      // ID that canonical history already emitted.
      const liveKeys = server.codexHistoryMessageIdentityKeys(
        liveEntry.message,
      );
      const alreadyListed = liveKeys.some(
        (key) => isCanonicalIdIdentityKey(key) && seenCanonicalIdKeys.has(key),
      );
      if (alreadyListed) continue;
      let nextMatchIndex = -1;
      for (
        let nextLiveIndex = liveIndex + 1;
        nextLiveIndex < liveEntries.length;
        nextLiveIndex++
      ) {
        nextMatchIndex = findCodexCanonicalMatchIndex(
            server,
          canonicalEntries,
          liveEntries[nextLiveIndex].message,
          canonicalCursor,
          canMatchAssistantContent,
        );
        if (nextMatchIndex !== -1) break;
      }
      if (nextMatchIndex !== -1) {
        appendCanonicalUntil(nextMatchIndex);
      } else if (!hasCanonicalAnchor) {
        appendCanonicalUntil(canonicalEntries.length);
      }
      if (shouldRetainCodexLiveHistoryMessage(liveEntry.message)) {
        merged.push({ message: liveEntry.message, retained: true });
      }
      continue;
    }

    appendCanonicalUntil(matchIndex + 1);
  }
  appendCanonicalUntil(canonicalEntries.length);

  const retainedMessages: ServerMessage[] = [];
  const retainedEntries: HistoryEntry[] = [];
  let canonicalRevision = 0;
  const previousRevision = session.historyRevision;
  const requiresNewBaselineRevision = previousRevision > 0;
  const targetRevision = requiresNewBaselineRevision
    ? Math.max(merged.length, previousRevision + 1)
    : merged.length;
  const sequenceOffset = targetRevision - merged.length;
  const mergedEntries = merged.map(({ message, retained }, index) => {
    const seq = sequenceOffset + index + 1;
    if (retained) {
      (message as Record<string, unknown>).historySeq = seq;
      retainedMessages.push(message);
      retainedEntries.push({ seq, message });
    } else {
      canonicalRevision = seq;
    }
    return { seq, message };
  });
  canonicalEntries.splice(0, canonicalEntries.length, ...mergedEntries);

  session.codexOrderedHistoryEntries =
    buildCodexOrderedHistoryWindow(mergedEntries);
  session.codexOrderedHistoryRevision = targetRevision;

  session.pastMessages = history;
  session.history = retainedMessages;
  session.historyEntries = retainedEntries;
  session.historyRevision = targetRevision;
  session.codexCanonicalHistoryRevision = canonicalRevision;
  session.codexHistoryResetRevision = targetRevision;
  session.historyLowWatermark =
    retainedEntries[0]?.seq ?? session.historyRevision + 1;

  if (session.pendingCodexUserEchoUuids) {
    for (const uuid of canonicalUserUuids) {
      session.pendingCodexUserEchoUuids.delete(uuid);
    }
    for (const uuid of [...session.pendingCodexUserEchoUuids]) {
      const stillLive = retainedMessages.some(
        (message) =>
          message.type === "user_input" && message.userMessageUuid === uuid,
      );
      if (!stillLive) session.pendingCodexUserEchoUuids.delete(uuid);
    }
  }
}

export function buildCodexOrderedHistoryWindow(
  entries: HistoryEntry[],
): HistoryEntry[] {
  if (entries.length <= MAX_HISTORY_PER_SESSION) {
    return entries.map((entry) => ({
      seq: entry.seq,
      message: entry.message,
    }));
  }

  const tail = entries.slice(-MAX_HISTORY_PER_SESSION);
  if (tail.some((entry) => entry.message.type === "user_input")) {
    return tail;
  }

  let latestUser: HistoryEntry | undefined;
  for (let index = entries.length - 1; index >= 0; index--) {
    if (entries[index].message.type === "user_input") {
      latestUser = entries[index];
      break;
    }
  }
  return latestUser
    ? [latestUser, ...entries.slice(-(MAX_HISTORY_PER_SESSION - 1))]
    : tail;
}

export function findCodexCanonicalMatchIndex(
  server: BridgeWebSocketServer,
  canonicalEntries: HistoryEntry[],
  liveMessage: ServerMessage,
  start: number,
  allowAssistantContentMatch: boolean,
): number {
  const liveKeys = server.codexHistoryMessageIdentityKeys(liveMessage);
  if (liveKeys.length > 0) {
    for (let index = start; index < canonicalEntries.length; index++) {
      const canonicalKeys = server.codexHistoryMessageIdentityKeys(
        canonicalEntries[index].message,
      );
      if (liveKeys.some((key) => canonicalKeys.includes(key))) return index;
    }
  }

  if (!allowAssistantContentMatch || liveMessage.type !== "assistant") {
    return -1;
  }
  const liveContent = historyValueKey(liveMessage.message.content);
  for (let index = start; index < canonicalEntries.length; index++) {
    const canonicalMessage = canonicalEntries[index].message;
    if (canonicalMessage.type === "user_input") break;
    if (
      canonicalMessage.type === "assistant" &&
      historyValueKey(canonicalMessage.message.content) === liveContent
    ) {
      return index;
    }
  }
  return -1;
}

export function seedCodexCanonicalUserTurnUuidMap(
  session: SessionInfo,
  history: SessionHistoryMessage[],
): void {
  if (session.provider !== "codex") return;
  for (const message of history) {
    if (
      message.role !== "user" ||
      !message.rawItemId ||
      !message.uuid
    ) {
      continue;
    }
    session.codexUserTurnUuidByRawId ??= new Map<string, string>();
    session.codexUserTurnUuidByRawId.set(message.rawItemId, message.uuid);
  }
}

export function shouldRetainCodexLiveHistoryMessage(message: ServerMessage): boolean {
  return !(
    message.type === "system" &&
    (message as Record<string, unknown>).subtype === "tip"
  );
}

function isCanonicalIdIdentityKey(key: string): boolean {
  return (
    !key.startsWith("assistant-content:") &&
    !key.startsWith("tool-result-content:")
  );
}

export function historyValueKey(value: unknown): string {
  try {
    return JSON.stringify(value);
  } catch {
    return String(value);
  }
}

export async function sendCodexCanonicalHistorySnapshot(
  server: BridgeWebSocketServer,
  ws: WebSocket,
  sessionId: string,
  session: SessionInfo,
): Promise<boolean> {
  try {
    const thread = await server.codexCanonicalHistoryEntries(session);
    if (!thread) return false;
    const { rows: entries, dropped } = newestCodexEntries(server, ws, thread);
    server.send(ws, {
      type: "history_snapshot",
      sessionId,
      fromSeq: entries[0]?.seq ?? session.historyRevision + 1,
      toSeq: session.historyRevision,
      messages: [...entries],
      status: session.status,
      reason: "reset",
      ...(dropped > 0 ? { olderHistoryAvailable: true } : {}),
    } satisfies Extract<ServerMessage, { type: "history_snapshot" }>);
    sendCodexCurrentSettings(server, ws, sessionId, session);
    server.sendQueueState(ws, sessionId, session);
    sendBackgroundTasksState(server, ws, sessionId, session);
    sendCodexGoalState(server, ws, sessionId, session);
    server.sendCachedCommands(ws, sessionId, session);
    return true;
  } catch (err) {
    server.send(ws, {
      type: "error",
      sessionId,
      message: `Failed to read Codex thread history: ${
        err instanceof Error ? err.message : String(err)
      }`,
    });
    return true;
  }
}

export async function sendCodexCanonicalLegacyHistory(
  server: BridgeWebSocketServer,
  ws: WebSocket,
  sessionId: string,
  session: SessionInfo,
): Promise<boolean> {
  try {
    const thread = await server.codexCanonicalHistoryEntries(session);
    if (!thread) return false;
    const { rows: entries, dropped } = newestCodexEntries(server, ws, thread);
    server.send(ws, {
      type: "history",
      messages: entries.map((entry) => entry.message),
      sessionId,
      ...(dropped > 0 ? { olderHistoryAvailable: true } : {}),
    } as Record<string, unknown>);
    sendCodexCurrentSettings(server, ws, sessionId, session);
    server.send(ws, {
      type: "status",
      status: session.status,
      sessionId,
    } as Record<string, unknown>);
    server.sendQueueState(ws, sessionId, session);
    sendBackgroundTasksState(server, ws, sessionId, session);
    sendCodexGoalState(server, ws, sessionId, session);
    server.sendCachedCommands(ws, sessionId, session);
    return true;
  } catch (err) {
    server.send(ws, {
      type: "error",
      sessionId,
      message: `Failed to read Codex thread history: ${
        err instanceof Error ? err.message : String(err)
      }`,
    });
    return true;
  }
}

export function shouldResetCodexHistoryDelta(
  server: BridgeWebSocketServer,
  session: SessionInfo,
  sinceSeq: number,
  resultKind: "delta" | "snapshot",
): boolean {
  if (!codexThreadIdForSession(session)) return false;
  const resetRevision = session.codexHistoryResetRevision ??
    session.codexCanonicalHistoryRevision;
  if (typeof resetRevision !== "number") return true;
  if (sinceSeq < resetRevision) return true;
  return resultKind === "snapshot";
}

export async function codexHistoryToServerMessages(
  server: BridgeWebSocketServer,
  session: SessionInfo,
  history: SessionHistoryMessage[],
): Promise<ServerMessage[]> {
  const messages: ServerMessage[] = [];
  for (const item of history) {
    const converted = await server.codexHistoryMessageToServerMessage(
      session,
      item,
    );
    if (converted) messages.push(converted);
  }
  return messages;
}

export function sessionHistoryText(content: SessionHistoryMessage["content"]): string {
  if (typeof content === "string") return content;
  if (!Array.isArray(content)) return "";
  return content
    .map((item) => {
      if (item.type === "text" && typeof item.text === "string") {
        return item.text;
      }
      if (item.type === "thinking" && typeof item.thinking === "string") {
        return item.thinking;
      }
      return "";
    })
    .filter((text) => text.length > 0)
    .join("\n");
}

export function sessionHistoryAssistantContent(
  content: SessionHistoryMessage["content"],
): AssistantContent[] {
  if (typeof content === "string") {
    return content.trim().length > 0
      ? [{ type: "text", text: content }]
      : [];
  }
  if (!Array.isArray(content)) return [];
  const items: AssistantContent[] = [];
  for (const item of content) {
    if (item.type === "text" && typeof item.text === "string") {
      items.push({ type: "text", text: item.text, ...(item.asyncInput ? { asyncInput: item.asyncInput } : {}) });
    } else if (
      item.type === "thinking" &&
      typeof item.thinking === "string"
    ) {
      items.push({ type: "thinking", thinking: item.thinking });
    } else if (
      item.type === "tool_use" &&
      typeof item.id === "string" &&
      typeof item.name === "string"
    ) {
      items.push({
        type: "tool_use",
        id: item.id,
        name: item.name,
        input: item.input ?? {},
      });
    }
  }
  return items;
}

export function sessionHistorySingleToolUseId(
  content: SessionHistoryMessage["content"],
): string | undefined {
  if (!Array.isArray(content) || content.length !== 1) return undefined;
  const item = content[0];
  return item.type === "tool_use" && typeof item.id === "string"
    ? item.id
    : undefined;
}

export async function registerPastUserMessageImages(
  server: BridgeWebSocketServer,
  session: SessionInfo,
  msg: Record<string, unknown>,
): Promise<ImageRef[]> {
  const existingImages = Array.isArray(msg.images)
    ? (msg.images as ImageRef[])
    : [];
  if (!server.imageStore) return [...existingImages];
  const refs: ImageRef[] = [...existingImages];

  if (Array.isArray(msg.imagePaths)) {
    const paths = msg.imagePaths.filter(
      (path): path is string => typeof path === "string" && path.length > 0,
    );
    if (paths.length > 0) {
      refs.push(
        ...(await server.imageStore.registerImages(paths, session.projectPath)),
      );
    }
  }

  if (Array.isArray(msg.imageBase64)) {
    for (const image of msg.imageBase64) {
      const rawImage = image as Record<string, unknown>;
      if (
        typeof rawImage.data !== "string" ||
        typeof rawImage.mimeType !== "string"
      ) {
        continue;
      }
      const ref = server.imageStore.registerFromBase64(
        rawImage.data,
        rawImage.mimeType,
      );
      if (ref) refs.push(ref);
    }
  }

  const messageUuid = typeof msg.uuid === "string" ? msg.uuid : undefined;
  const providerSessionId = session.claudeSessionId;
  if (
    (session.provider === "claude" || session.provider === "codex") &&
    refs.length === 0 &&
    messageUuid &&
    providerSessionId
  ) {
    try {
      const extracted = await extractMessageImages(
        providerSessionId,
        messageUuid,
      );
      for (const image of extracted) {
        const ref = server.imageStore.registerFromBase64(
          image.base64,
          image.mimeType,
        );
        if (ref) refs.push(ref);
      }
    } catch (err) {
      console.warn(
        `[ws] Failed to restore user message images for ${messageUuid}: ${
          err instanceof Error ? err.message : String(err)
        }`,
      );
    }
  }

  return uniqueImageRefs(refs);
}

function uniqueImageRefs(refs: ImageRef[]): ImageRef[] {
  return [...new Map(refs.map((ref) => [ref.id, ref])).values()];
}

/** Re-registers markdown-embedded images when history is restored. */
export async function resolveAssistantImages(
  server: BridgeWebSocketServer,
  session: SessionInfo,
  content: unknown,
): Promise<AssistantImageRef[]> {
  if (!server.assistantImageResolver) return [];
  const texts = assistantTextBlocks(content);
  if (!hasMarkdownImages(texts)) return [];
  return server.assistantImageResolver(texts, session.projectPath);
}

export async function registerPastToolResultImages(
  server: BridgeWebSocketServer,
  session: SessionInfo,
  msg: Record<string, unknown>,
): Promise<ImageRef[]> {
  const existingImages = Array.isArray(msg.images)
    ? (msg.images as ImageRef[])
    : [];
  if (!server.imageStore) return [...existingImages];

  const paths = new Set<string>();
  if (Array.isArray(msg.imagePaths)) {
    for (const path of msg.imagePaths) {
      if (typeof path === "string" && path.length > 0) paths.add(path);
    }
    if (session.provider === "antigravity") {
      const dir = session.process instanceof AntigravityProcess
        ? session.process.artifactDirectory
        : undefined;
      const refs = await server.imageStore.registerArtifactImages([...paths], dir);
      return refs.length ? refs : existingImages;
    }
  }

  const content = typeof msg.content === "string" ? msg.content : "";
  if (content) {
    const outputs = session.provider === "antigravity" && msg.toolName === "ImageGeneration"
      ? generatedImageResultPaths(content)
      : server.imageStore.extractImagePaths(content);
    for (const path of outputs) paths.add(path);
  }

  const refs: ImageRef[] = [...existingImages];
  if (paths.size > 0) {
    refs.push(
      ...(await server.imageStore.registerImages([...paths], session.projectPath)),
    );
  }

  if (Array.isArray(msg.imageBase64)) {
    for (const image of msg.imageBase64) {
      const rawImage = image as Record<string, unknown>;
      if (
        typeof rawImage.data !== "string" ||
        typeof rawImage.mimeType !== "string"
      ) {
        continue;
      }
      const ref = server.imageStore.registerFromBase64(
        rawImage.data,
        rawImage.mimeType,
      );
      if (ref) refs.push(ref);
    }
  }

  return uniqueImageRefs(refs);
}

export async function getCodexThreadHistoryFromRpc(
  server: BridgeWebSocketServer,
  threadId: string,
  projectPath?: string,
  preferredProcess?: CodexProcess,
): Promise<SessionHistoryMessage[]> {
  return (await readCodexThreadHistoryFromRpc(
    server,
    threadId,
    projectPath,
    preferredProcess,
  )).messages;
}

async function readCodexThreadHistoryFromRpc(
  server: BridgeWebSocketServer,
  threadId: string,
  projectPath?: string,
  preferredProcess?: CodexProcess,
  fullItemIds?: ReadonlySet<string>,
): Promise<{
  messages: SessionHistoryMessage[];
  stubbedItemIds?: ReadonlySet<string>;
}> {
  const activeProcess = preferredProcess ?? server.getActiveCodexProcess();
  const process =
    activeProcess ?? (await server.createStandaloneCodexProcess(projectPath));
  const isStandalone = process !== activeProcess;
  try {
    const thread = fullItemIds
      ? await process.readThread(threadId, true, { fullItemIds })
      : await process.readThread(threadId, true);
    return {
      messages: codexThreadToSessionHistory(thread),
      stubbedItemIds: codexStubbedItemIds(thread),
    };
  } catch (err) {
    if (isCodexThreadNotMaterializedError(err)) return { messages: [] };
    throw err;
  } finally {
    if (isStandalone) {
      process.stop();
    }
  }
}

export function isCodexThreadNotMaterializedError(err: unknown): boolean {
  const message = err instanceof Error ? err.message : String(err);
  return (
    message.includes("is not materialized yet") &&
    message.includes("includeTurns is unavailable before first user message")
  );
}

export async function getCodexThreadHistory(
  server: BridgeWebSocketServer,
  threadId: string,
  projectPath?: string,
): Promise<SessionHistoryMessage[]> {
  if (!server.getActiveCodexProcess() && process.env.NODE_ENV === "test") {
    return getCodexSessionHistory(threadId);
  }
  return getCodexThreadHistoryFromRpc(server, threadId, projectPath);
}

export function codexHistoryFromThreadOrFallback(params: {
  thread: unknown;
  expectedUserTurns: number;
  fallback: SessionHistoryMessage[];
}): SessionHistoryMessage[] {
  const messages = codexThreadToSessionHistory(params.thread);
  if (countCodexHistoryUserTurns(messages) >= params.expectedUserTurns) {
    return messages;
  }
  return params.fallback;
}
