import type { TokenUsageDay } from "./token-usage-store.js";
import { isAttachmentId, MAX_FILE_ATTACHMENTS } from "./attachment-store.js";
import { isProvider, PROVIDERS, type Provider } from "./providers.js";
import type { AcpCatalog, AcpSettings } from "./acp-provider.js";
import type {
  AntigravityCatalog,
  AntigravitySettings,
} from "./antigravity-process.js";
import type {
  AntigravityApprovalHistoryView,
  AntigravityPermissionList,
  AntigravityPermissionLists,
} from "./antigravity-permissions.js";
import type { ClaudeProjectReview } from "./claude-project-trust.js";
import type { AssistantImageRef } from "./markdown-images.js";
import { commandSchema, type BotRequest, type BotResponse } from "./bots/protocol.js";
import type { CodexRecoveryState } from "./codex-recovery.js";
import type { GoalNotification } from "./goal-notifications.js";
import type {
  GitHubError,
  GitHubItemDetail,
  GitHubItemKind,
  GitHubItemSummary,
  GitHubWorkflowRunDetail,
  GitHubWorkflowRunSummary,
} from "./github-cli.js";
import type { GalleryImageInfo } from "./gallery-store.js";
import type { ImageRef } from "./image-store.js";
import type {
  PromptHistoryEntry,
  PromptHistoryImportEntry,
} from "./prompt-history-store.js";
import type { WindowInfo } from "./screenshot.js";
import type { WorktreeInfo } from "./worktree.js";
import {
  isPerformanceFilter,
  type PerformanceFilter,
} from "./performance-mode.js";
import {
  COMPLETION_KINDS,
  COMPLETION_NAME_MAX_LENGTH,
  type CompletionKind,
} from "./completion-usage.js";
import {
  isValidSharedStateKey,
  isValidSharedStateValue,
  SHARED_STATE_MAX_SEED_ENTRIES,
} from "./shared-state-store.js";

// Re-export for convenience
export type { ImageRef } from "./image-store.js";
export type { PerformanceFilter } from "./performance-mode.js";

// ---- Assistant message content types (used by ServerMessage and session.ts) ----

export interface AssistantTextContent {
  asyncInput?: Record<string, unknown>;
  type: "text";
  text: string;
}

export interface AssistantToolUseContent {
  type: "tool_use";
  id: string;
  name: string;
  input: Record<string, unknown>;
}

export interface AssistantThinkingContent {
  type: "thinking";
  thinking: string;
}

export type AssistantContent =
  | AssistantTextContent
  | AssistantToolUseContent
  | AssistantThinkingContent;

/** Shape of the assistant message object within ServerMessage. */
export interface AssistantMessage {
  id: string;
  role: "assistant";
  content: AssistantContent[];
  model: string;
}

// ---- Client <-> Server message types ----

export type PermissionMode =
  | "default"
  | "auto"
  | "acceptEdits"
  | "bypassPermissions"
  | "plan";

export type ExecutionMode = "default" | "acceptEdits" | "fullAccess";
export type CodexApprovalPolicy =
  | "untrusted"
  | "on-request"
  | "on-failure"
  | "never";
export type CodexApprovalsReviewer =
  | "user"
  | "auto_review"
  | "guardian_subagent";
export type CodexPermissionsMode =
  | "default"
  | "autoReview"
  | "fullAccess"
  | "custom";

export interface AutoReviewTrigger {
  type?: string;
  reason?: string;
  rule?: string;
  [key: string]: unknown;
}

export interface AutoReviewMetadata {
  decision?: string;
  mode?: string;
  reason?: string;
  trigger?: AutoReviewTrigger;
  [key: string]: unknown;
}

export { isProvider, type Provider } from "./providers.js";

export type CodexGoalStatus =
  | "active"
  | "paused"
  | "blocked"
  | "usageLimited"
  | "budgetLimited"
  | "complete";

export interface CodexGoal {
  threadId: string;
  objective: string;
  status: CodexGoalStatus;
  tokenBudget: number | null;
  tokensUsed: number;
  timeUsedSeconds: number;
  createdAt: number;
  updatedAt: number;
}

/**
 * A live background task of a session. Claude reports shells, monitors and
 * subagents; Codex reports terminals and child agent threads that outlive
 * the turn that started them.
 */
export interface BackgroundTaskInfo {
  taskId: string;
  taskType: string;
  description?: string;
  subagentType?: string;
  /** Live model/MCP progress summary for this task (`system/task_progress`). */
  summary?: string;
  /** Most recent tool invoked inside this task (`system/task_progress`). */
  lastToolName?: string;
  /**
   * For an Antigravity swarm worker: its place in the order workers joined,
   * from 0. Clients colour a worker by it, the same as on its board posts.
   */
  swarmIndex?: number;
}

/**
 * Ephemeral mid-turn live agent activity state. Opt-in via `agent_activity` in
 * `supportedServerMessages`; `activity: null` clears any previously published
 * mid-turn state.
 */
export interface AgentActivityState {
  /** Human-readable live phrase (e.g. Claude `task_summary` / `task_progress` summary, Codex MCP progress). */
  summary?: string;
  /** Tool currently streaming its input JSON (`content_block_start`) or running (`tool_progress`). */
  toolName?: string;
  toolUseId?: string;
  /** Short hint extracted while streaming tool JSON (`file_path`, `description`, `command`, `query`, `pattern`). */
  toolHint?: string;
  /** True while the model is still streaming tool JSON arguments (`content_block_start`). */
  preparingTool?: boolean;
  /** Elapsed tool execution seconds (`tool_progress`). */
  elapsedSeconds?: number;
  /** Estimated thinking tokens during redacted thinking (`system/thinking_tokens`). */
  thinkingTokens?: number;
  /** Low-level phase when no tool/summary is active (`requesting` = waiting for model response). */
  phase?: "requesting";
}

/** What a conversation has cost so far. */
export type SessionCost = {
  usd: number;
  /**
   * What the same tokens cost at the list prices of the API, for a plan that
   * is not billed by usage or an agent that reports no amount. Not a charge.
   */
  estimated: boolean;
  /** Turns are missing, for example those from before a resume. */
  partial?: boolean;
};

export type SessionUsage = {
  contextUsage?: { used: number; size: number };
  cost?: SessionCost;
};

/**
 * State of the whole conversation, for the bar above the chat. Each message
 * replaces the one before. Kept out of chat history and sent again after a
 * history sync. Opt-in: an older app would show an unknown type as an error.
 */
export type SessionUsageMessage = SessionUsage & {
  type: "session_usage";
  sessionId?: string;
};

export type AgentActivityMessage = {
  type: "agent_activity";
  sessionId?: string;
  activity: AgentActivityState | null;
};

/**
 * Claude session recap (`away_summary` or `/recap` command output). Opt-in via
 * `session_recap` in `supportedServerMessages`.
 */
export type SessionRecapMessage = {
  type: "session_recap";
  content: string;
  source?: "away_summary" | "recap_command";
  timestamp?: string;
};

/** Task types that are agents rather than shells or monitors. */
const AGENT_BACKGROUND_TASK_TYPES = new Set([
  "local_agent",
  "remote_agent",
  "local_workflow",
  "codex_agent",
  "antigravity_agent",
]);

export function isAgentBackgroundTask(task: BackgroundTaskInfo): boolean {
  return AGENT_BACKGROUND_TASK_TYPES.has(task.taskType);
}

export interface QueuedInputItem {
  clientMessageId?: string;
  /** Public metadata only. The queued payload stays on the Bridge. */
  attachmentSummaries?: MediaAttachmentSummary[];
  waitingForUsageLimit?: boolean;
  /** ISO reset time when this input is waiting for a usage limit. */
  retryAt?: string;
  itemId: string;
  text: string;
  createdAt: string;
  updatedAt?: string;
  imageCount?: number;
  skills?: Array<{ name: string; path: string }>;
  mentions?: Array<{ name: string; path: string }>;
}

export type InputDelivery = "steer" | "queue";


/** A project selector used by recent-session filters. */
export type RecentProjectFilter = {
  projectPath?: string;
  projectId?: string;
  workspaceKind?: "project" | "unassigned";
};

export interface MediaAttachmentInput {
  base64: string;
  mimeType: string;
  name?: string;
}

/** An upload made with `prepare_file_upload.purpose: "attachment"`. */
export interface FileAttachmentRef {
  id: string;
  /**
   * What the app shows while the message waits in its outbox. The Bridge
   * takes the name, the size and the place from its own folder.
   */
  name?: string;
  mimeType?: string;
  size?: number;
  expiresAt?: string;
}

export interface MediaAttachmentSummary {
  name: string;
  mimeType: string;
  size?: number;
}

/** Names a sub-agent by its own id, or by the tool call that started it. */
export interface SubagentRef {
  agentId?: string;
  toolUseId?: string;
}

/** The session, running or about to start, whose directories are judged. */
interface ClaudeTrustTarget {
  projectPath: string;
  /** A running session; the other fields are not read then. */
  sessionId?: string;
  /** The conversation to resume, which can have a worktree and a project. */
  claudeSessionId?: string;
  projectId?: string;
  worktreePath?: string;
  additionalDirectories?: string[];
}

