import { randomUUID } from "node:crypto";
import { WebSocket } from "ws";
import { parseClientMessage } from "../../parser.js";
import { acpProvider, isAcpProcess, isAcpProvider } from "../../acp-provider-registry.js";
import type { AcpSessionProcess } from "../../acp-provider.js";
import type { ClientMessage, Provider } from "../../parser.js";
import { deriveCodexPermissionsMode } from "../../codex-permissions.js";
import type { SessionInfo } from "../../session.js";
import type { SessionHistoryMessage } from "../../sessions-index.js";
import { renameClaudeSession } from "../../sessions-index.js";
import { CodexProcess } from "../../codex-process.js";
import {
  buildHandoffNoteRequest,
  buildHandoffPrompt,
  handoffSessionTitle,
  handoffAgentName,
  handoffModeFields,
  handoffModeOfSource,
  handoffStartOptions,
  queuedMessageFiles,
  writeHandoffFiles,
  writeHandoffTranscript,
} from "../../session-handoff.js";
import type { BridgeWebSocketServer } from "../../websocket.js";
import { waitForSessionIdle, waitForSessionRunning } from "../rewind-fork.js";
import { sessionTranscriptMessages } from "../session-history.js";
import { workspaceForRuntimeSession } from "../workspaces.js";
import { handleStart } from "./session-start.js";
import { stopSessionAndNotify } from "./session-catalog.js";

const NEW_MESSAGE_MESSAGE =
  "Handoff cancelled: the messages of the original session changed, so it goes on";

/** How long a running turn may take to stop after the interrupt. */
const INTERRUPT_WAIT_MS = 15_000;
/** How long the note request may take to start a turn. */
const NOTE_START_WAIT_MS = 10_000;
/** How long the source agent may take to write the note. */
const NOTE_TURN_WAIT_MS = 180_000;
/** A reply shorter than this is not a usable note. */
const NOTE_MIN_LENGTH = 40;
/** How long an ACP target may take to sign in and open its session. */
const TARGET_READY_WAIT_MS = 120_000;
/** How long the target may take to get its provider session id. */
const NAME_PERSIST_WAIT_MS = 120_000;
const NAME_PERSIST_POLL_MS = 2_000;

/** Timings, replaceable in tests. */
export const handoffTimings = {
  interruptWaitMs: INTERRUPT_WAIT_MS,
  noteStartWaitMs: NOTE_START_WAIT_MS,
  noteTurnWaitMs: NOTE_TURN_WAIT_MS,
  targetReadyWaitMs: TARGET_READY_WAIT_MS,
  namePersistWaitMs: NAME_PERSIST_WAIT_MS,
  namePersistPollMs: NAME_PERSIST_POLL_MS,
};

/** Source sessions with a handoff under way. */
const handoffsInProgress = new Set<string>();

export function isHandoffInProgress(sessionId: string): boolean {
  return handoffsInProgress.has(sessionId);
}

type NoteOutcome =
  | { kind: "note"; text: string }
  /** The source could not write one; the Bridge-built context is used. */
  | { kind: "unavailable"; reason: string }
  /** The user stopped the note turn: keep the source and do not hand off. */
  | { kind: "cancelled" };

/**
 * Stop a session and continue its task in a new session of another provider.
 *
 * The source agent writes a handoff note in one last turn. The Bridge adds
 * the recent conversation and the path of a saved transcript, starts the
 * target in the same directory with that as its first prompt, and stops the
 * source. When the source cannot write the note (usage limit, error, timeout)
 * the target starts from the Bridge-built context alone.
 *
 * With `keepSource` no note is asked for and the source stays open, which is
 * what a session at its usage limit needs. It must not work on the same files
 * by itself later, so what would start it again is moved or called off.
 */
