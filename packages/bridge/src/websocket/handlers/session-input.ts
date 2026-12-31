import { randomUUID } from "node:crypto";
import { WebSocket } from "ws";
import type { QueuedSessionInput, SessionInfo } from "../../session.js";
import { appendAttachmentBlock, attachmentBlockOf, type StoredAttachment } from "../../attachment-store.js";
import { SdkProcess } from "../../sdk-process.js";
import { CodexProcess } from "../../codex-process.js";
import { isAcpProcess, providerLabel } from "../../acp-provider-registry.js";
import type { AcpSessionProcess, InputAdmission } from "../../acp-provider.js";
import { AntigravityProcess } from "../../antigravity-process.js";
import { summarizeMediaAttachments } from "../../media-attachments.js";
import type {
  ClientMessage,
  MediaAttachmentInput,
  MediaAttachmentSummary,
  ServerMessage,
} from "../../parser.js";
import { nextCodexUserTurnUuid } from "../shared.js";
import type { BridgeWebSocketServer } from "../../websocket.js";
import {
  interruptAndRetract,
  interruptSession,
  editUserMessage,
} from "../rewind-fork.js";
import { hasInputConflictSince } from "../session-state.js";

function validateAndSummarizeMediaAttachments(
  attachments: MediaAttachmentInput[],
  session: { provider: string; process: unknown },
): { summaries: MediaAttachmentSummary[] } | { error: string } {
  if (!(session.process instanceof AntigravityProcess)) {
    return {
      error:
        "Media attachments (PDF, audio, video) are currently supported only for Antigravity sessions.",
    };
  }
  if (session.process.isReady && !session.process.supportsMediaAttachments) {
    return {
      error:
        "This version of Antigravity CLI does not support PDF, audio, or video attachments (requires agy 1.5.27+).",
    };
  }
  return summarizeMediaAttachments(attachments);
}

// A transport replacement can resend an input while the first socket is
// still waiting for a steer or replay. Serialize only copies of the same id.
// The session records receipts separately from its short history window.
const pendingDeliveries = new WeakMap<SessionInfo, Map<string, Promise<void>>>();

function acknowledgeExistingInput(
  server: BridgeWebSocketServer,
  session: SessionInfo,
  ws: WebSocket,
  clientMessageId: string,
): boolean {
  const sessionId = session.id;
  if (session.queuedInput?.clientMessageId === clientMessageId) {
    server.sendQueueState(ws, sessionId, session);
    server.send(ws, {
      type: "input_ack",
      sessionId,
      clientMessageId,
      acceptedSeq: session.historyRevision,
      queued: true,
    });
    return true;
  }
  const entry = session.historyEntries.find(
    ({ message }) =>
      message.type === "user_input" && message.clientMessageId === clientMessageId,
  );
  const receipt = entry?.seq ?? session.inputReceipts?.get(clientMessageId);
  if (receipt === undefined) return false;
  if (typeof receipt !== "number") {
    // A cancelled queue item or a rewound turn must stay removed.
    server.send(ws, {
      type: "input_rejected",
      sessionId,
      clientMessageId,
      reason: "Input was removed",
    });
    return true;
  }
  // Restore the actual turn, including any image references and provider
  // UUID. A retry can be older than the current session revision.
  if (entry) server.send(ws, { ...entry.message, sessionId, historySeq: entry.seq });
  server.send(ws, {
    type: "input_ack",
    sessionId,
    clientMessageId,
    acceptedSeq: receipt,
    queued: false,
  });
  return true;
}

function admit(session: SessionInfo): InputAdmission | undefined {
  const acp: AcpSessionProcess | undefined =
    isAcpProcess(session.process) ? session.process : undefined;
  return acp?.admitInput?.();
}

