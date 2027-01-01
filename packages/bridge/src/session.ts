import type { BridgeWork } from "./idle-restart.js";
import type { TokenUsageStore } from "./token-usage-store.js";
import { keepAttachmentBlock, type AttachmentStore } from "./attachment-store.js";
import { questionOnlyServer, withAsyncQuestion } from "./async-question.js";
import { currentGitBranch } from "./git-project-state.js";
import { randomUUID } from "node:crypto";
import { execFileSync } from "node:child_process";
import { existsSync, readdirSync, readFileSync, realpathSync } from "node:fs";
import { homedir } from "node:os";
import { join, resolve } from "node:path";
import {
  pathToSlug,
  claudeAbandonedBranchUuids,
  claudeQueuedPromptAsUserEntry,
  attachedOnlyText,
  isClaudePromptEntry,
  isCodexUserTurnUuid,
  getClaudeSessionAiTitle,
  renameClaudeSession,
  renameCodexSession,
  saveCodexSessionAdditionalWritableRoots,
  saveCodexSessionProfile,
  type SessionHistoryMessage,
} from "./sessions-index.js";
import {
  SdkProcess,
  type StartOptions,
  type RewindFilesResult,
} from "./sdk-process.js";
import { CLAUDE_PROJECT_UNTRUSTED_ERROR_CODE } from "./claude-project-trust.js";
import {
  CodexProcess,
  normalizeCodexReasoningEffortForModel,
  type CodexStartOptions,
} from "./codex-process.js";
import {
  AntigravityProcess,
  type AntigravitySettings,
} from "./antigravity-process.js";
import { copilotNamingOptions } from "./copilot-assist.js";
import { CopilotProcess } from "./copilot-process.js";
import {
  acpProvider,
  acpSettingsSnapshot,
  isAcpProcess,
  isAcpProvider,
  providerLabel,
  type AcpLaunchOptions,
  type AcpProcess,
} from "./acp-provider-registry.js";
import type { AcpSettings } from "./acp-provider.js";
import { acpTranscriptRow, trimAcpTranscript } from "./acp-transcript.js";
import { generatedImageResultPaths } from "./antigravity-images.js";
import type {
  AntigravityCompactionRecord,
  AntigravityPermissionGrants,
} from "./antigravity-store.js";
import type { AntigravityPermissionRequestedEvent } from "./antigravity-permissions.js";
import type {
  ServerMessage,
  ProcessStatus,
  AssistantToolUseContent,
  AutoReviewMetadata,
  MediaAttachmentInput,
  Provider,
  QueuedInputItem,
  CodexGoal,
  BackgroundTaskInfo,
  AgentActivityState,
  SessionUsage,
} from "./parser.js";
import { isAgentBackgroundTask } from "./parser.js";
import type { ImageRef, ImageStore } from "./image-store.js";
import {
  assistantTextBlocks,
  hasMarkdownImages,
  type AssistantImageResolver,
} from "./markdown-images.js";
import type { GalleryStore, GalleryImageMeta } from "./gallery-store.js";
import { withDerivedCodexPermissionsMode } from "./codex-permissions.js";
import { GoalNotifications } from "./goal-notifications.js";
import { createWorktree, worktreeExists } from "./worktree.js";
import { bridgeDataPathError, isBridgeDataPath } from "./worktree-hook-trust.js";
import {
  SESSION_MESSAGE_HEADER,
  SessionMessenger,
  type SessionTranscriptEntry,
  type SessionInboxState,
  type SessionMessengerOptions,
  type SessionPeer,
  type SessionRef,
  type SessionReplyOutcome,
} from "./session-messaging.js";
import { nextCodexUserTurnUuid } from "./websocket/shared.js";
import { SessionToolRelay } from "./session-tool-relay.js";
import type { WorkerImages } from "./bots/worker-images.js";
import { WorkerMailbox, type WorkerHost } from "./bots/worker-mailbox.js";
import { isWorkerProvider } from "./bots/protocol.js";
import { resolveSessionEnv } from "./session-shell-env.js";
import type { WorkerOrigin } from "./workers/worker-origin.js";
import type { WorktreeStore } from "./worktree-store.js";
import {
  buildAutoRenameTranscript,
  generateAutoRenameName,
} from "./auto-rename.js";

export interface WorktreeOptions {
  useWorktree?: boolean;
  worktreeBranch?: string;
  /** Reuse an existing worktree path (skip creation). */
  existingWorktreePath?: string;
  /**
   * Set by `prepareWorktree`: the worktree was created for this session, and
   * its branch was named after this session id.
   */
  prepared?: { sessionId: string; setupErrors: string[] };
}

export interface SessionCreationOptions {
  /** Keep the session hidden until `releaseDeferredProcessMessages`. */
  deferProcessMessages?: boolean;
  /** Started or resumed by a bot as its worker. */
  botWorker?: boolean;
  /** Started by another session with `start_worker`. */
  sessionWorker?: boolean;
  /** Goes on with a worker's conversation under a new id. */
  continuesWorker?: boolean;
  /** Goes on with the attachments of another session (fork, rewind, handoff). */
  attachmentFolder?: string;
}

export interface SessionInfo {
  id: string;
  /** Started by a bot or another session. A worker cannot start workers. */
  isWorker?: boolean;
  /** Who launched this process as a worker. */
  launchedBy?: "bot" | "session";
  /** All provider roots, including ad-hoc roots outside a saved project. */
  additionalRoots?: string[];
  /** Where the files attached to this conversation are kept; see AttachmentStore. */
  attachmentFolder?: string;
  process: SdkProcess | CodexProcess | AcpProcess;
  provider: Provider;
  history: ServerMessage[];
  historyEntries: HistoryEntry[];
  /** IDs only. Automatic retries can arrive long after the history window moved. */
  inputReceipts?: Map<string, number | "queued" | "removed">;
  historyRevision: number;
  /**
   * Counts recorded user inputs, without those an agent injects itself. Unlike
   * history entries it is never trimmed or renumbered.
   */
  userInputRevision?: number;
  historyLowWatermark: number;
  /** Past conversation loaded from disk on resume (SessionHistoryMessage[]). */
  pastMessages?: unknown[];
  /** Rich replay + live tail, separate from the 100-message chat window. */
  acpTranscript?: SessionHistoryMessage[];
  /** Set on eviction so transcript reads can verify and prepend older stored rows. */
  acpEvictedDigest?: string;
  /**
   * True until the first Codex history response consumes the history already
   * loaded during resume. This also distinguishes a loaded empty history from
   * a session that has not loaded canonical history yet.
   */
  codexInitialHistoryPending?: boolean;
  projectPath: string;
  claudeSessionId?: string;
  /** User-assigned session name (via /rename or mobile rename). */
  name?: string;
  status: ProcessStatus;
  createdAt: Date;
  lastActivityAt: Date;
  gitBranch: string;
  /** If this session uses a worktree, the path to it. */
  worktreePath?: string;
  /** Branch name of the worktree. */
  worktreeBranch?: string;
  /** Codex-specific settings used to start this session (for resume). */
  codexSettings?: {
    profile?: string;
    approvalPolicy?: string;
    approvalsReviewer?: string;
    codexPermissionsMode?: string;
    sandboxMode?: string;
    model?: string;
    modelReasoningEffort?: string;
    serviceTier?: string;
    networkAccessEnabled?: boolean;
    webSearchMode?: string;
    additionalWritableRoots?: string[];
  };
  /** Claude sandbox enabled state (for resume). */
  sandboxEnabled?: boolean;
  /** Zero means the reset is unknown; usage must be checked before sending. */
  usageLimitUntil?: number;
  usageLimitCheckPending?: boolean;
  /** Changes to the queued input that still wait; see holdQueuedInput. */
  queueHolds?: number;
  usageLimitRevision?: number;
  usageLimitTimer?: ReturnType<typeof setTimeout>;
  /** Pending input waiting for the next turn or a usage-limit reset. */
  queuedInput?: QueuedSessionInput;
  /**
   * True once the agent showed output (text, tool use, permission request)
   * after the latest user input. A prompt without output can be retracted.
   */
  turnOutputSinceUserInput?: boolean;
  /**
   * History revision at the last in-place rewind. Clients synced before it
   * hold removed entries and must take a full snapshot.
   */
  historyResetSeq?: number;
  /** Set once [trimHistory] has dropped messages from the live window. */
  olderHistoryDropped?: boolean;
  /** Latest Codex goal state. Kept out of chat history. */
  codexGoal?: CodexGoal | null;
  /** Live Claude background tasks. Kept out of chat history. */
  backgroundTasks?: BackgroundTaskInfo[];
  /** Ephemeral mid-turn live agent activity state. Kept out of chat history. */
  agentActivity?: AgentActivityState | null;
  /** Context window and cost of the conversation. Kept out of chat history. */
  usage?: SessionUsage;
  /** Synthetic Codex user UUIDs waiting for their app-server echo. */
  pendingCodexUserEchoUuids?: Set<string>;
  /** Raw Codex app-server user item ids mapped to valid Sozoro turn UUIDs. */
  codexUserTurnUuidByRawId?: Map<string, string>;
  /** Last Bridge history seq covered by the canonical Codex thread snapshot. */
  codexCanonicalHistoryRevision?: number;
  /** Monotonic revision that invalidates deltas from an older Codex baseline. */
  codexHistoryResetRevision?: number;
  /** Latest Codex user input, retained even when the history tail is trimmed. */
  codexLatestUserInput?: Extract<ServerMessage, { type: "user_input" }>;
  /** Last merged Codex snapshot, retained to preserve live event ordering. */
  codexOrderedHistoryEntries?: HistoryEntry[];
  /** Bridge history revision covered by codexOrderedHistoryEntries. */
  codexOrderedHistoryRevision?: number;
  /** Whether to generate a session name after the first assistant response. */
  autoRename?: boolean;
  autoRenameAttempts?: number;
  autoRenamePending?: boolean;
  /**
   * `name` is the title Claude gave the session, not a name the user chose.
   * Such a name is shown but never saved as the session's custom title.
   */
  nameIsClaudeTitle?: boolean;
  /** A pending look-up of Claude's own title. */
  claudeTitleTimer?: ReturnType<typeof setTimeout>;
}

export interface HistoryEntry {
  seq: number;
  message: ServerMessage;
}

export type HistoryDeltaResult =
  | {
      kind: "delta";
      fromSeq: number;
      toSeq: number;
      entries: HistoryEntry[];
    }
  | {
      kind: "snapshot";
      fromSeq: number;
      toSeq: number;
      entries: HistoryEntry[];
      reason: "compacted" | "reset";
    };

export interface QueuedSessionInput extends QueuedInputItem {
  clientMessageId?: string;
  userMessageUuid?: string;
  images?: Array<{
    base64: string;
    mimeType: string;
  }>;
  imageRefs?: ImageRef[];
  attachments?: MediaAttachmentInput[];
}

export { providerLabel } from "./acp-provider-registry.js";

export interface SessionSummary {
  id: string;
  botOrigin?: { botId: string; operationId: string; name?: string; deleted: boolean; issue?: "failure" | "unknown" };
  /** Who started this worker: a bot (the same as `botOrigin`) or a session. */
  workerOrigin?: WorkerOrigin;
  provider: Provider;
  projectPath: string;
  claudeSessionId?: string;
  /** User-assigned session name. */
  name?: string;
  status: ProcessStatus;
  createdAt: string;
  lastActivityAt: string;
  gitBranch: string;
  lastMessage: string;
  /** Number of live background tasks. Absent when there are none. */
  /** Running Bridge terminals in this session's directory. Absent when none. */
  terminalCount?: number;
  backgroundTaskCount?: number;
  /** The prompt remains open while its foreground work is paused. */
  waitingForBackground?: boolean;
  /** Agents among backgroundTaskCount. Absent when there are none. */
  backgroundAgentCount?: number;
  worktreePath?: string;
  worktreeBranch?: string;
  permissionMode?: string;
  executionMode?: string;
  planMode?: boolean;
  model?: string;
  codexSettings?: {
    profile?: string;
    approvalPolicy?: string;
    approvalsReviewer?: string;
    codexPermissionsMode?: string;
    sandboxMode?: string;
    model?: string;
    modelReasoningEffort?: string;
    serviceTier?: string;
    networkAccessEnabled?: boolean;
    webSearchMode?: string;
    additionalWritableRoots?: string[];
  };
  acpSettings?: AcpSettings;
  antigravitySettings?: AntigravitySettings;
  /** User-selected Claude model, effort and fast mode. */
  claudeSettings?: {
    model?: string;
    effort?: string;
    fastMode?: boolean;
    ultracode?: boolean;
  };
  agentNickname?: string;
  agentRole?: string;
  /** Claude sandbox enabled state. */
  sandboxEnabled?: boolean;
  /** Oldest unresolved user prompt, including permissions and questions. */
  pendingPermission?: {
    toolUseId: string;
    toolName: string;
    input: Record<string, unknown>;
    autoReview?: AutoReviewMetadata;
  };
  queuedInput?: QueuedInputItem;
  /** Messages from other sessions that wait to be delivered. */
  sessionInbox?: SessionInboxState;
  /** Set while the usage limit is reached; no `resetAt` when it is unknown. */
  usageLimit?: { resetAt?: string };
}

export const MAX_HISTORY_PER_SESSION = 100;
const MAX_IDLE_SESSIONS = 30;

export type GalleryImageCallback = (meta: GalleryImageMeta) => void;
export type SessionUpdatedCallback = (sessionId: string) => void;

type ProcessMessageDeliveryState = {
  deferred: boolean;
  discarded: boolean;
  messages: ServerMessage[];
};

function mergeCodexSettings(
  current: SessionInfo["codexSettings"],
  msg: Extract<ServerMessage, { type: "system" }>,
): SessionInfo["codexSettings"] {
  const model = sanitizeCodexModel(msg.model);
  const hasRuntimePermissionUpdate =
    msg.approvalPolicy !== undefined ||
    msg.approvalsReviewer !== undefined ||
    msg.sandboxMode !== undefined;
  const currentSettings = { ...(current ?? {}) };
  if (hasRuntimePermissionUpdate && msg.codexPermissionsMode === undefined) {
    delete currentSettings.codexPermissionsMode;
  }
  const next = {
    ...currentSettings,
    ...(msg.approvalPolicy !== undefined
      ? { approvalPolicy: msg.approvalPolicy }
      : {}),
    ...(msg.approvalsReviewer !== undefined
      ? { approvalsReviewer: msg.approvalsReviewer }
      : {}),
    ...(msg.codexPermissionsMode !== undefined
      ? { codexPermissionsMode: msg.codexPermissionsMode }
      : {}),
    ...(msg.sandboxMode !== undefined ? { sandboxMode: msg.sandboxMode } : {}),
    ...(model !== undefined ? { model } : {}),
    ...(msg.modelReasoningEffort !== undefined
      ? { modelReasoningEffort: msg.modelReasoningEffort }
      : {}),
    ...(msg.serviceTier !== undefined
      ? { serviceTier: msg.serviceTier }
      : {}),
    ...(msg.networkAccessEnabled !== undefined
      ? { networkAccessEnabled: msg.networkAccessEnabled }
      : {}),
    ...(msg.webSearchMode !== undefined
      ? { webSearchMode: msg.webSearchMode }
      : {}),
    ...(msg.additionalWritableRoots !== undefined
      ? { additionalWritableRoots: msg.additionalWritableRoots }
      : {}),
  };

  return Object.values(next).some((value) => value !== undefined)
    ? next
    : current;
}

function sanitizeCodexModel(model: unknown): string | undefined {
  if (typeof model !== "string") return undefined;
  const normalized = model.trim();
  if (!normalized || normalized === "codex") return undefined;
  return normalized;
}

/** Output that makes an interrupted prompt no longer retractable. */
export function isVisibleTurnOutput(msg: ServerMessage): boolean {
  switch (msg.type) {
    case "stream_delta":
      return msg.text.trim().length > 0;
    case "assistant":
      return msg.message.content.some(
        (block) =>
          block.type === "tool_use" ||
          (block.type === "text" && block.text.trim().length > 0),
      );
    case "tool_result":
    case "permission_request":
      return true;
    default:
      return false;
  }
}

export interface RetractableUserInput {
  text: string;
  historySeq: number;
}

function pastMessageText(content: unknown): string {
  if (typeof content === "string") return content;
  if (!Array.isArray(content)) return "";
  return content
    .map((block) =>
      block && typeof block === "object" && (block as { type?: unknown }).type === "text"
        ? String((block as { text?: unknown }).text ?? "")
        : "",
    )
    .join("");
}

export function publicQueuedInput(item?: QueuedSessionInput): QueuedInputItem | undefined {
  if (!item) return undefined;
  return {
    ...(item.clientMessageId ? { clientMessageId: item.clientMessageId } : {}),
    ...(item.waitingForUsageLimit ? { waitingForUsageLimit: true } : {}),
    ...(item.retryAt ? { retryAt: item.retryAt } : {}),
    itemId: item.itemId,
    text: item.text,
    createdAt: item.createdAt,
    ...(item.updatedAt ? { updatedAt: item.updatedAt } : {}),
    ...(item.imageCount ? { imageCount: item.imageCount } : {}),
    ...(item.attachmentSummaries?.length ? { attachmentSummaries: item.attachmentSummaries } : {}),
    ...(item.skills?.length ? { skills: item.skills } : {}),
    ...(item.mentions?.length ? { mentions: item.mentions } : {}),
  };
}