export type ClientMessage =
  | BotRequest
  | {
      type: "client_capabilities";
      appVersion?: string;
      protocolVersion?: number;
      minimumProtocolVersion?: number;
      supportedServerMessages?: string[];
      deliveryRevision?: number;
      performanceMode?: boolean;
      sessionPerformanceModes?: Record<string, boolean>;
      performanceFilter?: PerformanceFilter;
      sessionPerformanceFilters?: Record<string, PerformanceFilter>;
      /**
       * The client loads older messages itself (`get_session_transcript`), so
       * the restored history it gets is limited to this many newest rows.
       */
      historyWindow?: number;
    }
  | {
      type: "start";
      projectPath: string;
      initialPrompt?: string;
      provider?: Provider;
      sessionId?: string;
      continue?: boolean;
      permissionMode?: PermissionMode;
      executionMode?: ExecutionMode;
      approvalPolicy?: CodexApprovalPolicy;
      approvalsReviewer?: CodexApprovalsReviewer;
      codexPermissionsMode?: CodexPermissionsMode;
      planMode?: boolean;
      sandboxMode?: string;
      model?: string;
      /** An agent-defined ACP thought level. Legacy Antigravity clients use effort. */
      thoughtLevel?: string;
      effort?: "low" | "medium" | "high" | "xhigh" | "max";
      /** Claude Code fast mode (supported models only). */
      claudeFastMode?: boolean;
      /** Claude Code ultracode (standing workflow orchestration). */
      claudeUltracode?: boolean;
      maxTurns?: number;
      maxBudgetUsd?: number;
      fallbackModel?: string;
      forkSession?: boolean;
      persistSession?: boolean;
      profile?: string;
      modelReasoningEffort?: string;
      serviceTier?: string;
      networkAccessEnabled?: boolean;
      /** Wire-only consent marker consumed by parseClientMessage. */
      workspaceNetworkOptIn?: boolean;
      webSearchMode?: string;
      additionalWritableRoots?: string[];
      projectId?: string;
      projectName?: string;
      workspaceKind?: "project";
      useWorktree?: boolean;
      worktreeBranch?: string;
      existingWorktreePath?: string;
      autoRename?: boolean;
      requestId?: string;
    }
  | {
      type: "input";
      text: string;
      sessionId?: string;
      clientMessageId?: string;
      baseSeq?: number;
      images?: Array<{ base64: string; mimeType: string }>;
      /** Non-image media attachments (PDF, audio, video) for Antigravity 1.5.27+. */
      attachments?: MediaAttachmentInput[];
      /** Files of any type, uploaded to the session before (docs/chat-file-attachments.md). */
      fileAttachments?: FileAttachmentRef[];
      imageId?: string;
      imageBase64?: string;
      mimeType?: string;
      skill?: { name: string; path: string };
      skills?: Array<{ name: string; path: string }>;
      mentions?: Array<{ name: string; path: string }>;
      /**
       * How input sent during an active turn is delivered. `steer` injects it
       * into the running turn; `queue` holds it for the next turn. Omitted by
       * older clients: Codex queues and Claude interrupts the turn.
       */
      delivery?: InputDelivery;
    }
  | {
      type: "update_queued_input";
      sessionId: string;
      itemId: string;
      text: string;
      skills?: Array<{ name: string; path: string }>;
      mentions?: Array<{ name: string; path: string }>;
    }
  | { type: "steer_queued_input"; sessionId: string; itemId: string }
  | { type: "cancel_queued_input"; sessionId: string; itemId: string }
  /** Drop messages from other sessions that wait for this one (all, or one). */
  | { type: "discard_session_messages"; sessionId: string; itemId?: string }
  /** Steer (or immediately deliver when idle) waiting messages from other sessions. */
  | { type: "steer_session_messages"; sessionId: string; itemId?: string }
  | {
      type: "push_register";
      token: string;
      platform: "ios" | "android" | "web";
      requestId?: string;
      locale?: string;
      privacyMode?: boolean;
      /** Which pushes about worker sessions this device wants. Default: all. */
      workerNotifications?: WorkerNotifications;
    }
  | { type: "push_unregister"; token: string }
  | {
      type: "set_permission_mode";
      mode: PermissionMode;
      executionMode?: ExecutionMode;
      approvalPolicy?: CodexApprovalPolicy;
      approvalsReviewer?: CodexApprovalsReviewer;
      codexPermissionsMode?: CodexPermissionsMode;
      planMode?: boolean;
      sessionId?: string;
    }
  | {
      type: "set_codex_model";
      model: string;
      modelReasoningEffort?: string;
      sessionId?: string;
    }
  | {
      type: "set_codex_speed";
      serviceTier: string;
      sessionId?: string;
    }
  | { type: "get_provider_catalog"; provider: Provider; requestId?: string }
  | {
      type: "set_provider_settings";
      sessionId?: string;
      model?: string;
      thoughtLevel?: string;
    }
  | { type: "set_antigravity_model"; sessionId: string; model: string }
  | {
      /** Model family and/or thinking level of an Antigravity session. */
      type: "set_antigravity_settings";
      sessionId: string;
      model?: string;
      thoughtLevel?: string;
    }
  | {
      /** Models, thinking levels, modes and plan a new Antigravity session gets. */
      type: "get_antigravity_catalog";
      requestId?: string;
    }
  | {
      /** Shared Antigravity permission rules and Bridge approval history. */
      type: "get_antigravity_permissions";
      requestId?: string;
      sessionId?: string;
    }
  | {
      /** Adds or removes a rule in `~/.gemini/config/config.json`. */
      type: "update_antigravity_permission";
      requestId?: string;
      action: "add" | "remove";
      list: AntigravityPermissionList;
      rule: string;
      sessionId?: string;
    }
  | {
      /** Dismisses one or all entries from Bridge approval history. */
      type: "dismiss_antigravity_approval_history";
      requestId?: string;
      id?: string;
      clearAll?: boolean;
      sessionId?: string;
    }
  | {
      type: "set_claude_settings";
      sessionId: string;
      model?: string;
      effort?: "low" | "medium" | "high" | "xhigh" | "max";
      fastMode?: boolean;
      ultracode?: boolean;
    }
  | { type: "set_codex_recovery"; sessionId: string; enabled: boolean }
  | { type: "cancel_codex_recovery"; sessionId: string }
  | { type: "get_goal"; sessionId: string; background?: boolean }
  | {
      type: "set_goal";
      sessionId: string;
      objective?: string;
      status?: CodexGoalStatus;
    }
  | { type: "clear_goal"; sessionId: string }
  | { type: "set_sandbox_mode"; sandboxMode: string; sessionId?: string }
  | {
      type: "approve";
      id: string;
      clearContext?: boolean;
      sessionId?: string;
    }
  | { type: "approve_always"; id: string; sessionId?: string }
  | { type: "reject"; id: string; message?: string; sessionId?: string }
  | { type: "answer"; toolUseId: string; result: string; sessionId?: string }
  | { type: "install_tool_suggestion"; toolUseId: string; sessionId?: string }
  | { type: "list_sessions" }
  | { type: "stop_session"; sessionId: string }
  | {
      type: "rename_session";
      sessionId: string;
      name?: string;
      provider?: string;
      providerSessionId?: string;
      projectPath?: string;
    }
  | { type: "get_history"; sessionId: string }
  | { type: "get_history_delta"; sessionId: string; sinceSeq: number }
  | {
      /** Read-only full conversation transcript, paged from the end. */
      type: "get_session_transcript";
      sessionId: string;
      requestId: string;
      /** Exclusive end index of the requested page. */
      beforeIndex?: number;
      /** First page only: end the page at the latest compaction boundary. */
      untilLatestCompaction?: boolean;
      limit?: number;
    }
  | {
      /**
       * Read-only conversation of a sub-agent, paged like
       * `get_session_transcript` and answered with `session_transcript`.
       */
      type: "get_subagent_transcript";
      sessionId: string;
      requestId: string;
      /** The sub-agent's own id, such as the `taskId` of a background task. */
      agentId?: string;
      /** The tool call that started it. One of the two is required. */
      toolUseId?: string;
      beforeIndex?: number;
      limit?: number;
    }
  | { type: "get_session_context"; sessionId: string }
  | {
      type: "resolve_session_link";
      requestId: string;
      sessionId: string;
      provider?: Provider;
    }
  | {
      type: "list_recent_sessions";
      limit?: number;
      offset?: number;
      projectPath?: string;
      projectId?: string;
      workspaceKind?: "project" | "unassigned";
      requestScope?: "list" | "project";
      requestId?: string;
      provider?: Provider;
      /**
       * Also list Antigravity conversations when no provider is selected.
       * Clients that can open them send it (capability `antigravity_v1`).
       */
      includeAntigravity?: boolean;
      /** Optional providers the client can open in a mixed listing. */
      includeProviders?: Provider[];
      namedOnly?: boolean;
      searchQuery?: string;
      /**
       * Pinned provider sessions to return in `recent_sessions.pinnedSessions`
       * independent of pagination (first list page only). Additive: older
       * Bridges ignore it.
       */
      pinnedSessions?: Array<{
        provider: Provider;
        sessionId: string;
      }>;
      /**
       * Recent-session filters (capability `recent_sessions_filters_v1`).
       * See docs/recent-sessions-filters.md.
       */
      projectFilters?: RecentProjectFilter[];
      modifiedAfter?: string;
      modifiedBefore?: string;
      dateField?: "modified" | "created";
      /** Capability recent_session_origin_v1. Omit for all origins. */
      sessionOrigin?: "manual" | "worker";
      originBotId?: string;
      pinnedOnly?: boolean;
      pinnedProjects?: RecentProjectFilter[];
      searchContent?: boolean;
      /**
       * Leave out sessions of hidden projects (capability
       * `hidden_projects_v1`, docs/hidden-projects.md). Ignored for project
       * scope and `pinnedOnly`.
       */
      excludeHiddenProjects?: boolean;
      /**
       * Set by the Bridge from the shared `hidden_projects` value when
       * `excludeHiddenProjects` applies; a value sent by a client is dropped.
       */
      hiddenProjectPatterns?: string[];
    }
  | {
      type: "resume_session";
      sessionId: string;
      projectPath: string;
      permissionMode?: PermissionMode;
      executionMode?: ExecutionMode;
      approvalPolicy?: CodexApprovalPolicy;
      approvalsReviewer?: CodexApprovalsReviewer;
      codexPermissionsMode?: CodexPermissionsMode;
      planMode?: boolean;
      provider?: Provider;
      sandboxMode?: string;
      model?: string;
      effort?: "low" | "medium" | "high" | "xhigh" | "max";
      /** Claude Code fast mode (supported models only). */
      claudeFastMode?: boolean;
      /** Claude Code ultracode (standing workflow orchestration). */
      claudeUltracode?: boolean;
      maxTurns?: number;
      maxBudgetUsd?: number;
      fallbackModel?: string;
      forkSession?: boolean;
      persistSession?: boolean;
      profile?: string;
      modelReasoningEffort?: string;
      serviceTier?: string;
      networkAccessEnabled?: boolean;
      /** Wire-only consent marker consumed by parseClientMessage. */
      workspaceNetworkOptIn?: boolean;
      webSearchMode?: string;
      additionalWritableRoots?: string[];
      projectId?: string;
      projectName?: string;
      workspaceKind?: "project";
      resumeRequestId?: string;
    }
  | {
      type: "list_gallery";
      /** Legacy alias retained for older app clients. */
      project?: string;
      projectPath?: string;
      sessionId?: string;
      requestId?: string;
    }
  | {
      type: "reveal_file_local";
      projectPath: string;
      filePath: string;
      requestId: string;
      proofPort: number;
      proofToken: string;
    }
  | {
      type: "check_local_bridge";
      requestId: string;
      proofPort: number;
      proofToken: string;
    }
  | {
      type: "open_file_local";
      projectPath: string;
      filePath: string;
      requestId: string;
      proofPort: number;
      proofToken: string;
    }
  | {
      type: "reveal_file";
      projectPath: string;
      filePath: string;
      requestId: string;
      proofPath: string;
      proofToken: string;
    }
  | {
      type: "read_file";
      projectPath: string;
      filePath: string;
      maxLines?: number;
      requestId?: string;
      /**
       * Set by apps that can load an image from `mediaUrl`: an image over the
       * inline base64 limit is served over HTTP instead of being rejected.
       * Older Bridges ignore it and keep returning the size error.
       */
      largeImageUrl?: boolean;
    }
  | {
      type: "read_model_file";
      projectPath: string;
      filePath: string;
      requestId?: string;
    }
  | {
      type: "read_media_file";
      projectPath: string;
      filePath: string;
      requestId?: string;
    }
  | {
      /** Full text of one file for the in-app editor. */
      type: "read_file_for_edit";
      /** A project root, or an AI settings folder when `kind` says so. */
      projectPath: string;
      filePath: string;
      /** Defaults to `project`. */
      kind?: "project" | "ai_settings";
      requestId: string;
    }
  | {
      /** The global AI settings files the editor may open. */
      type: "list_ai_settings";
      requestId: string;
    }
  | {
      /** Saves a file opened with `read_file_for_edit`. */
      type: "write_file";
      projectPath: string;
      filePath: string;
      kind?: "project" | "ai_settings";
      content: string;
      /** `sha256` of the file as the editor loaded it. */
      baseSha256: string;
      requestId: string;
    }
  | {
      type: "prepare_file_download";
      projectPath: string;
      filePath: string;
      requestId: string;
    }
  | {
      type: "prepare_file_upload";
      projectPath: string;
      directoryPath: string;
      fileName: string;
      sizeBytes: number;
      conflictPolicy: "rename" | "overwrite" | "skip";
      requestId: string;
      /**
       * `attachment` stores the file for the chat of `sessionId`, outside the
       * project. The Bridge picks the place and ignores `directoryPath`.
       */
      purpose?: "attachment";
      sessionId?: string;
    }
  | {
      type: "finalize_file_upload";
      uploadToken: string;
      sha256: string;
      requestId: string;
    }
  | { type: "cancel_file_upload"; uploadToken: string }
  | { type: "list_files"; projectPath: string; requestId?: string }
  | {
      type: "sync_file_index";
      projectPath: string;
      requestId?: string;
      knownRevision?: string;
    }
  | {
      type: "list_directory";
      path: string;
      requestId?: string;
      includeHidden?: boolean;
      includeFiles?: boolean;
    }
  | {
      type: "get_diff";
      projectPath: string;
      staged?: boolean;
      requestId?: string;
    }
  | {
      type: "get_diff_image";
      projectPath: string;
      filePath: string;
      version: "old" | "new" | "both";
      requestId?: string;
    }
  | {
      type: "interrupt";
      sessionId?: string;
      /**
       * Also retract the interrupted prompt when the agent has produced no
       * visible output for it yet (Claude Code's Esc-to-edit behavior). Old
       * Bridges ignore the field and perform a plain interrupt.
       */
      retract?: boolean;
      /**
       * What Stop is aimed at. "turn" never stops Claude background tasks;
       * "background_tasks" stops them even while a turn runs. Absent: the
       * Bridge decides from the turn state (old apps).
       */
      target?: "turn" | "background_tasks";
    }
  | {
      /** Rewind to just before a user message and resend it edited. */
      type: "edit_message";
      sessionId: string;
      targetUuid: string;
      text: string;
      clientMessageId?: string;
    }
  | { type: "list_project_history" }
  | { type: "remove_project_history"; projectPath: string }
  | { type: "bootstrap_project"; parentPath: string; name: string; initializeGit: boolean; sourcePath?: string; requestId: string }
  | { type: "trust_project"; projectPath: string; requestId: string; sessionId?: string }
  | { type: "initialize_git"; projectPath: string; requestId: string }
  | ({ type: "get_claude_project_trust"; requestId: string } & ClaudeTrustTarget)
  | ({
      type: "trust_claude_project";
      requestId: string;
      /** From the `claude_project_trust` the user confirmed. */
      fingerprint: string;
    } & ClaudeTrustTarget)
  | { type: "list_projects"; requestId?: string }
  | {
      type: "create_project";
      name: string;
      rootPaths: string[];
      requestId?: string;
    }
  | {
      type: "update_project";
      projectId: string;
      name: string;
      rootPaths: string[];
      requestId?: string;
    }
  | { type: "remove_project"; projectId: string; requestId?: string }
  | { type: "list_worktrees"; projectPath: string; requestId?: string }
  | {
      type: "remove_worktree";
      projectPath: string;
      worktreePath: string;
      requestId?: string;
    }
  | {
      type: "rewind";
      sessionId: string;
      targetUuid: string;
      mode: "conversation" | "code" | "both";
    }
  | { type: "rewind_dry_run"; sessionId: string; targetUuid: string }
  | { type: "fork"; sessionId: string; targetUuid?: string }
  | {
      /**
       * Stop a session and continue its task in a new session of another
       * provider. See docs/session-handoff.md.
       */
      type: "handoff_session";
      sessionId: string;
      targetProvider: Provider;
      /** What the target should do; it continues the task when omitted. */
      instruction?: string;
      /**
       * Hand over the conversation as it is and leave the source open. Needs
       * `session_handoff_keep_source_v1`: older Bridges stop the source.
       */
      keepSource?: boolean;
      /**
       * The app's remembered `start` options for the target provider (model,
       * effort, permission mode and the like). The Bridge takes the project,
       * worktree and prompt from the source, and replaces the permission mode
       * when the source's mode has a counterpart in the target.
       */
      start?: Record<string, unknown>;
    }
  | { type: "list_windows" }
  | {
      type: "take_screenshot";
      mode: "fullscreen" | "window";
      windowId?: number;
      projectPath: string;
      sessionId?: string;
      requestId?: string;
    }
  | {
      type: "get_debug_bundle";
      sessionId: string;
      traceLimit?: number;
      includeDiff?: boolean;
    }
  /** Tokens used through this Bridge per day (`token_usage_v1`). */
  | { type: "get_token_usage" }
  | {
      type: "get_usage";
      /**
       * Also read Antigravity's plan quota anew. Clients send it only when a
       * person asks for a refresh; without it the last reading is returned.
       */
      refreshAntigravity?: boolean;
      /**
       * Optional CLIs whose plan usage is wanted besides Antigravity's, which
       * is always reported. Clients name one only while it is turned on, as
       * reading it starts the CLI.
       */
      includeProviders?: string[];
    }
  | {
      type: "worker_decision";
      id: string;
      choice: "once" | "always" | "deny" | "revoke";
    }
  | {
      type: "get_worker_policy";
      requestId?: string;
    }
  | {
      type: "set_worker_policy";
      requestId?: string;
      version: number;
      scope: "global" | "project" | "bot";
      scopeKey?: string;
      disabledProviders?: Array<"claude" | "codex" | "antigravity" | "copilot">;
      autonomy?: "default" | "proactive" | "on_request";
      rules?: Array<{ id?: string; text: string }>;
    }
  | { type: "list_recordings" }
  | { type: "get_recording"; sessionId: string }
  | { type: "get_message_images"; claudeSessionId: string; messageUuid: string }
  | {
      type: "backup_prompt_history";
      data: string;
      appVersion: string;
      dbVersion: number;
    }
  | { type: "restore_prompt_history" }
  | { type: "get_prompt_history_backup_info" }
  | {
      type: "record_prompt_history";
      text: string;
      projectPath?: string;
      projectId?: string;
      projectName?: string;
      clientId: string;
      clientName?: string;
      sessionId?: string;
      usedAt?: string;
    }
  | {
      type: "sync_prompt_history";
      clientId: string;
      clientName?: string;
      sinceRevision?: number;
      entries?: PromptHistoryImportEntry[];
      includeDeleted?: boolean;
    }
  | {
      type: "mutate_prompt_history";
      id?: string;
      text?: string;
      projectPath?: string;
      projectId?: string;
      action: "favorite" | "delete" | "restore";
      isFavorite?: boolean;
      updatedAt?: string;
    }
  | {
      type: "import_prompt_history_v1";
      clientId: string;
      clientName?: string;
      entries: PromptHistoryImportEntry[];
    }
  | {
      type: "archive_session";
      sessionId: string;
      provider: Provider;
      projectPath: string;
    }
  | { type: "refresh_branch"; sessionId: string }
  // ---- Pins shared by every client of this Bridge (docs/pin-sync.md) ----
  | {
      /**
       * Ask for the pinned sessions and projects; answered with `pins`.
       * `seed` carries the pins the client kept locally and is adopted only
       * while the Bridge has never stored any.
       */
      type: "get_pins";
      seed?: {
        sessions?: Array<{
          provider: Provider;
          sessionId: string;
          projectPath: string;
        }>;
        projects?: string[];
      };
    }
  | {
      type: "set_session_pin";
      provider: Provider;
      sessionId: string;
      projectPath: string;
      pinned: boolean;
    }
  | { type: "set_project_pin"; projectPath: string; pinned: boolean }
  // ---- Shared state of this Bridge (docs/shared-state.md) ----
  | { type: "get_shared_state" }
  | {
      /**
       * Store `value` under `key` (null deletes it); answered by a
       * `shared_state_changed` broadcast that repeats `mutationId`.
       * `mode: "max"` keeps a stored string that is not smaller.
       */
      type: "set_shared_state";
      key: string;
      value?: unknown;
      mode?: "max";
      mutationId?: string;
    }
  | {
      /** Offer local copies; only keys the Bridge does not have are adopted. */
      type: "seed_shared_state";
      entries: Record<string, unknown>;
    }
  | {
      /**
       * A composer completion was chosen (docs/completion-ranking.md). The
       * Bridge counts it and broadcasts `shared_state_changed`.
       */
      type: "record_completion_use";
      kind: CompletionKind;
      name: string;
    }
  // ---- Git Operations (Phase 1-3) ----
  | {
      type: "git_stage";
      projectPath: string;
      files?: string[];
      hunks?: { file: string; hunkIndex: number }[];
      requestId?: string;
    }
  | {
      type: "git_unstage";
      projectPath: string;
      files?: string[];
      requestId?: string;
    }
  | {
      type: "git_unstage_hunks";
      projectPath: string;
      hunks: { file: string; hunkIndex: number }[];
      requestId?: string;
    }
  | {
      type: "git_commit";
      projectPath: string;
      sessionId?: string;
      message?: string;
      autoGenerate?: boolean;
      requestId?: string;
    }
  | { type: "git_push"; projectPath: string; requestId?: string }
  | { type: "git_branches"; projectPath: string; requestId?: string }
  | {
      type: "git_create_branch";
      projectPath: string;
      name: string;
      checkout?: boolean;
      requestId?: string;
    }
  | {
      type: "git_checkout_branch";
      projectPath: string;
      branch: string;
      requestId?: string;
    }
  | {
      type: "git_revert_file";
      projectPath: string;
      files: string[];
      requestId?: string;
    }
  | {
      type: "git_revert_hunks";
      projectPath: string;
      hunks: { file: string; hunkIndex: number }[];
      requestId?: string;
    }
  | { type: "git_fetch"; projectPath: string; requestId?: string }
  | { type: "git_pull"; projectPath: string; requestId?: string }
  | {
      type: "git_status";
      projectPath: string;
      sessionId?: string;
      includeRemote?: boolean;
      requestId?: string;
    }
  | { type: "git_remote_status"; projectPath: string; requestId?: string }
  | {
      type: "git_log";
      projectPath: string;
      /** Page size, 1-200. Defaults to 50. */
      limit?: number;
      /** Commits to skip from HEAD, for paging. */
      skip?: number;
      requestId: string;
    }
  | {
      type: "git_commit_diff";
      projectPath: string;
      /** Abbreviated or full commit hash. */
      commit: string;
      requestId: string;
    }
  | {
      type: "github_list";
      projectPath: string;
      kind: GitHubItemKind;
      requestId: string;
    }
  | {
      type: "github_item";
      projectPath: string;
      kind: GitHubItemKind;
      number: number;
      requestId: string;
    }
  | {
      type: "github_runs";
      projectPath: string;
      requestId: string;
    }
  | {
      type: "github_run";
      projectPath: string;
      runId: number;
      requestId: string;
    }
  // ---- Remote Terminal (docs/design/terminal.md) ----
  | {
      type: "terminal_list";
      requestId: string;
      projectPath?: string;
    }
  | {
      type: "terminal_open";
      requestId: string;
      projectPath?: string;
      sessionId?: string;
      cols: number;
      rows: number;
    }
  | {
      type: "terminal_attach";
      requestId: string;
      terminalId: string;
      cols?: number;
      rows?: number;
    }
  | {
      type: "terminal_detach";
      terminalId: string;
    }
  | {
      type: "terminal_input";
      terminalId: string;
      data: string;
      /**
       * The client's emulator produced this by itself, answering a query in
       * the output. It is not the user typing.
       */
      reply?: boolean;
    }
  | {
      type: "terminal_resize";
      terminalId: string;
      cols: number;
      rows: number;
    }
  | {
      type: "terminal_close";
      requestId: string;
      terminalId: string;
    };