export async function handleHandoffSession(
  server: BridgeWebSocketServer,
  msg: Extract<ClientMessage, { type: "handoff_session" }>,
  ws: WebSocket,
): Promise<void> {
  const sourceSessionId = msg.sessionId;
  const fail = (message: string) => {
    server.send(ws, {
      type: "error",
      sessionId: sourceSessionId,
      message,
      errorCode: "handoff_failed",
    });
  };
  const session = server.sessionManager.get(sourceSessionId);
  if (!session) {
    fail(`Session ${sourceSessionId} not found`);
    return;
  }
  const target = msg.targetProvider;
  if (session.provider === target) {
    fail(`This session already runs in ${handoffAgentName(target)}`);
    return;
  }
  if (handoffsInProgress.has(sourceSessionId)) {
    fail("A handoff of this session is already in progress");
    return;
  }

  const keepSource = msg.keepSource === true;
  handoffsInProgress.add(sourceSessionId);
  // The target gets the queued message, so the source must not start it when
  // its turn is interrupted or its usage limit resets meanwhile.
  const releaseQueue = server.sessionManager.holdQueuedInput(sourceSessionId);
  try {
    const before = inputVersion(session);
    // A running turn is stopped first: the note has to be a turn of its own,
    // and Antigravity would steer the running turn with the request instead.
    if (!isSessionIdle(session)) {
      session.process.interrupt();
      const idle = await waitForSessionIdle(session, handoffTimings.interruptWaitMs);
      if (gotInputSince(session, before)) {
        fail(NEW_MESSAGE_MESSAGE);
        return;
      }
      // Nothing stops the source later, and both would edit the same files.
      if (!idle && keepSource) {
        fail("Handoff failed: the running turn could not be interrupted");
        return;
      }
    }
    if (server.sessionManager.get(sourceSessionId) !== session) {
      fail("The session stopped before it could be handed off");
      return;
    }

    // Read while the source is alive: Codex history comes from its
    // app-server. Reading before the note turn also keeps the note request
    // and its reply out of the conversation given to the target.
    let history: SessionHistoryMessage[] = [];
    try {
      history = await sessionTranscriptMessages(server, session);
    } catch (err) {
      console.warn(`[ws] handoff: could not read the transcript: ${err}`);
      history = session.acpTranscript?.slice() ?? [];
    }
    // Reading can take a while, and the transcript lacks what came meanwhile.
    if (gotInputSince(session, before)) {
      fail(NEW_MESSAGE_MESSAGE);
      return;
    }

    const noteRequestId = randomUUID();
    const note: NoteOutcome = keepSource
      ? { kind: "unavailable", reason: "the source is kept as it is" }
      : await requestHandoffNote(server, session, target, ws, noteRequestId);
    // The request itself is no message the target would miss.
    if (typeof session.inputReceipts?.get(noteRequestId) === "number") before.revision++;
    if (note.kind === "cancelled") {
      fail("Handoff cancelled: the handoff note was interrupted");
      return;
    }
    if (note.kind === "unavailable") {
      console.log(`[ws] handoff: no note from the source (${note.reason})`);
    }
    if (server.sessionManager.get(sourceSessionId) !== session) {
      fail("The session stopped before it could be handed off");
      return;
    }

    let transcriptPath: string | undefined;
    if (history.length > 0) {
      try {
        transcriptPath = await writeHandoffTranscript({
          source: session.provider,
          target,
          history,
        });
      } catch (err) {
        console.warn(`[ws] could not save the transcript: ${err}`);
      }
    }
    const queued = session.queuedInput;
    // The prompt has the queued message as it is now, so also taking it back
    // matters from here on.
    const queuedVersion = inputVersion(session).queued;
    const sourceChanged = () =>
      gotInputSince(session, before) || inputVersion(session).queued !== queuedVersion;
    const queuedFiles = queued
      ? await writeHandoffFiles(queuedMessageFiles(queued))
      : [];
    const prompt = buildHandoffPrompt({
      source: session.provider,
      target,
      history,
      ...(note.kind === "note" ? { note: note.text } : {}),
      ...(msg.instruction ? { instruction: msg.instruction } : {}),
      ...(transcriptPath ? { transcriptPath } : {}),
      ...(queued ? { queued: { text: queued.text, files: queuedFiles } } : {}),
      ...(keepSource
        ? {
            keptSource: {
              usageLimited: isLimitedNow(session),
              ...(server.sessionManager.sessionMessenger ? { sessionId: sourceSessionId } : {}),
            },
          }
        : {}),
    });

    const summary = server.sessionManager
      .list()
      .find((item) => item.id === sourceSessionId);
    const workspace = workspaceForRuntimeSession(server, session);
    // Without a name the target would be titled after the handoff prompt.
    const name = session.name?.trim() || handoffSessionTitle(history);
    const options = await targetStartOptions(
      server,
      session,
      target,
      msg.start,
      summary?.executionMode,
    );
    // These agents sign in and open their session after `handleStart`. Until
    // then the handoff can be called off, and the target must not have begun.
    const promptWhenReady = isAcpProvider(target);
    // The client switches to the target as soon as it is created.
    if (sourceChanged()) {
      fail(NEW_MESSAGE_MESSAGE);
      return;
    }
    const newSessionId = await handleStart(
      server,
      {
        ...options,
        type: "start",
        projectPath: session.projectPath,
        provider: target,
        ...(promptWhenReady ? {} : { initialPrompt: prompt }),
        ...(workspace?.kind === "project" && workspace.projectId
          ? { projectId: workspace.projectId }
          : workspace && workspace.rootPaths.length > 1
            ? { additionalWritableRoots: workspace.rootPaths.slice(1) }
            : session.additionalRoots?.length
              ? { additionalWritableRoots: session.additionalRoots }
              : {}),
        ...(session.worktreePath
          ? {
              existingWorktreePath: session.worktreePath,
              ...(session.worktreeBranch
                ? { worktreeBranch: session.worktreeBranch }
                : {}),
            }
          : {}),
        // The name is carried over, so none is generated.
        ...(name ? { autoRename: false } : {}),
      },
      ws,
      {
        handoffSourceSessionId: sourceSessionId,
        rawInitialPrompt: true,
        ...(name ? { name } : {}),
      },
    );
    // The source keeps running. handleStart has reported the reason, but not
    // to the chat of the source.
    if (!newSessionId) {
      fail(`Handoff failed: ${handoffAgentName(target)} could not be started`);
      return;
    }

    // The client already shows the target, so it is told there as well.
    const stopTarget = (reason: string) => {
      server.send(ws, { type: "error", sessionId: newSessionId, message: reason });
      stopSessionAndNotify(server, newSessionId);
      fail(reason);
    };

    const started = server.sessionManager.get(newSessionId)?.process;
    if (isAcpProcess(started)) {
      // The prompt is not there yet for a Stop in the target to remove.
      const acp: AcpSessionProcess = started;
      const admission = acp.admitInput?.();
      if (!(await isReadyInTime(started.waitUntilReady()))) {
        stopTarget(`Handoff failed: ${handoffAgentName(target)} took too long to start`);
        return;
      }
      if (!started.isRunning) throw new Error(`${handoffAgentName(target)} has ended`);
      if (admission?.interrupted) {
        stopTarget(`Handoff cancelled: ${handoffAgentName(target)} was stopped before it began`);
        return;
      }
    }

    // The target does not know a message sent to the source meanwhile, from
    // another device for example. Two agents must not work on the project, so
    // the one that has the message goes on. The history cannot tell: it is
    // short, and a Codex history read numbers its entries anew.
    if (sourceChanged()) {
      stopTarget(NEW_MESSAGE_MESSAGE);
      return;
    }
    if (name) {
      void server.finishBeforeRestart(persistSessionName(server, newSessionId, name));
    }
    if (!keepSource) stopSessionAndNotify(server, sourceSessionId);
    let delivered = true;
    if (promptWhenReady) {
      const clientMessageId = randomUUID();
      await server.handleClientMessage(
        { type: "input", sessionId: newSessionId, text: prompt, clientMessageId },
        ws,
        true,
      );
      // A refused input is reported to the client, not thrown.
      delivered = server.sessionManager.get(newSessionId)?.inputReceipts
        ?.has(clientMessageId) ?? false;
    }
    if (keepSource && !delivered) {
      fail(`Handoff failed: ${handoffAgentName(target)} did not take the message`);
    } else if (keepSource) {
      // Codex continues an interrupted turn by itself once its limit resets.
      if (session.process instanceof CodexProcess) session.process.cancelRecovery();
      if (session.process.isRunning && !isSessionIdle(session)) session.process.interrupt();
      if (queued && inputVersion(session).queued === queuedVersion) server.sessionManager.cancelQueuedInput(sourceSessionId, queued.itemId);
      server.broadcastSessionList();
    }
  } catch (err) {
    console.error("[ws] handoff failed:", err);
    fail(`Handoff failed: ${err instanceof Error ? err.message : String(err)}`);
  } finally {
    handoffsInProgress.delete(sourceSessionId);
    releaseQueue();
    // Messages held back during the handoff, when the source lives on.
    server.sessionManager.sessionMessenger?.poke(sourceSessionId);
  }
}