export async function handleInput(
  server: BridgeWebSocketServer,
  msg: Extract<ClientMessage, { type: "input" }>,
  ws: WebSocket,
  echoInput: boolean,
): Promise<void> {
  // Keep a message from another session from taking the next turn while
  // the user's input waits on replay, gallery reads or earlier output.
  const session = server.resolveSession(msg.sessionId);
  if (!session) return deliverUserInput(server, msg, ws, echoInput, session);
  const admission = admit(session);
  const id = msg.clientMessageId;
  const pending =
    pendingDeliveries.get(session) ?? new Map<string, Promise<void>>();
  if (id) {
    pendingDeliveries.set(session, pending);
    while (pending.has(id)) await pending.get(id);
    if (
      server.resolveSession(session.id) === session &&
      acknowledgeExistingInput(server, session, ws, id)
    ) {
      return;
    }
  }
  // Optional calls: test doubles of the manager do not have these.
  server.sessionManager.beginUserInput?.(session.id);
  try {
    const delivery = deliverUserInput(server, msg, ws, echoInput, session, admission);
    if (id) pending.set(id, delivery);
    await delivery;
  } finally {
    if (id) pending.delete(id);
    server.sessionManager.endUserInput?.(session.id);
  }
}

async function deliverUserInput(
  server: BridgeWebSocketServer,
  msg: Extract<ClientMessage, { type: "input" }>,
  ws: WebSocket,
  echoInput: boolean,
  session: SessionInfo | undefined,
  admission?: InputAdmission,
): Promise<void> {
  const clientMessageId = msg.clientMessageId;
  const unavailable = (message: string): void => {
    const sessionId = session?.id ?? msg.sessionId;
    if (sessionId && (clientMessageId || session?.provider === "claude")) {
      server.send(ws, { type: "input_rejected", sessionId, clientMessageId, reason: message });
    }
    server.send(ws, { type: "error", sessionId, message });
  };
  if (!session) {
    const pendingInputs = msg.sessionId
      ? server.pendingClaudeResumeInputs.get(ws)?.get(msg.sessionId)
      : undefined;
    if (pendingInputs) {
      pendingInputs.push(msg);
      return;
    }
    return unavailable("No active session. Send 'start' first.");
  }
  const provider = providerLabel(session.provider);
  const stopped = `${provider} session is not running. Start it again.`;
  let text = msg.text;
  const baseSeq = msg.baseSeq;
  const codexSkills = msg.skills ?? (msg.skill ? [msg.skill] : []);
  const codexMentions = msg.mentions ?? [];

  // Normalize images: support new `images` array and legacy single-image fields
  let images: Array<{ base64: string; mimeType: string }> = [];
  if (msg.images && msg.images.length > 0) {
    images = msg.images;
  } else if (msg.imageBase64 && msg.mimeType) {
    // Legacy single-image fallback
    images = [{ base64: msg.imageBase64, mimeType: msg.mimeType }];
  }

  // Resolve legacy gallery inputs before deciding where to deliver them.
  // Otherwise a slow lookup can lose the input slot to a second message.
  const fromGallery = !images.length && !!msg.imageId;
  if (fromGallery && msg.imageId) {
    const image = await server.galleryStore?.getImageAsBase64(msg.imageId).catch(() => null);
    if (!image) return unavailable("The selected gallery image is unavailable.");
    images = [image];
  }
  // Agents get images without a blank text, so the history must not keep one.
  if (images.length > 0 && !text.trim()) text = "";
  if (msg.fileAttachments?.length) {
    const files: StoredAttachment[] = [];
    for (const { id } of msg.fileAttachments) {
      const file = session.attachmentFolder &&
        await server.attachmentStore.resolve(session.attachmentFolder, id);
      if (!file) return unavailable("An attached file is no longer on the Bridge. Attach it again.");
      files.push(file);
    }
    // Part of the text, as the provider stores it: history then shows the
    // same message after a resume.
    text = appendAttachmentBlock(text, files);
    server.sessionManager.rememberAttachments(session);
  }
  if (isAcpProcess(session.process)) {
    // Nothing may yield here without a reason: an interrupt right behind the
    // input has to find it sent.
    if (admission?.pending) {
      await admission.pending;
    } else if (session.process.isReplaying) {
      await session.process.waitUntilReady().catch(() => {});
    }
    if (!session.process.isRunning && !server.sessionManager.isUsageLimited(session.id)) {
      return unavailable(stopped);
    }
    // Prior assistant output belongs above this input.
    if (session.process.isRunning) session.process.flushPendingOutput();
  }
  if (server.sessionManager.hasPendingMessages(session.id)) {
    await server.sessionManager.waitForPendingMessages(session.id);
  }
  // All asynchronous preparation must precede the busy/conflict checks.
  // Two distinct sends can wait on the same history drain. Only the first
  // can take the current Codex resolver, the other must steer or queue.
  if (server.resolveSession(session.id) !== session) return unavailable(stopped);
  // Before the message is recorded, so that a refused one can be sent again.
  if (admission?.refused) return unavailable(`Not sent: ${admission.refused}`);
  if (admission?.interrupted) return unavailable("Not sent: the session was interrupted.");
  const usageLimited = server.sessionManager.isUsageLimited(session.id);
  if (
    !usageLimited &&
    session.status !== "starting" &&
    session.process.isRunning === false
  ) {
    return unavailable(stopped);
  }
  // Snapshot busy state before dispatch. We prefer the actual enqueue
  // result returned by SdkProcess sendInput* below, but keep this as a
  // fallback for test doubles and async paths.
  const isAgentBusySnapshot =
    session.provider === "claude" && !session.process.isWaitingForInput;

  // Validate non-image media attachments (PDF / audio / video, Antigravity 1.5.27+)
  const attachments: MediaAttachmentInput[] =
    msg.attachments && msg.attachments.length > 0 ? msg.attachments : [];
  let attachmentSummaries: MediaAttachmentSummary[] | undefined;
  if (attachments.length > 0) {
    const checked = validateAndSummarizeMediaAttachments(attachments, session);
    if ("error" in checked) {
      server.send(ws, {
        type: "input_rejected",
        sessionId: session.id,
        ...(clientMessageId ? { clientMessageId } : {}),
        reason: checked.error,
      });
      server.send(ws, {
        type: "error",
        sessionId: session.id,
        message: checked.error,
      });
      return;
    }
    attachmentSummaries = checked.summaries;
  }

  // Add user_input to in-memory history.
  // The SDK stream does NOT emit user messages, so session.history would
  // otherwise lack them.  This ensures get_history responses include user
  // messages and replaceEntries on the client side preserves them.
  // Flutter already shows the user bubble optimistically. For Codex we
  // echo the accepted user_input back with its synthetic UUID so the live
  // bubble becomes rewindable/forkable without requiring a stop+resume.
  //
  // Register images in the image store so they can be served via HTTP
  // when the client re-enters the session and loads history.
  let imageRefs:
    | Array<{ id: string; url: string; mimeType: string }>
    | undefined;
  if (images.length > 0 && server.imageStore) {
    imageRefs = [];
    for (const img of images) {
      const ref = server.imageStore.registerFromBase64(
        img.base64,
        img.mimeType,
      );
      if (ref) imageRefs.push(ref);
    }
    if (imageRefs.length === 0) imageRefs = undefined;
  }

  if (
    clientMessageId &&
    baseSeq !== undefined &&
    hasInputConflictSince(server, session, baseSeq)
  ) {
    server.send(ws, {
      type: "input_rejected",
      sessionId: session.id,
      clientMessageId,
      reason: "conflict",
    });
    return;
  }

  const delivery = msg.delivery;
  const sdkTurnActive =
    session.provider === "claude"
      ? (session.process as Partial<Pick<SdkProcess, "isTurnActive">>)
          .isTurnActive
      : undefined;
  // ACP steers the running turn when it gets a prompt, so a
  // message is held back only when the client asks for a delivery.
  const turnActive =
    isAcpProcess(session.process)
      ? session.process.isTurnActive
      : session.provider === "codex"
      ? !session.process.isWaitingForInput
      : typeof sdkTurnActive === "boolean"
        ? sdkTurnActive
        : isAgentBusySnapshot;
  // Older clients omit `delivery`: Codex queues and Claude keeps the
  // legacy interrupt-and-send path below.
  const holdForDelivery =
    usageLimited || (turnActive &&
    (delivery !== undefined || session.provider === "codex"));

  if (holdForDelivery) {
    const pendingInput: QueuedSessionInput = {
      itemId: randomUUID(),
      ...(clientMessageId ? { clientMessageId } : {}),
      text,
      createdAt: new Date().toISOString(),
      ...(session.provider === "codex"
        ? { userMessageUuid: nextCodexUserTurnUuid(session) }
        : {}),
      ...(images.length > 0 ? { imageCount: images.length, images } : {}),
      ...(imageRefs ? { imageRefs } : {}),
      ...(attachments.length > 0
        ? { attachments, attachmentSummaries }
        : {}),
      ...(codexSkills.length > 0 ? { skills: codexSkills } : {}),
      ...(codexMentions.length > 0 ? { mentions: codexMentions } : {}),
    };

    let outcome: "steered" | "queued" | "rejected";
    if (delivery === "steer" && !usageLimited) {
      outcome = await server.sessionManager.steerInput(
        session.id,
        pendingInput,
      );
    } else if (session.queuedInput) {
      outcome = "rejected";
    } else {
      outcome = server.sessionManager.queueInput(session.id, pendingInput)
        ? "queued"
        : "rejected";
    }

    if (outcome === "rejected") {
      server.send(ws, {
        type: "input_rejected",
        sessionId: session.id,
        ...(clientMessageId ? { clientMessageId } : {}),
        reason: "Queue is full",
      });
      return;
    }
    if (!fromGallery && images.length > 0 && server.galleryStore && session.projectPath) {
      for (const img of images) {
        server.galleryStore
          .addImageFromBase64(
            img.base64,
            img.mimeType,
            session.projectPath,
            msg.sessionId,
          )
          .catch((err) => {
            console.warn(
              `[ws] Failed to persist queued image to gallery: ${err}`,
            );
          });
      }
    }
    server.send(ws, {
      type: "input_ack",
      sessionId: session.id,
      ...(clientMessageId ? { clientMessageId } : {}),
      acceptedSeq: session.historyRevision,
      queued: outcome === "queued",
    });
    server.broadcastSessionList();
    return;
  }

  if (session.process.isRunning === false) return unavailable(stopped);
  const userEntry = server.sessionManager.appendHistory(session.id, {
    type: "user_input",
    text,
    ...(session.provider === "codex"
      ? { userMessageUuid: nextCodexUserTurnUuid(session) }
      : {}),
    ...(clientMessageId ? { clientMessageId } : {}),
    timestamp: new Date().toISOString(),
    ...(images.length > 0 ? { imageCount: images.length } : {}),
    ...(imageRefs ? { images: imageRefs } : {}),
    ...(attachmentSummaries?.length ? { attachments: attachmentSummaries } : {}),
  } as ServerMessage);
  const acceptedSeq = userEntry?.seq ?? session.historyRevision;

  // An ACK cannot populate the sender's cache with image URLs or attachment summaries.
  if (userEntry && (session.provider === "codex" || echoInput || images.length > 0 || attachments.length > 0 || attachmentBlockOf(text))) {
    server.send(ws, {
      ...userEntry.message,
      sessionId: session.id,
      historySeq: acceptedSeq,
    } as ServerMessage & { sessionId: string; historySeq: number });
  }
  if (userEntry) {
    server.broadcastSessionMessage(
      session.id,
      {
        ...userEntry.message,
        historySeq: acceptedSeq,
      } as ServerMessage & { historySeq: number },
      ws,
    );
  }

  // Persist images to Gallery Store asynchronously (fire-and-forget)
  if (!fromGallery && images.length > 0 && server.galleryStore && session.projectPath) {
    for (const img of images) {
      server.galleryStore
        .addImageFromBase64(
          img.base64,
          img.mimeType,
          session.projectPath,
          msg.sessionId,
        )
        .catch((err) => {
          console.warn(`[ws] Failed to persist image to gallery: ${err}`);
        });
    }
  }

  if (isAcpProcess(session.process)) {
    const accepted = session.process.sendInput(
      text,
      images.length > 0 ? images : undefined,
      attachments.length > 0 ? attachments : undefined,
    );
    if (!accepted) return unavailable(stopped);
    server.send(ws, {
      type: "input_ack",
      sessionId: session.id,
      ...(clientMessageId ? { clientMessageId } : {}),
      acceptedSeq,
      queued: false,
    });
    return;
  }

  // Codex input path
  if (session.provider === "codex") {
    const codexProc = session.process as CodexProcess;
    if (images.length > 0) {
      codexProc.sendInputStructured(text, {
        images,
        skills: codexSkills,
        mentions: codexMentions,
      });
    } else if (codexSkills.length > 0 || codexMentions.length > 0) {
      codexProc.sendInputStructured(text, {
        skills: codexSkills,
        mentions: codexMentions,
      });
    } else {
      codexProc.sendInput(text);
    }
    server.send(ws, {
      type: "input_ack",
      sessionId: session.id,
      ...(clientMessageId ? { clientMessageId } : {}),
      acceptedSeq,
      queued: false,
    });
    return;
  }

  // Claude Code input path — enqueue first, then interrupt if busy
  const claudeProc = session.process as SdkProcess;
  let wasQueued = false;
  let shouldInterrupt = false;
  if (images.length > 0) {
    console.log(
      `[ws] Sending message with ${images.length} inline Base64 image(s)`,
    );
    if (typeof claudeProc.dispatchInputWithImages === "function") {
      const result = claudeProc.dispatchInputWithImages(text, images);
      wasQueued = result.queued;
      shouldInterrupt = result.shouldInterrupt;
    } else {
      const result = claudeProc.sendInputWithImages(text, images);
      wasQueued =
        typeof result === "boolean" ? result : isAgentBusySnapshot;
      shouldInterrupt = wasQueued;
    }
  } else {
    if (typeof claudeProc.dispatchInput === "function") {
      const result = claudeProc.dispatchInput(text);
      wasQueued = result.queued;
      shouldInterrupt = result.shouldInterrupt;
    } else {
      const result = session.process.sendInput(text);
      wasQueued =
        typeof result === "boolean" ? result : isAgentBusySnapshot;
      shouldInterrupt = wasQueued;
    }
  }

  // Acknowledge receipt so the client can mark the message state.
  // queued=true means the input was enqueued instead of being consumed
  // immediately by the SDK stream.
  server.send(ws, {
    type: "input_ack",
    sessionId: session.id,
    ...(clientMessageId ? { clientMessageId } : {}),
    acceptedSeq,
    queued: wasQueued,
  });

  if (shouldInterrupt) {
    console.log(
      `[ws] Agent is busy — will queue input and interrupt current turn`,
    );
    claudeProc.interrupt();
  }
}