export type TerminalErrorCode =
  | "terminal_disabled"
  | "terminal_unavailable"
  | "terminal_not_allowed"
  | "terminal_not_found"
  | "terminal_limit_reached"
  | "terminal_spawn_failed";

export interface TerminalSummary {
  terminalId: string;
  cwd: string;
  sessionId?: string;
  shell: string;
  title: string;
  cols: number;
  rows: number;
  createdAt: string;
  exited: boolean;
  exitCode?: number;
}

/** Image change detected in a git diff (binary image file). */
export interface ImageChange {
  filePath: string;
  isNew: boolean;
  isDeleted: boolean;
  isSvg: boolean;
  oldSize?: number;
  newSize?: number;
  /** Base64-encoded old image (included only for on-demand loads). */
  oldBase64?: string;
  /** Base64-encoded new image (included only for on-demand loads). */
  newBase64?: string;
  mimeType: string;
  /** Whether the image can be loaded on demand (auto-display or loadable range). */
  loadable: boolean;
  /** Whether the image qualifies for auto-display (≤ auto threshold). */
  autoDisplay?: boolean;
}

export interface DebugTraceEvent {
  ts: string;
  sessionId: string;
  direction: "incoming" | "outgoing" | "internal";
  channel: "ws" | "session" | "bridge";
  type: string;
  detail?: string;
}

export interface CodexCliJoinTarget {
  url: string;
  command: string;
}

/**
 * A context compaction boundary. Messages before it are summarized in the
 * model context. Opt-in: only sent to clients that list it in
 * `supportedServerMessages`.
 */
export type ContextCompactionMessage = {
  type: "context_compaction";
  /** Provider boundary id (Claude boundary uuid / Codex item id). */
  id?: string;
  provider: Provider;
  trigger?: "manual" | "auto";
  preTokens?: number;
  postTokens?: number;
  /** Claude / Antigravity compaction summary. Codex summaries are not readable. */
  summary?: string;
  timestamp?: string;
};

/**
 * `errorCode` of an `error` when the model declined the last user message. The
 * app then offers to edit it, to switch the model or to hand the session over.
 */
export const REQUEST_REFUSED = "request_refused";