/** A limit is only checked again when input waits, so its time can be over. */
function isLimitedNow({ usageLimitUntil }: SessionInfo): boolean {
  return usageLimitUntil !== undefined &&
    (usageLimitUntil === 0 || usageLimitUntil > Date.now());
}

interface InputVersion {
  revision: number;
  /** Changes when the user queues or edits a message, not when it is rescheduled. */
  queued: string | undefined;
}

function inputVersion({ userInputRevision, queuedInput }: SessionInfo): InputVersion {
  return {
    revision: userInputRevision ?? 0,
    queued: queuedInput && `${queuedInput.itemId} ${queuedInput.updatedAt}`,
  };
}

/** A queued message that is gone has been sent, or withdrawn by the user. */
function gotInputSince(session: SessionInfo, before: InputVersion): boolean {
  const now = inputVersion(session);
  return now.revision !== before.revision ||
    (now.queued !== undefined && now.queued !== before.queued);
}

async function isReadyInTime(ready: Promise<void>): Promise<boolean> {
  let timer: NodeJS.Timeout | undefined;
  const late = new Promise<false>((resolve) => {
    timer = setTimeout(() => resolve(false), handoffTimings.targetReadyWaitMs);
  });
  try {
    return await Promise.race([ready.then(() => true), late]);
  } finally {
    clearTimeout(timer);
  }
}