/**
 * Changing or sending a queued message is input like any other. Resolves to
 * undefined, once reported, when it must not follow a refused mode.
 */
async function changeQueuedInput<T>(
  server: BridgeWebSocketServer,
  ws: WebSocket,
  session: SessionInfo,
  change: () => T | Promise<T>,
): Promise<T | undefined> {
  const admission = admit(session);
  if (!admission?.pending) return change();
  const release = server.sessionManager.holdQueuedInput(session.id);
  try {
    await admission.pending;
    if (!admission.refused) return await change();
    server.send(ws, {
      type: "error",
      sessionId: session.id,
      message: `The queued message stays as it was: ${admission.refused}`,
    });
    server.broadcastSessionList();
    return undefined;
  } finally {
    release();
  }
}

export async function handleUpdateQueuedInput(
  server: BridgeWebSocketServer,
  msg: Extract<ClientMessage, { type: "update_queued_input" }>,
  ws: WebSocket,
): Promise<void> {
  const session = server.resolveSession(msg.sessionId);
  if (!session) {
    server.send(ws, {
      type: "error",
      sessionId: msg.sessionId,
      message: "No active session.",
    });
    return;
  }
  if (!msg.text.trim()) {
    server.send(ws, {
      type: "error",
      sessionId: msg.sessionId,
      message: "Queued message cannot be empty.",
    });
    return;
  }
  const success = await changeQueuedInput(server, ws, session, () =>
    server.sessionManager.updateQueuedInput(
      session.id,
      msg.itemId,
      msg.text,
      { skills: msg.skills ?? [], mentions: msg.mentions ?? [] },
    ));
  if (success === undefined) return;
  if (!success) {
    server.send(ws, {
      type: "error",
      sessionId: msg.sessionId,
      message: "Queued message not found.",
      errorCode: "queued_input_not_found",
    });
    return;
  }
  server.broadcastSessionList();
}