function buildComparablePathSet(paths: readonly string[]): Set<string> {
  const set = new Set<string>();
  for (const raw of paths) {
    const abs = resolve(raw);
    set.add(abs);
    try {
      set.add(realpathSync(abs));
    } catch {
      // File may not exist or be unreadable in tests; lexical path still matches.
    }
  }
  return set;
}

function matchesComparablePathSet(path: string, set: ReadonlySet<string>): boolean {
  const abs = resolve(path);
  if (set.has(abs)) return true;
  try {
    return set.has(realpathSync(abs));
  } catch {
    return false;
  }
}

function sessionPeer(session: SessionInfo): SessionPeer {
  return {
    sessionId: session.id,
    // Unnamed sessions are addressed by agent and id.
    name: session.name?.trim() || `${session.provider}-${session.id}`,
    provider: session.provider,
  };
}

const WORKTREE_SETUP_FAILED = "worktree_setup_failed";

// Codex warnings use the error envelope for display. They carry no turn
// outcome. Runtime errors and unclassified errors still block worker success.
// Worktree setup failures are recorded before the first prompt, not as a turn outcome.
// The same holds for the notice that a project's Claude settings were left out.
function isWorkerTurnError(message: Extract<ServerMessage, { type: "error" }>): boolean {
  return message.errorCode !== "codex_warning" &&
    message.errorCode !== WORKTREE_SETUP_FAILED &&
    message.errorCode !== CLAUDE_PROJECT_UNTRUSTED_ERROR_CODE;
}

/** What the agent said after the prompt recorded at `seq`. */
function replyOutcomeSince(
  session: SessionInfo,
  seq: number,
  strict = false,
): SessionReplyOutcome {
  let text = "";
  let failed = false;
  for (const entry of session.historyEntries) {
    if (entry.seq <= seq) continue;
    const message = entry.message;
    // Input that arrives before the turn's result was steered into it.
    if (message.type === "assistant") {
      const reply = message.message.content
        .filter((block) => block.type === "text")
        .map((block) => (block as { text: string }).text)
        .join("\n")
        .trim();
      // The last message with text is the answer; earlier ones lead up to it.
      if (reply) text = reply;
    } else if (message.type === "result") {
      if (message.subtype === "interrupted") return { kind: "interrupted" };
      if (message.subtype === "error") failed = true;
      // The turn ends here; what follows belongs to the next one.
      break;
    } else if (message.type === "error" && (!strict || isWorkerTurnError(message))) {
      failed = true;
    }
  }
  if (strict && failed) return { kind: "error" };
  if (text) return { kind: "text", text };
  return failed ? { kind: "error" } : { kind: "empty" };
}

/** The latest messages, oldest first, for `read_session`. */
function recentTranscript(
  session: SessionInfo,
  limit: number,
): SessionTranscriptEntry[] {
  const entries: SessionTranscriptEntry[] = [];
  for (let i = session.history.length - 1; i >= 0; i--) {
    if (entries.length >= limit) break;
    const message = session.history[i];
    if (message.type === "assistant") {
      const text = message.message.content
        .filter((block) => block.type === "text")
        .map((block) => (block as { text: string }).text)
        .join("\n")
        .trim();
      if (text) entries.unshift({ role: "assistant", text });
    } else if (message.type === "user_input") {
      const text = message.text.trim() ? message.text : attachedOnlyText(message);
      if (message.isMeta || message.isSynthetic || !text) continue;
      entries.unshift({
        role: SESSION_MESSAGE_HEADER.test(text.split("\n", 1)[0])
          ? "session"
          : "user",
        text,
      });
    }
  }
  // A resumed session, and a Codex session whose history was rebuilt from
  // its thread, keep the earlier conversation here.
  const past = session.pastMessages ?? [];
  for (let i = past.length - 1; i >= 0; i--) {
    if (entries.length >= limit) break;
    const item = past[i] as Partial<SessionHistoryMessage> | null;
    if (!item || item.isMeta) continue;
    if (item.role !== "user" && item.role !== "assistant") continue;
    const text = (
      typeof item.content === "string"
        ? item.content
        : (item.content ?? [])
            .filter((block) => block.type === "text")
            .map((block) => block.text ?? "")
            .join("\n")
    ).trim();
    if (!text) continue;
    entries.unshift({
      role:
        item.role === "assistant"
          ? "assistant"
          : SESSION_MESSAGE_HEADER.test(text.split("\n", 1)[0])
            ? "session"
            : "user",
      text,
    });
  }
  return entries;
}

function needsClaudeUuid(msg: ServerMessage): boolean {
  return msg.type === "user_input" && !msg.isMeta && !msg.isSynthetic &&
    !msg.userMessageUuid && (!!msg.text || !!msg.imageCount);
}

export class SessionManager {
  private sessions = new Map<string, SessionInfo>();
  private processMessageDelivery = new Map<
    string,
    ProcessMessageDeliveryState
  >();
  private pendingMessageDrains = new Map<string, Promise<void>>();
  private onMessage: (sessionId: string, msg: ServerMessage) => void;
  private imageStore: ImageStore | null;
  private galleryStore: GalleryStore | null;
  private onGalleryImage: GalleryImageCallback | null;
  private worktreeStore: WorktreeStore | null;
  private onSessionUpdated: SessionUpdatedCallback | null;
  tokenUsageStore?: TokenUsageStore;
  attachmentStore?: AttachmentStore;
  private assistantImageResolver: AssistantImageResolver | null = null;
  private onAntigravityCompaction:
    | ((claudeSessionId: string, record: AntigravityCompactionRecord) => void)
    | null = null;
  private onAntigravityPermissionGrants:
    | ((claudeSessionId: string, grants: AntigravityPermissionGrants) => void)
    | null = null;
  private onAntigravityPermissionRequested:
    | ((
        sessionId: string,
        projectPath: string,
        event: AntigravityPermissionRequestedEvent,
      ) => void)
    | null = null;
  private onAntigravityPermissionDecided:
    | ((
        toolUseId: string,
        decision: "approved" | "approved_for_session" | "rejected",
      ) => void)
    | null = null;
  private readonly idleSessionTtlMs: number;
  private idleEvictionTimer: ReturnType<typeof setInterval>;
  /** Null unless session messaging is enabled (docs/session-messaging.md). */
  private messenger: SessionMessenger | null = null;
  readonly workers = new WorkerMailbox(this.sessionMessengerHost(true));
  private workerRelay?: SessionToolRelay;
  private workerRelayReady?: Promise<void>;

  /** Worker-only MCP relay when an ACP agent takes no part in messaging. */
  async prepareWorkerRelay(): Promise<void> {
    if (this.sessionToolRelay?.isReady) return;
    this.workerRelay ??= new SessionToolRelay();
    this.workerRelayReady ??= this.workerRelay.start().catch(error => {
      this.workerRelay = undefined;
      this.workerRelayReady = undefined;
      throw error;
    });
    await this.workerRelayReady;
  }
  /** Hands the tools to the ACP agents; null while session messaging is off. */
  private sessionToolRelay: SessionToolRelay | null = null;
  private antigravityMessaging = false;
  private sessionToolTokens = new Map<string, string>();
  private userInputsInFlight = new Map<string, number>();
  /** Sessions whose turn has ended while its output is still being recorded. */
  private endingTurns = new Set<string>();
  private sessionProjectRoots: ((session: SessionInfo) => string[]) | null =
    null;
  private sessionDeliveryBlocked: ((sessionId: string) => boolean) | null =
    null;
  private renameStoredCopilot:
    | ((conversationId: string, name: string) => Promise<boolean>)
    | undefined;
  private isKnownWorker:
    | ((provider: Provider, conversationId: string) => boolean)
    | null = null;

  /** Cache completion entities per provider and effective cwd. */
  private commandCache = new Map<
    string,
    {
      slashCommands: string[];
      slashCommandDescriptions?: Record<string, string>;
      skills: string[];
      skillMetadata?: Array<Record<string, unknown>>;
      apps: string[];
      appMetadata?: Array<Record<string, unknown>>;
      plugins: string[];
      pluginMetadata?: Array<Record<string, unknown>>;
    }
  >();

  /** Returns true when async process message processing is currently queued or running. */
  hasPendingMessages(sessionId: string): boolean {
    return this.pendingMessageDrains.has(sessionId);
  }

  /** Waits for any in-flight async process message processing (e.g. image registration) on a session. */
  async waitForPendingMessages(sessionId: string): Promise<void> {
    const pending = this.pendingMessageDrains.get(sessionId);
    if (pending) await pending;
  }

  /** Enables attaching markdown-embedded images to assistant messages. */
  setAssistantImageResolver(resolver: AssistantImageResolver | null): void {
    this.assistantImageResolver = resolver;
  }

  /** Receives Antigravity compaction records for persistence. */
  setAntigravityCompactionHandler(
    handler:
      | ((claudeSessionId: string, record: AntigravityCompactionRecord) => void)
      | null,
  ): void {
    this.onAntigravityCompaction = handler;
  }

  /** Receives Antigravity session-scoped permission grants for persistence across resumes. */
  setAntigravityPermissionGrantsHandler(
    handler:
      | ((claudeSessionId: string, grants: AntigravityPermissionGrants) => void)
      | null,
  ): void {
    this.onAntigravityPermissionGrants = handler;
  }

  /** Receives Antigravity user-facing permission requests and decisions for approval history. */
  setAntigravityPermissionHistoryHandlers(
    onRequested:
      | ((
          sessionId: string,
          projectPath: string,
          event: AntigravityPermissionRequestedEvent,
        ) => void)
      | null,
    onDecided:
      | ((
          toolUseId: string,
          decision: "approved" | "approved_for_session" | "rejected",
        ) => void)
      | null,
  ): void {
    this.onAntigravityPermissionRequested = onRequested;
    this.onAntigravityPermissionDecided = onDecided;
  }

  constructor(
    onMessage: (sessionId: string, msg: ServerMessage) => void,
    imageStore?: ImageStore,
    galleryStore?: GalleryStore,
    onGalleryImage?: GalleryImageCallback,
    worktreeStore?: WorktreeStore,
    onSessionUpdated?: SessionUpdatedCallback,
  ) {
    this.onMessage = onMessage;
    this.imageStore = imageStore ?? null;
    this.galleryStore = galleryStore ?? null;
    this.onGalleryImage = onGalleryImage ?? null;
    this.worktreeStore = worktreeStore ?? null;
    this.onSessionUpdated = onSessionUpdated ?? null;
    const idleTtlMinutes = Number(process.env.BRIDGE_IDLE_SESSION_TTL_MINUTES);
    this.idleSessionTtlMs = Number.isFinite(idleTtlMinutes) && idleTtlMinutes > 0
      ? idleTtlMinutes * 60 * 1000
      : Infinity;
    this.idleEvictionTimer = setInterval(
      () => this.evictStaleIdleSessions(),
      60 * 1000,
    );
    this.idleEvictionTimer.unref?.();
  }

  /**
   * Creates the worktree requested by [worktreeOpts], without blocking the
   * Bridge, and returns options for create() that use it. Options without
   * a new worktree are returned unchanged.
   *
   * When creation fails, a bot worker gets the error. Other sessions run in
   * [projectPath] and show the failure at the top of the chat.
   */
  async prepareWorktree(
    projectPath: string,
    worktreeOpts: WorktreeOptions | undefined,
    creationOptions?: { botWorker?: boolean },
  ): Promise<WorktreeOptions | undefined> {
    if (!worktreeOpts?.useWorktree || worktreeOpts.existingWorktreePath) {
      return worktreeOpts;
    }
    let sessionId = randomUUID().slice(0, 8);
    while (this.sessions.has(sessionId)) sessionId = randomUUID().slice(0, 8);
    try {
      const wt = await createWorktree(projectPath, sessionId, worktreeOpts.worktreeBranch);
      console.log(`[session] Created worktree at ${wt.worktreePath} (branch: ${wt.branch})`);
      return {
        existingWorktreePath: wt.worktreePath,
        worktreeBranch: wt.branch,
        // Approved hooks that succeed are logged by createWorktree(); only
        // skipped hooks, failed hooks and refused copies surface as error banners.
        prepared: {
          sessionId,
          setupErrors: wt.setupErrors ?? [],
        },
      };
    } catch (err) {
      console.error(`[session] Failed to create worktree:`, err);
      if (creationOptions?.botWorker) throw err;
      // Fall through to use original projectPath
      return {
        prepared: {
          sessionId,
          setupErrors: [
            `Could not create a worktree, so this session runs in ${projectPath}.\n${(err as Error).message ?? String(err)}`,
          ],
        },
      };
    }
  }