export type ServerMessage =
  | BotResponse
  | {
      type: "system";
      subtype: string;
      sessionId?: string;
      claudeSessionId?: string;
      model?: string;
      provider?: Provider;
      projectPath?: string;
      workspace?: {
        kind: "project";
        projectId?: string;
        projectName?: string;
        rootPaths: string[];
      };
      approvalPolicy?: string;
      approvalsReviewer?: string;
      codexPermissionsMode?: CodexPermissionsMode;
      executionMode?: ExecutionMode;
      planMode?: boolean;
      slashCommands?: string[];
      /** Descriptions for `slashCommands`, keyed by command name. */
      slashCommandDescriptions?: Record<string, string>;
      skills?: string[];
      skillMetadata?: Array<{
        name: string;
        path: string;
        description: string;
        shortDescription?: string;
        enabled: boolean;
        scope: string;
        displayName?: string;
        defaultPrompt?: string;
        brandColor?: string;
      }>;
      apps?: string[];
      appMetadata?: Array<{
        id: string;
        name: string;
        description: string;
        installUrl?: string;
        isAccessible: boolean;
        isEnabled: boolean;
      }>;
      plugins?: string[];
      pluginMetadata?: Array<{
        id: string;
        name: string;
        path: string;
        marketplaceName: string;
        marketplacePath?: string;
        installed: boolean;
        enabled: boolean;
        displayName?: string;
        shortDescription?: string;
        longDescription?: string;
        defaultPrompt?: string;
        brandColor?: string;
        composerIcon?: string;
        composerIconUrl?: string;
      }>;
      worktreePath?: string;
      worktreeBranch?: string;
      permissionMode?: PermissionMode;
      sandboxMode?: string;
      modelReasoningEffort?: string;
      serviceTier?: string;
      networkAccessEnabled?: boolean;
      webSearchMode?: string;
      additionalWritableRoots?: string[];
      clearContext?: boolean;
      sourceSessionId?: string;
      /** The source session keeps running (fork), unlike restarts/rewinds. */
      forked?: boolean;
      /**
       * The session continues `sourceSessionId` in another provider. The
       * source has been stopped, and the chat screen has to be replaced.
       */
      handoff?: boolean;
      resumeRequestId?: string;
      requestId?: string;
      /** Claude settings, sent with subtype `claude_settings`. */
      effort?: string;
      fastMode?: boolean;
      ultracode?: boolean;
      tipCode?: string;
      codexCliJoin?: CodexCliJoinTarget;
      /** Antigravity session settings: current and selectable models/modes. */
      antigravity?: AntigravitySettings;
      acpSettings?: AcpSettings;
    }
  | {
      type: "assistant";
      message: AssistantMessage;
      messageUuid?: string;
      /** Local images embedded with markdown image syntax in the text. */
      images?: AssistantImageRef[];
      /**
       * Transient: local image paths already surfaced as ImageGeneration
       * tool_result cards, so markdown image attachment skips duplicates.
       * Stripped by SessionManager before sending to clients.
       */
      omitAssistantImagePaths?: string[];
    }
  | {
      type: "tool_result";
      toolUseId: string;
      content: string;
      toolName?: string;
      permissionOutcome?:
        | "approved"
        | "approved_for_session"
        | "rejected"
        | "answered";
      images?: ImageRef[];
      userMessageUuid?: string;
      rawContentBlocks?: unknown[];
      /**
       * Transient: set on replayed tool_result messages (e.g. Antigravity
       * `session/load`) so ImageStore re-registers images without duplicating
       * GalleryStore entries. Stripped before sending to clients.
       */
      skipGallery?: boolean;
      /** Internal allowlist for a log replay. Never scan its output for paths. */
      replayImagePaths?: string[];
    }
  | {
      type: "result";
      notification?: GoalNotification;
      subtype: string;
      result?: string;
      error?: string;
      cost?: number;
      duration?: number;
      sessionId?: string;
      stopReason?: string;
      inputTokens?: number;
      cachedInputTokens?: number;
      outputTokens?: number;
      /** Reasoning tokens, where the provider reports them apart. */
      thoughtTokens?: number;
      toolCalls?: number;
      fileEdits?: number;
    }
  | {
      type: "guardian_approval";
      risk: "medium" | "high";
      reason: string;
      authorization?: string;
    }
  | {
      type: "error";
      message: string;
      errorCode?: string;
      protocolVersion?: number;
      minimumProtocolVersion?: number;
      sessionId?: string;
      toolUseId?: string;
      path?: string;
      projectId?: string;
      workspaceKind?: "project" | "unassigned";
      requestId?: string;
      requestScope?: "list" | "project";
      offset?: number;
    }
  | {
      type: "push_registration_result";
      token: string;
      requestId: string;
      success: boolean;
      error?: string;
    }
  | {
      type: "session_link_resolution";
      requestId: string;
      sourceSessionId: string;
      status: "live" | "recent" | "unavailable";
      bridgeSessionId?: string;
      provider?: Provider;
      recentSession?: Record<string, unknown>;
    }
  | {
      type: "session_context";
      sessionId: string;
      context: Record<string, unknown>;
    }
  | { type: "session_activity"; sessionId?: string; at: string; historySeq?: number }
  | { type: "performance_mode_state"; deliveryRevision: number }
  | { type: "archive_result"; sessionId: string; success: boolean; error?: string }
  | { type: "branch_update"; sessionId: string; branch: string }
  | {
      type: "input_ack";
      sessionId: string;
      clientMessageId?: string;
      acceptedSeq: number;
      queued: boolean;
    }
  | {
      type: "input_rejected";
      sessionId: string;
      clientMessageId?: string;
      reason: string;
    }
  | {
      type: "past_history";
      claudeSessionId: string;
      sessionId: string;
      messages: unknown[];
      /** Only the newest rows were sent, see `historyWindow`. */
      olderHistoryAvailable?: boolean;
    }
  | {
      /** Answers `get_claude_project_trust` and `trust_claude_project`. */
      type: "claude_project_trust";
      requestId: string;
      /** Absent with `error`. */
      review?: ClaudeProjectReview;
      /** The running session was restarted with the project settings. */
      reloaded?: boolean;
      error?: string;
    }
  | {
      type: "project_setup_result";
      requestId: string;
      projectPath?: string;
      copiedFiles?: string[];
      error?: string;
    }
  | {
      type: "recent_sessions";
      sessions: unknown[];
      hasMore: boolean;
      pinnedSessions?: unknown[];
      limit?: number;
      offset?: number;
      projectPath?: string;
      projectId?: string;
      workspaceKind?: "project" | "unassigned";
      requestScope?: "list" | "project";
      requestId?: string;
    }
  | { type: "recording_list"; recordings: unknown[] }
  | { type: "recording_content"; sessionId: string; content: string }
  | {
      type: "session_list";
      sessions: unknown[];
      allowedDirs: string[];
      claudeModels: string[];
      claudeModelOptions: unknown[];
      claudeModelEfforts: Record<string, string[]>;
      codexModels: string[];
      codexModelReasoningEfforts: Record<string, string[]>;
      codexFallbackEffortModels?: string[];
      codexModelServiceTiers: Record<string, string[]>;
      codexModelServiceTierMetadata: Record<string, unknown>;
      codexProfiles: string[];
      defaultCodexProfile?: string;
      codexAutoReviewDisabled: boolean;
      bridgeVersion: string;
      bridgeInstanceId?: string;
      protocolVersion: number;
      minimumProtocolVersion: number;
      protocolCapabilities: string[];
      providerCatalogs?: Partial<Record<Provider, AcpCatalog>>;
      antigravityCatalog?: AcpCatalog;
    }
  | { type: "status"; status: ProcessStatus }
  | {
      type: "history";
      messages: ServerMessage[];
      /** Older messages exist that are not in this one. */
      olderHistoryAvailable?: boolean;
    }
  | ContextCompactionMessage
  | AgentActivityMessage
  | SessionUsageMessage
  | SessionRecapMessage
  | {
      type: "session_transcript";
      sessionId: string;
      requestId: string;
      provider: Provider;
      /** Index of messages[0] within the full transcript. */
      startIndex: number;
      /** Exclusive end index of this page. */
      endIndex: number;
      total: number;
      /** Past-history format, including `role: "compaction"` markers. */
      messages: unknown[];
    }
  | {
      type: "history_delta";
      filtered?: boolean;
      sessionId?: string;
      fromSeq: number;
      toSeq: number;
      messages: Array<{ seq: number; message: ServerMessage }>;
      status?: ProcessStatus;
    }
  | {
      type: "history_snapshot";
      filtered?: boolean;
      sessionId?: string;
      fromSeq: number;
      toSeq: number;
      messages: Array<{ seq: number; message: ServerMessage }>;
      status?: ProcessStatus;
      reason: "compacted" | "reset";
      olderHistoryAvailable?: boolean;
    }
  | {
      type: "conversation_queue";
      sessionId?: string;
      limit: number;
      items: QueuedInputItem[];
    }
  | {
      /** Full set of live background tasks; replaces the previous set. */
      type: "background_tasks";
      sessionId?: string;
      tasks: BackgroundTaskInfo[];
    }
  | { type: "codex_recovery_state"; sessionId?: string; recovery: CodexRecoveryState }
  | {
      type: "goal_state";
      notification?: GoalNotification;
      sessionId?: string;
      goal: CodexGoal | null;
    }
  | {
      type: "permission_request";
      toolUseId: string;
      toolName: string;
      input: Record<string, unknown>;
      autoReview?: AutoReviewMetadata;
    }
  | { type: "permission_resolved"; toolUseId: string }
  | { type: "stream_delta"; text: string }
  | { type: "thinking_delta"; text: string }
  | {
      type: "reveal_file_result";
      requestId: string;
      errorCode?: "not_local_mac" | "path_not_allowed" | "reveal_failed";
    }
  | {
      type: "local_bridge_check_result";
      requestId: string;
      isLocal: boolean;
      platform?: string;
    }
  | {
      type: "open_file_result";
      requestId: string;
      errorCode?:
        | "not_local_mac"
        | "path_not_allowed"
        | "unsafe_file_type"
        | "open_failed";
    }
  | {
      type: "file_content";
      projectPath?: string;
      requestId?: string;
      filePath: string;
      kind?: "text" | "image" | "audio" | "video" | "model" | "pdf";
      content: string;
      language?: string;
      error?: string;
      totalLines?: number;
      truncated?: boolean;
      base64?: string;
      mimeType?: string;
      sizeBytes?: number;
      mediaUrl?: string;
    }
  | {
      type: "file_edit_content";
      projectPath: string;
      requestId: string;
      filePath: string;
      content: string;
      /** Hash of the file's bytes; send it back as `baseSha256`. */
      sha256?: string;
      sizeBytes?: number;
      error?: string;
      errorCode?: string;
    }
  | {
      type: "ai_settings_list";
      requestId: string;
      roots: {
        id: "claude" | "codex" | "agents";
        /** Absolute path on the Bridge's machine; `projectPath` for edits. */
        path: string;
        /** Paths relative to `path`, `/`-separated. */
        files: string[];
        truncated?: true;
      }[];
      error?: string;
    }
  | {
      type: "write_file_result";
      projectPath: string;
      requestId: string;
      filePath: string;
      /** Hash and size of the saved file. Absent on failure. */
      sha256?: string;
      sizeBytes?: number;
      /** Hash of the file on disk when `errorCode` is `file_write_conflict`. */
      currentSha256?: string;
      error?: string;
      errorCode?: string;
    }
  | {
      type: "file_list";
      projectPath?: string;
      requestId?: string;
      files: string[];
      ignored?: boolean[];
      modifiedAt?: Record<string, number>;
      totalFiles?: number;
      truncated?: boolean;
      error?: string;
    }
  | {
      type: "file_index_sync";
      projectPath?: string;
      requestId?: string;
      mode: "full" | "delta" | "unchanged";
      revision?: string;
      files?: string[];
      added?: string[];
      removed?: string[];
      totalFiles?: number;
      truncated?: boolean;
      error?: string;
    }
  | {
      type: "file_download_ready";
      requestId: string;
      filePath: string;
      fileName: string;
      mimeType: string;
      sizeBytes: number;
      downloadUrl: string;
    }
  | {
      type: "file_upload_ready";
      requestId: string;
      fileName: string;
      sizeBytes: number;
      uploadUrl: string;
      uploadToken: string;
      /** For a chat attachment: the `id` in `input.fileAttachments`. */
      attachmentId?: string;
      expiresAt?: string;
    }
  | {
      type: "file_upload_complete";
      requestId: string;
      filePath: string;
      fileName: string;
      sizeBytes: number;
      sha256: string;
      skipped: boolean;
    }
  | { type: "project_history"; projects: string[]; removedProjects?: string[] }
  | {
      type: "projects";
      projects: Array<{
        id: string;
        name: string;
        rootPaths: string[];
        createdAt: string;
        updatedAt: string;
      }>;
      requestId?: string;
    }
  | {
      type: "gallery_list";
      images: GalleryImageInfo[];
      projectPath?: string;
      sessionId?: string;
      requestId?: string;
    }
  | { type: "gallery_new_image"; image: GalleryImageInfo }
  | {
      type: "directory_listing";
      path: string;
      directories: Array<{ name: string; path: string }>;
      files?: Array<{ name: string; path: string }>;
      requestId?: string;
    }
  | {
      type: "diff_result";
      hasCommits?: boolean;
      projectPath?: string;
      requestId?: string;
      staged?: boolean;
      diff: string;
      error?: string;
      errorCode?: string;
      imageChanges?: ImageChange[];
    }
  | {
      type: "diff_image_result";
      projectPath?: string;
      requestId?: string;
      filePath: string;
      version: "old" | "new" | "both";
      base64?: string;
      mimeType?: string;
      error?: string;
      oldBase64?: string;
      newBase64?: string;
    }
  | {
      type: "worktree_list";
      projectPath?: string;
      requestId?: string;
      worktrees: WorktreeInfo[];
      mainBranch?: string;
      error?: string;
    }
  | {
      type: "worktree_removed";
      projectPath?: string;
      requestId?: string;
      worktreePath: string;
      error?: string;
    }
  | { type: "tool_use_summary"; summary: string; precedingToolUseIds: string[] }
  | {
      /**
       * The session's conversation was rewound in place (edit or retract).
       * Clients drop their cached history and fetch it again.
       */
      type: "conversation_rewound";
      sessionId?: string;
    }
  | {
      /**
       * The interrupted prompt was removed from the conversation. Sent before
       * the replacement session's `session_created` so the client can put the
       * text back into the composer of the source session.
       */
      type: "input_retracted";
      sessionId?: string;
      text: string;
    }
  | {
      type: "rewind_preview";
      sessionId?: string;
      canRewind: boolean;
      filesChanged?: string[];
      insertions?: number;
      deletions?: number;
      error?: string;
    }
  | {
      type: "rewind_result";
      sessionId?: string;
      success: boolean;
      mode: "conversation" | "code" | "both";
      error?: string;
    }
  | {
      type: "user_input";
      text: string;
      clientMessageId?: string;
      userMessageUuid?: string;
      isSynthetic?: boolean;
      isMeta?: boolean;
      imageCount?: number;
      timestamp?: string;
      images?: ImageRef[];
      /** Metadata for non-image media attachments (PDF, audio, video). */
      attachments?: MediaAttachmentSummary[];
    }
  | { type: "window_list"; windows: WindowInfo[] }
  | {
      type: "screenshot_result";
      projectPath?: string;
      sessionId?: string;
      requestId?: string;
      success: boolean;
      image?: GalleryImageInfo;
      error?: string;
    }
  | {
      type: "debug_bundle";
      sessionId: string;
      generatedAt: string;
      session: {
        id: string;
        provider: Provider;
        status: ProcessStatus;
        projectPath: string;
        worktreePath?: string;
        worktreeBranch?: string;
        claudeSessionId?: string;
        createdAt: string;
        lastActivityAt: string;
      };
      pastMessageCount: number;
      historySummary: string[];
      debugTrace: DebugTraceEvent[];
      traceFilePath: string;
      reproRecipe: {
        wsUrlHint: string;
        startBridgeCommand: string;
        resumeSessionMessage: Record<string, unknown>;
        getHistoryMessage: Record<string, unknown>;
        getDebugBundleMessage: Record<string, unknown>;
        notes: string[];
      };
      agentPrompt: string;
      diff: string;
      diffError?: string;
      savedBundlePath?: string;
    }
  | { type: "usage_result"; providers: UsageInfoPayload[] }
  /** Days without usage are left out. */
  | { type: "token_usage_result"; today: string; days: TokenUsageDay[] }
  | {
      type: "worker_review";
      id: string;
      details: Record<string, unknown> | null;
    }
  | {
      type: "worker_policy_result";
      requestId?: string;
      policy: Record<string, unknown>;
    }
  | {
      type: "worker_policy_updated";
      scope: "global" | "project" | "bot";
      scopeKey?: string;
      summary?: string;
      version: number;
    }
  | {
      type: "provider_catalog";
      provider: Provider;
      requestId?: string;
      catalog?: AcpCatalog;
      error?: string;
    }
  | {
      type: "antigravity_catalog";
      requestId?: string;
      catalog?: AntigravityCatalog;
      error?: string;
    }
  | {
      type: "antigravity_permissions";
      requestId?: string;
      configPath?: string;
      permissions?: AntigravityPermissionLists;
      history?: AntigravityApprovalHistoryView[];
      error?: string;
    }
  | { type: "message_images_result"; messageUuid: string; images: ImageRef[] }
  | {
      type: "prompt_history_backup_result";
      success: boolean;
      backedUpAt?: string;
      error?: string;
    }
  | {
      type: "prompt_history_restore_result";
      success: boolean;
      data?: string;
      appVersion?: string;
      dbVersion?: number;
      backedUpAt?: string;
      error?: string;
    }
  | {
      type: "prompt_history_backup_info";
      exists: boolean;
      appVersion?: string;
      dbVersion?: number;
      backedUpAt?: string;
      sizeBytes?: number;
    }
  | {
      type: "prompt_history_sync_result";
      success: boolean;
      bridgeInstanceId?: string;
      revision?: number;
      syncedAt?: string;
      fullSnapshot?: boolean;
      entries?: PromptHistoryEntry[];
      error?: string;
    }
  | {
      type: "prompt_history_mutation_result";
      success: boolean;
      bridgeInstanceId?: string;
      revision?: number;
      entry?: PromptHistoryEntry;
      error?: string;
    }
  | {
      /**
       * Pinned sessions and projects of this Bridge: the answer to
       * `get_pins`, and broadcast after every change. Opt-in.
       */
      type: "pins";
      sessions: Array<{
        provider: Provider;
        sessionId: string;
        projectPath: string;
      }>;
      projects: string[];
    }
  | {
      /** Every shared entry: the answer to `get_shared_state`. Opt-in. */
      type: "shared_state";
      storeId: string;
      entries: Record<string, unknown>;
    }
  | {
      /** One entry changed (`value: null` = absent). Opt-in. */
      type: "shared_state_changed";
      key: string;
      value: unknown;
      mutationId?: string;
    }
  | {
      /** The answer to `seed_shared_state`. Opt-in. */
      type: "shared_state_seeded";
      storeId: string;
      adopted: string[];
    }
  | {
      type: "prompt_history_status";
      bridgeInstanceId: string;
      revision: number;
      entryCount: number;
      updatedAt?: string;
    }
  | {
      type: "rename_result";
      sessionId: string;
      name: string | null;
      success: boolean;
      error?: string;
    }
  // ---- Git Operations (Phase 1-3) ----
  | {
      type: "git_stage_result";
      projectPath?: string;
      requestId?: string;
      success: boolean;
      error?: string;
    }
  | {
      type: "git_unstage_result";
      projectPath?: string;
      requestId?: string;
      success: boolean;
      error?: string;
    }
  | {
      type: "git_unstage_hunks_result";
      projectPath?: string;
      requestId?: string;
      success: boolean;
      error?: string;
    }
  | {
      type: "git_commit_result";
      projectPath?: string;
      requestId?: string;
      success: boolean;
      commitHash?: string;
      message?: string;
      error?: string;
    }
  | {
      type: "git_push_result";
      projectPath?: string;
      requestId?: string;
      success: boolean;
      error?: string;
    }
  | {
      type: "git_branches_result";
      projectPath?: string;
      requestId?: string;
      current: string;
      branches: string[];
      checkedOutBranches?: string[];
      remoteStatusByBranch?: Record<
        string,
        { ahead: number; behind: number; hasUpstream: boolean }
      >;
      error?: string;
    }
  | {
      type: "git_create_branch_result";
      projectPath?: string;
      requestId?: string;
      success: boolean;
      error?: string;
    }
  | {
      type: "git_checkout_branch_result";
      projectPath?: string;
      requestId?: string;
      success: boolean;
      error?: string;
    }
  | {
      type: "git_revert_file_result";
      projectPath?: string;
      requestId?: string;
      success: boolean;
      error?: string;
    }
  | {
      type: "git_revert_hunks_result";
      projectPath?: string;
      requestId?: string;
      success: boolean;
      error?: string;
    }
  | {
      type: "git_fetch_result";
      projectPath?: string;
      requestId?: string;
      success: boolean;
      error?: string;
    }
  | {
      type: "git_pull_result";
      projectPath?: string;
      requestId?: string;
      success: boolean;
      message?: string;
      error?: string;
    }
  | {
      type: "git_status_result";
      sessionId?: string;
      projectPath: string;
      requestId?: string;
      hasUncommittedChanges: boolean;
      stagedCount: number;
      unstagedCount: number;
      untrackedCount: number;
      remoteStatusIncluded?: boolean;
      hasRemoteChanges?: boolean;
      commitsAhead?: number;
      commitsBehind?: number;
      hasUpstream?: boolean;
      branch?: string;
      remoteError?: string;
      error?: string;
    }
  | {
      type: "git_remote_status_result";
      projectPath?: string;
      requestId?: string;
      ahead: number;
      behind: number;
      branch: string;
      hasUpstream: boolean;
      error?: string;
    }
  | {
      type: "git_log_result";
      projectPath: string;
      requestId: string;
      /** Echo of the requested offset. */
      skip: number;
      commits: {
        hash: string;
        shortHash: string;
        parents: string[];
        authorName: string;
        authoredAt: string;
        refs: string[];
        subject: string;
        body: string;
      }[];
      hasMore: boolean;
      error?: string;
      errorCode?: string;
    }
  | {
      type: "git_commit_diff_result";
      projectPath: string;
      requestId: string;
      /** Full hash when resolved, otherwise the requested value. */
      commit: string;
      diff: string;
      error?: string;
      errorCode?: string;
    }
  | {
      type: "github_list_result";
      requestId: string;
      projectPath: string;
      kind: GitHubItemKind;
      /** "owner/name" */
      repository?: string;
      items?: GitHubItemSummary[];
      error?: GitHubError;
    }
  | {
      type: "github_item_result";
      requestId: string;
      projectPath: string;
      kind: GitHubItemKind;
      number: number;
      item?: GitHubItemDetail;
      error?: GitHubError;
    }
  | {
      type: "github_runs_result";
      requestId: string;
      projectPath: string;
      /** "owner/name" */
      repository?: string;
      runs?: GitHubWorkflowRunSummary[];
      error?: GitHubError;
    }
  | {
      type: "github_run_result";
      requestId: string;
      projectPath: string;
      runId: number;
      run?: GitHubWorkflowRunDetail;
      error?: GitHubError;
    }
  // ---- Remote Terminal (docs/design/terminal.md) ----
  | {
      type: "terminal_list_result";
      requestId: string;
      terminals?: TerminalSummary[];
      /**
       * Canonical form of the requested `projectPath`, comparable with
       * `TerminalSummary.cwd`. Absent when no path was sent or it cannot
       * host a terminal.
       */
      projectCwd?: string;
      error?: string;
      errorCode?: TerminalErrorCode;
    }
  | {
      type: "terminal_open_result";
      requestId: string;
      terminal?: TerminalSummary;
      error?: string;
      errorCode?: TerminalErrorCode;
    }
  | {
      type: "terminal_attach_result";
      requestId: string;
      terminalId: string;
      terminal?: TerminalSummary;
      replayData?: string;
      error?: string;
      errorCode?: TerminalErrorCode;
    }
  | {
      type: "terminal_output";
      terminalId: string;
      data: string;
    }
  | {
      type: "terminal_exit";
      terminalId: string;
      exitCode?: number;
      signal?: number;
      /**
       * The terminal was removed from the Bridge (closed by a client or
       * evicted while idle) and can no longer be attached.
       */
      closed?: boolean;
    }
  | {
      type: "terminal_close_result";
      requestId: string;
      terminalId: string;
      error?: string;
      errorCode?: TerminalErrorCode;
    };

