import type { AcpModelInfo, AcpModelOption } from "./acp-protocol.js";
import type { PermissionMode, Provider } from "./parser.js";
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

/** Settings operations are on the owning process, never a client-selected CLI. */
export interface AcpSessionProcess {
  readonly catalog: AcpCatalog;
  readonly settings: AcpSettings;
  readonly isReady: boolean;
  readonly isRunning: boolean;
  start(projectPath: string, options?: AcpStartOptions): void;
  waitUntilReady(): Promise<void>;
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