  create(
    projectPath: string,
    options?: StartOptions,
    pastMessages?: unknown[],
    worktreeOpts?: WorktreeOptions,
    provider?: Provider,
    codexOptions?: CodexStartOptions,
    creationOptions?: SessionCreationOptions,
    acpOptions?: AcpLaunchOptions,
  ): string {
    if (worktreeOpts?.useWorktree && !worktreeOpts.existingWorktreePath) {
      // Creating a worktree can take minutes. Callers create it with
      // prepareWorktree() first, so the Bridge keeps running meanwhile.
      throw new Error("worktree_not_prepared");
    }
    // An agent edits the files of its working directories without asking.
    // The Bridge's own data directory is never one of them: the hook
    // approvals and keys in it are for the person at this machine to change.
    for (const root of [
      projectPath,
      worktreeOpts?.existingWorktreePath,
      ...(options?.additionalDirectories ?? []),
      ...(codexOptions?.additionalWritableRoots ?? []),
      ...(acpOptions?.additionalDirectories ?? []),
    ]) {
      if (root && isBridgeDataPath(root)) throw new Error(bridgeDataPathError(root));
    }
    const preparedId = worktreeOpts?.prepared?.sessionId;
    const id = preparedId && !this.sessions.has(preparedId) ? preparedId : randomUUID().slice(0, 8);
    const effectiveProvider = provider ?? "claude";
    const effectiveCodexOptions = codexOptions
      ? {
          ...codexOptions,
          modelReasoningEffort: normalizeCodexReasoningEffortForModel(
            codexOptions.model,
            codexOptions.modelReasoningEffort,
          ),
        }
      : undefined;
    const proc =
      effectiveProvider === "codex"
        ? new CodexProcess()
        : effectiveProvider === "claude"
          ? new SdkProcess()
          : new (acpProvider(effectiveProvider).Process)();
    const storedId = codexOptions?.threadId ?? acpOptions?.sessionId ?? options?.sessionId;
    const attachmentFolder = this.attachmentStore && (
      creationOptions?.attachmentFolder ??
      (storedId ? this.attachmentStore.folderFor(effectiveProvider, storedId) : undefined) ??
      this.attachmentStore.newFolder()
    );
    if (attachmentFolder) {
      // A launch fixes what the agent may read, so this is set before one.
      proc.attachmentDirectory = this.attachmentStore?.folderPath(attachmentFolder);
    }
    // Probes build their own processes and stay on the Bridge environment.
    proc.sessionEnvResolver = resolveSessionEnv;
    const messageDelivery: ProcessMessageDeliveryState = {
      deferred: creationOptions?.deferProcessMessages === true,
      discarded: false,
      messages: [],
    };
    this.processMessageDelivery.set(id, messageDelivery);

    const deliverProcessMessage = (msg: ServerMessage): void => {
      if (messageDelivery.discarded) return;
      if (messageDelivery.deferred) {
        messageDelivery.messages.push(msg);
        return;
      }
      this.onMessage(id, msg);
    };

    // Handle worktree: reuse existing or create new
    let wtPath: string | undefined;
    let wtBranch: string | undefined;
    // Shown at the top of the chat: a session that silently lost its
    // worktree or its copied files is easy to misread as working normally.
    const worktreeSetupErrors: string[] = [];
    worktreeSetupErrors.push(...(worktreeOpts?.prepared?.setupErrors ?? []));
    if (worktreeOpts?.existingWorktreePath) {
      wtPath = worktreeOpts.existingWorktreePath;
      wtBranch = worktreeOpts.worktreeBranch;
      if (!worktreeOpts.prepared) {
        console.log(`[session] Reusing existing worktree at ${wtPath}`);
      }
    }

    // Use worktree path as cwd if available
    const effectiveCwd = wtPath ?? projectPath;

    const gitBranch = currentGitBranch(effectiveCwd);

    const session: SessionInfo = {
      id,
      process: proc,
      provider: effectiveProvider,
      additionalRoots: effectiveCodexOptions?.additionalWritableRoots ??
        acpOptions?.additionalDirectories ?? options?.additionalDirectories,
      attachmentFolder,
      history: [],
      historyEntries: [],
      historyRevision: 0,
      historyLowWatermark: 1,
      pastMessages:
        pastMessages && pastMessages.length > 0 ? pastMessages : undefined,
      projectPath,
      status: "starting",
      createdAt: new Date(),
      lastActivityAt: new Date(),
      gitBranch,
      worktreePath: wtPath,
      worktreeBranch: wtBranch,
      // Claude and Antigravity title their own sessions; the Bridge prompts
      // for a name only for Codex and Copilot.
      autoRename:
        (effectiveProvider === "codex" || effectiveProvider === "copilot") &&
        options?.autoRename === true &&
        !acpOptions?.sessionId &&
        !options.sessionId &&
        !options.continueMode &&
        !effectiveCodexOptions?.threadId,
      // Pre-populate claudeSessionId for resumed sessions so that get_history
      // can return it immediately (before the SDK sends a system/result event).
      // A fork gets a new provider id from system/init instead.
      claudeSessionId:
        isAcpProvider(effectiveProvider)
          ? acpOptions?.sessionId
          : options?.forkSession
            ? undefined
            : (options?.sessionId ??
              (options?.continueMode ? undefined : options?.newSessionId)),
    };
    const launchedWorker =
      creationOptions?.botWorker === true ||
      creationOptions?.sessionWorker === true;
    const resumedId =
      effectiveProvider === "codex"
        ? effectiveCodexOptions?.threadId
        : session.claudeSessionId;
    session.isWorker =
      launchedWorker ||
      creationOptions?.continuesWorker === true ||
      (resumedId !== undefined &&
        this.isKnownWorker?.(effectiveProvider, resumedId) === true);
    if (launchedWorker) session.launchedBy = creationOptions?.botWorker ? "bot" : "session";
    if (effectiveProvider === "codex") {
      this.seedCodexPastUserTurnUuidMap(session);
    }
    // History only: the client has no session id yet and loads the history
    // when it opens the chat.
    for (const message of worktreeSetupErrors) {
      this.appendHistoryToSession(session, {
        type: "error",
        errorCode: WORKTREE_SETUP_FAILED,
        message,
      } as ServerMessage);
    }

    // Cache tool_use id → name for enriching tool_result messages
    const toolUseNames = new Map<string, string>();

    const goalNotifications = new GoalNotifications();
    // Image resolution can outlive session/load. Capture replay status when the
    // event arrives, so queued history never leaks back out as live messages.
    type ProcessEvent = { message: ServerMessage; replaying: boolean };
    const pendingProcessMessages: ProcessEvent[] = [];
    let processingAsyncProcessMessage = false;

    const resultImagePaths = (msg: Extract<ServerMessage, { type: "tool_result" }>) =>
      msg.replayImagePaths ?? (
        proc instanceof AntigravityProcess && msg.toolName === "ImageGeneration"
          ? generatedImageResultPaths(msg.content)
          : this.imageStore?.extractImagePaths(msg.content) ?? []
      );

    const processMessage = async ({ message: msg, replaying }: ProcessEvent): Promise<void> => {
      try {
        session.lastActivityAt = new Date();
        const previousProviderSessionId = session.claudeSessionId;

        if (msg.type === "background_tasks") {
          const prevCounts = backgroundTaskCounts(session.backgroundTasks);
          session.backgroundTasks = msg.tasks;
          const nextCounts = backgroundTaskCounts(msg.tasks);
          deliverProcessMessage({ ...msg, sessionId: session.id });
          if (
            prevCounts.backgroundTaskCount !== nextCounts.backgroundTaskCount ||
            prevCounts.backgroundAgentCount !== nextCounts.backgroundAgentCount
          ) {
            this.onSessionUpdated?.(session.id);
          }
          return;
        }

        if (msg.type === "agent_activity") {
          session.agentActivity = msg.activity;
          if (!replaying) {
            deliverProcessMessage({ ...msg, sessionId: session.id });
          }
          return;
        }

        if (msg.type === "session_usage") {
          const { type: _type, sessionId: _sessionId, ...usage } = msg;
          session.usage = usage;
          deliverProcessMessage({ ...msg, sessionId: session.id });
          return;
        }

        if (
          (msg.type === "status" && msg.status === "idle") ||
          msg.type === "result"
        ) {
          session.agentActivity = null;
        }

        if (msg.type === "goal_state") {
          session.codexGoal = msg.goal;
          deliverProcessMessage({
            ...msg,
            notification: goalNotifications.update(msg.goal),
          });
          return;
        }

        if (effectiveProvider === "codex") {
          if (msg.type === "status" && msg.status === "running") {
            goalNotifications.beginTurn();
          }
          if (
            (msg.type === "system" && msg.subtype === "init") ||
            (msg.type === "result" && msg.subtype === "success" &&
              goalNotifications.goal === undefined)
          ) {
            try {
              const goal = await (proc as CodexProcess).getGoal();
              goalNotifications.baseline(goal);
              session.codexGoal = goal;
              deliverProcessMessage({ type: "goal_state", goal });
            } catch (error) {
              if (
                error instanceof Error && "code" in error &&
                error.code === -32601
              ) {
                // Old app-servers cannot run Goals; preserve ordinary notifications.
                goalNotifications.baseline(null);
                session.codexGoal = null;
              }
              // Transient failures remain unknown, not equivalent to no goal.
            }
          }
          if (msg.type === "result" && msg.subtype === "success") {
            msg = { ...msg, notification: goalNotifications.result() };
          }
        }

        if (
          msg.type === "system" &&
          (msg.subtype === "init" || msg.subtype === "supported_commands") &&
          (msg.slashCommands ||
            msg.slashCommandDescriptions ||
            msg.skills ||
            msg.skillMetadata ||
            msg.apps ||
            msg.appMetadata ||
            msg.plugins ||
            msg.pluginMetadata)
        ) {
          const commandCacheKey = this.commandCacheKey(
            effectiveProvider,
            effectiveCwd,
          );
          const previousCommands = this.commandCache.get(commandCacheKey);
          this.commandCache.set(commandCacheKey, {
            slashCommands:
              msg.slashCommands ?? previousCommands?.slashCommands ?? [],
            slashCommandDescriptions:
              msg.slashCommandDescriptions ??
              previousCommands?.slashCommandDescriptions,
            skills: msg.skills ?? previousCommands?.skills ?? [],
            skillMetadata:
              (msg.skillMetadata as
                | Array<Record<string, unknown>>
                | undefined) ??
              previousCommands?.skillMetadata,
            apps: msg.apps ?? previousCommands?.apps ?? [],
            appMetadata:
              (msg.appMetadata as
                | Array<Record<string, unknown>>
                | undefined) ??
              previousCommands?.appMetadata,
            plugins: msg.plugins ?? previousCommands?.plugins ?? [],
            pluginMetadata:
              (msg.pluginMetadata as
                | Array<Record<string, unknown>>
                | undefined) ??
              previousCommands?.pluginMetadata,
          });
        }

        // Claude sends a names-only init every turn; keep the descriptions
        // from supportedCommands() so the app's command list does not lose them.
        if (
          effectiveProvider === "claude" &&
          msg.type === "system" &&
          msg.subtype === "init" &&
          msg.slashCommands &&
          !msg.skillMetadata
        ) {
          const names = new Set(msg.slashCommands);
          const metadata = this.commandCache
            .get(this.commandCacheKey(effectiveProvider, effectiveCwd))
            ?.skillMetadata?.filter(
              (entry) => typeof entry.name === "string" && names.has(entry.name),
            )
            .map(({ shortDescription: _short, ...entry }) => entry);
          if (metadata && metadata.length > 0) {
            msg = { ...msg, skillMetadata: metadata } as ServerMessage;
          }
        }

        if (effectiveProvider === "claude") {
          // Capture Claude session_id from result events
          if (msg.type === "result" && "sessionId" in msg && msg.sessionId) {
            session.claudeSessionId = msg.sessionId;
            this.saveSessionMappings(session);
          }
          if (msg.type === "system" && "sessionId" in msg && msg.sessionId) {
            session.claudeSessionId = msg.sessionId;
            this.saveSessionMappings(session);
          }

          // Cache tool_use names from assistant messages
          if (msg.type === "assistant" && Array.isArray(msg.message.content)) {
            for (const content of msg.message.content) {
              if (content.type === "tool_use") {
                const toolUse = content as AssistantToolUseContent;
                toolUseNames.set(toolUse.id, toolUse.name);
              }
            }
          }

          // Enrich tool_result with toolName
          if (msg.type === "tool_result") {
            const cachedName = toolUseNames.get(msg.toolUseId);
            if (cachedName) {
              msg = { ...msg, toolName: cachedName };
            }
          }
        } else if (isAcpProvider(effectiveProvider)) {
          if (msg.type === "system" && "sessionId" in msg && msg.sessionId) {
            session.claudeSessionId = msg.sessionId;
            this.saveSessionMappings(session);
          }
        } else {
          // Codex: capture thread_id for session tracking and worktree restore.
          if (msg.type === "system" && "sessionId" in msg && msg.sessionId) {
            session.claudeSessionId = msg.sessionId;
            this.saveSessionMappings(session);
            if (session.codexSettings?.profile) {
              void saveCodexSessionProfile(
                msg.sessionId,
                session.codexSettings.profile,
              );
            }
            if (session.codexSettings?.additionalWritableRoots) {
              void saveCodexSessionAdditionalWritableRoots(
                msg.sessionId,
                session.codexSettings.additionalWritableRoots,
              );
            }
          }
          if (msg.type === "system") {
            session.codexSettings = mergeCodexSettings(
              session.codexSettings,
              msg,
            );
          }
          const messageModel = sanitizeCodexModel(
            msg.type === "assistant" ? msg.message.model : undefined,
          );
          if (msg.type === "assistant" && messageModel) {
            session.codexSettings = {
              ...(session.codexSettings ?? {}),
              model: messageModel,
            };
          }
        }

        if (
          session.claudeSessionId &&
          session.claudeSessionId !== previousProviderSessionId &&
          !replaying
        ) {
          this.onSessionUpdated?.(session.id);
        }

        // Attach images the assistant embedded with ![label](path).
        if (msg.type === "assistant") {
          const omitted = msg.omitAssistantImagePaths;
          if (this.assistantImageResolver) {
            const texts = assistantTextBlocks(msg.message.content);
            if (hasMarkdownImages(texts)) {
              const resolvedImages = await this.assistantImageResolver(
                texts,
                session.projectPath,
              );
              const omittedSet = omitted?.length
                ? buildComparablePathSet(omitted)
                : null;
              const images = omittedSet
                ? resolvedImages.filter(
                    (img) => !matchesComparablePathSet(img.path, omittedSet),
                  )
                : resolvedImages;
              if (images.length > 0) {
                msg = { ...msg, images };
              }
            }
          }
          if (omitted !== undefined) {
            const { omitAssistantImagePaths: _, ...cleanMsg } = msg;
            msg = cleanMsg as typeof msg;
          }
        }

        const replayImagePaths = msg.type === "tool_result" ? msg.replayImagePaths : undefined;
        if (msg.type === "tool_result") {
          const skipGallery = msg.skipGallery === true;
          if (this.imageStore) {
            const paths = resultImagePaths(msg);
            if (paths.length > 0) {
              const images = replayImagePaths && proc instanceof AntigravityProcess
                ? await this.imageStore.registerArtifactImages(paths, proc.artifactDirectory)
                : await this.imageStore.registerImages(paths, session.projectPath);
              if (images.length > 0) {
                msg = { ...msg, images };
              }

              // Also register in GalleryStore (disk-persistent), except during history replay
              if (this.galleryStore && !skipGallery) {
                for (const p of paths) {
                  const meta = await this.galleryStore.addImage(
                    p,
                    session.projectPath,
                    session.id,
                  );
                  if (meta && this.onGalleryImage) {
                    this.onGalleryImage(meta);
                  }
                }
              }
            }

            // Extract base64 images from content blocks (e.g., MCP screenshots)
            if (msg.rawContentBlocks) {
              const imageBlocks = (
                msg.rawContentBlocks as Array<Record<string, unknown>>
              ).filter(
                (c) =>
                  c.type === "image" &&
                  (c.source as Record<string, unknown>)?.type === "base64",
              );

              if (imageBlocks.length > 0) {
                const existingImages = msg.images ?? [];
                const newImages: ImageRef[] = [];

                for (const block of imageBlocks) {
                  const source = block.source as Record<string, unknown>;
                  if (
                    typeof source?.data !== "string" ||
                    typeof source?.media_type !== "string"
                  )
                    continue;
                  const b64Data = source.data as string;
                  const mimeType = source.media_type as string;
                  const ref = this.imageStore.registerFromBase64(
                    b64Data,
                    mimeType,
                  );
                  if (ref) {
                    newImages.push(ref);

                    // Also persist to GalleryStore
                    if (this.galleryStore && !skipGallery) {
                      const meta = await this.galleryStore.addImageFromBase64(
                        b64Data,
                        mimeType,
                        session.projectPath,
                        session.id,
                      );
                      if (meta && this.onGalleryImage) {
                        this.onGalleryImage(meta);
                      }
                    }
                  }
                }

                if (newImages.length > 0) {
                  msg = { ...msg, images: [...existingImages, ...newImages] };
                }
              }
            }
          }

          if (msg.rawContentBlocks !== undefined || msg.skipGallery !== undefined || replayImagePaths) {
            // Strip transient fields before sending to client or storing in history
            const { rawContentBlocks: _raw, skipGallery: _skip, replayImagePaths: _paths, ...cleanMsg } = msg;
            msg = cleanMsg as typeof msg;
          }
        }

        if (isVisibleTurnOutput(msg)) session.turnOutputSinceUserInput = true;

        // Don't add streaming deltas to history
        let mergedUserInput = false;
        let historyMsg: ServerMessage = msg;
        if (msg.type !== "stream_delta" && msg.type !== "thinking_delta") {
          if (this.shouldSuppressCodexCanonicalUserEcho(session, msg)) {
            return;
          }
          const mergedMsg = this.mergeUserInputIntoHistory(session, msg);
          if (mergedMsg) {
            mergedUserInput = true;
            historyMsg = mergedMsg;
          } else {
            historyMsg = this.buildHistoryProcessMessage(session, msg);
            this.appendHistoryToSession(session, historyMsg, replayImagePaths);
          }
        }

        if (!replaying) {
          deliverProcessMessage(
            this.buildLiveProcessMessage(session, historyMsg, mergedUserInput),
          );
        }

        if (
          historyMsg.type === "permission_request" ||
          historyMsg.type === "permission_resolved" ||
          (historyMsg.type === "tool_result" &&
            historyMsg.permissionOutcome !== undefined)
        ) {
          this.onSessionUpdated?.(session.id);
        }

        // SDK failures can terminate a turn without a result. The CLI may
        // still be flushing the transcript when either event arrives.
        if (effectiveProvider === "claude" &&
            (msg.type === "result" || msg.type === "error")) {
          this.backfillUserUuidsFromDisk(session);
          if (session.history.some(needsClaudeUuid)) {
            setTimeout(() => {
              if (this.sessions.get(session.id) === session) {
                this.backfillUserUuidsFromDisk(session);
              }
            }, 1000).unref();
          }
        }
        if (msg.type === "result") {
          this.scheduleAutoRename(session);
          this.scheduleClaudeTitleLookup(session, [0, 5_000]);
        } else if (msg.type === "assistant") {
          this.scheduleAutoRename(session);
          // Claude writes its title a few seconds after the first prompt,
          // without announcing it.
          this.scheduleClaudeTitleLookup(session, [1_000, 4_000, 15_000]);
        }
      } catch (err) {
        console.error(
          `[session] Error processing message for session ${id}:`,
          err,
        );
      }
    };

    const drainProcessMessages = async (
      firstMessage: ProcessEvent,
    ): Promise<void> => {
      processingAsyncProcessMessage = true;
      const run = (async () => {
        try {
          let nextMessage: ProcessEvent | undefined = firstMessage;
          while (nextMessage) {
            await processMessage(nextMessage);
            nextMessage = pendingProcessMessages.shift();
          }
        } finally {
          // Release the queue in the same tick as the last empty check.
          processingAsyncProcessMessage = false;
        }
      })();
      this.pendingMessageDrains.set(id, run);
      try {
        await run;
      } finally {
        if (this.pendingMessageDrains.get(id) === run) {
          this.pendingMessageDrains.delete(id);
        }
      }
    };

    const processMessageMayAwait = (msg: ServerMessage): boolean => {
      if (
        effectiveProvider === "codex" &&
        ((msg.type === "system" && msg.subtype === "init") ||
          (msg.type === "result" && msg.subtype === "success" &&
            goalNotifications.goal === undefined))
      ) {
        return true;
      }
      if (msg.type === "assistant" && this.assistantImageResolver) {
        return hasMarkdownImages(assistantTextBlocks(msg.message.content));
      }
      if (msg.type !== "tool_result" || !this.imageStore) return false;
      if (resultImagePaths(msg).length > 0) {
        return true;
      }
      return Boolean(msg.rawContentBlocks && this.galleryStore);
    };

    proc.on("message", (msg) => {
      const event = {
        message: msg,
        replaying: isAcpProcess(proc) && proc.isReplaying,
      };
      if (processingAsyncProcessMessage) {
        pendingProcessMessages.push(event);
        return;
      }
      if (processMessageMayAwait(msg)) {
        void drainProcessMessages(event);
        return;
      }
      void processMessage(event);
    });

    proc.on("status", (status) => {
      const prevStatus = session.status;
      const wasStarting = prevStatus === "starting";
      session.status = status;
      if (status === "idle") {
        this.evictStaleIdleSessions();
        // Claude reports no `input_ready` when it finishes starting.
        if (wasStarting && this.messenger) {
          queueMicrotask(() => {
            if (this.sessions.get(id) === session) this.messenger?.poke(id);
          });
        }
      } else if (
        status === "running" &&
        prevStatus !== "running" &&
        this.messenger
      ) {
        // Steer waiting messages once the session resumes working (for example
        // after approval or compaction).
        queueMicrotask(() => {
          if (this.sessions.get(id) === session) this.messenger?.poke(id);
        });
      }
    });

    if (isAcpProcess(proc)) {
      proc.on("background_wait_changed", () => {
        if (this.sessions.get(id) === session) this.onSessionUpdated?.(id);
      });
      proc.on("title", (title, chosen) => {
        if (this.sessions.get(id) !== session || (session.name && !chosen)) return;
        if (chosen) this.renameSession(id, title);
        else session.name = title;
        this.onSessionUpdated?.(session.id);
      });
    }
    if (proc instanceof AntigravityProcess) {
      proc.on("compaction", (record) => {
        if (this.sessions.get(id) !== session) return;
        const providerSessionId = session.claudeSessionId ?? proc.sessionId;
        if (providerSessionId) {
          this.onAntigravityCompaction?.(providerSessionId, record);
        }
      });
      proc.on("usage_limit_changed", () => {
        if (this.sessions.get(id) !== session) return;
        // The new model draws on another quota, which may be free or used up.
        session.usageLimitRevision = (session.usageLimitRevision ?? 0) + 1;
        session.usageLimitUntil = proc.usageLimitResetAt;
        if (this.isUsageLimited(id)) this.scheduleUsageLimitQueue(session);
        else this.releaseUsageLimit(session);
        this.onSessionUpdated?.(id);
      });
      proc.on("permission_grants", (grants) => {
        if (this.sessions.get(id) !== session) return;
        const providerSessionId = session.claudeSessionId ?? proc.sessionId;
        if (providerSessionId) {
          this.onAntigravityPermissionGrants?.(providerSessionId, grants);
        }
      });
      proc.on("permission_requested", (event) => {
        if (this.sessions.get(id) !== session) return;
        this.onAntigravityPermissionRequested?.(
          session.id,
          session.projectPath,
          event,
        );
      });
      proc.on("permission_decided", ({ toolUseId, decision }) => {
        if (this.sessions.get(id) !== session) return;
        this.onAntigravityPermissionDecided?.(toolUseId, decision);
      });
    }

    if (proc instanceof CodexProcess) {
      proc.on("thread_name", (name: string) => {
        if (this.sessions.get(id) !== session || session.name === name) return;
        this.renameSession(id, name);
        this.onSessionUpdated?.(id);
      });
    }
    proc.on("token_usage", (record) => {
      void this.tokenUsageStore?.add(session.provider, record);
    });

    proc.on("usage_limit", (retryAt?: number) => {
      if (this.sessions.get(id) !== session) return;
      session.usageLimitRevision = (session.usageLimitRevision ?? 0) + 1;
      if (session.queuedInput && session.process instanceof CodexProcess) {
        session.process.noteManualInput();
      }
      session.usageLimitUntil = Math.max(
        session.usageLimitUntil ?? 0,
        typeof retryAt === "number" && Number.isFinite(retryAt) && retryAt > Date.now()
          ? retryAt : 0,
      );
      this.scheduleUsageLimitQueue(session);
      this.onSessionUpdated?.(id);
    });

    const turnEnded = () => {
      if (this.sessions.get(id) !== session || (!this.messenger && !this.workers.waiting(id))) return;
      // The end that waits covers this one: a second would end the turn that
      // the first one starts.
      if (this.endingTurns.has(id)) return;
      if (this.hasPendingMessages(id)) {
        void this.notifySessionTurnEnd(session);
      } else {
        this.workers.turnEnded(id);
        this.messenger?.onTurnEnd(id);
      }
    };
    // Drain only after a completed turn has published its idle status, so
    // the delivered prompt's "running" cannot be overtaken by that "idle",
    // and never on stop/exit.
    proc.on("input_ready", () => {
      // The user's queued input goes first; messages from other sessions
      // wait for the next free moment.
      this.drainQueuedInput(session);
      turnEnded();
    });
    // The answer is complete: a stop of the next turn must not take it back.
    if (proc instanceof CopilotProcess) proc.on("turn_followed", turnEnded);

    proc.on("exit", () => {
      session.status = "idle";
      clearTimeout(session.usageLimitTimer);
      session.usageLimitTimer = undefined;
      session.usageLimitUntil = undefined;
      session.queuedInput = undefined;
      this.workers.gone(id);
      this.messenger?.onSessionGone(sessionPeer(session));
      this.revokeSessionToolToken(id);
      // Add status message to history so it stays in sync with session.status
      this.appendHistoryToSession(session, {
        type: "status",
        status: "idle",
      } as ServerMessage);
      this.broadcastQueue(session);
      this.evictStaleIdleSessions();
    });

    // Retry name persistence after the SDK/CLI has flushed transcript files.
    // This covers early renames that happened before the provider session id
    // or JSONL file was available.
    if (proc instanceof SdkProcess) {
      proc.on("session_end", async () => {
        if (!session.name || session.nameIsClaudeTitle) return;
        try {
          if (session.provider === "claude" && session.claudeSessionId) {
            await renameClaudeSession(
              session.worktreePath ?? session.projectPath,
              session.claudeSessionId,
              session.name,
            );
          } else if (session.provider === "codex" && session.claudeSessionId) {
            await renameCodexSession(session.claudeSessionId, session.name);
          }
        } catch (err) {
          console.warn(
            `[session] Failed to re-persist session name on session end:`,
            err,
          );
        }
      });
    }

    // Store Claude sandbox state for resume
    if (effectiveProvider === "claude" && options?.sandboxEnabled != null) {
      session.sandboxEnabled = options.sandboxEnabled;
    }

    if (effectiveProvider === "codex" && effectiveCodexOptions) {
      session.codexSettings = {
        profile: effectiveCodexOptions.profile,
        approvalPolicy: effectiveCodexOptions.approvalPolicy,
        approvalsReviewer: effectiveCodexOptions.approvalsReviewer,
        codexPermissionsMode: effectiveCodexOptions.codexPermissionsMode,
        sandboxMode: effectiveCodexOptions.sandboxMode,
        model: effectiveCodexOptions.model,
        modelReasoningEffort: effectiveCodexOptions.modelReasoningEffort,
        serviceTier: effectiveCodexOptions.serviceTier,
        networkAccessEnabled: effectiveCodexOptions.networkAccessEnabled,
        webSearchMode: effectiveCodexOptions.webSearchMode,
        additionalWritableRoots: effectiveCodexOptions.additionalWritableRoots,
      };
      // Resume starts know the thread id up front.
      if (effectiveCodexOptions.threadId) {
        session.claudeSessionId = effectiveCodexOptions.threadId;
        this.saveSessionMappings(session);
        if (effectiveCodexOptions.profile) {
          void saveCodexSessionProfile(
            effectiveCodexOptions.threadId,
            effectiveCodexOptions.profile,
          );
        }
        if (effectiveCodexOptions.additionalWritableRoots) {
          void saveCodexSessionAdditionalWritableRoots(
            effectiveCodexOptions.threadId,
            effectiveCodexOptions.additionalWritableRoots,
          );
        }
      }
    }

    try {
      // A session's worker always gets the tools to answer with, also where
      // Antigravity is left out of session messaging.
      const excluded = !this.offersSessionTools(effectiveProvider);
      const normal = excluded && !creationOptions?.sessionWorker
        ? undefined
        : this.messenger?.toolsFor(id, {
            worker: session.isWorker,
            replyOnly: excluded,
          });
      // Bots can write to every session, which then has to answer them.
      const sessionTools = creationOptions?.botWorker || normal
        ? this.workers.tools(id, normal, creationOptions?.botWorker)
        : normal;
      if (proc instanceof CodexProcess) {
        proc.start(
          effectiveCwd,
          sessionTools
            ? { ...effectiveCodexOptions, sessionTools }
            : effectiveCodexOptions,
        );
      } else if (isAcpProcess(proc)) {
        const relay = launchedWorker && !this.sessionToolRelay?.isReady
          ? this.workerRelay : this.sessionToolRelay;
        const relayed = sessionTools
          ? relay?.register(launchedWorker ? sessionTools : withAsyncQuestion(sessionTools))
          : undefined;
        if (launchedWorker && !relayed) throw new Error("Worker relay is unavailable.");
        if (relayed) this.sessionToolTokens.set(id, relayed.token);
        else if (sessionTools && this.sessionToolRelay) {
          console.warn(
            `[session] Session tool relay is not ready; ${providerLabel(effectiveProvider)} session ${id} starts without the session tools`,
          );
        }
        proc.start(
          effectiveCwd,
          relayed
            ? { ...acpOptions, sessionToolServer: relayed.server }
            : { ...acpOptions, sessionToolServer: questionOnlyServer() },
        );
      } else {
        proc.start(
          effectiveCwd,
          { ...options, sessionTools: launchedWorker ? sessionTools : withAsyncQuestion(sessionTools) },
        );
      }
    } catch (error) {
      messageDelivery.discarded = true;
      messageDelivery.messages.length = 0;
      this.processMessageDelivery.delete(id);
      this.revokeSessionToolToken(id);
      throw error;
    }

    // Add session to Map only after proc.start() succeeds.
    // If start() throws, no zombie session is left behind.
    this.sessions.set(id, session);
    this.evictStaleIdleSessions();

    console.log(
      `[session] Created ${effectiveProvider} session ${id} for ${effectiveCwd}${wtPath ? ` (worktree of ${projectPath})` : ""}`,
    );
    return id;
  }