function isSessionIdle(session: SessionInfo): boolean {
  return session.status === "idle" && (session.process.status ?? "idle") === "idle";
}

function executionModeForTarget(
  mode: string | undefined,
): "default" | "acceptEdits" | "fullAccess" {
  return mode === "fullAccess" || mode === "acceptEdits" ? mode : "default";
}

type StartMessage = Extract<ClientMessage, { type: "start" }>;

/**
 * Model, effort and permission mode of the target.
 *
 * The mode follows the source where the target has a counterpart (auto to
 * auto, full access to full access). Everything else, and the mode when
 * there is no counterpart, comes from the start options the app remembers
 * for the target provider. Only legacy providers fall back to the source's
 * execution mode. New ACP providers must advertise any mode we carry over.
 */
async function targetStartOptions(
  server: BridgeWebSocketServer,
  session: SessionInfo,
  target: Provider,
  remembered: Record<string, unknown> | undefined,
  sourceExecutionMode: string | undefined,
): Promise<Partial<StartMessage>> {
  const process = session.process as {
    permissionMode?: string;
    currentModeBeforePlan?: string;
    approvalPolicy?: string;
    approvalsReviewer?: string;
  };
  const codex = session.codexSettings;
  const sourceMode = handoffModeOfSource({
    provider: session.provider,
    permissionMode: process.permissionMode,
    modeBeforePlan: process.currentModeBeforePlan,
    codexPermissionsMode:
      session.provider === "codex"
        ? deriveCodexPermissionsMode({
            codexPermissionsMode: codex?.codexPermissionsMode,
            approvalPolicy: codex?.approvalPolicy ?? process.approvalPolicy,
            approvalsReviewer:
              codex?.approvalsReviewer ?? process.approvalsReviewer,
            sandboxMode: codex?.sandboxMode,
          })
        : undefined,
  });
  let acpModes: readonly string[] | undefined;
  if (isAcpProvider(target) && (sourceMode || target !== "antigravity")) {
    try {
      acpModes = (await acpProvider(target).catalog(server)).permissionModes;
    } catch {
      // Antigravity validates the legacy fallback in start. Other agents
      // receive no mode until they explicitly advertise support.
    }
  }
  const modeFields = handoffModeFields(target, sourceMode, {
    codexAutoReview: !server.codexAutoReviewDisabled,
    acpModes,
    rememberedMode: remembered?.permissionMode,
  });

  const legacy: Partial<StartMessage> = {
    executionMode: executionModeForTarget(sourceExecutionMode),
  };
  if (!remembered) return modeFields ? (modeFields as Partial<StartMessage>) : legacy;

  const options = handoffStartOptions(target, remembered, modeFields);
  // The options come from the app as it stored them. They pass the same
  // check as a `start` sent by the app, so a bad value cannot reach a
  // provider; the mode still carries over when they are refused.
  const checked = parseClientMessage(
    JSON.stringify({ ...options, type: "start", projectPath: session.projectPath }),
  );
  if (!checked || checked.type !== "start") {
    console.warn("[ws] handoff: the remembered start options were not valid");
    return modeFields ? (modeFields as Partial<StartMessage>) : legacy;
  }
  return options as Partial<StartMessage>;
}