export interface UsageWindowPayload {
  utilization: number;
  resetsAt: string;
}

export interface UsageInfoPayload {
  provider: Provider;
  /** Quota group name, for providers with several groups (Antigravity). */
  label?: string;
  fiveHour: UsageWindowPayload | null;
  sevenDay: UsageWindowPayload | null;
  month?: UsageWindowPayload;
  modelWindows?: Array<UsageWindowPayload & { label: string }>;
  error?: string;
}

export type ProcessStatus =
  | "starting"
  | "idle"
  | "running"
  | "waiting_approval"
  | "compacting";

// ---- Helpers ----

/** Normalize tool_result content: may be string or array of content blocks. */
export function normalizeToolResultContent(
  content: string | unknown[],
): string {
  if (Array.isArray(content)) {
    return (content as Array<Record<string, unknown>>)
      .filter((c) => c.type === "text")
      .map((c) => c.text as string)
      .join("\n");
  }
  return typeof content === "string" ? content : String(content ?? "");
}

const CLAUDE_EFFORTS = ["low", "medium", "high", "xhigh", "max"] as const;
const PERMISSION_MODES = [
  "default",
  "auto",
  "acceptEdits",
  "bypassPermissions",
  "plan",
] as const;
const EXECUTION_MODES = ["default", "acceptEdits", "fullAccess"] as const;
const APPROVAL_POLICIES = [
  "untrusted",
  "on-request",
  "on-failure",
  "never",
] as const;
const APPROVAL_REVIEWERS = [
  "user",
  "auto_review",
  "guardian_subagent",
] as const;
const CODEX_PERMISSION_MODES = [
  "default",
  "autoReview",
  "fullAccess",
  "custom",
] as const;
const WEB_SEARCH_MODES = ["disabled", "cached", "live"] as const;

function isFileEditKind(
  value: unknown,
): value is "project" | "ai_settings" | undefined {
  return value === undefined || value === "project" || value === "ai_settings";
}

function isNonEmptyString(value: unknown): value is string {
  return typeof value === "string" && value.trim().length > 0;
}

function isOptionalString(value: unknown): boolean {
  return value === undefined || typeof value === "string";
}

function isOptionalBoolean(value: unknown): boolean {
  return value === undefined || typeof value === "boolean";
}

function isOptionalNonEmptyString(value: unknown): boolean {
  return (
    value === undefined ||
    (typeof value === "string" && value.trim().length > 0)
  );
}

/** `attention` drops completions and progress; `off` drops everything. */
export type WorkerNotifications = "all" | "attention" | "off";

function isEnum(value: unknown, allowed: readonly string[]): boolean {
  return typeof value === "string" && allowed.includes(value);
}

function isOptionalEnum(
  value: unknown,
  allowed: readonly string[],
): boolean {
  return value === undefined || isEnum(value, allowed);
}

function isOptionalStringArray(value: unknown): boolean {
  return (
    value === undefined ||
    (Array.isArray(value) && value.every((item) => typeof item === "string"))
  );
}

/** Options shared by new and resumed sessions must follow one contract. */
function hasValidSessionOptions(msg: Record<string, unknown>): boolean {
  return (
    isOptionalEnum(msg.provider, PROVIDERS) &&
    isOptionalString(msg.sandboxMode) &&
    isOptionalString(msg.model) &&
    isOptionalEnum(msg.effort, CLAUDE_EFFORTS) &&
    isOptionalBoolean(msg.claudeFastMode) &&
    isOptionalBoolean(msg.claudeUltracode) &&
    (msg.maxTurns === undefined ||
      (Number.isInteger(msg.maxTurns) && Number(msg.maxTurns) >= 1)) &&
    (msg.maxBudgetUsd === undefined ||
      (typeof msg.maxBudgetUsd === "number" &&
        Number.isFinite(msg.maxBudgetUsd) &&
        msg.maxBudgetUsd >= 0)) &&
    isOptionalString(msg.fallbackModel) &&
    isOptionalBoolean(msg.forkSession) &&
    isOptionalBoolean(msg.persistSession) &&
    isOptionalString(msg.profile) &&
    isOptionalNonEmptyString(msg.modelReasoningEffort) &&
    isOptionalNonEmptyString(msg.serviceTier) &&
    isOptionalBoolean(msg.networkAccessEnabled) &&
    isOptionalBoolean(msg.workspaceNetworkOptIn) &&
    isOptionalEnum(msg.permissionMode, PERMISSION_MODES) &&
    isOptionalEnum(msg.executionMode, EXECUTION_MODES) &&
    isOptionalEnum(msg.approvalPolicy, APPROVAL_POLICIES) &&
    isOptionalEnum(msg.approvalsReviewer, APPROVAL_REVIEWERS) &&
    isOptionalEnum(msg.codexPermissionsMode, CODEX_PERMISSION_MODES) &&
    isOptionalBoolean(msg.planMode) &&
    isOptionalEnum(msg.webSearchMode, WEB_SEARCH_MODES) &&
    isOptionalStringArray(msg.additionalWritableRoots) &&
    isOptionalNonEmptyString(msg.projectId) &&
    isOptionalNonEmptyString(msg.projectName) &&
    isOptionalEnum(msg.workspaceKind, ["project"])
  );
}

function hasValidStartOptions(msg: Record<string, unknown>): boolean {
  return (
    hasValidSessionOptions(msg) &&
    isOptionalNonEmptyString(msg.thoughtLevel) &&
    isOptionalString(msg.sessionId) &&
    isOptionalBoolean(msg.continue) &&
    isOptionalBoolean(msg.useWorktree) &&
    isOptionalString(msg.worktreeBranch) &&
    isOptionalString(msg.existingWorktreePath) &&
    isOptionalBoolean(msg.autoRename)
  );
}

// ---- Parser ----

const RECENT_SESSIONS_MAX_LIMIT = 500;
const RECENT_SESSIONS_MAX_OFFSET = 100_000;
const RECENT_SESSIONS_MAX_REQUEST_ID_LENGTH = 128;
const RECENT_SESSIONS_MAX_PINNED_SESSIONS = 1000;
const RECENT_SESSIONS_MAX_PROJECT_FILTERS = 100;

function isValidRecentProjectFilters(value: unknown): boolean {
  if (!Array.isArray(value)) return false;
  if (value.length > RECENT_SESSIONS_MAX_PROJECT_FILTERS) return false;
  return value.every((entry) => {
    if (!entry || typeof entry !== "object" || Array.isArray(entry))
      return false;
    const { projectPath, projectId, workspaceKind } = entry as Record<
      string,
      unknown
    >;
    if (projectPath !== undefined && typeof projectPath !== "string")
      return false;
    if (projectId !== undefined && typeof projectId !== "string") return false;
    if (
      workspaceKind !== undefined &&
      workspaceKind !== "project" &&
      workspaceKind !== "unassigned"
    )
      return false;
    return isNonEmptyString(projectPath) || isNonEmptyString(projectId);
  });
}

function isValidRecentDate(value: unknown): boolean {
  return (
    typeof value === "string" &&
    value.trim().length > 0 &&
    Number.isFinite(Date.parse(value))
  );
}

const PIN_MAX_PATH_LENGTH = 4096;

function isValidPinProjectPath(value: unknown, allowEmpty: boolean): boolean {
  return (
    typeof value === "string" &&
    value.length <= PIN_MAX_PATH_LENGTH &&
    (allowEmpty || value.length > 0)
  );
}

function isValidPinSeed(value: unknown): boolean {
  if (value === undefined) return true;
  if (!value || typeof value !== "object" || Array.isArray(value)) return false;
  const { sessions, projects } = value as Record<string, unknown>;
  if (sessions !== undefined) {
    if (!isValidRecentPinnedSessions(sessions)) return false;
    const pins = sessions as Array<Record<string, unknown>>;
    if (!pins.every((pin) => isValidPinProjectPath(pin.projectPath, true)))
      return false;
  }
  if (projects !== undefined) {
    if (!Array.isArray(projects)) return false;
    if (projects.length > RECENT_SESSIONS_MAX_PINNED_SESSIONS) return false;
    if (!projects.every((path) => isValidPinProjectPath(path, false)))
      return false;
  }
  return true;
}

function isValidRecentPinnedSessions(value: unknown): boolean {
  if (!Array.isArray(value)) return false;
  if (value.length > RECENT_SESSIONS_MAX_PINNED_SESSIONS) return false;
  return value.every((pin) => {
    if (!pin || typeof pin !== "object") return false;
    const { provider, sessionId } = pin as Record<string, unknown>;
    return isProvider(provider) && isNonEmptyString(sessionId);
  });
}
const GALLERY_MAX_PROJECT_PATH_LENGTH = 4096;
const GALLERY_MAX_SESSION_ID_LENGTH = 512;
const GALLERY_MAX_REQUEST_ID_LENGTH = 128;
const FILE_INDEX_MAX_REVISION_LENGTH = 128;