  get(id: string): SessionInfo | undefined {
    return this.sessions.get(id);
  }

  releaseDeferredProcessMessages(id: string): boolean {
    const delivery = this.processMessageDelivery.get(id);
    if (!delivery || delivery.discarded || !delivery.deferred) return false;
    delivery.deferred = false;
    const messages = delivery.messages.splice(0);
    for (const message of messages) {
      if (delivery.discarded) break;
      this.onMessage(id, message);
    }
    return true;
  }

  appendHistory(sessionId: string, msg: ServerMessage): HistoryEntry | undefined {
    const session = this.sessions.get(sessionId);
    if (!session) return undefined;
    const entry = this.appendHistoryToSession(session, msg);
    if (msg.type === "user_input") {
      this.messenger?.onUserInput(sessionId, msg.text);
    }
    this.markPendingCodexUserEcho(session, msg);
    return entry;
  }

  getHistorySince(
    sessionId: string,
    sinceSeq: number,
  ): HistoryDeltaResult | undefined {
    const session = this.sessions.get(sessionId);
    if (!session) return undefined;

    const toSeq = session.historyRevision;
    const entries = session.historyEntries;
    if (session.historyResetSeq !== undefined && sinceSeq < session.historyResetSeq) {
      return {
        kind: "snapshot",
        fromSeq: entries[0]?.seq ?? toSeq + 1,
        toSeq,
        entries: [...entries],
        reason: "compacted",
      };
    }
    if (entries.length === 0) {
      return {
        kind: "delta",
        fromSeq: toSeq + 1,
        toSeq,
        entries: [],
      };
    }

    const firstSeq = entries[0].seq;
    if (sinceSeq < firstSeq - 1) {
      return {
        kind: "snapshot",
        fromSeq: firstSeq,
        toSeq,
        entries: [...entries],
        reason: "compacted",
      };
    }

    const deltaEntries = entries.filter((entry) => entry.seq > sinceSeq);
    return {
      kind: "delta",
      fromSeq: deltaEntries[0]?.seq ?? toSeq + 1,
      toSeq,
      entries: deltaEntries,
    };
  }

  // ---- Session messaging (docs/session-messaging.md) ----

  /**
   * Let the sessions started from now on message each other. Off by
   * default: it gives every agent the session tools and lets one session start
   * a turn in another.
   */
  enableSessionMessaging(
    options?: SessionMessengerOptions & {
      /** Antigravity sessions take part too (default true). */
      antigravity?: boolean;
    },
  ): SessionMessenger {
    this.messenger ??= new SessionMessenger(this.sessionMessengerHost(), {
      ...options,
      onInboxChanged: (sessionId) => {
        options?.onInboxChanged?.(sessionId);
        // The waiting messages are part of the session summary.
        if (this.sessions.has(sessionId)) this.onSessionUpdated?.(sessionId);
      },
    });
    this.antigravityMessaging ||= options?.antigravity !== false;
    if (!this.sessionToolRelay) {
      const relay = new SessionToolRelay();
      this.sessionToolRelay = relay;
      relay.start().catch((err) => {
        console.warn(`[session] Session tool relay did not start: ${err}`);
        if (this.sessionToolRelay === relay) this.sessionToolRelay = null;
      });
    }
    return this.messenger;
  }

  private revokeSessionToolToken(sessionId: string): void {
    this.workerRelay?.revoke(this.sessionToolTokens.get(sessionId));
    this.sessionToolRelay?.revoke(this.sessionToolTokens.get(sessionId));
    this.sessionToolTokens.delete(sessionId);
  }

  /** Antigravity sessions started from now on get the session tools. */
  get relaysSessionToolsToAntigravity(): boolean {
    return this.offersSessionTools("antigravity");
  }

  /**
   * Whether sessions of the agent started from now on get the session tools.
   * Registering a new ACP agent must not opt it into cross-session tools.
   */
  private offersSessionTools(provider: Provider): boolean {
    if (!isAcpProvider(provider)) return true;
    return this.sessionToolRelay !== null && isWorkerProvider(provider) &&
      (provider !== "antigravity" || this.antigravityMessaging);
  }

  get sessionMessenger(): SessionMessenger | null {
    return this.messenger;
  }

  /**
   * Workspace roots of a session; sessions sharing one are in one project.
   * Those can always message each other; a session of another project only
   * after the user mentioned it.
   */
  setSessionProjectRoots(
    resolver: ((session: SessionInfo) => string[]) | null,
  ): void {
    this.sessionProjectRoots = resolver;
  }

  /** How to name a Copilot conversation that no longer runs. */
  setStoredCopilotRename(
    rename: (conversationId: string, name: string) => Promise<boolean>,
  ): void {
    this.renameStoredCopilot = rename;
  }

  /**
   * Conversations that were started as workers. A worker stays one when it is
   * stopped and resumed from the history.
   */
  setKnownWorkers(
    known: ((provider: Provider, conversationId: string) => boolean) | null,
  ): void {
    this.isKnownWorker = known;
  }

  isWorker(sessionId: string): boolean {
    const session = this.sessions.get(sessionId);
    if (!session) return false;
    return (
      session.isWorker === true ||
      (session.claudeSessionId !== undefined &&
        this.isKnownWorker?.(session.provider, session.claudeSessionId) === true)
    );
  }

  /** Sessions that must not get a message right now (for example a handoff). */
  setSessionDeliveryBlocked(
    blocked: ((sessionId: string) => boolean) | null,
  ): void {
    this.sessionDeliveryBlocked = blocked;
  }

  sessionMessengerHost(worker = false): WorkerHost {
    return {
      get: (sessionId) => {
        const session = this.sessions.get(sessionId);
        return session && this.isMessagingPeer(session)
          ? this.sessionRef(session)
          : undefined;
      },
      peers: (sessionId) => {
        const self = this.sessions.get(sessionId);
        if (!self) return [];
        return Array.from(this.sessions.values())
          .filter((other) => other !== self && this.isMessagingPeer(other))
          .map((other) => this.sessionRef(other));
      },
      canDeliver: (sessionId) => {
        const session = this.sessions.get(sessionId);
        return session !== undefined && this.canStartAgentTurn(session);
      },
      deliverImages: (id, text, images) => {
        const session = this.sessions.get(id);
        if (!worker || !session || !this.canStartAgentTurn(session) || !this.acceptsWorkerImages(session)) return;
        return this.startAgentTurn(session, text, images);
      },
      steerImages: async (id, text, images) => {
        const session = this.sessions.get(id);
        if (!worker || !session || !this.acceptsWorkerImages(session)) return { ok: false };
        return this.steerAgentInputNow(session, text, images);
      },
      deliver: (sessionId, text) => {
        const session = this.sessions.get(sessionId);
        if (!session || !this.canStartAgentTurn(session)) return undefined;
        return this.startAgentTurn(session, text);
      },
      steer: (sessionId, text, onRejected) => {
        const session = this.sessions.get(sessionId);
        if (!session || !this.canSteerAgentInput(session)) return false;
        return this.steerAgentInput(session, text, onRejected);
      },
      steerNow: async (sessionId, text) => {
        const session = this.sessions.get(sessionId);
        if (!session) return { ok: false, error: "No active session." };
        return this.steerAgentInputNow(session, text);
      },
      replySince: (sessionId, seq) => {
        const session = this.sessions.get(sessionId);
        return session ? replyOutcomeSince(session, seq, worker) : { kind: "empty" };
      },
      recent: (sessionId, limit) => {
        const session = this.sessions.get(sessionId);
        return session ? recentTranscript(session, limit) : [];
      },
    };
  }

  /** Listed and still running: an ended process stays listed until removed. */
  private isMessagingPeer(session: SessionInfo): boolean {
    return (
      this.isSessionPublished(session.id) &&
      session.process.isRunning !== false
    );
  }

  /** The turn-end hook, once everything the turn produced is in the history. */
  private async notifySessionTurnEnd(session: SessionInfo): Promise<void> {
    // Messages with images are recorded asynchronously; reading the reply
    // before they land would return an earlier text, or none.
    this.endingTurns.add(session.id);
    try {
      while (this.hasPendingMessages(session.id)) {
        await this.waitForPendingMessages(session.id);
      }
    } finally {
      this.endingTurns.delete(session.id);
    }
    if (this.sessions.get(session.id) !== session) return;
    this.workers.turnEnded(session.id);
    this.messenger?.onTurnEnd(session.id);
  }

  /**
   * The user's own input is on its way into the session (it may await before
   * it is sent): nothing from another session may start a turn meanwhile.
   */
  beginUserInput(sessionId: string): void {
    this.userInputsInFlight.set(
      sessionId,
      (this.userInputsInFlight.get(sessionId) ?? 0) + 1,
    );
  }