/** Ask the source agent for a handoff note and wait for its reply. */
async function requestHandoffNote(
  server: BridgeWebSocketServer,
  session: SessionInfo,
  target: Provider,
  ws: WebSocket,
  clientMessageId: string,
): Promise<NoteOutcome> {
  if (!isSessionIdle(session)) {
    return { kind: "unavailable", reason: "the session is not idle" };
  }
  if (!session.process.isRunning) {
    return { kind: "unavailable", reason: "the agent process is not running" };
  }
  if (server.sessionManager.isUsageLimited(session.id)) {
    return { kind: "unavailable", reason: "the usage limit is reached" };
  }

  await server.handleClientMessage(
    {
      type: "input",
      sessionId: session.id,
      text: buildHandoffNoteRequest(target),
      clientMessageId,
    },
    ws,
    true,
  );
  const requestSeq = session.historyEntries.find(
    (entry) =>
      entry.message.type === "user_input" &&
      entry.message.clientMessageId === clientMessageId,
  )?.seq;
  if (requestSeq === undefined) {
    return { kind: "unavailable", reason: "the note request was not accepted" };
  }

  if (!(await waitForSessionRunning(session, handoffTimings.noteStartWaitMs))) {
    // The reply may already be complete when the turn was very short.
    const early = noteFromHistory(session, requestSeq);
    if (early.kind !== "unavailable") return early;
    return { kind: "unavailable", reason: "the note turn did not start" };
  }
  if (!(await waitForSessionIdle(session, handoffTimings.noteTurnWaitMs))) {
    if (session.process.isRunning) session.process.interrupt();
    await waitForSessionIdle(session, handoffTimings.interruptWaitMs);
    return { kind: "unavailable", reason: "the note turn did not finish" };
  }
  return noteFromHistory(session, requestSeq);
}

/** The reply to the note request, read from the live history. */
function noteFromHistory(session: SessionInfo, requestSeq: number): NoteOutcome {
  let text = "";
  let failed = false;
  for (const entry of session.historyEntries) {
    if (entry.seq <= requestSeq) continue;
    const message = entry.message;
    if (message.type === "assistant") {
      const reply = message.message.content
        .filter((block) => block.type === "text")
        .map((block) => (block as { text: string }).text)
        .join("\n")
        .trim();
      // The last message with text is the note; earlier ones are preamble.
      if (reply) text = reply;
    } else if (message.type === "result") {
      if (message.subtype === "interrupted") return { kind: "cancelled" };
      if (message.subtype === "error") failed = true;
    } else if (message.type === "error") {
      failed = true;
    }
  }
  if (failed) return { kind: "unavailable", reason: "the note turn failed" };
  if (text.length < NOTE_MIN_LENGTH) {
    return { kind: "unavailable", reason: "the reply was empty" };
  }
  return { kind: "note", text };
}

/**
 * Write the carried-over name to the target's own storage. Until that works
 * the name only lives in memory.
 *
 * The provider id appears before the provider has written anything: Codex
 * refuses to name a thread whose rollout is still empty, and a Claude
 * transcript does not exist before the first turn. So a failed attempt is
 * repeated until it succeeds or the wait is over.
 */
export async function persistSessionName(
  server: BridgeWebSocketServer,
  sessionId: string,
  name: string,
): Promise<void> {
  const deadline = Date.now() + handoffTimings.namePersistWaitMs;
  let lastError: unknown;
  while (Date.now() < deadline) {
    const session = server.sessionManager.get(sessionId);
    // Stopped, or renamed by the user in the meantime.
    if (!session || session.name !== name) return;
    // The in-memory name is sufficient for adapters without a name store.
    if (session.provider !== "claude" && session.provider !== "codex" &&
        session.provider !== "antigravity" && session.provider !== "copilot") return;
    const providerSessionId =
      session.claudeSessionId ??
      (session.process instanceof CodexProcess
        ? (session.process.sessionId ?? undefined)
        : undefined);
    if (providerSessionId) {
      try {
        if (session.provider === "copilot") {
          // Waits for the end of the turn by itself.
          await server.sessionManager.storeCopilotName(session, name);
          return;
        }
        if (session.provider === "codex") {
          await (session.process as CodexProcess).renameThread(name);
          return;
        }
        if (session.provider === "antigravity") {
          // The recent-session list picks it up when its cache expires.
          await server.antigravityStore.setName(providerSessionId, name);
          return;
        }
        const saved = await renameClaudeSession(
          session.worktreePath ?? session.projectPath,
          providerSessionId,
          name,
        );
        if (saved) return;
        lastError = "the Claude transcript does not exist yet";
      } catch (err) {
        lastError = err;
      }
    }
    await new Promise((resolve) =>
      setTimeout(resolve, handoffTimings.namePersistPollMs),
    );
  }
  if (lastError !== undefined) {
    console.warn(`[ws] handoff: could not save the session name: ${lastError}`);
  }
}
