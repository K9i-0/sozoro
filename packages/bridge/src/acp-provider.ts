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

/** Shared start/load fields. Adapters can extend these with local resume state. */
export interface AcpStartOptions {
  sessionId?: string;
  model?: string;
  thoughtLevel?: string;
  permissionMode?: PermissionMode;
  additionalDirectories?: string[];
  /** Only the Bridge can supply a relay. Never copy this from a client. */
  sessionToolServer?: SessionToolServerSpec;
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
  supportsFork?: boolean;
  supportsMediaAttachments?: boolean;
}

/** Events consumed by SessionManager. Providers may add private events. */
export interface AcpProcessEvents {
  message: [ServerMessage];
  status: [ProcessStatus];
  exit: [number | null];
  input_ready: [];
  usage_limit: [retryAt?: number];
  title: [string];
  background_wait_changed: [];
}

type Images = Array<{ base64: string; mimeType: string }>;

/**
 * Commands and state consumed by SessionManager and the WebSocket handlers.
 * Processes also extend EventEmitter with AcpProcessEvents (or a superset).
 * Keeping the event map separate allows provider-specific typed events.
 */
export interface AcpSessionProcess {
  sessionEnvResolver: SessionEnvResolver | null;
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
  steerWorkerImages(text: string, images: Images): Promise<boolean> | undefined;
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
}

export interface AcpRecentSession {
  provider: AcpProviderId;
  sessionId: string;
  projectPath: string;
  modified: string;
  name?: string;
}