  endUserInput(sessionId: string): void {
    const count = (this.userInputsInFlight.get(sessionId) ?? 1) - 1;
    if (count > 0) {
      this.userInputsInFlight.set(sessionId, count);
      return;
    }
    this.userInputsInFlight.delete(sessionId);
    this.workers.poke(sessionId);
    this.messenger?.poke(sessionId);
  }

  /** The user stopped the running turn. */
  noteUserInterrupt(sessionId: string): void {
    // The turn that others wait for is over; the stop is for the next one.
    if (this.endingTurns.has(sessionId)) return;
    this.workers.interrupt(sessionId);
    this.messenger?.onInterrupted(sessionId);
  }

  private projectRootsOf(session: SessionInfo): string[] {
    const roots = this.sessionProjectRoots?.(session) ?? [];
    return roots.length > 0 ? roots : [session.projectPath];
  }

  private sessionRef(session: SessionInfo): SessionRef {
    const summary = this.buildSessionSummary(session);
    return {
      ...sessionPeer(session),
      status: session.status,
      projectRoots: this.projectRootsOf(session),
      ...(summary.waitingForBackground ? { waitingForBackground: true } : {}),
      ...(summary.model ? { model: summary.model } : {}),
      ...(summary.lastMessage ? { lastMessage: summary.lastMessage } : {}),
    };
  }

  /**
   * Whether a prompt sent now starts a turn of its own. The same test as for
   * queued user input, plus: the user's own queued input goes first, and a
   * session waiting for its user is left alone.
   */
  private canStartAgentTurn(session: SessionInfo): boolean {
    if (!this.isSessionPublished(session.id)) return false;
    if (session.status !== "idle" || session.queuedInput) return false;
    if (this.userInputsInFlight.has(session.id)) return false;
    // The last turn's output is still being recorded.
    if (this.hasPendingMessages(session.id)) return false;
    if (this.isUsageLimited(session.id)) return false;
    if (this.sessionDeliveryBlocked?.(session.id)) return false;
    return this.isReadyForNewTurn(session);
  }

  /** What a restart of the Bridge would interrupt in the sessions. */
  countWork(): Omit<BridgeWork, "requests" | "bots" | "terminals"> {
    const counts = { working: 0, waitingForUser: 0, pendingMessages: 0, backgroundTasks: 0, wakeUps: 0 };
    for (const session of this.sessions.values()) {
      if (
        session.status === "waiting_approval" ||
        session.process.getPendingPermissions().length > 0
      ) {
        counts.waitingForUser++;
      } else if (
        session.status !== "idle" ||
        this.hasPendingMessages(session.id) ||
        // Codex starts the next turn of a goal by itself.
        (session.codexGoal?.status === "active" && session.process.isRunning)
      ) {
        counts.working++;
      } else if (
        session.queuedInput ||
        this.userInputsInFlight.has(session.id) ||
        // Accepted, but not yet taken by Claude Code.
        (session.process instanceof SdkProcess &&
          (session.process.hasInputQueue || session.process.hasPendingSteer)) ||
        this.workers.waiting(session.id) ||
        this.messenger?.hasPendingExchange(session.id) ||
        // Goes on by itself when the usage limit is over.
        (session.process instanceof CodexProcess &&
          session.process.getRecoveryState().phase === "waiting")
      ) {
        counts.pendingMessages++;
      } else if (session.backgroundTasks?.length && session.process.isRunning) {
        // The list stays when the process ends, but its tasks do not.
        counts.backgroundTasks++;
      } else if (session.process instanceof SdkProcess && session.process.waitsForWakeUp) {
        counts.wakeUps++;
      }
    }
    return counts;
  }

  canCloseCompletedWorker(id: string, seq: number): boolean {
    const session = this.sessions.get(id);
    if (!session || !this.canStartAgentTurn(session) || this.workers.waiting(id) ||
      this.messenger?.hasPendingExchange(id) || session.backgroundTasks?.length ||
      session.process.getPendingPermissions().length ||
      (session.codexGoal && session.codexGoal.status !== "complete") ||
      (session.process instanceof CodexProcess && session.process.getRecoveryState().phase === "waiting")) return false;
    // A steer or even a fully finished follow-up invalidates the original completion.
    let success = false;
    for (const entry of session.historyEntries) {
      if (entry.seq < seq) continue;
      const msg = entry.message;
      if (msg.type === "user_input" && entry.seq !== seq) return false;
      if (msg.type === "error" && isWorkerTurnError(msg)) return false;
      if (msg.type === "result") {
        if (msg.subtype !== "success" || success) return false;
        success = true;
      }
    }
    return success && session.historyEntries.some(entry => entry.seq === seq && entry.message.type === "user_input");
  }

  private isReadyForNewTurn(session: SessionInfo): boolean {
    if (session.process instanceof CodexProcess) {
      return session.process.isWaitingForInput;
    }
    if (session.process instanceof SdkProcess) {
      return (
        session.process.isRunning !== false &&
        !session.process.isTurnActive &&
        // A steer the SDK has not taken starts the next turn by itself; a
        // message sent now would get that turn's text as its reply.
        !session.process.hasPendingSteer &&
        session.process.status === "idle"
      );
    }
    if (isAcpProcess(session.process)) {
      // Also false while a plan waits for review.
      return (
        session.process.isRunning &&
        !session.process.isReplaying &&
        session.process.isWaitingForInput
      );
    }
    return false;
  }

  /** User-initiated immediate steer or delivery of waiting session messages. */
  async steerSessionMessages(
    id: string,
    itemId?: string,
  ): Promise<{ ok: true } | { ok: false; error: string }> {
    if (!this.messenger) {
      return { ok: false, error: "Session messaging is disabled." };
    }
    if (!this.sessions.has(id)) {
      return { ok: false, error: "No active session." };
    }
    return this.messenger.deliverNow(id, itemId);
  }

  /**
   * Whether input from another session may join the running turn. Not while
   * the session waits for approval, has user input arriving right now,
   * compacts, is usage-limited, or is handed off. A user's queued input for
   * the next turn does not block steering into the current turn.
   */
  private canSteerAgentInput(session: SessionInfo): boolean {
    if (!this.isSessionPublished(session.id)) return false;
    if (session.status !== "running") return false;
    if (this.userInputsInFlight.has(session.id)) return false;
    if (this.isUsageLimited(session.id)) return false;
    if (this.sessionDeliveryBlocked?.(session.id)) return false;
    if (session.process instanceof CodexProcess) {
      return !session.process.isWaitingForInput;
    }
    if (session.process instanceof SdkProcess) {
      return session.process.isRunning !== false && session.process.isTurnActive;
    }
    if (isAcpProcess(session.process)) {
      return (
        session.process.isRunning &&
        !session.process.isReplaying &&
        session.process.isTurnActive
      );
    }
    return false;
  }

  private recordSteeredAgentInput(session: SessionInfo, text: string): void {
    if (this.sessions.get(session.id) !== session) return;
    const userMsg = {
      type: "user_input",
      text,
      ...(session.process instanceof CodexProcess
        ? { userMessageUuid: nextCodexUserTurnUuid(session) }
        : {}),
      timestamp: new Date().toISOString(),
    } as ServerMessage;
    session.lastActivityAt = new Date();
    const hadTurnOutput = session.turnOutputSinceUserInput;
    this.appendHistoryToSession(session, userMsg);
    session.turnOutputSinceUserInput = hadTurnOutput;
    this.markPendingCodexUserEcho(session, userMsg);
    this.onMessage(session.id, userMsg);
  }

  /**
   * Put `text` into the running turn and record it as a prompt. It is no
   * input of the user: an `@name` in it opens no other project. Once it is
   * the newest prompt, the stop button no longer takes the user's own prompt
   * back into the composer.
   */
  private steerAgentInput(
    session: SessionInfo,
    text: string,
    onRejected: () => void,
  ): boolean {
    const record = () => this.recordSteeredAgentInput(session, text);
    if (session.process instanceof CodexProcess) {
      // Codex answers the steer; a turn that just ended refuses it.
      session.process
        .steerInputStructured(text, { unattended: true })
        .then(record, (err) => {
          console.warn(
            `[session] Steered message refused for ${session.id}; it waits in the inbox: ${err instanceof Error ? err.message : err}`,
          );
          onRejected();
        })
        .catch((err) => {
          console.warn(`[session] Steered message not recorded for ${session.id}: ${err}`);
        });
      return true;
    }
    if (session.process instanceof SdkProcess) {
      // Without a running turn `steerInput` would start one.
      if (!session.process.isTurnActive) return false;
      session.process.steerInput(text);
    } else if (session.process instanceof CopilotProcess) {
      // Copilot drops what it has not read when the turn ends or is stopped.
      return session.process.steer(text, undefined, (read) => (read ? record() : onRejected()));
    } else if (isAcpProcess(session.process)) {
      // A prompt sent during a turn joins it.
      if (!session.process.sendInput(text)) return false;
    } else {
      return false;
    }
    record();
    return true;
  }

  /** User-initiated steer of waiting session messages into the running turn. */
  private async steerAgentInputNow(
    session: SessionInfo,
    text: string,
    images?: WorkerImages,
  ): Promise<{ ok: true } | { ok: false; error: string }> {
    if (!this.isSessionPublished(session.id)) {
      return { ok: false, error: "No active session." };
    }
    if (this.isUsageLimited(session.id)) {
      return {
        ok: false,
        error: "Message is waiting for the usage limit to reset.",
      };
    }
    if (this.sessionDeliveryBlocked?.(session.id)) {
      return { ok: false, error: "Session is busy with a handoff." };
    }
    if (session.status === "waiting_approval") {
      return { ok: false, error: "Session is waiting for approval." };
    }
    if (session.status !== "running") {
      return { ok: false, error: "Session is not running a turn." };
    }
    try {
      if (session.process instanceof CodexProcess) {
        await session.process.steerInputStructured(text, { unattended: true, ...(images && { images }) });
      } else if (session.process instanceof SdkProcess) {
        if (!session.process.isTurnActive) {
          return { ok: false, error: "Session is not running a turn." };
        }
        session.process.steerInput(text, images);
      } else if (isAcpProcess(session.process)) {
        if (
          !session.process.isRunning ||
          session.process.isReplaying ||
          !session.process.isTurnActive
        ) {
          return { ok: false, error: "Session is not running a turn." };
        }
        const { process } = session;
        if (process instanceof CopilotProcess) {
          const read = await new Promise<boolean>((resolve) => {
            if (!process.steer(text, images, resolve)) resolve(false);
          });
          if (!read) {
            return { ok: false, error: `${providerLabel(session.provider)} did not take the message.` };
          }
        } else if (images) {
          const delivery = process.steerWorkerImages(text, images);
          if (!delivery) return { ok: false, error: "Image steer unavailable." };
          this.recordSteeredAgentInput(session, text);
          return await delivery ? { ok: true } : { ok: false, error: "Image steer rejected." };
        } else if (!process.sendInput(text)) {
          return { ok: false, error: `${providerLabel(session.provider)} session is not running.` };
        }
      } else {
        return { ok: false, error: "No active session process." };
      }
    } catch (err) {
      return {
        ok: false,
        error: err instanceof Error ? err.message : String(err),
      };
    }
    this.recordSteeredAgentInput(session, text);
    return { ok: true };
  }

  private acceptsWorkerImages(session: SessionInfo): boolean {
    return session.process instanceof CodexProcess ||
      session.process instanceof SdkProcess ||
      (isAcpProcess(session.process) && session.process.supportsImages);
  }

  /** Record `text` as a prompt and start a turn with it. */
  private startAgentTurn(session: SessionInfo, text: string, images?: WorkerImages): number | undefined {
    if (isAcpProcess(session.process)) {
      session.process.flushPendingOutput();
    }
    const userMsg = {
      type: "user_input",
      text,
      ...(session.process instanceof CodexProcess
        ? { userMessageUuid: nextCodexUserTurnUuid(session) }
        : {}),
      timestamp: new Date().toISOString(),
    } as ServerMessage;
    session.lastActivityAt = new Date();
    const entry = this.appendHistoryToSession(session, userMsg);
    this.markPendingCodexUserEcho(session, userMsg);
    this.onMessage(session.id, userMsg);
    if (session.process instanceof CodexProcess) {
      if (images && !session.process.isWaitingForInput) return;
      session.process.sendInputStructured(text, images ? { images } : {});
    } else if (isAcpProcess(session.process)) {
      if (images) {
        if (!session.process.sendInput(text, images)) return;
      } else session.process.sendInput(text);
    } else if (images) {
      session.process.dispatchInputWithImages(text, images);
    } else {
      session.process.dispatchInput(text);
    }
    return entry.seq;
  }

  list(): SessionSummary[] {
    return Array.from(this.sessions.values())
      .filter((session) => this.isSessionPublished(session.id))
      .map((session) => this.buildSessionSummary(session));
  }

  summary(sessionId: string): SessionSummary | undefined {
    if (!this.isSessionPublished(sessionId)) return undefined;
    const session = this.sessions.get(sessionId);
    return session ? this.buildSessionSummary(session) : undefined;
  }

  private isSessionPublished(sessionId: string): boolean {
    const delivery = this.processMessageDelivery.get(sessionId);
    return delivery != null && !delivery.deferred && !delivery.discarded;
  }

  /**
   * Copies inherited conversation history and transcript from a forked
   * Antigravity source session into the newly created session when
   * `session/load` did not replay any conversation messages.
   */
  seedForkedAntigravityHistory(
    sourceSessionId: string,
    targetSessionId: string,
  ): boolean {
    const source = this.sessions.get(sourceSessionId);
    const target = this.sessions.get(targetSessionId);
    if (!source || !target) return false;
    if (source.provider !== "antigravity" || target.provider !== "antigravity") {
      return false;
    }
    const hasConversation = target.history.some(
      (msg) =>
        msg.type === "user_input" ||
        msg.type === "assistant" ||
        msg.type === "tool_result" ||
        msg.type === "context_compaction",
    );
    if (hasConversation) return false;

    const inheritedMessages = source.history.filter(
      (msg) =>
        msg.type === "user_input" ||
        msg.type === "assistant" ||
        msg.type === "tool_result" ||
        msg.type === "context_compaction" ||
        msg.type === "result",
    );
    const inheritedTranscript = source.acpTranscript?.map((item) =>
      structuredClone(item),
    );
    if (inheritedMessages.length === 0 && !inheritedTranscript?.length) {
      return false;
    }

    const startupMessages = target.history.slice();
    target.history = [];
    target.historyEntries = [];
    target.historyRevision = 0;
    target.historyLowWatermark = 1;
    target.acpTranscript = [];
    for (const msg of inheritedMessages) {
      const cloned = structuredClone(msg);
      delete (cloned as Record<string, unknown>).historySeq;
      this.appendHistoryToSession(target, cloned);
    }
    for (const msg of startupMessages) {
      const cloned = structuredClone(msg);
      delete (cloned as Record<string, unknown>).historySeq;
      this.appendHistoryToSession(target, cloned);
    }
    if (inheritedTranscript && inheritedTranscript.length > 0) {
      target.acpTranscript = inheritedTranscript;
      target.acpEvictedDigest = source.acpEvictedDigest;
    }
    target.olderHistoryDropped = source.olderHistoryDropped;
    return true;
  }

  private buildSessionSummary(session: SessionInfo): SessionSummary {
    const acp = isAcpProcess(session.process) ? acpSettingsSnapshot(session.process) : undefined;
    const codexSettings = session.process instanceof CodexProcess
      ? withDerivedCodexPermissionsMode(
          session.codexSettings ??
            (session.process.codexPermissionsMode
              ? { codexPermissionsMode: session.process.codexPermissionsMode }
              : undefined),
        )
      : session.codexSettings;
    const processWithPending = session.process as {
      getPendingPermission?: () =>
        | {
            toolUseId: string;
            toolName: string;
            input: Record<string, unknown>;
            autoReview?: AutoReviewMetadata;
          }
        | undefined;
      getPendingPermissions?: () =>
        | Array<{
            toolUseId: string;
            toolName: string;
            input: Record<string, unknown>;
            autoReview?: AutoReviewMetadata;
          }>
        | undefined;
    };
    const processPendingPermissions =
      processWithPending.getPendingPermissions?.() ??
      (() => {
        const pending = processWithPending.getPendingPermission?.();
        return pending ? [pending] : [];
      })();
    // Non-blocking questions remain answerable after the turn is idle.
    const optional = (pending: (typeof processPendingPermissions)[number]) =>
      pending.toolName === "AskUserQuestion" && pending.input.isBlocking === false;
    const pendingInput = session.status === "waiting_approval"
      ? processPendingPermissions.find(pending => !optional(pending)) ?? processPendingPermissions[0]
      : processPendingPermissions.find(optional);
    const executionMode =
      session.process instanceof SdkProcess
        ? session.process.permissionMode === "bypassPermissions"
          ? "fullAccess"
          : session.process.permissionMode === "acceptEdits"
            ? "acceptEdits"
            : "default"
        : session.process instanceof CodexProcess
          ? (codexSettings?.approvalPolicy ??
              session.process.approvalPolicy) === "never"
            ? "fullAccess"
            : "default"
          : session.process.permissionMode === "bypassPermissions"
            ? "fullAccess"
            : session.process.permissionMode === "acceptEdits"
              ? "acceptEdits"
              : "default";
    const planMode =
      session.process instanceof SdkProcess
        ? session.process.permissionMode === "plan"
        : session.process instanceof CodexProcess
          ? session.process.collaborationMode === "plan"
          : session.process.permissionMode === "plan";
    return {
      id: session.id,
      provider: session.provider,
      projectPath: session.projectPath,
      claudeSessionId: session.claudeSessionId,
      name: session.name,
      status: session.status,
      createdAt: session.createdAt.toISOString(),
      lastActivityAt: session.lastActivityAt.toISOString(),
      gitBranch: session.gitBranch,
      lastMessage: this.extractLastMessage(session),
      ...backgroundTaskCounts(session.backgroundTasks),
      ...(isAcpProcess(session.process) && session.process.waitingForBackground
        ? { waitingForBackground: true }
        : {}),
      worktreePath: session.worktreePath,
      worktreeBranch: session.worktreeBranch,
      permissionMode:
        session.process instanceof SdkProcess
          ? session.process.permissionMode
          : session.process instanceof CodexProcess
            ? session.process.collaborationMode === "plan"
              ? "plan"
              : (codexSettings?.approvalPolicy ??
                  session.process.approvalPolicy) === "never"
                ? "bypassPermissions"
                : "acceptEdits"
            : session.process.permissionMode,
      executionMode,
      planMode,
      model:
        session.process instanceof CodexProcess
          ? undefined
          : session.process.model,
      codexSettings,
      ...(acp ? { acpSettings: acp.acpSettings } : {}),
      ...(acp?.antigravity ? { antigravitySettings: acp.antigravity } : {}),
      ...(session.process instanceof SdkProcess
        ? { claudeSettings: session.process.settings }
        : {}),
      agentNickname:
        session.process instanceof CodexProcess
          ? (session.process.agentNickname ?? undefined)
          : undefined,
      agentRole:
        session.process instanceof CodexProcess
          ? (session.process.agentRole ?? undefined)
          : undefined,
      sandboxEnabled: session.sandboxEnabled,
      pendingPermission: pendingInput,
      queuedInput: publicQueuedInput(session.queuedInput),
      ...(this.messenger?.inboxState(session.id)
        ? { sessionInbox: this.messenger.inboxState(session.id) }
        : {}),
      ...(session.usageLimitUntil !== undefined
        ? {
            usageLimit: session.usageLimitUntil > 0
              ? { resetAt: new Date(session.usageLimitUntil).toISOString() }
              : {},
          }
        : {}),
    };
  }