export async function handleCancelQueuedInput(
  server: BridgeWebSocketServer,
  msg: Extract<ClientMessage, { type: "cancel_queued_input" }>,
  ws: WebSocket,
): Promise<void> {
  const session = server.resolveSession(msg.sessionId);
  if (!session) {
    server.send(ws, {
      type: "error",
      sessionId: msg.sessionId,
      message: "No active session.",
    });
    return;
  }
  const success = server.sessionManager.cancelQueuedInput(
    session.id,
    msg.itemId,
  );
  if (!success) {
    server.send(ws, {
      type: "error",
      sessionId: msg.sessionId,
      message: "Queued message not found.",
      errorCode: "queued_input_not_found",
    });
    return;
  }
  server.broadcastSessionList();
}

export async function handleSteerQueuedInput(
  server: BridgeWebSocketServer,
  msg: Extract<ClientMessage, { type: "steer_queued_input" }>,
  ws: WebSocket,
): Promise<void> {
  const session = server.resolveSession(msg.sessionId);
  if (!session) {
    server.send(ws, {
      type: "error",
      sessionId: msg.sessionId,
      message: "No active session.",
    });
    return;
  }
  const result = await changeQueuedInput(server, ws, session, () =>
    server.sessionManager.steerQueuedInput(session.id, msg.itemId));
  if (!result) return;
  if (!result.ok) {
    server.send(ws, {
      type: "error",
      sessionId: msg.sessionId,
      message: result.error,
      errorCode:
        result.error === "Queued message not found."
          ? "queued_input_not_found"
          : "queued_input_steer_failed",
    });
    return;
  }
  server.broadcastSessionList();
}

