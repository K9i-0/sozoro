import type { TokenUsageRecord } from "./token-usage-store.js";
import type { AcpModelInfo, AcpModelOption } from "./acp-protocol.js";
import type {
  AutoReviewMetadata,
  MediaAttachmentInput,
  PermissionMode,
  ProcessStatus,
  Provider,
  ServerMessage,
} from "./parser.js";
import type { SessionEnvResolver } from "./session-shell-env.js";
import type { SessionToolServerSpec } from "./session-tool-relay.js";

export type AcpProviderId = Exclude<Provider, "claude" | "codex">;

/** Start failure with the error code clients can act on. */
export class AcpStartError extends Error {
  constructor(
    message: string,
    readonly errorCode?: string,
  ) {
    super(message);
  }
}

/** Shared start/load fields. Adapters can extend these with local resume state. */
export interface AcpStartOptions {
  sessionId?: string;
  model?: string;
  thoughtLevel?: string;
  permissionMode?: PermissionMode;
  additionalDirectories?: string[];
  /** Only the Bridge can supply a relay. Never copy this from a client. */
  sessionToolServer?: SessionToolServerSpec;
  /** Optional context sent once with the first prompt (e.g. worker policy). */
  initialContext?: string;
}

/** What the agent offers before the first prompt. IDs are opaque to the Bridge. */
export interface AcpCatalog {
  model?: string;
  models: AcpModelInfo[];
  baseModel?: string;
  modelOptions: AcpModelOption[];
  thoughtLevel?: string;
  permissionModes: PermissionMode[];
  authMode?: string;
  tier?: { id?: string; name: string };
  agentVersion?: string;
}

/** Whole-session snapshots, including choices that depend on the current model. */
export interface AcpSettings extends AcpCatalog {
  thoughtLevels: string[];
  permissionMode?: PermissionMode;
  contextUsage?: { used: number; size: number };
  /** What the conversation has cost so far, in GitHub AI Credits (Copilot). */
  aiCredits?: number;
  supportsFork?: boolean;
  supportsMediaAttachments?: boolean;
}

/** Events consumed by SessionManager. Providers may add private events. */
export interface AcpProcessEvents {
  message: [ServerMessage];
  status: [ProcessStatus];
  exit: [number | null];
  input_ready: [];
  /** A turn ended, but input that waited has started the next one already. */
  turn_followed: [];
  usage_limit: [retryAt?: number];
  /** `chosen`: the user asked for it with a command of the CLI. */
  title: [title: string, chosen?: boolean];
  background_wait_changed: [];
  /** Tokens just used, for the totals per day. */
  token_usage: [TokenUsageRecord];
}

type Images = Array<{ base64: string; mimeType: string }>;

/** Ties input to the settings and interrupts of the moment it arrived. */
export interface InputAdmission {
  /**
   * The start or settings changes to wait for first; never rejects. Settles in
   * the order the input arrived in.
   */
  pending?: Promise<void>;
  /** After `pending`: why the input must not follow the mode change before it, as a clause. */
  readonly refused: string | undefined;
  /** The user has pressed stop since. */
  readonly interrupted: boolean;
}

/**
 * Commands and state consumed by SessionManager and the WebSocket handlers.
 * Processes also extend EventEmitter with AcpProcessEvents (or a superset).
 * Keeping the event map separate allows provider-specific typed events.
 */
export interface AcpSessionProcess {
  sessionEnvResolver: SessionEnvResolver | null;
  /** The attachments of this conversation, which the agent may read without asking. */
  attachmentDirectory?: string;
  readonly sessionId: string | null;
  readonly status: ProcessStatus;
  readonly catalog: AcpCatalog;
  readonly settings: AcpSettings;
  readonly model?: string;
  readonly permissionMode?: PermissionMode;
  readonly isReady: boolean;
  readonly isRunning: boolean;
  readonly isReplaying: boolean;
  readonly isWaitingForInput: boolean;
  readonly isTurnActive: boolean;
  readonly waitingForBackground: boolean;
  readonly supportsImages: boolean;
  start(projectPath: string, options?: AcpStartOptions): void;
  waitUntilReady(): Promise<void>;
  stop(): void;
  interrupt(): void;
  flushPendingOutput(): void;
  sendInput(text: string, images?: Images, attachments?: MediaAttachmentInput[]): boolean;
  getPendingPermissions(): Array<{
    toolUseId: string;
    toolName: string;
    input: Record<string, unknown>;
    autoReview?: AutoReviewMetadata;
  }>;
  approve(toolUseId?: string): boolean;
  approveAlways(toolUseId?: string): boolean;
  reject(toolUseId?: string, message?: string): boolean;
  answer(toolUseId: string, result: string): boolean;
  setModel(model: string): Promise<void>;
  setThoughtLevel(level: string): Promise<void>;
  setPermissionMode(mode: PermissionMode): Promise<void>;
  /** Switches only when that leaves the agent less free than it is now. */
  restrictPermissionMode?(mode: PermissionMode): Promise<void>;
  /** Changes both without letting a message in between. */
  applySettings?(settings: { model?: string; thoughtLevel?: string }): Promise<void>;
  /** To be called as soon as input, new or queued, arrives or changes. */
  admitInput?(): InputAdmission;
}

export interface AcpRecentSession {
  provider: AcpProviderId;
  sessionId: string;
  projectPath: string;
  modified: string;
  name?: string;
  summary?: string;
  firstPrompt?: string;
  lastPrompt?: string;
  /** Where the session runs when that is not the project itself. */
  resumeCwd?: string;
}