  private appendHistoryToSession(
    session: SessionInfo,
    msg: ServerMessage,
    replayImagePaths?: string[],
  ): HistoryEntry {
    const entry = {
      seq: session.historyRevision + 1,
      message: msg,
    };
    (msg as Record<string, unknown>).historySeq = entry.seq;
    session.historyRevision = entry.seq;
    if (
      session.provider === "claude" &&
      msg.type === "system" &&
      msg.subtype === "init" &&
      msg.skillMetadata
    ) {
      this.dropOlderInitCommandMetadata(session);
    }
    session.history.push(msg);
    session.historyEntries.push(entry);
    if (msg.type === "user_input" && !msg.isMeta && !msg.isSynthetic) {
      session.userInputRevision = (session.userInputRevision ?? 0) + 1;
    }
    if (msg.type === "user_input" && msg.clientMessageId) {
      (session.inputReceipts ??= new Map()).set(msg.clientMessageId, entry.seq);
    }
    if (msg.type === "user_input" && !msg.isMeta) {
      session.turnOutputSinceUserInput = false;
    }
    if (session.provider === "codex" && msg.type === "user_input") {
      session.codexLatestUserInput = msg;
    }
    if (isAcpProvider(session.provider)) {
      this.appendAcpTranscript(session, msg, replayImagePaths);
    }
    this.trimHistory(session);
    return entry;
  }

  private static readonly MAX_ACP_TRANSCRIPT = 5000;

  private appendAcpTranscript(
    session: SessionInfo,
    msg: ServerMessage,
    replayImagePaths?: string[],
  ): void {
    const item = acpTranscriptRow(msg, replayImagePaths);
    if (!item) return;
    session.acpTranscript ??= [];
    session.acpTranscript.push(item);
    session.acpEvictedDigest = trimAcpTranscript(
      session.acpTranscript,
      session.acpEvictedDigest,
      SessionManager.MAX_ACP_TRANSCRIPT,
    );
  }

  private mergeUserInputIntoHistory(
    session: SessionInfo,
    msg: ServerMessage,
  ): ServerMessage | null {
    if (msg.type !== "user_input") return null;

    for (let i = session.history.length - 1; i >= 0; i--) {
      const current = session.history[i];
      if (current.type !== "user_input") continue;
      if (!this.isSameUserInput(session, current, msg)) continue;

      const mergedMsg = {
        ...current,
        userMessageUuid: this.mergeUserMessageUuid(current, msg),
        timestamp:
          ("timestamp" in current && current.timestamp) ||
          ("timestamp" in msg ? msg.timestamp : undefined),
      } as ServerMessage;

      const entry = session.historyEntries[i];
      if (entry) {
        (mergedMsg as Record<string, unknown>).historySeq = entry.seq;
        entry.message = mergedMsg;
      }
      session.history[i] = mergedMsg;
      this.clearPendingCodexUserEcho(session, current);
      this.clearPendingCodexUserEcho(session, msg);
      return mergedMsg;
    }

    return null;
  }

  private buildLiveProcessMessage(
    session: SessionInfo,
    msg: ServerMessage,
    mergedUserInput: boolean,
  ): ServerMessage {
    if (
      session.provider === "codex" &&
      msg.type === "user_input" &&
      !mergedUserInput &&
      "userMessageUuid" in msg &&
      msg.userMessageUuid
    ) {
      // Current mobile builds treat a user_input with userMessageUuid as a UUID
      // backfill for an optimistic local message.  New remote turns need to be
      // added as chat entries, while history still keeps the Codex item id.
      const { userMessageUuid: _, ...liveMsg } = msg;
      return liveMsg as ServerMessage;
    }
    return msg;
  }

  private shouldSuppressCodexCanonicalUserEcho(
    session: SessionInfo,
    msg: ServerMessage,
  ): boolean {
    if (session.provider !== "codex" || msg.type !== "user_input") {
      return false;
    }
    const rawId = "userMessageUuid" in msg ? msg.userMessageUuid : undefined;
    if (!rawId || isCodexUserTurnUuid(rawId)) return false;
    const canonicalUuid = session.codexUserTurnUuidByRawId?.get(rawId);
    if (!canonicalUuid) return false;
    return this.hasPastCodexUserMessage(session, canonicalUuid);
  }

  private seedCodexPastUserTurnUuidMap(session: SessionInfo): void {
    for (const message of session.pastMessages ?? []) {
      if (!message || typeof message !== "object") continue;
      const item = message as {
        role?: unknown;
        uuid?: unknown;
        rawItemId?: unknown;
        isMeta?: unknown;
      };
      if (
        item.role !== "user" ||
        item.isMeta === true ||
        typeof item.rawItemId !== "string" ||
        typeof item.uuid !== "string"
      ) {
        continue;
      }
      session.codexUserTurnUuidByRawId ??= new Map<string, string>();
      session.codexUserTurnUuidByRawId.set(item.rawItemId, item.uuid);
    }
  }

  private hasPastCodexUserMessage(
    session: SessionInfo,
    uuid: string,
  ): boolean {
    return (session.pastMessages ?? []).some((message) => {
      if (!message || typeof message !== "object") return false;
      const item = message as {
        role?: unknown;
        uuid?: unknown;
        isMeta?: unknown;
      };
      return item.role === "user" && item.uuid === uuid && item.isMeta !== true;
    });
  }

  private buildHistoryProcessMessage(
    session: SessionInfo,
    msg: ServerMessage,
  ): ServerMessage {
    if (session.provider !== "codex" || msg.type !== "user_input") return msg;
    const uuid = "userMessageUuid" in msg ? msg.userMessageUuid : undefined;
    if (!uuid || isCodexUserTurnUuid(uuid)) return msg;
    return {
      ...msg,
      userMessageUuid: this.codexUserTurnUuidForRawItem(session, uuid),
    } as ServerMessage;
  }

  private isSameUserInput(
    session: SessionInfo,
    existing: ServerMessage,
    incoming: ServerMessage,
  ): boolean {
    if (existing.type !== "user_input" || incoming.type !== "user_input") {
      return false;
    }
    // Internal messages are hidden by the client. A visible input merged
    // into one would disappear, even if it has a real provider UUID.
    if (
      (existing.isMeta === true) !== (incoming.isMeta === true) ||
      (existing.isSynthetic === true) !== (incoming.isSynthetic === true)
    ) return false;

    const existingClientId =
      "clientMessageId" in existing ? existing.clientMessageId : undefined;
    const incomingClientId =
      "clientMessageId" in incoming ? incoming.clientMessageId : undefined;
    if (existingClientId && incomingClientId) {
      return existingClientId === incomingClientId;
    }

    const existingUuid =
      "userMessageUuid" in existing ? existing.userMessageUuid : undefined;
    const incomingUuid =
      "userMessageUuid" in incoming ? incoming.userMessageUuid : undefined;
    if (existingUuid && incomingUuid && existingUuid === incomingUuid) {
      return true;
    }

    // ACP replays numbered turns. Live decisions carry separate client ids
    // and must never be consumed as text echoes of those earlier turns.
    if (isAcpProvider(session.provider)) return false;

    if (session.provider === "claude" && !existingUuid && incomingUuid) {
      return true;
    }

    if (existing.text !== incoming.text) return false;
    const existingHasImageCount = "imageCount" in existing;
    const incomingHasImageCount = "imageCount" in incoming;
    if (existingHasImageCount && incomingHasImageCount) {
      const existingImages = existing.imageCount ?? 0;
      const incomingImages = incoming.imageCount ?? 0;
      if (existingImages !== incomingImages) return false;
    }
    if (isCodexUserTurnUuid(existingUuid) || isCodexUserTurnUuid(incomingUuid)) {
      return (
        this.isPendingCodexUserEcho(session, existingUuid) ||
        this.isPendingCodexUserEcho(session, incomingUuid)
      );
    }
    return !existingUuid || !incomingUuid;
  }

  private mergeUserMessageUuid(
    existing: ServerMessage,
    incoming: ServerMessage,
  ): string | undefined {
    const existingUuid =
      existing.type === "user_input" && "userMessageUuid" in existing
        ? existing.userMessageUuid
        : undefined;
    const incomingUuid =
      incoming.type === "user_input" && "userMessageUuid" in incoming
        ? incoming.userMessageUuid
        : undefined;
    if (isCodexUserTurnUuid(existingUuid)) {
      return existingUuid;
    }
    if (isCodexUserTurnUuid(incomingUuid)) {
      return incomingUuid;
    }
    return existingUuid || incomingUuid;
  }

  private markPendingCodexUserEcho(
    session: SessionInfo,
    msg: ServerMessage,
  ): void {
    if (session.provider !== "codex" || msg.type !== "user_input") return;
    const uuid = "userMessageUuid" in msg ? msg.userMessageUuid : undefined;
    if (!isCodexUserTurnUuid(uuid)) return;
    session.pendingCodexUserEchoUuids ??= new Set<string>();
    session.pendingCodexUserEchoUuids.add(uuid);
  }

  private clearPendingCodexUserEcho(
    session: SessionInfo,
    msg: ServerMessage,
  ): void {
    if (session.provider !== "codex" || msg.type !== "user_input") return;
    const uuid = "userMessageUuid" in msg ? msg.userMessageUuid : undefined;
    if (!isCodexUserTurnUuid(uuid)) return;
    session.pendingCodexUserEchoUuids?.delete(uuid);
  }

  private isPendingCodexUserEcho(
    session: SessionInfo,
    uuid: string | undefined,
  ): boolean {
    return (
      isCodexUserTurnUuid(uuid) &&
      (session.pendingCodexUserEchoUuids?.has(uuid) ?? false)
    );
  }

  private codexUserTurnUuidForRawItem(
    session: SessionInfo,
    rawId: string,
  ): string {
    session.codexUserTurnUuidByRawId ??= new Map<string, string>();
    const existing = session.codexUserTurnUuidByRawId.get(rawId);
    if (existing) return existing;
    const uuid = nextCodexUserTurnUuid(session, { includeQueued: true });
    session.codexUserTurnUuidByRawId.set(rawId, uuid);
    return uuid;
  }

  /**
   * Claude sends an init every turn, each forwarded with the command
   * descriptions. Keep them only on the newest init in history: replay ends
   * with it, so the app still gets them, and history does not hold a copy
   * per turn.
   */
  private dropOlderInitCommandMetadata(session: SessionInfo): void {
    for (let i = session.history.length - 1; i >= 0; i--) {
      const old = session.history[i];
      if (old.type !== "system" || old.subtype !== "init" || !old.skillMetadata) {
        continue;
      }
      const { skillMetadata: _metadata, ...rest } = old;
      const stripped = rest as ServerMessage;
      session.history[i] = stripped;
      const historyEntry = session.historyEntries[i];
      if (historyEntry?.message === old) historyEntry.message = stripped;
    }
  }

  private trimHistory(session: SessionInfo): void {
    while (session.history.length > MAX_HISTORY_PER_SESSION) {
      // Keep the retained in-memory history as a chronological tail.  The
      // mobile client renders history snapshots directly; preferentially
      // preserving user_input/system entries makes long sessions degrade into
      // a run of user bubbles after compaction.
      session.history.shift();
      session.historyEntries.shift();
      session.olderHistoryDropped = true;
    }

    session.historyLowWatermark =
      session.historyEntries[0]?.seq ?? session.historyRevision + 1;
  }

  /**
   * Show a Claude session under the title Claude gave it, while the user has
   * given it no name. Each entry of `delaysMs` is one look-up, tried in turn
   * until the title is found.
   */
  private scheduleClaudeTitleLookup(
    session: SessionInfo,
    delaysMs: readonly number[],
  ): void {
    if (session.provider !== "claude" || session.name) return;
    if (session.claudeTitleTimer || delaysMs.length === 0) return;
    const [delayMs, ...rest] = delaysMs;
    session.claudeTitleTimer = setTimeout(() => {
      void this.adoptClaudeTitle(session).then((settled) => {
        session.claudeTitleTimer = undefined;
        if (!settled) this.scheduleClaudeTitleLookup(session, rest);
      });
    }, delayMs);
    session.claudeTitleTimer.unref?.();
  }

  /** Returns false when Claude has not written a title yet. */
  private async adoptClaudeTitle(session: SessionInfo): Promise<boolean> {
    const stale = () =>
      this.sessions.get(session.id) !== session || Boolean(session.name);
    if (stale()) return true;
    if (!session.claudeSessionId) return false;
    const title = await getClaudeSessionAiTitle(
      session.worktreePath ?? session.projectPath,
      session.claudeSessionId,
    ).catch(() => undefined);
    if (stale()) return true;
    if (!title) return false;
    session.name = title;
    session.nameIsClaudeTitle = true;
    this.onSessionUpdated?.(session.id);
    return true;
  }

  private scheduleAutoRename(session: SessionInfo, delayMs = 0): void {
    if (!this.shouldAutoRename(session)) return;
    session.autoRenamePending = true;
    session.autoRenameAttempts = (session.autoRenameAttempts ?? 0) + 1;
    setTimeout(() => {
      void this.autoRenameSession(session).catch((err) => {
        console.warn(`[session] Failed to auto-rename session ${session.id}:`, err);
      }).finally(() => {
        session.autoRenamePending = false;
        if (this.sessions.get(session.id) === session && this.shouldAutoRename(session)) {
          this.scheduleAutoRename(session, 5_000);
        }
      });
    }, delayMs).unref?.();
  }

  private shouldAutoRename(session: SessionInfo): boolean {
    if (!session.autoRename || session.autoRenamePending || session.name ||
        (session.autoRenameAttempts ?? 0) >= 2) return false;
    if (this.isInternalAutoRenameSession(session)) return false;
    // A first turn that failed or was stopped is not worth a request.
    if (session.provider === "copilot" &&
        !session.history.some((message) => message.type === "assistant")) return false;
    return buildAutoRenameTranscript(session.history) !== null;
  }

  private isInternalAutoRenameSession(session: SessionInfo): boolean {
    if (session.codexSettings?.model === "codex-auto-review") return true;
    const firstUser = session.history.find((msg) => msg.type === "user_input");
    return (
      firstUser?.type === "user_input" &&
      firstUser.text.startsWith(
        "The following is the Codex agent history whose request action",
      )
    );
  }

  private async autoRenameSession(session: SessionInfo): Promise<void> {
    if (!session.autoRename || session.name || this.sessions.get(session.id) !== session) return;
    const transcript = buildAutoRenameTranscript(session.history);
    if (!transcript) return;

    const name = await generateAutoRenameName({
      provider: session.provider,
      projectPath: session.worktreePath ?? session.projectPath,
      transcript,
      ...(session.process instanceof CopilotProcess
        ? { copilot: copilotNamingOptions(session.process.settings) }
        : {}),
    });
    if (!name || !session.autoRename || session.name) return;
    // The CLI can take a while; skip if the session was destroyed meanwhile.
    if (this.sessions.get(session.id) !== session) return;

    if (session.provider === "copilot") {
      // Shown at once; it is stored when the turn has ended.
      session.name = name;
      this.onSessionUpdated?.(session.id);
      await this.storeCopilotName(session, name, true);
      return;
    }
    const persisted = await this.persistSessionName(session, name);
    if (!persisted || !session.autoRename || session.name) return;
    session.name = name;
    this.onSessionUpdated?.(session.id);
  }