export function parseClientMessage(data: string): ClientMessage | null {
  try {
    const msg = JSON.parse(data) as Record<string, unknown>;
    if (!msg.type || typeof msg.type !== "string") return null;
    if (
      msg.requestId !== undefined &&
      (typeof msg.requestId !== "string" ||
        msg.requestId.trim().length === 0 ||
        msg.requestId.length > GALLERY_MAX_REQUEST_ID_LENGTH)
    )
      return null;
    const hasOnlyKeys = (allowedKeys: readonly string[]): boolean => {
      const allowed = new Set(allowedKeys);
      return Object.keys(msg).every((key) => allowed.has(key));
    };
    const isPromptHistoryEntry = (value: unknown): boolean => {
      if (!value || typeof value !== "object") return false;
      const entry = value as Record<string, unknown>;
      if (typeof entry.text !== "string") return false;
      if (
        entry.projectPath !== undefined &&
        typeof entry.projectPath !== "string"
      )
        return false;
      if (entry.projectId !== undefined && typeof entry.projectId !== "string")
        return false;
      if (entry.projectName !== undefined && typeof entry.projectName !== "string")
        return false;
      if (
        entry.id !== undefined &&
        typeof entry.id !== "string"
      )
        return false;
      if (
        entry.useCount !== undefined &&
        (!Number.isInteger(entry.useCount) || Number(entry.useCount) < 0)
      )
        return false;
      if (
        entry.totalUseCount !== undefined &&
        (!Number.isInteger(entry.totalUseCount) ||
          Number(entry.totalUseCount) < 0)
      )
        return false;
      if (
        entry.isFavorite !== undefined &&
        typeof entry.isFavorite !== "boolean"
      )
        return false;
      return true;
    };

    switch (msg.type) {
      case "client_capabilities":
        if (
          msg.deliveryRevision !== undefined &&
          (!Number.isSafeInteger(msg.deliveryRevision) || Number(msg.deliveryRevision) < 0)
        ) return null;
        if (
          msg.performanceMode !== undefined && typeof msg.performanceMode !== "boolean"
        ) return null;
        if (
          msg.sessionPerformanceModes !== undefined && (
            msg.sessionPerformanceModes === null ||
            typeof msg.sessionPerformanceModes !== "object" ||
            Array.isArray(msg.sessionPerformanceModes) ||
            Object.values(msg.sessionPerformanceModes).some((value) => typeof value !== "boolean")
          )
        ) return null;
        if (
          msg.performanceFilter !== undefined &&
          !isPerformanceFilter(msg.performanceFilter)
        ) return null;
        if (
          msg.sessionPerformanceFilters !== undefined && (
            msg.sessionPerformanceFilters === null ||
            typeof msg.sessionPerformanceFilters !== "object" ||
            Array.isArray(msg.sessionPerformanceFilters) ||
            Object.values(msg.sessionPerformanceFilters).some((value) => !isPerformanceFilter(value))
          )
        ) return null;
        if (
          msg.historyWindow !== undefined &&
          (!Number.isInteger(msg.historyWindow) || Number(msg.historyWindow) < 1)
        ) return null;
        if (msg.appVersion !== undefined && typeof msg.appVersion !== "string")
          return null;
        if (
          msg.protocolVersion !== undefined &&
          (!Number.isInteger(msg.protocolVersion) ||
            Number(msg.protocolVersion) < 1)
        )
          return null;
        if (
          msg.minimumProtocolVersion !== undefined &&
          (!Number.isInteger(msg.minimumProtocolVersion) ||
            Number(msg.minimumProtocolVersion) < 1)
        )
          return null;
        if (
          msg.minimumProtocolVersion !== undefined &&
          (msg.protocolVersion === undefined ||
            Number(msg.minimumProtocolVersion) > Number(msg.protocolVersion))
        )
          return null;
        if (msg.supportedServerMessages !== undefined) {
          if (!Array.isArray(msg.supportedServerMessages)) return null;
          if (
            msg.supportedServerMessages.some(
              (type) => typeof type !== "string",
            )
          )
            return null;
        }
        break;
      case "start":
        if (msg.initialPrompt !== undefined && (typeof msg.initialPrompt !== "string" || msg.initialPrompt.length > 16000)) return null;
        if (
          typeof msg.projectPath !== "string" ||
          !hasValidStartOptions(msg)
        )
          return null;
        break;
      case "input":
        if (typeof msg.text !== "string") return null;
        if (
          msg.delivery !== undefined &&
          msg.delivery !== "steer" &&
          msg.delivery !== "queue"
        )
          return null;
        if (
          msg.clientMessageId !== undefined &&
          typeof msg.clientMessageId !== "string"
        )
          return null;
        if (
          msg.baseSeq !== undefined &&
          (typeof msg.baseSeq !== "number" ||
            !Number.isInteger(msg.baseSeq) ||
            msg.baseSeq < 0)
        )
          return null;
        // Validate images array if provided
        if (msg.images !== undefined) {
          if (!Array.isArray(msg.images)) return null;
          for (const img of msg.images) {
            if (
              typeof img?.base64 !== "string" ||
              typeof img?.mimeType !== "string"
            )
              return null;
          }
        }
        // Validate media attachments array if provided (PDF / audio / video)
        if (msg.attachments !== undefined) {
          if (!Array.isArray(msg.attachments)) return null;
          for (const att of msg.attachments) {
            if (
              typeof att?.base64 !== "string" ||
              typeof att?.mimeType !== "string" ||
              (att.name !== undefined && typeof att.name !== "string")
            )
              return null;
          }
        }
        if (
          msg.fileAttachments !== undefined &&
          (!Array.isArray(msg.fileAttachments) ||
            msg.fileAttachments.length > MAX_FILE_ATTACHMENTS ||
            !msg.fileAttachments.every((file) => isAttachmentId(file?.id)))
        )
          return null;
        if (msg.skills !== undefined) {
          if (!Array.isArray(msg.skills)) return null;
          for (const skill of msg.skills) {
            if (
              typeof skill?.name !== "string" ||
              typeof skill?.path !== "string"
            )
              return null;
          }
        }
        if (msg.mentions !== undefined) {
          if (!Array.isArray(msg.mentions)) return null;
          for (const mention of msg.mentions) {
            if (
              typeof mention?.name !== "string" ||
              typeof mention?.path !== "string"
            )
              return null;
          }
        }
        // Legacy: imageBase64 requires mimeType
        if (msg.imageBase64 && typeof msg.mimeType !== "string") return null;
        break;
      case "update_queued_input":
        if (
          typeof msg.sessionId !== "string" ||
          typeof msg.itemId !== "string" ||
          typeof msg.text !== "string"
        )
          return null;
        if (msg.skills !== undefined) {
          if (!Array.isArray(msg.skills)) return null;
          for (const skill of msg.skills) {
            if (
              typeof skill?.name !== "string" ||
              typeof skill?.path !== "string"
            )
              return null;
          }
        }
        if (msg.mentions !== undefined) {
          if (!Array.isArray(msg.mentions)) return null;
          for (const mention of msg.mentions) {
            if (
              typeof mention?.name !== "string" ||
              typeof mention?.path !== "string"
            )
              return null;
          }
        }
        break;
      case "steer_queued_input":
        if (
          typeof msg.sessionId !== "string" ||
          typeof msg.itemId !== "string"
        )
          return null;
        break;
      case "cancel_queued_input":
        if (
          typeof msg.sessionId !== "string" ||
          typeof msg.itemId !== "string"
        )
          return null;
        break;
      case "discard_session_messages":
      case "steer_session_messages":
        if (
          typeof msg.sessionId !== "string" ||
          (msg.itemId !== undefined && typeof msg.itemId !== "string")
        )
          return null;
        break;
      case "push_register":
        if (typeof msg.token !== "string") return null;
        if (msg.requestId != null && typeof msg.requestId !== "string")
          return null;
        if (
          msg.platform !== "ios" &&
          msg.platform !== "android" &&
          msg.platform !== "web"
        )
          return null;
        break;
      case "push_unregister":
        if (typeof msg.token !== "string") return null;
        break;
      case "set_permission_mode":
        if (
          !isEnum(msg.mode, PERMISSION_MODES) ||
          !isOptionalEnum(msg.executionMode, EXECUTION_MODES) ||
          !isOptionalEnum(msg.approvalPolicy, APPROVAL_POLICIES) ||
          !isOptionalEnum(msg.approvalsReviewer, APPROVAL_REVIEWERS) ||
          !isOptionalEnum(msg.codexPermissionsMode, CODEX_PERMISSION_MODES) ||
          !isOptionalBoolean(msg.planMode)
        )
          return null;
        break;
      case "set_codex_model":
        if (typeof msg.model !== "string" || msg.model.trim() === "")
          return null;
        if (
          msg.modelReasoningEffort !== undefined &&
          (typeof msg.modelReasoningEffort !== "string" ||
            msg.modelReasoningEffort.trim().length === 0)
        )
          return null;
        if (msg.sessionId !== undefined && typeof msg.sessionId !== "string")
          return null;
        break;
      case "set_codex_speed":
        if (
          typeof msg.serviceTier !== "string" ||
          msg.serviceTier.trim().length === 0
        )
          return null;
        if (msg.sessionId !== undefined && typeof msg.sessionId !== "string")
          return null;
        break;
      case "set_antigravity_model":
        if (typeof msg.sessionId !== "string" || !msg.sessionId) return null;
        if (typeof msg.model !== "string" || msg.model.trim() === "")
          return null;
        break;
      case "set_provider_settings":
      case "set_antigravity_settings":
        if (msg.type === "set_provider_settings") {
          if (!isOptionalNonEmptyString(msg.sessionId)) return null;
        } else if (typeof msg.sessionId !== "string" || !msg.sessionId) return null;
        if (!isOptionalNonEmptyString(msg.model)) return null;
        if (!isOptionalNonEmptyString(msg.thoughtLevel)) return null;
        if (msg.model === undefined && msg.thoughtLevel === undefined) return null;
        break;
      case "get_provider_catalog":
      case "get_antigravity_catalog":
        if (msg.type === "get_provider_catalog" && !isProvider(msg.provider)) return null;
        if (msg.requestId !== undefined && typeof msg.requestId !== "string")
          return null;
        break;
      case "get_antigravity_permissions":
        if (msg.requestId !== undefined && typeof msg.requestId !== "string")
          return null;
        if (msg.sessionId !== undefined && typeof msg.sessionId !== "string")
          return null;
        break;
      case "update_antigravity_permission":
        if (msg.requestId !== undefined && typeof msg.requestId !== "string")
          return null;
        if (msg.action !== "add" && msg.action !== "remove") return null;
        if (msg.list !== "allow" && msg.list !== "ask" && msg.list !== "deny")
          return null;
        if (typeof msg.rule !== "string" || msg.rule.trim() === "") return null;
        if (msg.sessionId !== undefined && typeof msg.sessionId !== "string")
          return null;
        break;
      case "dismiss_antigravity_approval_history":
        if (msg.requestId !== undefined && typeof msg.requestId !== "string")
          return null;
        if (!isOptionalNonEmptyString(msg.id)) return null;
        if (!isOptionalBoolean(msg.clearAll)) return null;
        if (msg.id === undefined && msg.clearAll !== true) return null;
        if (msg.sessionId !== undefined && typeof msg.sessionId !== "string")
          return null;
        break;
      case "set_claude_settings":
        if (typeof msg.sessionId !== "string" || !msg.sessionId) return null;
        if (!isOptionalNonEmptyString(msg.model)) return null;
        if (!isOptionalEnum(msg.effort, CLAUDE_EFFORTS)) return null;
        if (!isOptionalBoolean(msg.fastMode)) return null;
        if (!isOptionalBoolean(msg.ultracode)) return null;
        if (
          msg.model === undefined &&
          msg.effort === undefined &&
          msg.fastMode === undefined &&
          msg.ultracode === undefined
        )
          return null;
        break;
      case "set_codex_recovery":
        if (typeof msg.enabled !== "boolean") return null;
        if (typeof msg.sessionId !== "string" || !msg.sessionId) return null;
        break;
      case "cancel_codex_recovery":
        if (typeof msg.sessionId !== "string" || !msg.sessionId) return null;
        break;
      case "get_goal":
        if (msg.background !== undefined && typeof msg.background !== "boolean") return null;
        if (typeof msg.sessionId !== "string") return null;
        break;
      case "clear_goal":
        if (typeof msg.sessionId !== "string") return null;
        break;
      case "set_goal": {
        if (typeof msg.sessionId !== "string") return null;
        const hasObjective = msg.objective !== undefined;
        const hasStatus = msg.status !== undefined;
        if (!hasObjective && !hasStatus) return null;
        if (
          hasObjective &&
          (typeof msg.objective !== "string" ||
            msg.objective.trim().length === 0 ||
            msg.objective.length > 4000)
        ) {
          return null;
        }
        if (
          hasStatus &&
          ![
            "active",
            "paused",
            "blocked",
            "usageLimited",
            "budgetLimited",
            "complete",
          ].includes(String(msg.status))
        ) {
          return null;
        }
        break;
      }
      case "set_sandbox_mode":
        if (typeof msg.sandboxMode !== "string") return null;
        break;
      case "approve":
        if (typeof msg.id !== "string") return null;
        break;
      case "approve_always":
        if (typeof msg.id !== "string") return null;
        break;
      case "reject":
        if (typeof msg.id !== "string") return null;
        break;
      case "answer":
        if (typeof msg.toolUseId !== "string" || typeof msg.result !== "string")
          return null;
        break;
      case "install_tool_suggestion":
        if (typeof msg.toolUseId !== "string") return null;
        break;
      case "list_sessions":
        break;
      case "stop_session":
        if (typeof msg.sessionId !== "string") return null;
        break;
      case "rename_session":
        if (typeof msg.sessionId !== "string") return null;
        break;
      case "get_history":
        if (typeof msg.sessionId !== "string") return null;
        break;
      case "get_history_delta":
        if (typeof msg.sessionId !== "string") return null;
        if (
          typeof msg.sinceSeq !== "number" ||
          !Number.isInteger(msg.sinceSeq) ||
          msg.sinceSeq < 0
        )
          return null;
        break;
      case "get_session_context":
        if (typeof msg.sessionId !== "string") return null;
        break;
      case "resolve_session_link":
        if (
          typeof msg.requestId !== "string" ||
          typeof msg.sessionId !== "string"
        )
          return null;
        if (!isOptionalEnum(msg.provider, PROVIDERS)) return null;
        break;
      case "list_recent_sessions":
        if (
          msg.limit !== undefined &&
          (typeof msg.limit !== "number" ||
            !Number.isInteger(msg.limit) ||
            msg.limit < 1 ||
            msg.limit > RECENT_SESSIONS_MAX_LIMIT)
        )
          return null;
        if (
          msg.offset !== undefined &&
          (typeof msg.offset !== "number" ||
            !Number.isInteger(msg.offset) ||
            msg.offset < 0 ||
            msg.offset > RECENT_SESSIONS_MAX_OFFSET)
        )
          return null;
        if (
          msg.projectPath !== undefined &&
          typeof msg.projectPath !== "string"
        )
          return null;
        if (msg.projectId !== undefined && typeof msg.projectId !== "string")
          return null;
        if (
          msg.projectId !== undefined &&
          !isNonEmptyString(msg.projectId)
        )
          return null;
        if (
          msg.workspaceKind !== undefined &&
          msg.workspaceKind !== "project" &&
          msg.workspaceKind !== "unassigned"
        )
          return null;
        if (
          msg.requestScope !== undefined &&
          msg.requestScope !== "list" &&
          msg.requestScope !== "project"
        )
          return null;
        if (
          msg.requestId !== undefined &&
          (typeof msg.requestId !== "string" ||
            msg.requestId.trim().length === 0 ||
            msg.requestId.length > RECENT_SESSIONS_MAX_REQUEST_ID_LENGTH)
        )
          return null;
        if (!isOptionalEnum(msg.provider, PROVIDERS)) return null;
        if (msg.includeProviders !== undefined &&
          (!Array.isArray(msg.includeProviders) || !msg.includeProviders.every(isProvider))) return null;
        if (
          msg.namedOnly !== undefined &&
          typeof msg.namedOnly !== "boolean"
        )
          return null;
        if (
          msg.searchQuery !== undefined &&
          typeof msg.searchQuery !== "string"
        )
          return null;
        if (
          msg.pinnedSessions !== undefined &&
          !isValidRecentPinnedSessions(msg.pinnedSessions)
        )
          return null;
        if (
          msg.projectFilters !== undefined &&
          !isValidRecentProjectFilters(msg.projectFilters)
        )
          return null;
        if (
          msg.pinnedProjects !== undefined &&
          !isValidRecentProjectFilters(msg.pinnedProjects)
        )
          return null;
        if (
          msg.modifiedAfter !== undefined &&
          !isValidRecentDate(msg.modifiedAfter)
        )
          return null;
        if (
          msg.modifiedBefore !== undefined &&
          !isValidRecentDate(msg.modifiedBefore)
        )
          return null;
        if (
          msg.dateField !== undefined &&
          msg.dateField !== "modified" &&
          msg.dateField !== "created"
        )
          return null;
        if (msg.sessionOrigin !== undefined && msg.sessionOrigin !== "manual" && msg.sessionOrigin !== "worker") return null;
        if (msg.originBotId !== undefined && (msg.sessionOrigin !== "worker" ||
            typeof msg.originBotId !== "string" || !msg.originBotId.trim() || msg.originBotId.length > 128)) return null;
        if (
          msg.pinnedOnly !== undefined &&
          typeof msg.pinnedOnly !== "boolean"
        )
          return null;
        if (
          msg.searchContent !== undefined &&
          typeof msg.searchContent !== "boolean"
        )
          return null;
        if (
          msg.excludeHiddenProjects !== undefined &&
          typeof msg.excludeHiddenProjects !== "boolean"
        )
          return null;
        break;
      case "resume_session":
        if (
          typeof msg.sessionId !== "string" ||
          typeof msg.projectPath !== "string"
        )
          return null;
        if (
          msg.resumeRequestId !== undefined &&
          typeof msg.resumeRequestId !== "string"
        )
          return null;
        if (!hasValidSessionOptions(msg)) return null;
        break;
      case "list_gallery":
        if (
          !hasOnlyKeys([
            "type",
            "project",
            "projectPath",
            "sessionId",
            "requestId",
          ])
        )
          return null;
        if (
          msg.project !== undefined &&
          (typeof msg.project !== "string" ||
            msg.project.trim().length === 0 ||
            msg.project.length > GALLERY_MAX_PROJECT_PATH_LENGTH)
        )
          return null;
        if (
          msg.projectPath !== undefined &&
          (typeof msg.projectPath !== "string" ||
            msg.projectPath.trim().length === 0 ||
            msg.projectPath.length > GALLERY_MAX_PROJECT_PATH_LENGTH)
        )
          return null;
        if (
          msg.project !== undefined &&
          msg.projectPath !== undefined &&
          msg.project !== msg.projectPath
        )
          return null;
        if (
          msg.sessionId !== undefined &&
          (typeof msg.sessionId !== "string" ||
            msg.sessionId.trim().length === 0 ||
            msg.sessionId.length > GALLERY_MAX_SESSION_ID_LENGTH)
        )
          return null;
        if (
          msg.requestId !== undefined &&
          (typeof msg.requestId !== "string" ||
            msg.requestId.trim().length === 0 ||
            msg.requestId.length > GALLERY_MAX_REQUEST_ID_LENGTH)
        )
          return null;
        break;
      case "check_local_bridge":
        if (
          !hasOnlyKeys(["type", "requestId", "proofPort", "proofToken"]) ||
          typeof msg.requestId !== "string" ||
          msg.requestId.trim().length === 0 ||
          msg.requestId.length > 4096 ||
          msg.requestId.includes("\0") ||
          typeof msg.proofPort !== "number" || !Number.isInteger(msg.proofPort) || msg.proofPort < 1024 || msg.proofPort > 65535 ||
          typeof msg.proofToken !== "string" || !/^[a-f0-9]{64}$/.test(msg.proofToken)
        ) return null;
        break;
      case "reveal_file_local":
      case "open_file_local":
        if (
          !hasOnlyKeys(["type", "projectPath", "filePath", "requestId", "proofPort", "proofToken"]) ||
          ![msg.projectPath, msg.filePath, msg.requestId].every(
            (value) => typeof value === "string" && value.trim().length > 0 &&
              value.length <= 4096 && !value.includes("\0"),
          ) ||
          typeof msg.proofPort !== "number" || !Number.isInteger(msg.proofPort) || msg.proofPort < 1024 || msg.proofPort > 65535 ||
          typeof msg.proofToken !== "string" || !/^[a-f0-9]{64}$/.test(msg.proofToken)
        ) return null;
        break;
      case "reveal_file":
        if (
          !hasOnlyKeys(["type", "projectPath", "filePath", "requestId", "proofPath", "proofToken"]) ||
          ![msg.projectPath, msg.filePath, msg.requestId, msg.proofPath].every(
            (value) => typeof value === "string" && value.trim().length > 0 &&
              value.length <= 4096 && !value.includes("\0"),
          ) ||
          typeof msg.proofToken !== "string" ||
          !/^[a-f0-9]{64}$/.test(msg.proofToken)
        ) return null;
        break;
      case "read_file":
      case "read_media_file":
      case "read_model_file":
        if (typeof msg.projectPath !== "string") return null;
        if (typeof msg.filePath !== "string") return null;
        if (
          msg.type === "read_file" &&
          msg.largeImageUrl !== undefined &&
          typeof msg.largeImageUrl !== "boolean"
        ) return null;
        break;
      case "read_file_for_edit":
        if (
          !hasOnlyKeys(["type", "projectPath", "filePath", "kind", "requestId"])
        )
          return null;
        if (!isNonEmptyString(msg.requestId)) return null;
        if (!isNonEmptyString(msg.projectPath)) return null;
        if (!isNonEmptyString(msg.filePath)) return null;
        if (!isFileEditKind(msg.kind)) return null;
        break;
      case "list_ai_settings":
        if (!hasOnlyKeys(["type", "requestId"])) return null;
        if (!isNonEmptyString(msg.requestId)) return null;
        break;
      case "write_file":
        if (
          !hasOnlyKeys([
            "type",
            "projectPath",
            "filePath",
            "kind",
            "content",
            "baseSha256",
            "requestId",
          ])
        )
          return null;
        if (!isNonEmptyString(msg.requestId)) return null;
        if (!isNonEmptyString(msg.projectPath)) return null;
        if (!isNonEmptyString(msg.filePath)) return null;
        if (!isFileEditKind(msg.kind)) return null;
        if (typeof msg.content !== "string") return null;
        if (
          typeof msg.baseSha256 !== "string" ||
          !/^[0-9a-f]{64}$/i.test(msg.baseSha256)
        )
          return null;
        break;
      case "prepare_file_download":
        if (
          !hasOnlyKeys([
            "type",
            "projectPath",
            "filePath",
            "requestId",
          ]) ||
          typeof msg.projectPath !== "string" ||
          msg.projectPath.trim().length === 0 ||
          typeof msg.filePath !== "string" ||
          msg.filePath.trim().length === 0 ||
          typeof msg.requestId !== "string" ||
          msg.requestId.trim().length === 0 ||
          msg.requestId.length > GALLERY_MAX_REQUEST_ID_LENGTH
        )
          return null;
        break;
      case "prepare_file_upload":
        if (
          !hasOnlyKeys([
            "type",
            "projectPath",
            "directoryPath",
            "fileName",
            "sizeBytes",
            "conflictPolicy",
            "requestId",
            "purpose",
            "sessionId",
          ]) ||
          (msg.purpose !== undefined && msg.purpose !== "attachment") ||
          (msg.purpose === "attachment"
            ? typeof msg.sessionId !== "string" || msg.sessionId.length === 0
            : msg.sessionId !== undefined) ||
          typeof msg.projectPath !== "string" ||
          msg.projectPath.trim().length === 0 ||
          typeof msg.directoryPath !== "string" ||
          typeof msg.fileName !== "string" ||
          msg.fileName.length === 0 ||
          msg.fileName.length > 255 ||
          typeof msg.sizeBytes !== "number" ||
          !Number.isSafeInteger(msg.sizeBytes) ||
          msg.sizeBytes < 0 ||
          !["rename", "overwrite", "skip"].includes(msg.conflictPolicy as string) ||
          typeof msg.requestId !== "string" ||
          msg.requestId.trim().length === 0 ||
          msg.requestId.length > GALLERY_MAX_REQUEST_ID_LENGTH
        )
          return null;
        break;
      case "finalize_file_upload":
        if (
          !hasOnlyKeys(["type", "uploadToken", "sha256", "requestId"]) ||
          typeof msg.uploadToken !== "string" ||
          !/^[a-f0-9]{48}$/.test(msg.uploadToken) ||
          typeof msg.sha256 !== "string" ||
          !/^[a-f0-9]{64}$/i.test(msg.sha256) ||
          typeof msg.requestId !== "string" ||
          msg.requestId.trim().length === 0 ||
          msg.requestId.length > GALLERY_MAX_REQUEST_ID_LENGTH
        )
          return null;
        break;
      case "cancel_file_upload":
        if (
          !hasOnlyKeys(["type", "uploadToken"]) ||
          typeof msg.uploadToken !== "string" ||
          !/^[a-f0-9]{48}$/.test(msg.uploadToken)
        )
          return null;
        break;
      case "list_files":
        if (typeof msg.projectPath !== "string") return null;
        break;
      case "sync_file_index":
        if (
          !hasOnlyKeys(["type", "projectPath", "requestId", "knownRevision"]) ||
          typeof msg.projectPath !== "string" ||
          msg.projectPath.trim().length === 0 ||
          !isOptionalNonEmptyString(msg.requestId) ||
          (msg.knownRevision !== undefined &&
            (typeof msg.knownRevision !== "string" ||
              msg.knownRevision.trim().length === 0 ||
              msg.knownRevision.length > FILE_INDEX_MAX_REVISION_LENGTH))
        )
          return null;
        break;
      case "list_directory":
        if (msg.includeFiles !== undefined && typeof msg.includeFiles !== "boolean") return null;
        if (!hasOnlyKeys(["type", "path", "requestId", "includeHidden", "includeFiles"]))
          return null;
        if (
          typeof msg.path !== "string" ||
          msg.path.trim().length === 0
        )
          return null;
        if (
          msg.requestId !== undefined &&
          (typeof msg.requestId !== "string" || msg.requestId.trim().length === 0)
        )
          return null;
        if (
          msg.includeHidden !== undefined &&
          typeof msg.includeHidden !== "boolean"
        )
          return null;
        break;
      case "get_diff":
        if (typeof msg.projectPath !== "string") return null;
        break;
      case "get_diff_image":
        if (typeof msg.projectPath !== "string") return null;
        if (typeof msg.filePath !== "string") return null;
        if (
          msg.version !== "old" &&
          msg.version !== "new" &&
          msg.version !== "both"
        )
          return null;
        break;
      case "interrupt":
        if (msg.retract !== undefined && typeof msg.retract !== "boolean")
          return null;
        if (
          msg.target !== undefined &&
          msg.target !== "turn" &&
          msg.target !== "background_tasks"
        )
          return null;
        break;
      case "edit_message":
        if (typeof msg.sessionId !== "string") return null;
        if (typeof msg.targetUuid !== "string" || !msg.targetUuid) return null;
        if (typeof msg.text !== "string" || !msg.text.trim()) return null;
        if (msg.clientMessageId !== undefined && typeof msg.clientMessageId !== "string")
          return null;
        break;
      case "list_project_history":
        break;
      case "remove_project_history":
        if (typeof msg.projectPath !== "string") return null;
        break;
      case "bot_request": {
        if (!hasOnlyKeys(["type", "requestId", "command"]) || !isNonEmptyString(msg.requestId)) return null;
        const command = commandSchema.safeParse(msg.command);
        if (!command.success) return null;
        return { type: "bot_request", requestId: msg.requestId, command: command.data };
      }
      case "list_projects":
        if (msg.requestId !== undefined && typeof msg.requestId !== "string")
          return null;
        break;
      case "bootstrap_project":
        if (typeof msg.parentPath !== "string" || !isNonEmptyString(msg.name) ||
            typeof msg.initializeGit !== "boolean" || !isNonEmptyString(msg.requestId) ||
            (msg.sourcePath !== undefined && !isNonEmptyString(msg.sourcePath))) return null;
        break;
      case "trust_project":
        if (msg.sessionId !== undefined && !isNonEmptyString(msg.sessionId)) return null;
      case "initialize_git":
        if (!isNonEmptyString(msg.projectPath) || !isNonEmptyString(msg.requestId)) return null;
        break;
      case "trust_claude_project":
        if (!isNonEmptyString(msg.fingerprint)) return null;
      // falls through
      case "get_claude_project_trust":
        if (
          !isNonEmptyString(msg.requestId) ||
          !isNonEmptyString(msg.projectPath) ||
          !isOptionalNonEmptyString(msg.sessionId) ||
          !isOptionalNonEmptyString(msg.claudeSessionId) ||
          !isOptionalNonEmptyString(msg.projectId) ||
          !isOptionalNonEmptyString(msg.worktreePath) ||
          (msg.additionalDirectories !== undefined &&
            (!Array.isArray(msg.additionalDirectories) ||
              !msg.additionalDirectories.every(isNonEmptyString)))
        )
          return null;
        break;
      case "create_project":
        if (!isOptionalNonEmptyString(msg.name) || msg.name === undefined)
          return null;
        if (
          !Array.isArray(msg.rootPaths) ||
          msg.rootPaths.length === 0 ||
          !msg.rootPaths.every(isNonEmptyString)
        )
          return null;
        if (msg.requestId !== undefined && typeof msg.requestId !== "string")
          return null;
        break;
      case "update_project":
        if (!isOptionalNonEmptyString(msg.projectId) || msg.projectId === undefined)
          return null;
        if (!isOptionalNonEmptyString(msg.name) || msg.name === undefined)
          return null;
        if (
          !Array.isArray(msg.rootPaths) ||
          msg.rootPaths.length === 0 ||
          !msg.rootPaths.every(isNonEmptyString)
        )
          return null;
        if (msg.requestId !== undefined && typeof msg.requestId !== "string")
          return null;
        break;
      case "remove_project":
        if (!isOptionalNonEmptyString(msg.projectId) || msg.projectId === undefined)
          return null;
        if (msg.requestId !== undefined && typeof msg.requestId !== "string")
          return null;
        break;
      case "list_worktrees":
        if (typeof msg.projectPath !== "string") return null;
        break;
      case "remove_worktree":
        if (
          typeof msg.projectPath !== "string" ||
          typeof msg.worktreePath !== "string"
        )
          return null;
        break;
      case "rewind":
        if (
          typeof msg.sessionId !== "string" ||
          typeof msg.targetUuid !== "string"
        )
          return null;
        if (
          msg.mode !== "conversation" &&
          msg.mode !== "code" &&
          msg.mode !== "both"
        )
          return null;
        break;
      case "rewind_dry_run":
        if (
          typeof msg.sessionId !== "string" ||
          typeof msg.targetUuid !== "string"
        )
          return null;
        break;
      case "fork":
        if (typeof msg.sessionId !== "string") return null;
        if (msg.targetUuid !== undefined && typeof msg.targetUuid !== "string")
          return null;
        break;
      case "handoff_session":
        if (
          typeof msg.sessionId !== "string" ||
          !isProvider(msg.targetProvider)
        )
          return null;
        if (
          msg.instruction !== undefined &&
          typeof msg.instruction !== "string"
        )
          return null;
        if (msg.keepSource !== undefined && typeof msg.keepSource !== "boolean")
          return null;
        if (
          msg.start !== undefined &&
          (typeof msg.start !== "object" ||
            msg.start === null ||
            Array.isArray(msg.start))
        )
          return null;
        break;
      case "list_windows":
        break;
      case "take_screenshot":
        if (msg.mode !== "fullscreen" && msg.mode !== "window") return null;
        if (msg.mode === "window" && typeof msg.windowId !== "number")
          return null;
        if (typeof msg.projectPath !== "string") return null;
        break;
      case "get_debug_bundle":
        if (typeof msg.sessionId !== "string") return null;
        if (msg.traceLimit !== undefined && typeof msg.traceLimit !== "number")
          return null;
        if (
          msg.includeDiff !== undefined &&
          typeof msg.includeDiff !== "boolean"
        )
          return null;
        break;
      case "get_token_usage":
        break;
      case "get_usage":
        if (!isOptionalBoolean(msg.refreshAntigravity)) return null;
        if (!isOptionalStringArray(msg.includeProviders)) return null;
        break;
      case "worker_decision":
        if (typeof msg.id !== "string" || !msg.id) return null;
        if (msg.choice !== "once" && msg.choice !== "always" && msg.choice !== "revoke") {
          return { type: "worker_decision", id: msg.id, choice: "deny" };
        }
        break;
      case "get_worker_policy":
        if (!isOptionalString(msg.requestId)) return null;
        break;
      case "set_worker_policy":
        if (!isOptionalString(msg.requestId)) return null;
        if (
          typeof msg.version !== "number" ||
          !Number.isInteger(msg.version) ||
          msg.version < 0
        )
          return null;
        if (
          msg.scope !== "global" &&
          msg.scope !== "project" &&
          msg.scope !== "bot"
        )
          return null;
        if (!isOptionalString(msg.scopeKey)) return null;
        if (
          msg.disabledProviders !== undefined &&
          (!Array.isArray(msg.disabledProviders) ||
            !msg.disabledProviders.every(
              (p) =>
                p === "claude" ||
                p === "codex" ||
                p === "antigravity" ||
                p === "copilot",
            ))
        )
          return null;
        if (
          msg.autonomy !== undefined &&
          msg.autonomy !== "default" &&
          msg.autonomy !== "proactive" &&
          msg.autonomy !== "on_request"
        )
          return null;
        if (
          msg.rules !== undefined &&
          (!Array.isArray(msg.rules) ||
            !msg.rules.every(
              (r) =>
                r &&
                typeof r === "object" &&
                typeof (r as { text?: unknown }).text === "string" &&
                ((r as { id?: unknown }).id === undefined ||
                  typeof (r as { id?: unknown }).id === "string"),
            ))
        )
          return null;
        break;
      case "list_recordings":
        break;
      case "get_recording":
        if (typeof msg.sessionId !== "string") return null;
        break;
      case "get_subagent_transcript":
      case "get_session_transcript":
        if (msg.type === "get_subagent_transcript") {
          const ids = [msg.agentId, msg.toolUseId].filter((id) => id !== undefined);
          if (ids.length !== 1 || typeof ids[0] !== "string" || !ids[0]) return null;
        }
        if (typeof msg.sessionId !== "string") return null;
        if (typeof msg.requestId !== "string") return null;
        if (
          msg.beforeIndex !== undefined &&
          (typeof msg.beforeIndex !== "number" ||
            !Number.isInteger(msg.beforeIndex) ||
            msg.beforeIndex < 0)
        )
          return null;
        if (
          msg.limit !== undefined &&
          (typeof msg.limit !== "number" ||
            !Number.isInteger(msg.limit) ||
            msg.limit <= 0)
        )
          return null;
        if (
          msg.untilLatestCompaction !== undefined &&
          typeof msg.untilLatestCompaction !== "boolean"
        )
          return null;
        break;
      case "get_message_images":
        if (
          typeof msg.claudeSessionId !== "string" ||
          typeof msg.messageUuid !== "string"
        )
          return null;
        break;
      case "backup_prompt_history":
        if (typeof msg.data !== "string") return null;
        if (typeof msg.appVersion !== "string") return null;
        if (
          typeof msg.dbVersion !== "number" ||
          !Number.isInteger(msg.dbVersion)
        )
          return null;
        break;
      case "restore_prompt_history":
        break;
      case "get_prompt_history_backup_info":
        break;
      case "record_prompt_history":
        if (typeof msg.text !== "string") return null;
        if (typeof msg.clientId !== "string") return null;
        if (
          msg.projectPath !== undefined &&
          typeof msg.projectPath !== "string"
        )
          return null;
        if (msg.projectId !== undefined && typeof msg.projectId !== "string")
          return null;
        if (msg.projectName !== undefined && typeof msg.projectName !== "string")
          return null;
        if (msg.clientName !== undefined && typeof msg.clientName !== "string")
          return null;
        if (msg.sessionId !== undefined && typeof msg.sessionId !== "string")
          return null;
        if (msg.usedAt !== undefined && typeof msg.usedAt !== "string")
          return null;
        break;
      case "sync_prompt_history":
        if (typeof msg.clientId !== "string") return null;
        if (msg.clientName !== undefined && typeof msg.clientName !== "string")
          return null;
        if (
          msg.sinceRevision !== undefined &&
          (!Number.isInteger(msg.sinceRevision) || Number(msg.sinceRevision) < 0)
        )
          return null;
        if (
          msg.entries !== undefined &&
          (!Array.isArray(msg.entries) ||
            !msg.entries.every(isPromptHistoryEntry))
        )
          return null;
        if (
          msg.includeDeleted !== undefined &&
          typeof msg.includeDeleted !== "boolean"
        )
          return null;
        break;
      case "mutate_prompt_history":
        if (!["favorite", "delete", "restore"].includes(String(msg.action)))
          return null;
        if (msg.id !== undefined && typeof msg.id !== "string") return null;
        if (msg.text !== undefined && typeof msg.text !== "string") return null;
        if (
          msg.projectPath !== undefined &&
          typeof msg.projectPath !== "string"
        )
          return null;
        if (msg.projectId !== undefined && typeof msg.projectId !== "string")
          return null;
        if (
          msg.isFavorite !== undefined &&
          typeof msg.isFavorite !== "boolean"
        )
          return null;
        if (msg.updatedAt !== undefined && typeof msg.updatedAt !== "string")
          return null;
        break;
      case "import_prompt_history_v1":
        if (typeof msg.clientId !== "string") return null;
        if (msg.clientName !== undefined && typeof msg.clientName !== "string")
          return null;
        if (msg.mode !== undefined) return null;
        if (
          !Array.isArray(msg.entries) ||
          !msg.entries.every(isPromptHistoryEntry)
        )
          return null;
        break;
      case "refresh_branch":
        if (typeof msg.sessionId !== "string") return null;
        break;
      // ---- Git Operations (Phase 1-3) ----
      case "git_stage":
        if (typeof msg.projectPath !== "string") return null;
        if (!Array.isArray(msg.files) && !Array.isArray(msg.hunks)) return null;
        if (msg.hunks !== undefined) {
          if (!Array.isArray(msg.hunks)) return null;
          for (const h of msg.hunks as unknown[]) {
            const hunk = h as Record<string, unknown>;
            if (
              typeof hunk?.file !== "string" ||
              typeof hunk?.hunkIndex !== "number"
            )
              return null;
          }
        }
        break;
      case "git_unstage":
        if (typeof msg.projectPath !== "string") return null;
        break;
      case "git_unstage_hunks":
        if (typeof msg.projectPath !== "string") return null;
        if (!Array.isArray(msg.hunks) || msg.hunks.length === 0) return null;
        for (const h of msg.hunks as unknown[]) {
          const hunk = h as Record<string, unknown>;
          if (
            typeof hunk?.file !== "string" ||
            typeof hunk?.hunkIndex !== "number"
          )
            return null;
        }
        break;
      case "git_commit":
        if (
          !hasOnlyKeys([
            "type",
            "projectPath",
            "sessionId",
            "message",
            "autoGenerate",
            "requestId",
          ])
        )
          return null;
        if (typeof msg.projectPath !== "string") return null;
        if (msg.sessionId !== undefined && typeof msg.sessionId !== "string")
          return null;
        if (msg.message !== undefined && typeof msg.message !== "string")
          return null;
        if (
          msg.autoGenerate !== undefined &&
          typeof msg.autoGenerate !== "boolean"
        )
          return null;
        break;
      case "git_push":
        if (!hasOnlyKeys(["type", "projectPath", "requestId"])) return null;
        if (typeof msg.projectPath !== "string") return null;
        break;
      case "git_branches":
        if (!hasOnlyKeys(["type", "projectPath", "requestId"])) return null;
        if (typeof msg.projectPath !== "string") return null;
        break;
      case "git_create_branch":
        if (typeof msg.projectPath !== "string") return null;
        if (typeof msg.name !== "string") return null;
        if (msg.checkout !== undefined && typeof msg.checkout !== "boolean")
          return null;
        break;
      case "git_checkout_branch":
        if (typeof msg.projectPath !== "string") return null;
        if (typeof msg.branch !== "string") return null;
        break;
      case "git_revert_file":
        if (typeof msg.projectPath !== "string") return null;
        if (!Array.isArray(msg.files)) return null;
        break;
      case "git_revert_hunks":
        if (typeof msg.projectPath !== "string") return null;
        if (!Array.isArray(msg.hunks) || msg.hunks.length === 0) return null;
        for (const h of msg.hunks as unknown[]) {
          const hunk = h as Record<string, unknown>;
          if (
            typeof hunk?.file !== "string" ||
            typeof hunk?.hunkIndex !== "number"
          )
            return null;
        }
        break;
      case "git_fetch":
        if (typeof msg.projectPath !== "string") return null;
        break;
      case "git_pull":
        if (typeof msg.projectPath !== "string") return null;
        break;
      case "git_status":
        if (typeof msg.projectPath !== "string") return null;
        if (msg.sessionId !== undefined && typeof msg.sessionId !== "string")
          return null;
        if (
          msg.includeRemote !== undefined &&
          typeof msg.includeRemote !== "boolean"
        )
          return null;
        break;
      case "git_remote_status":
        if (typeof msg.projectPath !== "string") return null;
        break;
      case "git_log":
        if (!isNonEmptyString(msg.requestId)) return null;
        if (!isNonEmptyString(msg.projectPath)) return null;
        if (
          msg.limit !== undefined &&
          (typeof msg.limit !== "number" ||
            !Number.isSafeInteger(msg.limit) ||
            msg.limit < 1 ||
            msg.limit > 200)
        )
          return null;
        if (
          msg.skip !== undefined &&
          (typeof msg.skip !== "number" ||
            !Number.isSafeInteger(msg.skip) ||
            msg.skip < 0)
        )
          return null;
        break;
      case "git_commit_diff":
        if (!isNonEmptyString(msg.requestId)) return null;
        if (!isNonEmptyString(msg.projectPath)) return null;
        if (
          typeof msg.commit !== "string" ||
          !/^[0-9a-f]{7,64}$/i.test(msg.commit)
        )
          return null;
        break;
      case "github_list":
      case "github_item":
        if (
          !isNonEmptyString(msg.requestId) ||
          !isNonEmptyString(msg.projectPath) ||
          (msg.kind !== "pr" && msg.kind !== "issue")
        )
          return null;
        if (
          msg.type === "github_item" &&
          (typeof msg.number !== "number" ||
            !Number.isSafeInteger(msg.number) ||
            msg.number <= 0)
        )
          return null;
        break;
      case "github_runs":
      case "github_run":
        if (
          !isNonEmptyString(msg.requestId) ||
          !isNonEmptyString(msg.projectPath)
        )
          return null;
        if (
          msg.type === "github_run" &&
          (typeof msg.runId !== "number" ||
            !Number.isSafeInteger(msg.runId) ||
            msg.runId <= 0)
        )
          return null;
        break;
      case "archive_session":
        if (typeof msg.sessionId !== "string") return null;
        if (!isOptionalEnum(msg.provider, PROVIDERS) || msg.provider === undefined)
          return null;
        if (typeof msg.projectPath !== "string") return null;
        break;
      case "get_shared_state":
        break;
      case "set_shared_state":
        if (!isValidSharedStateKey(msg.key)) return null;
        if (
          msg.value !== undefined &&
          msg.value !== null &&
          !isValidSharedStateValue(msg.value)
        )
          return null;
        if (msg.mode !== undefined && msg.mode !== "max") return null;
        if (!isOptionalNonEmptyString(msg.mutationId)) return null;
        break;
      case "seed_shared_state": {
        const entries = msg.entries;
        if (!entries || typeof entries !== "object" || Array.isArray(entries))
          return null;
        if (Object.keys(entries).length > SHARED_STATE_MAX_SEED_ENTRIES)
          return null;
        break;
      }
      case "record_completion_use":
        if (!isEnum(msg.kind, COMPLETION_KINDS)) return null;
        if (!isNonEmptyString(msg.name)) return null;
        if (msg.name.length > COMPLETION_NAME_MAX_LENGTH) return null;
        break;
      case "get_pins":
        if (!isValidPinSeed(msg.seed)) return null;
        break;
      case "set_session_pin":
        if (!isEnum(msg.provider, PROVIDERS)) return null;
        if (!isNonEmptyString(msg.sessionId)) return null;
        if (!isValidPinProjectPath(msg.projectPath, true)) return null;
        if (typeof msg.pinned !== "boolean") return null;
        break;
      case "set_project_pin":
        if (!isValidPinProjectPath(msg.projectPath, false)) return null;
        if (typeof msg.pinned !== "boolean") return null;
        break;
      case "terminal_list":
        if (!isNonEmptyString(msg.requestId)) return null;
        if (
          msg.projectPath !== undefined &&
          typeof msg.projectPath !== "string"
        )
          return null;
        break;
      case "terminal_open":
        if (!isNonEmptyString(msg.requestId)) return null;
        if (
          msg.projectPath !== undefined &&
          typeof msg.projectPath !== "string"
        )
          return null;
        if (!isOptionalNonEmptyString(msg.sessionId)) return null;
        if (
          typeof msg.cols !== "number" ||
          !Number.isInteger(msg.cols) ||
          msg.cols < 2 ||
          msg.cols > 500
        )
          return null;
        if (
          typeof msg.rows !== "number" ||
          !Number.isInteger(msg.rows) ||
          msg.rows < 1 ||
          msg.rows > 200
        )
          return null;
        break;
      case "terminal_attach":
        if (!isNonEmptyString(msg.requestId)) return null;
        if (
          !isNonEmptyString(msg.terminalId) ||
          msg.terminalId.length > 128
        )
          return null;
        if (
          msg.cols !== undefined &&
          (typeof msg.cols !== "number" ||
            !Number.isInteger(msg.cols) ||
            msg.cols < 2 ||
            msg.cols > 500)
        )
          return null;
        if (
          msg.rows !== undefined &&
          (typeof msg.rows !== "number" ||
            !Number.isInteger(msg.rows) ||
            msg.rows < 1 ||
            msg.rows > 200)
        )
          return null;
        break;
      case "terminal_detach":
        if (
          !isNonEmptyString(msg.terminalId) ||
          msg.terminalId.length > 128
        )
          return null;
        break;
      case "terminal_input":
        if (
          !isNonEmptyString(msg.terminalId) ||
          msg.terminalId.length > 128
        )
          return null;
        if (typeof msg.data !== "string" || msg.data.length > 65536)
          return null;
        if (msg.reply !== undefined && typeof msg.reply !== "boolean")
          return null;
        break;
      case "terminal_resize":
        if (
          !isNonEmptyString(msg.terminalId) ||
          msg.terminalId.length > 128
        )
          return null;
        if (
          typeof msg.cols !== "number" ||
          !Number.isInteger(msg.cols) ||
          msg.cols < 2 ||
          msg.cols > 500
        )
          return null;
        if (
          typeof msg.rows !== "number" ||
          !Number.isInteger(msg.rows) ||
          msg.rows < 1 ||
          msg.rows > 200
        )
          return null;
        break;
      case "terminal_close":
        if (!isNonEmptyString(msg.requestId)) return null;
        if (
          !isNonEmptyString(msg.terminalId) ||
          msg.terminalId.length > 128
        )
          return null;
        break;
      default:
        return null;
    }

    // Older clients always sent true by default. Never convert that into
    // a new workspace network grant on upgrade.
    if (msg.type === "start" || msg.type === "resume_session") {
      if (msg.networkAccessEnabled === true && msg.workspaceNetworkOptIn !== true) {
        delete msg.networkAccessEnabled;
      }
      delete msg.workspaceNetworkOptIn;
    }
    return msg as unknown as ClientMessage;
  } catch {
    return null;
  }
}