export async function handleSteerSessionMessages(
  server: BridgeWebSocketServer,
  msg: Extract<ClientMessage, { type: "steer_session_messages" }>,
  ws: WebSocket,
): Promise<void> {
  const session = server.resolveSession(msg.sessionId);
  if (!session) {
    server.send(ws, {
      type: "error",
      sessionId: msg.sessionId,
      message: "No active session.",
    });
    return;
  }
  const result = await server.sessionManager.steerSessionMessages(
    session.id,
    msg.itemId,
  );
  if (!result.ok) {
    server.send(ws, {
      type: "error",
      sessionId: msg.sessionId,
      message: result.error,
      errorCode:
        result.error === "Waiting message not found."
          ? "session_message_not_found"
          : "session_message_steer_failed",
    });
    return;
  }
  server.broadcastSessionList();
}

export async function handleInterrupt(
  server: BridgeWebSocketServer,
  msg: Extract<ClientMessage, { type: "interrupt" }>,
  ws: WebSocket,
): Promise<void> {
  const session = server.resolveSession(msg.sessionId);
  if (!session) {
    server.send(ws, {
      type: "error",
      sessionId: msg.sessionId,
      message: "No active session.",
    });
    return;
  }
  if (msg.target === "background_tasks" && session.provider === "claude") {
    // Background tasks only: the running turn, if any, continues.
    (session.process as SdkProcess).stopBackgroundTasks();
    return;
  }
  server.sessionManager.noteUserInterrupt?.(session.id);
  const turnOnly = msg.target === "turn";
  if (msg.retract === true) {
    interruptAndRetract(server, ws, session, { turnOnly }).catch((err) => {
      console.warn(
        `[ws] Failed to retract interrupted prompt: ${err instanceof Error ? err.message : String(err)}`,
      );
    });
    return;
  }
  interruptSession(session, turnOnly);
}

export async function handleEditMessage(
  server: BridgeWebSocketServer,
  msg: Extract<ClientMessage, { type: "edit_message" }>,
  ws: WebSocket,
): Promise<void> {
  await editUserMessage(server, ws, msg);
}