  /** Stores the name with the conversation, also when the session ends first. */
  async storeCopilotName(session: SessionInfo, name: string, generated = false): Promise<void> {
    const copilot = session.process;
    if (!(copilot instanceof CopilotProcess) || await copilot.rename(name, generated)) return;
    const ended = !copilot.isRunning;
    if (ended && session.name === name && session.claudeSessionId) {
      await this.renameStoredCopilot?.(session.claudeSessionId, name);
    }
  }

  private async persistSessionName(
    session: SessionInfo,
    name: string,
  ): Promise<boolean> {
    if (session.provider !== "codex") return false;
    if (session.process instanceof CodexProcess) {
      try {
        await session.process.renameThread(name);
        return true;
      } catch (err) {
        console.warn(`[session] Failed to auto-rename Codex thread:`, err);
      }
    }
    if (session.claudeSessionId) {
      await renameCodexSession(session.claudeSessionId, name);
      return true;
    }
    return false;
  }

  private extractLastMessage(s: SessionInfo): string {
    // Search in-memory history (newest first) for assistant text
    for (let i = s.history.length - 1; i >= 0; i--) {
      const msg = s.history[i];
      if (msg.type === "assistant") {
        const textBlock = msg.message.content.find((c) => c.type === "text");
        if (textBlock && "text" in textBlock && textBlock.text) {
          return textBlock.text.replace(/\s+/g, " ").trim().slice(0, 100);
        }
      }
    }
    // Fallback to pastMessages (raw Claude CLI format)
    if (s.pastMessages) {
      for (let i = s.pastMessages.length - 1; i >= 0; i--) {
        const msg = s.pastMessages[i] as Record<string, unknown>;
        if (msg.role === "assistant") {
          // Handle string content (defensive — normally array)
          if (typeof msg.content === "string") {
            return msg.content.replace(/\s+/g, " ").trim().slice(0, 100);
          }
          const content = msg.content as
            | Array<Record<string, unknown>>
            | undefined;
          const textBlock = content?.find((c) => c.type === "text");
          if (textBlock?.text)
            return (textBlock.text as string)
              .replace(/\s+/g, " ")
              .trim()
              .slice(0, 100);
        }
      }
    }
    return "";
  }

  queueInput(id: string, input: QueuedSessionInput): boolean {
    const session = this.sessions.get(id);
    if (!session) return false;
    if (session.queuedInput) return false;
    if (session.process instanceof CodexProcess) {
      session.process.noteManualInput();
    }
    session.queuedInput = input;
    if (input.clientMessageId) {
      (session.inputReceipts ??= new Map()).set(input.clientMessageId, "queued");
    }
    this.scheduleUsageLimitQueue(session);
    session.lastActivityAt = new Date();
    this.broadcastQueue(session);
    return true;
  }

  updateQueuedInput(
    id: string,
    itemId: string,
    text: string,
    options?: {
      skills?: Array<{ name: string; path: string }>;
      mentions?: Array<{ name: string; path: string }>;
    },
  ): boolean {
    const session = this.sessions.get(id);
    if (!session) return false;
    const current = session.queuedInput;
    if (!current || current.itemId !== itemId) return false;
    session.queuedInput = {
      ...current,
      // Clients edit what the user wrote; the attached files stay.
      text: keepAttachmentBlock(text, current.text),
      updatedAt: new Date().toISOString(),
      skills: options?.skills,
      mentions: options?.mentions,
    };
    session.lastActivityAt = new Date();
    this.broadcastQueue(session);
    return true;
  }

  /**
   * Keeps the queued input from being sent when the turn ends while a change to
   * it has to wait. The returned function lets it go again.
   */
  holdQueuedInput(id: string): () => void {
    const session = this.sessions.get(id);
    if (!session) return () => {};
    session.queueHolds = (session.queueHolds ?? 0) + 1;
    return () => {
      session.queueHolds = (session.queueHolds ?? 1) - 1;
      if (this.sessions.get(id) === session) this.drainQueuedInput(session);
    };
  }

  cancelQueuedInput(id: string, itemId: string): boolean {
    const session = this.sessions.get(id);
    if (!session) return false;
    if (!session.queuedInput || session.queuedInput.itemId !== itemId) {
      return false;
    }
    session.queuedInput = undefined;
    // Stops the timer, unless messages from other sessions still need it.
    this.scheduleUsageLimitQueue(session);
    session.lastActivityAt = new Date();
    this.broadcastQueue(session);
    this.workers.poke(id);
    this.messenger?.poke(id);
    return true;
  }

  async steerQueuedInput(
    id: string,
    itemId: string,
  ): Promise<{ ok: true } | { ok: false; error: string }> {
    const session = this.sessions.get(id);
    if (!session) {
      return { ok: false, error: "No active session." };
    }
    const queued = session.queuedInput;
    if (!queued || queued.itemId !== itemId) {
      return { ok: false, error: "Queued message not found." };
    }

    if (this.isUsageLimited(id)) {
      return { ok: false, error: "Message is waiting for the usage limit to reset." };
    }
    const result = await this.steerIntoTurn(session, queued, () => {
      if (session.queuedInput?.itemId === itemId) {
        session.queuedInput = undefined;
      }
      this.broadcastQueue(session);
    });
    return result;
  }

  /**
   * Deliver new input into the running turn. When steering is rejected (for
   * example because the turn just ended on the provider side) the input is
   * held in the queue so the user can retry or edit it.
   */
  async steerInput(
    id: string,
    input: QueuedSessionInput,
  ): Promise<"steered" | "queued" | "rejected"> {
    const session = this.sessions.get(id);
    if (!session) return "rejected";
    if (this.isUsageLimited(id)) return this.queueInput(id, input) ? "queued" : "rejected";
    if (session.process instanceof CodexProcess) {
      session.process.noteManualInput();
    }
    const result = await this.steerIntoTurn(session, input);
    if (result.ok) return "steered";
    console.warn(
      `[session] Steer failed for ${id}; holding input in queue: ${result.error}`,
    );
    if (!this.queueInput(id, input)) return "rejected";
    // The turn may have ended before the steer failed; send it now if so.
    this.drainQueuedInput(session);
    return session.queuedInput?.itemId === input.itemId ? "queued" : "steered";
  }

  private async steerIntoTurn(
    session: SessionInfo,
    input: QueuedSessionInput,
    beforeHistory?: () => void,
  ): Promise<{ ok: true } | { ok: false; error: string }> {
    try {
      if (session.process instanceof CodexProcess) {
        await session.process.steerInputStructured(input.text, {
          images: input.images,
          skills: input.skills,
          mentions: input.mentions,
        });
      } else if (session.process instanceof SdkProcess) {
        session.process.steerInput(input.text, input.images);
      } else if (isAcpProcess(session.process)) {
        // A prompt sent during a turn joins it.
        if (!session.process.sendInput(input.text, input.images, input.attachments)) {
          return { ok: false, error: `${providerLabel(session.provider)} session is not running.` };
        }
      } else {
        return { ok: false, error: "No active session process." };
      }
    } catch (err) {
      return {
        ok: false,
        error: err instanceof Error ? err.message : String(err),
      };
    }

    beforeHistory?.();
    session.lastActivityAt = new Date();
    const userMsg = this.buildQueuedUserInputMessage(input);
    // A steer joins the running turn: output already shown for that turn
    // still makes it non-retractable.
    const hadTurnOutput = session.turnOutputSinceUserInput;
    this.appendHistoryToSession(session, userMsg);
    this.messenger?.onUserInput(
      session.id,
      userMsg.type === "user_input" ? userMsg.text : undefined,
    );
    session.turnOutputSinceUserInput = hadTurnOutput;
    this.markPendingCodexUserEcho(session, userMsg);
    this.onMessage(session.id, userMsg);
    return { ok: true };
  }

  /**
   * Raw Claude plan usage from the first running Claude session that answers,
   * so usage refreshes avoid spawning a separate Claude Code process.
   * Resolves to undefined when no Claude session can answer.
   */
  async readClaudePlanUsage(): Promise<unknown> {
    for (const session of this.sessions.values()) {
      if (!(session.process instanceof SdkProcess)) continue;
      try {
        const usage = await session.process.readPlanUsage();
        if (usage !== undefined) return usage;
      } catch {
        // Try the next session; the caller falls back to a standalone query.
      }
    }
    return undefined;
  }

  isUsageLimited(id: string): boolean {
    return this.sessions.get(id)?.usageLimitUntil !== undefined;
  }

  private scheduleUsageLimitQueue(session: SessionInfo): void {
    clearTimeout(session.usageLimitTimer);
    clearTimeout(session.claudeTitleTimer);
    session.usageLimitTimer = undefined;
    if (!this.isUsageLimited(session.id) || !this.awaitsUsageReset(session)) return;
    const retryAt = session.usageLimitUntil!;
    if (session.queuedInput) {
      session.queuedInput = {
        ...session.queuedInput,
        waitingForUsageLimit: true,
        retryAt: retryAt > Date.now() ? new Date(retryAt).toISOString() : undefined,
      };
      this.broadcastQueue(session);
    }
    session.usageLimitTimer = setTimeout(() => {
      session.usageLimitTimer = undefined;
      if (this.sessions.get(session.id) !== session) return;
      if (retryAt > Date.now()) {
        this.scheduleUsageLimitQueue(session);
        return;
      }
      void this.refreshUsageLimitQueue(session);
    }, retryAt === 0 ? 60_000 : Math.min(2_147_483_647, Math.max(0, retryAt - Date.now())));
    session.usageLimitTimer.unref?.();
  }

  /**
   * ACP agents know their reset time without asking anyone, so their limit is
   * lifted on time even with an empty queue: messages from other sessions
   * wait for it too.
   */
  private awaitsUsageReset(session: SessionInfo): boolean {
    return session.queuedInput !== undefined || isAcpProcess(session.process) ||
      // Nobody can tell when an unknown reset is over, so it is looked up.
      session.usageLimitUntil === 0;
  }

  private async refreshUsageLimitQueue(session: SessionInfo): Promise<void> {
    if (session.usageLimitCheckPending || !this.awaitsUsageReset(session)) return;
    session.usageLimitCheckPending = true;
    const previousRevision = session.usageLimitRevision;
    let reset: number | undefined;
    let timeout: ReturnType<typeof setTimeout> | undefined;
    try {
      reset = await Promise.race([
        isAcpProcess(session.process)
          ? Promise.resolve(
              session.process instanceof AntigravityProcess
                ? session.process.usageLimitResetAt
                : undefined,
            )
          : session.process.readUsageLimitResetAt(),
        new Promise<never>((_, reject) => {
          timeout = setTimeout(() => reject(new Error("Usage lookup timed out")), 10_000);
          timeout.unref?.();
        }),
      ]);
    } catch {
      // Failed/unsupported usage reads never discard input or guess a reset time.
      reset = 0;
    } finally {
      clearTimeout(timeout);
      session.usageLimitCheckPending = false;
    }
    if (this.sessions.get(session.id) !== session || !this.awaitsUsageReset(session)) return;
    // A newer provider rejection wins over an in-flight lookup.
    if (session.usageLimitRevision !== previousRevision) {
      this.scheduleUsageLimitQueue(session);
      return;
    }
    session.usageLimitUntil = reset;
    if (reset !== undefined) {
      this.scheduleUsageLimitQueue(session);
    } else {
      this.releaseUsageLimit(session);
    }
    this.onSessionUpdated?.(session.id);
  }

  /** The limit is gone: deliver what waited for it. */
  private releaseUsageLimit(session: SessionInfo): void {
    clearTimeout(session.usageLimitTimer);
    session.usageLimitTimer = undefined;
    if (session.queuedInput) {
      session.queuedInput = { ...session.queuedInput, retryAt: undefined, waitingForUsageLimit: undefined };
      this.broadcastQueue(session);
      this.drainQueuedInput(session);
    }
    this.workers.poke(session.id);
    this.messenger?.poke(session.id);
  }

  private broadcastQueue(session: SessionInfo): void {
    const item = publicQueuedInput(session.queuedInput);
    this.onMessage(session.id, {
      type: "conversation_queue",
      sessionId: session.id,
      limit: 1,
      items: item ? [item] : [],
    });
  }

  private drainQueuedInput(session: SessionInfo): void {
    const queued = session.queuedInput;
    if (!queued || session.queueHolds || this.isUsageLimited(session.id)) return;
    if (session.process instanceof CodexProcess) {
      if (!session.process.isWaitingForInput) return;
    } else if (session.process instanceof SdkProcess) {
      if (session.process.isTurnActive || session.process.status !== "idle") {
        return;
      }
    } else if (isAcpProcess(session.process)) {
      // Also false while a plan waits for review.
      if (!session.process.isWaitingForInput) return;
    } else {
      return;
    }

    clearTimeout(session.usageLimitTimer);
    clearTimeout(session.claudeTitleTimer);
    session.usageLimitTimer = undefined;
    session.queuedInput = undefined;
    this.broadcastQueue(session);

    const userMsg = this.buildQueuedUserInputMessage(queued);
    this.appendHistoryToSession(session, userMsg);
    this.messenger?.onUserInput(
      session.id,
      userMsg.type === "user_input" ? userMsg.text : undefined,
    );
    this.markPendingCodexUserEcho(session, userMsg);
    this.onMessage(session.id, userMsg);

    if (session.process instanceof CodexProcess) {
      session.process.sendInputStructured(queued.text, {
        images: queued.images,
        skills: queued.skills,
        mentions: queued.mentions,
      });
    } else if (isAcpProcess(session.process)) {
      session.process.sendInput(queued.text, queued.images, queued.attachments);
    } else if (queued.images && queued.images.length > 0) {
      session.process.dispatchInputWithImages(queued.text, queued.images);
    } else {
      session.process.dispatchInput(queued.text);
    }
  }

  private buildQueuedUserInputMessage(queued: QueuedSessionInput): ServerMessage {
    return {
      type: "user_input",
      text: queued.text,
      ...(queued.clientMessageId
        ? { clientMessageId: queued.clientMessageId }
        : {}),
      ...(queued.userMessageUuid ? { userMessageUuid: queued.userMessageUuid } : {}),
      timestamp: new Date().toISOString(),
      ...(queued.imageCount ? { imageCount: queued.imageCount } : {}),
      ...(queued.imageRefs ? { images: queued.imageRefs } : {}),
      ...(queued.attachmentSummaries?.length
        ? { attachments: queued.attachmentSummaries }
        : {}),
    } as ServerMessage;
  }

  getCachedCommands(
    provider: Provider,
    effectiveCwd: string,
  ):
    | {
        slashCommands: string[];
        slashCommandDescriptions?: Record<string, string>;
        skills: string[];
        skillMetadata?: Array<Record<string, unknown>>;
        apps: string[];
        appMetadata?: Array<Record<string, unknown>>;
        plugins: string[];
        pluginMetadata?: Array<Record<string, unknown>>;
      }
    | undefined {
    return this.commandCache.get(this.commandCacheKey(provider, effectiveCwd));
  }

  private commandCacheKey(provider: Provider, effectiveCwd: string): string {
    return `${provider}\u0000${effectiveCwd}`;
  }

  /** Get worktree store for external use (e.g., resume_session in websocket.ts). */
  getWorktreeStore(): WorktreeStore | null {
    return this.worktreeStore;
  }

  /** Lets a resume of the conversation find its attachments again. */
  rememberAttachments(session: SessionInfo): void {
    if (!session.attachmentFolder || !session.claudeSessionId) return;
    void this.attachmentStore
      ?.bind(session.provider, session.claudeSessionId, session.attachmentFolder)
      .catch((err) => {
        console.warn(`[session] Could not remember the attachments: ${err}`);
      });
  }

  /** Save what belongs to a provider session ID once it is available. */
  private saveSessionMappings(session: SessionInfo): void {
    this.rememberAttachments(session);
    if (
      this.worktreeStore &&
      session.claudeSessionId &&
      session.worktreePath &&
      session.worktreeBranch
    ) {
      this.worktreeStore.set(session.claudeSessionId, {
        worktreePath: session.worktreePath,
        worktreeBranch: session.worktreeBranch,
        projectPath: session.projectPath,
      });
    }
  }

  /**
   * Rewind files to their state at the specified user message.
   * Delegates to the session's SdkProcess.rewindFiles().
   */
  async rewindFiles(
    id: string,
    targetUuid: string,
    dryRun?: boolean,
  ): Promise<RewindFilesResult> {
    const session = this.sessions.get(id);
    if (!session) {
      return { canRewind: false, error: "Session not found" };
    }
    if (session.provider !== "claude") {
      return {
        canRewind: false,
        error: `Rewind is not supported for ${providerLabel(session.provider)} sessions`,
      };
    }
    return (session.process as SdkProcess).rewindFiles(targetUuid, dryRun);
  }

  /**
   * Rewind the conversation to just before a specific user message.
   * Stops the current process and restarts with resumeSessionAt pointing at
   * the assistant message before the selected user message. If the selected
   * message is the first turn, there is no previous assistant boundary, so a
   * fresh empty Claude session is created.
   */
  rewindConversation(
    id: string,
    targetUuid: string,
    onReady: (newSessionId: string) => void,
  ): void {
    const session = this.sessions.get(id);
    if (!session) {
      throw new Error(`Session ${id} not found`);
    }
    if (session.provider !== "claude") {
      throw new Error(
        `Rewind is not supported for ${providerLabel(session.provider)} sessions`,
      );
    }

    const claudeSessionId = session.claudeSessionId;
    if (!claudeSessionId) {
      throw new Error("Session has no Claude session ID");
    }

    const assistantUuid = this.findAssistantUuidBeforeUser(session, targetUuid);
    this.restartClaudeAt(id, session, assistantUuid, onReady);
  }

  /**
   * Remove a user turn (the latest one when [targetUuid] is null) and
   * everything after it from the conversation, keeping this session and its
   * id (Codex App's edit-and-resend). Returns the removed prompt's text.
   *
   * Codex rewinds its thread on the running app-server; Claude restarts the
   * same SdkProcess with `resumeSessionAt` the assistant message before the
   * prompt. Clients are told with `conversation_rewound` and refetch history.
   */
  async rewindInPlace(
    id: string,
    targetUuid: string | null,
  ): Promise<{ text: string }> {
    // The app can switch the model and send a message again right after it.
    const process = this.sessions.get(id)?.process;
    if (process instanceof SdkProcess) await process.settingsSettled();
    const session = this.sessions.get(id);
    if (!session) throw new Error(`Session ${id} not found`);
    if (isAcpProcess(session.process)) {
      throw new Error(`Rewind is not supported for ${providerLabel(session.provider)} sessions`);
    }
    if (session.status !== "idle") {
      throw new Error("Cannot rewind while the agent is running");
    }
    if (session.queuedInput) {
      throw new Error("Cannot rewind while input is queued");
    }

    type Item = {
      source: "past" | "live";
      index: number;
      role: "user" | "assistant" | "other";
      uuid?: string;
      text: string;
    };
    const items: Item[] = [];
    (session.pastMessages ?? []).forEach((raw, index) => {
      const pm = raw as {
        role?: string;
        uuid?: string;
        isMeta?: boolean;
        content?: unknown;
      };
      const role =
        pm.role === "user" && pm.isMeta !== true
          ? "user"
          : pm.role === "assistant"
            ? "assistant"
            : "other";
      items.push({
        source: "past",
        index,
        role,
        uuid: pm.uuid,
        text: role === "user" ? pastMessageText(pm.content) : "",
      });
    });
    session.history.forEach((msg, index) => {
      if (msg.type === "user_input" && !msg.isMeta) {
        items.push({
          source: "live",
          index,
          role: "user",
          uuid: msg.userMessageUuid,
          text: msg.text,
        });
      } else if (msg.type === "assistant") {
        items.push({
          source: "live",
          index,
          role: "assistant",
          uuid: msg.messageUuid,
          text: "",
        });
      }
    });

    let targetPos = -1;
    for (let i = items.length - 1; i >= 0; i--) {
      if (items[i].role !== "user") continue;
      if (targetUuid === null || items[i].uuid === targetUuid) {
        targetPos = i;
        break;
      }
    }
    if (targetPos < 0) throw new Error("Rewind target not found");
    const target = items[targetPos];
    const earlier = items.slice(0, targetPos);
    const trimmed = (session.historyEntries[0]?.seq ?? 1) > 1;

    if (session.process instanceof CodexProcess) {
      const userOrdinal = earlier.filter((item) => item.role === "user").length + 1;
      const parsed = target.uuid?.match(/^codex:user-turn:(\d+)$/);
      const ordinal = parsed ? Number(parsed[1]) : userOrdinal;
      if (!parsed && trimmed) {
        throw new Error("Cannot locate the Codex turn to rewind");
      }
      await session.process.rewindBeforeUserTurn(ordinal);
    } else {
      const sdkProcess = session.process as SdkProcess;
      let assistantUuid: string | null = null;
      let earlierUser = false;
      for (let i = earlier.length - 1; i >= 0; i--) {
        if (earlier[i].role === "assistant" && earlier[i].uuid) {
          assistantUuid = earlier[i].uuid!;
          break;
        }
        if (earlier[i].role === "user") earlierUser = true;
      }
      if (!assistantUuid && (earlierUser || trimmed)) {
        throw new Error("Cannot locate the turn before the rewound prompt");
      }
      if (assistantUuid && !session.claudeSessionId) {
        throw new Error("Session has no Claude session ID");
      }
      const options = this.claudeCarriedOptions(session);
      const cwd = session.worktreePath ?? session.projectPath;
      sdkProcess.start(
        cwd,
        assistantUuid
          ? {
              ...options,
              sessionId: session.claudeSessionId!,
              resumeSessionAt: assistantUuid,
            }
          : options,
      );
    }

    // A late transport retry must not re-run a prompt removed by rewind.
    const firstRemoved = target.source === "past" ? 0 : target.index;
    for (const { message } of session.historyEntries.slice(firstRemoved)) {
      if (message.type === "user_input" && message.clientMessageId) {
        session.inputReceipts?.set(message.clientMessageId, "removed");
      }
    }
    // Drop the prompt and everything after it from Bridge-side history.
    if (target.source === "past") {
      session.pastMessages = (session.pastMessages ?? []).slice(0, target.index);
      session.history.length = 0;
      session.historyEntries.length = 0;
    } else {
      session.history.splice(target.index);
      session.historyEntries.splice(target.index);
    }
    if (session.provider === "codex") {
      // Codex history is re-read from the rewound thread.
      session.codexOrderedHistoryEntries = [];
      session.codexOrderedHistoryRevision = session.historyRevision + 1;
      session.codexLatestUserInput = undefined;
    }
    session.turnOutputSinceUserInput = undefined;
    session.historyRevision += 1;
    session.historyResetSeq = session.historyRevision;
    session.historyLowWatermark =
      session.historyEntries[0]?.seq ?? session.historyRevision + 1;
    session.lastActivityAt = new Date();
    this.onMessage(id, { type: "conversation_rewound" } as ServerMessage);
    return { text: target.text };
  }

  private claudeCarriedOptions(session: SessionInfo): StartOptions {
    const sdkProcess = session.process as SdkProcess;
    const { model, effort, fastMode, ultracode } = sdkProcess.settings;
    const normal = this.messenger?.toolsFor(session.id, { worker: session.isWorker });
    const byBot = session.launchedBy === "bot";
    const composed = byBot || normal
      ? this.workers.tools(session.id, normal, byBot)
      : undefined;
    // The same tools the process was launched with.
    const sessionTools = session.launchedBy ? composed : withAsyncQuestion(composed);
    return {
      sessionTools,
      ...sdkProcess.startLimits,
      permissionMode: sdkProcess.permissionMode,
      ...(session.sandboxEnabled != null
        ? { sandboxEnabled: session.sandboxEnabled }
        : {}),
      ...(model ? { model } : {}),
      ...(effort ? { effort } : {}),
      ...(fastMode ? { fastMode } : {}),
      ...(ultracode ? { ultracode } : {}),
    };
  }

  /**
   * The latest prompt, when it can still be retracted: it is the newest user
   * input, the agent has shown no output for it, it carries no images, and no
   * further input is queued behind it.
   */
  retractableUserInput(id: string): RetractableUserInput | null {
    const session = this.sessions.get(id);
    if (!session || session.turnOutputSinceUserInput !== false) return null;
    if (session.queuedInput) return null;
    if (session.process instanceof SdkProcess && session.process.hasInputQueue) {
      return null;
    }
    for (let i = session.history.length - 1; i >= 0; i--) {
      const msg = session.history[i];
      if (msg.type !== "user_input") continue;
      if (msg.isMeta) continue;
      if (msg.isSynthetic) return null;
      // Sent by another session: not the user's to take back into the
      // composer.
      if (SESSION_MESSAGE_HEADER.test(msg.text.split("\n", 1)[0])) return null;
      if ((msg.imageCount ?? 0) > 0 || (msg.images?.length ?? 0) > 0) {
        return null;
      }
      const historySeq = (msg as { historySeq?: unknown }).historySeq;
      if (typeof historySeq !== "number") return null;
      return { text: msg.text, historySeq };
    }
    return null;
  }

  private restartClaudeAt(
    id: string,
    session: SessionInfo,
    assistantUuid: string | null,
    onReady: (newSessionId: string) => void,
  ): void {
    const claudeSessionId = session.claudeSessionId;
    const projectPath = session.projectPath;
    // Carry the user's runtime choices into the restarted session.
    const carriedOptions = this.claudeCarriedOptions(session);
    const worktreePath = session.worktreePath;
    const worktreeBranch = session.worktreeBranch;

    // Stop and destroy the current session
    this.destroy(id);

    // Create a new session with resumeSessionAt (assistant UUID). When there
    // is no previous assistant, start empty rather than keeping the selected
    // user turn in history.
    const newId = this.create(
      projectPath,
      assistantUuid && claudeSessionId
        ? {
            ...carriedOptions,
            sessionId: claudeSessionId,
            resumeSessionAt: assistantUuid,
          }
        : carriedOptions,
      undefined,
      worktreePath
        ? { existingWorktreePath: worktreePath, worktreeBranch }
        : undefined,
    );

    onReady(newId);
  }

  /**
   * Find the assistant message UUID immediately before a given user message UUID.
   *
   * Searches in-memory history first, then pastMessages (disk history).
   */
  private findAssistantUuidBeforeUser(
    session: SessionInfo,
    userUuid: string,
  ): string | null {
    // 1. Search in-memory history
    let previousAssistantUuid: string | null = null;
    for (const msg of session.history) {
      if (msg.type === "assistant" && "messageUuid" in msg && msg.messageUuid) {
        previousAssistantUuid = msg.messageUuid as string;
        continue;
      }
      if (
        (msg.type === "user_input" || msg.type === "tool_result") &&
        "userMessageUuid" in msg &&
        msg.userMessageUuid === userUuid
      ) {
        return previousAssistantUuid;
      }
    }

    // 2. Search pastMessages (disk history with uuid field)
    if (session.pastMessages) {
      previousAssistantUuid = null;
      for (const raw of session.pastMessages) {
        const pm = raw as { role?: string; uuid?: string };
        if (pm.role === "assistant" && pm.uuid) {
          previousAssistantUuid = pm.uuid;
          continue;
        }
        if (pm.role === "user" && pm.uuid === userUuid) {
          return previousAssistantUuid;
        }
      }
    }

    return null;
  }

  /**
   * Read the Claude CLI conversation history file from disk and backfill
   * `userMessageUuid` into in-memory history entries that are missing it.
   *
   * The SDK does not echo user messages via the stream, so in-memory
   * `user_input` entries (pushed by websocket.ts) lack UUIDs.  The disk
   * file supplies the UUID once the CLI persists the prompt.
   *
   * Also re-broadcasts the updated `user_input` message so the Flutter
   * client can update its UserChatEntry.messageUuid values.
   */
  private backfillUserUuidsFromDisk(session: SessionInfo): void {
    if (!session.history.some(needsClaudeUuid)) return;
    if (!session.claudeSessionId || !session.projectPath) return;

    const historyPath = this.findHistoryJsonlPath(session);
    if (!historyPath) return;

    let lines: string[];
    try {
      const raw = readFileSync(historyPath, "utf-8").trim();
      if (!raw) return;
      lines = raw.split("\n");
    } catch {
      // File may not exist yet (e.g., very new session)
      return;
    }

    // Collect user message text→uuid queue from disk.
    // Use an array per text key so duplicate messages ("yes", "ok", etc.)
    // are matched in order rather than collapsed to one UUID.
    const diskUuids = new Map<string, string[]>();
    // Turns removed by a rewind or edit stay in the transcript; resending
    // the same text must not pick up their uuids.
    const abandoned = claudeAbandonedBranchUuids(lines);
    // Reserve both resumed turns and previously backfilled live turns.
    const used = new Set<string>();
    for (const past of (session.pastMessages ?? []) as SessionHistoryMessage[]) {
      if (past?.uuid) used.add(past.uuid);
    }
    for (const msg of session.history) {
      if (msg.type === "user_input" && msg.userMessageUuid) used.add(msg.userMessageUuid);
    }
    for (const line of lines) {
      try {
        const row = JSON.parse(line) as Record<string, unknown>;
        if (
          row.isSidechain || row.isVisibleInTranscriptOnly || row.isMeta ||
          row.isCompactSummary ||
          (typeof row.uuid === "string" && abandoned?.has(row.uuid))
        ) continue;
        const entry = claudeQueuedPromptAsUserEntry(row) ?? row;
        if (entry.type !== "user" && entry.role !== "user") continue;
        const uuid = entry.uuid;
        if (
          typeof uuid !== "string" || !uuid || used.has(uuid) ||
          abandoned?.has(uuid) || !isClaudePromptEntry(entry)
        ) continue;
        const { content } = entry.message as {
          content: string | { type: string; text?: string }[];
        };
        const text = typeof content === "string" ? content : content
          .filter(block => block?.type === "text")
          .map(block => block.text).join("\n");
        const queue = diskUuids.get(text) ?? [];
        queue.push(uuid);
        diskUuids.set(text, queue);
        used.add(uuid);
      } catch {
        // Ignore malformed or partially written rows.
      }
    }

    for (const msg of session.history) {
      if (msg.type !== "user_input" || !needsClaudeUuid(msg)) continue;
      const uuid = diskUuids.get(msg.text)?.shift();
      if (!uuid) continue;
      msg.userMessageUuid = uuid;
      // A client disconnected after sending may already have the original
      // input sequence cached. A result-only delta would omit this update.
      session.historyResetSeq = session.historyRevision;
      this.onMessage(session.id, msg);
    }
  }

  private findHistoryJsonlPath(session: SessionInfo): string | null {
    if (!session.claudeSessionId) return null;

    const projectsDir = join(homedir(), ".claude", "projects");
    const fileName = `${session.claudeSessionId}.jsonl`;
    const slugCandidates = new Set<string>([pathToSlug(session.projectPath)]);

    // Worktree sessions are persisted under the worktree slug, not projectPath.
    if (session.worktreePath) {
      slugCandidates.add(pathToSlug(session.worktreePath));
    }

    for (const slug of slugCandidates) {
      const candidate = join(projectsDir, slug, fileName);
      if (existsSync(candidate)) return candidate;
    }

    // Fallback: scan all project dirs in case metadata paths drift.
    try {
      const entries = readdirSync(projectsDir, { withFileTypes: true });
      for (const entry of entries) {
        if (!entry.isDirectory() || entry.name.startsWith(".")) continue;
        const candidate = join(projectsDir, entry.name, fileName);
        if (existsSync(candidate)) return candidate;
      }
    } catch {
      return null;
    }

    return null;
  }

  /**
   * Rename a running session (in-memory only).
   * Persistent storage is handled by the caller (websocket.ts).
   */
  renameSession(id: string, name: string | null): boolean {
    const session = this.sessions.get(id);
    if (!session) return false;
    session.name = name ?? undefined;
    session.nameIsClaudeTitle = false;
    session.autoRename = false;
    // A session whose name was cleared goes back to Claude's own title.
    if (!session.name) this.scheduleClaudeTitleLookup(session, [0]);
    return true;
  }

  destroy(id: string): boolean {
    const session = this.sessions.get(id);
    if (!session) return false;
    // First of all: senders hear of the stop through the inbox of a listed session.
    if (session.process instanceof CopilotProcess) session.process.refuseSteers();
    const delivery = this.processMessageDelivery.get(id);
    if (delivery) {
      delivery.discarded = true;
      delivery.messages.length = 0;
    }
    // Remove first so synchronous status/exit events from stop() cannot try to
    // evict the same session recursively.
    this.sessions.delete(id);
    this.workers.gone(id);
    this.messenger?.onSessionGone(sessionPeer(session));
    this.revokeSessionToolToken(id);
    clearTimeout(session.usageLimitTimer);
    clearTimeout(session.claudeTitleTimer);
    session.process.stop();
    session.process.removeAllListeners();
    this.processMessageDelivery.delete(id);
    console.log(`[session] Destroyed session ${id}`);
    return true;
  }

  private evictStaleIdleSessions(): void {
    const now = Date.now();
    const idleSessions = Array.from(this.sessions.values())
      .filter((session) => session.status === "idle" &&
        !this.workers.waiting(session.id) &&
        !session.queuedInput &&
        // Background agents/shells keep running after the turn goes idle;
        // destroying the session would kill them mid-flight.
        !session.backgroundTasks?.length &&
        session.process.getPendingPermissions().length === 0 &&
        !(session.provider === "codex" &&
          (session.process as CodexProcess).getRecoveryState().phase === "waiting"))
      .sort(
        (left, right) =>
          left.lastActivityAt.getTime() - right.lastActivityAt.getTime(),
      );
    const staleIdleSessions = idleSessions.filter(
      (session, index) =>
        index < Math.max(0, this.idleSessionCount() - MAX_IDLE_SESSIONS) ||
        now - session.lastActivityAt.getTime() >= this.idleSessionTtlMs,
    );

    for (const session of staleIdleSessions) {
      console.log(
        `[session] Evicting idle session ${session.id} (last active ${session.lastActivityAt.toISOString()})`,
      );
      this.destroy(session.id);
    }
    if (staleIdleSessions.length > 0) {
      this.onSessionUpdated?.(staleIdleSessions.at(-1)!.id);
    }
  }

  private idleSessionCount(): number {
    let count = 0;
    for (const session of this.sessions.values()) {
      if (session.status === "idle") count += 1;
    }
    return count;
  }

  destroyAll(): void {
    clearInterval(this.idleEvictionTimer);
    this.sessionToolRelay?.close();
    this.workerRelay?.close();
    for (const [id] of this.sessions) {
      this.destroy(id);
    }
  }
}

function backgroundTaskCounts(
  tasks: BackgroundTaskInfo[] | undefined,
): { backgroundTaskCount?: number; backgroundAgentCount?: number } {
  if (!tasks?.length) return {};
  const agents = tasks.filter(isAgentBackgroundTask).length;
  return {
    backgroundTaskCount: tasks.length,
    ...(agents > 0 ? { backgroundAgentCount: agents } : {}),
  };
}
