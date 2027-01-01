import type { TokenUsageRecord } from "./token-usage-store.js";
import { claudeReadRule } from "./attachment-store.js";
import {
  claudeUsageResetAt,
  futureResetAt,
  isHardClaudeUsageRejection,
} from "./usage-limit.js";
import { randomUUID } from "node:crypto";
import { existsSync, mkdirSync, readFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import { EventEmitter } from "node:events";
import {
  createSdkMcpServer,
  query,
  tool,
  type Query,
  type SDKMessage,
  type SDKAssistantMessage,
  type SDKAssistantMessageError,
  type PermissionResult,
  type PermissionUpdate,
  type ModelInfo,
} from "@anthropic-ai/claude-agent-sdk";
import { z } from "zod";
import {
  SESSION_TOOL_SERVER_NAME,
  type SessionToolHost,
} from "./session-messaging.js";
import {
  isClaudeBedrockModeEnabled,
  isClaudeVertexModeEnabled,
} from "./claude-provider.js";
import { projectNarrationBlocks } from "./claude-narration.js";
import {
  CLAUDE_PROJECT_UNTRUSTED_ERROR_CODE,
  claudeProjectSettings,
  claudeProjectUntrustedNotice,
  type ClaudeProjectSettings,
} from "./claude-project-trust.js";
import type { SessionEnvResolver } from "./session-shell-env.js";
import {
  cleanClaudeCompactSummary,
  normalizeClaudeCompactMetadata,
} from "./context-compaction.js";
import {
  normalizeToolResultContent,
  REQUEST_REFUSED,
  type AgentActivityState,
  type ContextCompactionMessage,
  type SessionRecapMessage,
  type ServerMessage,
  type ProcessStatus,
  type PermissionMode,
  type BackgroundTaskInfo,
} from "./parser.js";

// Tools that are auto-approved in acceptEdits mode
export const ACCEPT_EDITS_AUTO_APPROVE = new Set([
  "Read", "Glob", "Grep",
  "Edit", "Write", "NotebookEdit",
  "TaskCreate", "TaskUpdate", "TaskList", "TaskGet",
  "EnterPlanMode", "AskUserQuestion",
  "WebSearch", "WebFetch",
  "Task", "Skill",
]);

const FILE_EDIT_TOOLS = new Set([
  "Edit",
  "Write",
  "MultiEdit",
  "NotebookEdit",
]);

function toFiniteNumber(value: unknown): number | undefined {
  if (typeof value !== "number" || !Number.isFinite(value)) return undefined;
  return value;
}

export function isFileEditToolName(toolName: string): boolean {
  return FILE_EDIT_TOOLS.has(toolName);
}

export function extractTokenUsage(
  usage: unknown,
): {
  inputTokens?: number;
  cachedInputTokens?: number;
  outputTokens?: number;
} {
  if (!usage || typeof usage !== "object" || Array.isArray(usage)) {
    return {};
  }
  const obj = usage as Record<string, unknown>;

  const inputTokens = toFiniteNumber(obj.input_tokens)
    ?? toFiniteNumber(obj.inputTokens);
  const outputTokens = toFiniteNumber(obj.output_tokens)
    ?? toFiniteNumber(obj.outputTokens);
  const cachedReadTokens = toFiniteNumber(obj.cached_input_tokens)
    ?? toFiniteNumber(obj.cache_read_input_tokens)
    ?? toFiniteNumber(obj.cachedInputTokens)
    ?? toFiniteNumber(obj.cacheReadInputTokens);

  return {
    ...(inputTokens != null ? { inputTokens } : {}),
    ...(cachedReadTokens != null ? { cachedInputTokens: cachedReadTokens } : {}),
    ...(outputTokens != null ? { outputTokens } : {}),
  };
}

export function buildThinkingOptions(
  model: string | undefined,
): { thinking?: { type: "adaptive"; display: "summarized" } } {
  if (
    typeof model === "string"
    && /^claude-opus-(?:4-[7-9]|[5-9])(?:\[1m\])?$/.test(model.trim())
  ) {
    // Opus 4.7+ rejects the legacy "thinking.type.enabled" behavior and defaults
    // adaptive thinking display to "omitted" (silent redacted blocks). Request
    // "summarized" so live thinking_delta progress continues streaming.
    return { thinking: { type: "adaptive", display: "summarized" } };
  }
  return {};
}

export type ClaudeEffortLevel = "low" | "medium" | "high" | "xhigh" | "max";

export interface ClaudeModelMetadata {
  model: string;
  displayName?: string;
  description?: string;
  effortLevels: ClaudeEffortLevel[];
  supportsFastMode?: boolean;
}

/** Model settings the user selected for a running Claude session. */
export interface ClaudeSessionSettings {
  /** Selected model value from the model list (alias or id). */
  model?: string;
  effort?: ClaudeEffortLevel;
  fastMode?: boolean;
  /**
   * Claude Code ultracode: standing dynamic-workflow orchestration at any
   * effort level. Session-scoped; Claude Code never persists it.
   */
  ultracode?: boolean;
}

const CLAUDE_EFFORT_LEVELS = new Set<ClaudeEffortLevel>([
  "low",
  "medium",
  "high",
  "xhigh",
  "max",
]);

/**
 * Drop per-token pricing segments (" · $4/$20 per Mtok") from the SDK model
 * description. The interactive CLI picker hides them for subscription users,
 * and Bridge clients never show estimated API cost.
 */
export function stripClaudeModelPricing(description: string): string {
  return description
    .split(" · ")
    .map((segment) => segment.trim())
    .filter((segment) => segment.length > 0 && !segment.startsWith("$"))
    .join(" · ");
}

function normalizeClaudeModelMetadata(model: ModelInfo): ClaudeModelMetadata | null {
  if (!model.value) return null;
  const description = typeof model.description === "string"
    ? stripClaudeModelPricing(model.description)
    : "";
  const effortLevels = Array.isArray(model.supportedEffortLevels)
    ? model.supportedEffortLevels.filter((level): level is ClaudeEffortLevel =>
        CLAUDE_EFFORT_LEVELS.has(level as ClaudeEffortLevel),
      )
    : [];
  return {
    model: model.value,
    ...(model.displayName ? { displayName: model.displayName } : {}),
    ...(description ? { description } : {}),
    effortLevels: model.supportsEffort === false ? [] : effortLevels,
    ...(model.supportsFastMode === true ? { supportsFastMode: true } : {}),
  };
}

async function* createIdleUserMessageStream(): AsyncGenerator<SDKUserMsg> {
  await new Promise<never>(() => {});
}

export const CLAUDE_OAUTH_OPT_IN_ERROR_CODE =
  "claude_oauth_opt_in_required";

const CLAUDE_OAUTH_OPT_IN_MESSAGE =
  "⚠ Claude subscription authentication requires explicit opt-in\n\n" +
  "Set ANTHROPIC_API_KEY on the Bridge machine, or review the documented policy risk and restart Bridge with:\n\n" +
  "  BRIDGE_ALLOW_CLAUDE_OAUTH=1\n\n" +
  "https://github.com/K9i-0/ccpocket/blob/main/docs/auth-troubleshooting.md";

export function isClaudeOAuthOptInEnabled(
  env: NodeJS.ProcessEnv = process.env,
): boolean {
  return env.BRIDGE_ALLOW_CLAUDE_OAUTH === "1";
}

export function hasExplicitClaudeCredential(
  env: NodeJS.ProcessEnv = process.env,
): boolean {
  return Boolean(env.ANTHROPIC_API_KEY || env.ANTHROPIC_AUTH_TOKEN);
}

export function canStartClaudeSdk(env: NodeJS.ProcessEnv = process.env): boolean {
  return (
    hasExplicitClaudeCredential(env)
    // Amazon Bedrock and Vertex AI authenticate with their own cloud
    // credentials on the Bridge host, so their preflight does not require an
    // Anthropic credential or subscription opt-in. The resolved SDK auth
    // source is still checked below.
    || isClaudeBedrockModeEnabled(env)
    || isClaudeVertexModeEnabled(env)
    || isClaudeOAuthOptInEnabled(env)
  );
}

type ClaudeAuthClassification = "unknown" | "api_key" | "subscription";

const CLAUDE_AUTH_RESOLUTION_TIMEOUT_MS = 500;

export async function listAvailableClaudeModels(
  projectPath?: string,
): Promise<ClaudeModelMetadata[]> {
  if (!canStartClaudeSdk()) {
    throw new Error(CLAUDE_OAUTH_OPT_IN_MESSAGE);
  }

  const cwd = projectPath ?? process.cwd();
  const queryInstance = query({
    prompt: createIdleUserMessageStream(),
    options: {
      cwd,
      permissionMode: "default",
      // Project settings run commands when Claude Code starts, so they load
      // only for a directory the user trusts (claude-project-trust.ts).
      settingSources: claudeProjectSettings(cwd).settingSources,
      stderr: (data: string) => {
        const trimmed = data.trim();
        if (trimmed) {
          console.error(`[sdk-process:models:stderr] ${trimmed}`);
        }
      },
    },
  });
  const drain = (async () => {
    try {
      for await (const _message of queryInstance) {
        // Drain initialization/status messages so control requests can resolve.
      }
    } catch {
      // Closing the standalone query can reject the iterator; model loading is
      // best-effort and the supportedModels() result/error is handled below.
    }
  })();

  try {
    const initialization = await queryInstance.initializationResult();
    if (
      initialization.account.apiKeySource === "oauth" &&
      !isClaudeOAuthOptInEnabled()
    ) {
      throw new Error(CLAUDE_OAUTH_OPT_IN_MESSAGE);
    }
    return initialization.models
      .map(normalizeClaudeModelMetadata)
      .filter((model): model is ClaudeModelMetadata => model != null);
  } finally {
    queryInstance.close();
    void drain;
  }
}

export function buildAskUserAnswers(
  input: Record<string, unknown>,
  result: string,
): Record<string, string> {
  const extractQuestionTexts = (questions: unknown): string[] =>
    Array.isArray(questions)
      ? questions.flatMap((question) => {
        if (
          !question ||
          typeof question !== "object" ||
          Array.isArray(question)
        ) {
          return [];
        }
        const text = (question as Record<string, unknown>).question;
        return typeof text === "string" && text.trim().length > 0 ? [text] : [];
      })
      : [];
  const rawQuestionTexts = extractQuestionTexts(input.questions);
  const questionTexts = [...new Set(rawQuestionTexts)];

  if (questionTexts.length === 0) {
    console.warn(
      "[sdk-process] answer() could not resolve AskUserQuestion text",
    );
    return {};
  }
  if (questionTexts.length !== rawQuestionTexts.length) {
    console.warn("[sdk-process] AskUserQuestion contains duplicate question text");
  }

  const mapped = new Map<string, string>();
  const existingAnswers = input.answers;
  if (
    existingAnswers &&
    typeof existingAnswers === "object" &&
    !Array.isArray(existingAnswers)
  ) {
    const existingRecord = existingAnswers as Record<string, unknown>;
    for (const questionText of questionTexts) {
      const answer = existingRecord[questionText];
      if (typeof answer === "string") mapped.set(questionText, answer);
    }
  }

  try {
    const parsed = JSON.parse(result) as unknown;
    if (parsed && typeof parsed === "object" && !Array.isArray(parsed)) {
      const payload = parsed as Record<string, unknown>;
      const answers = payload.answers;
      const payloadQuestionTexts = extractQuestionTexts(payload.questions);
      const questionsMatch =
        payloadQuestionTexts.length === rawQuestionTexts.length &&
        payloadQuestionTexts.every(
          (questionText, index) => questionText === rawQuestionTexts[index],
        );
      if (
        questionsMatch &&
        answers &&
        typeof answers === "object" &&
        !Array.isArray(answers)
      ) {
        const answerRecord = answers as Record<string, unknown>;
        for (const questionText of questionTexts) {
          const answer = answerRecord[questionText];
          if (typeof answer === "string") {
            mapped.set(questionText, answer);
          } else if (
            Array.isArray(answer) &&
            answer.every((value) => typeof value === "string")
          ) {
            mapped.set(questionText, answer.join(", "));
          } else if (answer !== undefined) {
            console.warn(
              `[sdk-process] Ignoring invalid answer for question: ${questionText}`,
            );
          }
        }
        return Object.fromEntries(mapped);
      }
    }
  } catch {
    // A normal single-question answer is not JSON.
  }

  if (rawQuestionTexts.length === 1) {
    mapped.set(questionTexts[0], result);
  } else {
    console.warn(
      "[sdk-process] Ignoring non-envelope answer for multiple questions",
    );
  }
  return Object.fromEntries(mapped);
}

export function resolvePermissionMode(
  current: PermissionMode | undefined,
  requested: PermissionMode | undefined,
): PermissionMode | undefined {
  return requested ?? current;
}

/** Start-only limits that cannot change while the session runs. */
export type StartLimits = Pick<StartOptions, "fallbackModel" | "maxTurns" | "maxBudgetUsd">;

export interface StartOptions {
  /** The conversation to resume. */
  sessionId?: string;
  /**
   * UUID for a new conversation, chosen by the Bridge so that the id is known
   * before the first prompt. Ignored when resuming or continuing one.
   */
  newSessionId?: string;
  continueMode?: boolean;
  permissionMode?: PermissionMode;
  model?: string;
  effort?: ClaudeEffortLevel;
  /** Start in Claude Code fast mode (supported models only). */
  fastMode?: boolean;
  /** Start with Claude Code ultracode on. */
  ultracode?: boolean;
  maxTurns?: number;
  maxBudgetUsd?: number;
  fallbackModel?: string;
  forkSession?: boolean;
  persistSession?: boolean;
  /** When resuming, only resume messages up to this UUID (for conversation rewind). */
  resumeSessionAt?: string;
  /** Text to send as the first user message immediately after session starts. */
  initialInput?: string;
  /** Enable OS-level sandbox for Claude Code. Details configured via .claude/settings.json. */
  sandboxEnabled?: boolean;
  /** Generate a session name after the first completed turn. Bridge-only. */
  autoRename?: boolean;
  /** Additional workspace roots Claude may read and edit. */
  additionalDirectories?: string[];
  /** Bridge tools for talking to other sessions (docs/session-messaging.md). */
  sessionTools?: SessionToolHost;
  /** Additional instructions appended to the Claude Code preset system prompt. */
  systemPromptAppend?: string;
}

/**
 * The Bridge's own tools as an in-process MCP server, plus the names that
 * are allowed up front. Pre-allowed tools never reach `canUseTool`, so they
 * stay outside the permission flow. Built for every query: an instance
 * cannot be shared between queries.
 */
export function buildSessionToolServer(host: SessionToolHost): {
  mcpServers: Record<string, ReturnType<typeof createSdkMcpServer>>;
  allowedTools: string[];
} {
  const tools = host.definitions.map((definition) => {
    const shape: Record<string, z.ZodType> = {};
    for (const [name, param] of Object.entries(definition.params)) {
      const base = param.type === "boolean" ? z.boolean() : z.string();
      const described = base.describe(param.description);
      shape[name] = param.required ? described : described.optional();
    }
    return tool(
      definition.name,
      definition.description,
      shape,
      async (args) => {
        const result = await host.call(
          definition.name,
          args as Record<string, unknown>,
        );
        return {
          content: [{ type: "text" as const, text: result.text }],
          ...(result.isError ? { isError: true } : {}),
        };
      },
      {
        // A few small tools: keep them visible instead of behind tool search.
        alwaysLoad: true,
        ...(definition.readOnly
          ? { annotations: { readOnlyHint: true } }
          : {}),
      },
    );
  });
  return {
    mcpServers: {
      [SESSION_TOOL_SERVER_NAME]: createSdkMcpServer({
        name: SESSION_TOOL_SERVER_NAME,
        version: "1.0.0",
        tools,
      }),
    },
    allowedTools: host.definitions.map(
      (definition) => `mcp__${SESSION_TOOL_SERVER_NAME}__${definition.name}`,
    ),
  };
}

export interface RewindFilesResult {
  canRewind: boolean;
  error?: string;
  filesChanged?: string[];
  insertions?: number;
  deletions?: number;
}

const CLAUDE_SYSTEM_INJECTED_USER_TEXT =
  /^<(?:local-command-caveat|local-command-std(?:err|out)|task-notification|teammate-message|bash-(?:input|stdout))>/;
/** Assistant content block types that clients know how to render. */
const CLIENT_ASSISTANT_BLOCK_TYPES = new Set(["text", "tool_use", "thinking"]);
/** Marker the CLI records as a user message after an interrupt. */
const CLAUDE_INTERRUPT_MARKER_TEXT = /^\[Request interrupted by user(?: for tool use)?\]$/;

interface ClaudeAssistantErrorDetails {
  message: string;
  errorCode: string;
}

const UNKNOWN_CLAUDE_ASSISTANT_ERROR: ClaudeAssistantErrorDetails = {
  message: "Claude stopped because of an unknown request error.",
  errorCode: "claude_assistant_error",
};

const CLAUDE_ASSISTANT_ERRORS = {
  authentication_failed: {
    message: "Claude authentication failed. Sign in again on the Bridge machine.",
    errorCode: "auth_token_expired",
  },
  oauth_org_not_allowed: {
    message: "This Claude subscription organization cannot be used by the Agent SDK.",
    errorCode: "claude_oauth_org_not_allowed",
  },
  billing_error: {
    message: "Claude could not continue because of an account billing error.",
    errorCode: "claude_billing_error",
  },
  rate_limit: {
    message: "Claude is temporarily rate limited. Try again shortly.",
    errorCode: "claude_rate_limit",
  },
  invalid_request: {
    message: "Claude rejected this request as invalid.",
    errorCode: "claude_invalid_request",
  },
  model_not_found: {
    message: "The selected Claude model is not available for this account.",
    errorCode: "claude_model_not_found",
  },
  server_error: {
    message: "Claude encountered a server error.",
    errorCode: "claude_server_error",
  },
  unknown: UNKNOWN_CLAUDE_ASSISTANT_ERROR,
  max_output_tokens: {
    message: "Claude reached the maximum response length before finishing.",
    errorCode: "claude_max_output_tokens",
  },
  account_on_hold: {
    message: "Your Claude account is on hold. Check your account status.",
    errorCode: "claude_account_on_hold",
  },
  verification_required: {
    message: "Claude requires account verification before continuing.",
    errorCode: "claude_verification_required",
  },
  overloaded: {
    message: "Claude is temporarily overloaded. Please try again shortly.",
    errorCode: "claude_overloaded",
  },
  cloud_credential_error: {
    message: "Claude could not use the configured cloud provider credentials.",
    errorCode: "claude_cloud_credential_error",
  },
} satisfies Record<SDKAssistantMessageError, ClaudeAssistantErrorDetails>;

const SETTINGS_CHANGE_TIMEOUT_MS = 15_000;

function claudeAssistantErrorMessage(message: SDKAssistantMessage): ServerMessage | null {
  // Its error is an ordinary invalid_request. What a sub-agent is refused is
  // not the message of the user.
  if (message.message?.stop_reason === "refusal" && !message.parent_tool_use_id) {
    return { type: "error", message: "Claude declined this message.", errorCode: REQUEST_REFUSED };
  }
  const error: unknown = message.error;
  if (typeof error !== "string" || error.length === 0) return null;
  const details = Object.hasOwn(CLAUDE_ASSISTANT_ERRORS, error)
    ? CLAUDE_ASSISTANT_ERRORS[error as SDKAssistantMessageError]
    : UNKNOWN_CLAUDE_ASSISTANT_ERROR;
  return { type: "error", ...details };
}

function isRefusal(message: ServerMessage | null): boolean {
  return message?.type === "error" && message.errorCode === REQUEST_REFUSED;
}

/** Whether Claude Code accepts allowDangerouslySkipPermissions here. */
export function canArmBypassPermissions(
  uid: number | undefined = process.getuid?.(),
  env: NodeJS.ProcessEnv = process.env,
): boolean {
  if (uid !== 0) return true;
  return Boolean(env.IS_SANDBOX);
}

function hasAutoModeUncheckedDenial(result: Record<string, unknown>): boolean {
  return Array.isArray(result.permission_denials)
    && result.permission_denials.some((denial) =>
      Boolean(denial)
      && typeof denial === "object"
      && (denial as Record<string, unknown>).auto_mode_unchecked !== undefined
    );
}

function isInternalClaudeResultError(error: string): boolean {
  return (
    error.startsWith("[ede_diagnostic]") ||
    error.includes("Bun is not defined")
  );
}

const CLAUDE_LOCAL_COMMAND_TEXT =
  /^<local-command-(?:caveat|std(?:err|out))>/;

/**
 * Local command echoes (e.g. "Set model to …" after setModel) are emitted as
 * user frames outside any turn; they must not mark the session as running.
 */
function isClaudeLocalCommandFrame(msg: SDKMessage): boolean {
  if (msg.type !== "user") return false;
  const content = (msg as { message?: { content?: unknown } }).message?.content;
  const texts: string[] = [];
  if (typeof content === "string") {
    texts.push(content);
  } else if (Array.isArray(content)) {
    for (const block of content) {
      if (!block || typeof block !== "object") return false;
      const typed = block as { type?: unknown; text?: unknown };
      if (typed.type !== "text" || typeof typed.text !== "string") return false;
      texts.push(typed.text);
    }
  }
  return (
    texts.length > 0 &&
    texts.every((text) => CLAUDE_LOCAL_COMMAND_TEXT.test(text.trimStart()))
  );
}

function isClaudeSystemInjectedUserText(text: string): boolean {
  const normalized = text.trimStart();
  return (
    CLAUDE_SYSTEM_INJECTED_USER_TEXT.test(normalized) ||
    CLAUDE_INTERRUPT_MARKER_TEXT.test(normalized.trimEnd()) ||
    normalized.startsWith("Base directory for this skill:")
  );
}

/** After its time, a wake-up that did not start a turn is no longer waited for. */
const WAKE_UP_GRACE_MS = 60_000;
/** The longest delay that ScheduleWakeup accepts. */
const MAX_WAKE_UP_DELAY_MS = 60 * 60_000;

/** The one-time entries of `session_crons` in the input of a Stop hook. */
function oneTimeWakeUps(input: unknown): number[] {
  const crons = (input as { session_crons?: unknown } | null)?.session_crons;
  if (!Array.isArray(crons)) return [];
  return crons
    .filter((cron) => cron?.recurring === false)
    // `next_fire_at` is not in the types of the SDK. Without it, assume the
    // longest delay, so that a canceled wake-up does not count forever.
    .map(({ next_fire_at: fireAt }) =>
      typeof fireAt === "number" ? fireAt : Date.now() + MAX_WAKE_UP_DELAY_MS);
}

/**
 * Map the SDK's background_tasks_changed payload (REPLACE semantics) to the
 * client shape. Ambient tasks are not activity, so they are left out.
 */
export function backgroundTasksFromSdk(raw: unknown): BackgroundTaskInfo[] {
  if (!Array.isArray(raw)) return [];
  const tasks: BackgroundTaskInfo[] = [];
  for (const entry of raw) {
    if (!entry || typeof entry !== "object") continue;
    const task = entry as Record<string, unknown>;
    if (task.ambient === true || task.skip_transcript === true) continue;
    if (typeof task.task_id !== "string" || task.task_id.length === 0) continue;
    tasks.push({
      taskId: task.task_id,
      taskType: typeof task.task_type === "string" ? task.task_type : "unknown",
      ...(typeof task.description === "string" && task.description
        ? { description: task.description }
        : {}),
      ...(typeof task.subagent_type === "string" && task.subagent_type
        ? { subagentType: task.subagent_type }
        : {}),
    });
  }
  return tasks;
}

/**
 * Returns the Agent/Task tool_use id that produced a subagent frame, or null
 * for main-thread frames. The SDK sets `parent_tool_use_id` on assistant,
 * user and stream_event frames emitted inside a subagent.
 */
export function sdkParentToolUseId(msg: SDKMessage): string | null {
  if (
    msg.type !== "assistant" &&
    msg.type !== "user" &&
    msg.type !== "stream_event"
  ) {
    return null;
  }
  const parent = (msg as { parent_tool_use_id?: unknown }).parent_tool_use_id;
  return typeof parent === "string" && parent.length > 0 ? parent : null;
}

/**
 * Subagent frames share the main transcript only as tool activity, which the
 * app folds into tool_use_summary. Subagent prompts, narration, thinking,
 * interrupt markers and streaming deltas are not main-thread conversation.
 */
function subagentMessageToServerMessages(msg: SDKMessage): ServerMessage[] {
  if (msg.type === "user") {
    const content = (msg as { message?: { content?: unknown } }).message?.content;
    const hasToolResult =
      Array.isArray(content) &&
      content.some(
        (block) =>
          !!block &&
          typeof block === "object" &&
          (block as Record<string, unknown>).type === "tool_result",
      );
    return hasToolResult ? convertSdkMessages(msg) : [];
  }
  if (msg.type === "assistant") {
    const ast = msg as unknown as { message: Record<string, unknown> };
    const content = ast.message?.content;
    if (!Array.isArray(content)) return [];
    const toolUses = content.filter(
      (block) =>
        !!block &&
        typeof block === "object" &&
        (block as Record<string, unknown>).type === "tool_use",
    );
    if (toolUses.length === 0) return [];
    return convertSdkMessages({
      ...msg,
      message: { ...ast.message, content: toolUses },
    } as SDKMessage);
  }
  return [];
}

function stripRecapPrefix(raw: string): string {
  return raw
    .replace(/\x1b\[[0-9;]*m/g, "")
    .trim()
    .replace(/^(?:session\s+)?recap:\s*/i, "")
    .trim();
}

function extractLocalCommandParts(msg: SDKMessage): {
  isRecapCommand: boolean;
  stdout?: string;
} {
  if (msg.type !== "user") return { isRecapCommand: false };
  const content = (msg as { message?: { content?: unknown } }).message?.content;
  const texts: string[] = [];
  if (typeof content === "string") {
    texts.push(content);
  } else if (Array.isArray(content)) {
    for (const block of content) {
      if (
        block &&
        typeof block === "object" &&
        (block as Record<string, unknown>).type === "text" &&
        typeof (block as Record<string, unknown>).text === "string"
      ) {
        texts.push((block as Record<string, unknown>).text as string);
      }
    }
  }
  if (texts.length === 0) return { isRecapCommand: false };
  const combined = texts.join("\n");
  const isRecapCommand = /<command-name>\s*\/?recap\s*<\/command-name>/i.test(
    combined,
  );
  const stdoutMatch = combined.match(
    /<local-command-stdout>([\s\S]*?)<\/local-command-stdout>/i,
  );
  return {
    isRecapCommand,
    ...(stdoutMatch ? { stdout: stdoutMatch[1] } : {}),
  };
}

export function extractStreamingToolHint(
  partialJson: string,
): string | undefined {
  if (!partialJson) return undefined;
  const unescape = (val: string): string =>
    val.replace(/\\"/g, '"').replace(/\\\\/g, "\\").replace(/\\n/g, " ").trim();

  const pathMatch = partialJson.match(
    /"(?:file_path|notebook_path|path)"\s*:\s*"([^"\\]*(?:\\.[^"\\]*)*)"/,
  );
  if (pathMatch?.[1]) {
    const rawPath = unescape(pathMatch[1])
      .replace(/\\/g, "/")
      .replace(/\/+$/, "");
    const base = rawPath.slice(rawPath.lastIndexOf("/") + 1);
    if (base) return base;
  }

  for (const key of ["description", "query", "pattern", "command", "url"]) {
    const match = partialJson.match(
      new RegExp(`"${key}"\\s*:\\s*"([^"\\\\]*(?:\\\\.[^"\\\\]*)*)"`),
    );
    if (match?.[1]) {
      const text = unescape(match[1]);
      if (text) return text.length > 60 ? `${text.slice(0, 57)}...` : text;
    }
  }
  return undefined;
}

export function claudeCompactSummaryFromSdkMessage(
  msg: SDKMessage,
): string | undefined {
  if (msg.type !== "user") return undefined;
  const usr = msg as { isSynthetic?: boolean; message?: { content?: unknown } };
  if (usr.isSynthetic !== true) return undefined;
  const content = usr.message?.content;
  if (typeof content !== "string") return undefined;
  const summary = cleanClaudeCompactSummary(content);
  return summary || undefined;
}

/**
 * Convert an SDK message into zero or more WebSocket ServerMessages.
 * A single Claude `user` message after parallel tool calls can contain multiple
 * `tool_result` blocks; all of them must be emitted so client tool state stays accurate.
 */
export function sdkMessageToServerMessages(msg: SDKMessage): ServerMessage[] {
  if (sdkParentToolUseId(msg) !== null) {
    return subagentMessageToServerMessages(msg);
  }
  return convertSdkMessages(msg);
}

/**
 * Convert SDK messages to the ServerMessage format used by the WebSocket protocol.
 * Exported for testing.
 */
export function sdkMessageToServerMessage(msg: SDKMessage): ServerMessage | null {
  return sdkMessageToServerMessages(msg)[0] ?? null;
}

function convertSdkMessages(msg: SDKMessage): ServerMessage[] {
  switch (msg.type) {
    case "system": {
      const sys = msg as Record<string, unknown>;
      if (sys.subtype === "init") {
        return [{
          type: "system",
          subtype: "init",
          sessionId: msg.session_id,
          model: sys.model as string,
          ...(sys.slash_commands ? { slashCommands: sys.slash_commands as string[] } : {}),
          ...(sys.skills ? { skills: sys.skills as string[] } : {}),
        }];
      }
      if (sys.subtype === "compact_boundary") {
        // Arrives after compaction finished (`status: null`); the compacting
        // state itself comes from `status: "compacting"` frames.
        const compaction = normalizeClaudeCompactMetadata(sys.compact_metadata);
        return [{
          type: "context_compaction",
          provider: "claude",
          ...(typeof sys.uuid === "string" ? { id: sys.uuid } : {}),
          ...compaction,
          timestamp: new Date().toISOString(),
        }];
      }
      if (sys.subtype === "away_summary") {
        const raw =
          typeof sys.content === "string"
            ? sys.content
            : typeof sys.summary === "string"
              ? sys.summary
              : "";
        const cleaned = stripRecapPrefix(raw);
        if (!cleaned) return [];
        return [{
          type: "session_recap",
          content: cleaned,
          source: "away_summary",
          timestamp: new Date().toISOString(),
        }];
      }
      if (sys.subtype === "status" && sys.compact_result === "failed") {
        const compactError =
          typeof sys.compact_error === "string" ? sys.compact_error.trim() : "";
        return [{
          type: "error",
          message: compactError
            ? `Claude context compaction failed: ${compactError}`
            : "Claude context compaction failed.",
          errorCode: "claude_compaction_failed",
        }];
      }
      return [];
    }

    case "assistant": {
      const ast = msg as unknown as {
        message: Record<string, unknown>;
        uuid?: string;
        narration_block_indexes?: unknown;
      };
      const rawContent = ast.message.content;
      // Narration must be projected before filtering: indexes refer to the raw
      // content positions.
      const content = Array.isArray(rawContent)
        ? projectNarrationBlocks(rawContent, ast.narration_block_indexes).filter((block) => {
            if (!block || typeof block !== "object") return false;
            const candidate = block as Record<string, unknown>;
            // Server-side tool blocks (advisor, web search, ...) and redacted
            // thinking have no client rendering; clients show unknown block
            // types as raw placeholders.
            if (!CLIENT_ASSISTANT_BLOCK_TYPES.has(candidate.type as string)) {
              return false;
            }
            return !(
              candidate.type === "thinking" &&
              typeof candidate.thinking === "string" &&
              candidate.thinking.trim().length === 0
            );
          })
        : rawContent;
      if (Array.isArray(content) && content.length === 0) return [];
      return [{
        type: "assistant",
        message: {
          ...ast.message,
          content,
        } as ServerMessage extends { type: "assistant" } ? ServerMessage["message"] : never,
        ...(ast.uuid ? { messageUuid: ast.uuid } : {}),
      } as ServerMessage];
    }

    case "user": {
      const usr = msg as { message: { content?: unknown[] }; uuid?: string; isSynthetic?: boolean; isMeta?: boolean };

      // Filter out meta messages early (e.g., skill loading prompts).
      // Following Happy Coder's approach: isMeta messages are not user-facing.
      if (usr.isMeta) return [];

      const content = usr.message?.content;
      if (!Array.isArray(content)) return [];

      const results = content.filter(
        (c: unknown) => (c as Record<string, unknown>).type === "tool_result"
      );

      if (results.length > 0) {
        return results.map((entry) => {
          const item = entry as Record<string, unknown>;
          const rawContent = item.content as string | unknown[];
          return {
            type: "tool_result" as const,
            toolUseId: item.tool_use_id as string,
            content: normalizeToolResultContent(rawContent),
            ...(Array.isArray(rawContent) ? { rawContentBlocks: rawContent } : {}),
            ...(usr.uuid ? { userMessageUuid: usr.uuid } : {}),
          };
        });
      }

      // User text input (first prompt of each turn)
      const texts = content
        .filter((c: unknown) => (c as Record<string, unknown>).type === "text")
        .map((c: unknown) => (c as Record<string, unknown>).text as string);
      if (texts.length > 0) {
        const isSynthetic =
          usr.isSynthetic === true ||
          texts.every(isClaudeSystemInjectedUserText);
        return [{
          type: "user_input",
          text: texts.join("\n"),
          ...(usr.uuid ? { userMessageUuid: usr.uuid } : {}),
          ...(isSynthetic ? { isSynthetic: true } : {}),
          ...(usr.isMeta ? { isMeta: true } : {}),
        } as ServerMessage];
      }

      return [];
    }

    case "result": {
      const res = msg as Record<string, unknown>;
      const tokenUsage = extractTokenUsage(res.usage);
      // A turn that ended on an API error comes as success with is_error.
      // With an action auto mode could not check, result is the real reply.
      if (res.subtype === "success" && res.is_error === true && !hasAutoModeUncheckedDenial(res)) {
        return [{
          type: "result",
          subtype: "error",
          error: typeof res.result === "string" && res.result.trim()
            ? res.result
            : "Unknown error",
          cost: res.total_cost_usd as number,
          duration: res.duration_ms as number,
          sessionId: msg.session_id,
          stopReason: res.stop_reason as string | undefined,
          ...tokenUsage,
        }];
      }
      if (res.subtype === "success") {
        return [{
          type: "result",
          subtype: "success",
          result: res.result as string,
          cost: res.total_cost_usd as number,
          duration: res.duration_ms as number,
          sessionId: msg.session_id,
          stopReason: res.stop_reason as string | undefined,
          ...tokenUsage,
        }];
      }
      // Claude Code can misclassify a routine interrupt as
      // error_during_execution and prepend an internal-only EDE diagnostic.
      // Its own terminal renderer filters these records, so keep the same
      // boundary here while preserving any accompanying real error.
      const rawErrors = Array.isArray(res.errors)
        ? (res.errors as unknown[]).filter(
            (error): error is string => typeof error === "string",
          )
        : [];
      const visibleErrors = rawErrors.filter(
        (error) => !isInternalClaudeResultError(error),
      );
      if (rawErrors.length > 0 && visibleErrors.length === 0) {
        return [];
      }
      // All other result subtypes are errors
      const errorText =
        visibleErrors.length > 0 ? visibleErrors.join("\n") : "Unknown error";
      return [{
        type: "result",
        subtype: "error",
        error: errorText,
        sessionId: msg.session_id,
        stopReason: res.stop_reason as string | undefined,
        ...tokenUsage,
      }];
    }

    case "stream_event": {
      const stream = msg as unknown as { event: Record<string, unknown> };
      const event = stream.event;
      if (event.type === "content_block_delta") {
        const delta = event.delta as Record<string, unknown>;
        if (delta.type === "text_delta" && delta.text) {
          return [{ type: "stream_delta", text: delta.text as string }];
        }
        if (delta.type === "thinking_delta" && delta.thinking) {
          return [{ type: "thinking_delta", text: delta.thinking as string }];
        }
      }
      return [];
    }

    case "tool_use_summary": {
      const summary = msg as {
        summary: string;
        preceding_tool_use_ids: string[];
      };
      return [{
        type: "tool_use_summary",
        summary: summary.summary,
        precedingToolUseIds: summary.preceding_tool_use_ids,
      }];
    }

    default:
      return [];
  }
}

export interface SdkProcessEvents {
  message: [ServerMessage];
  status: [ProcessStatus];
  exit: [number | null];
  /** Fired just before "exit" to allow re-persisting session metadata. */
  session_end: [];
  /**
   * A turn finished and the idle status was published; the session can take
   * the next prompt. Not fired for stop/exit.
   */
  input_ready: [];
  usage_limit: [retryAt?: number];
  /** Tokens just used, for the totals per day. */
  token_usage: [TokenUsageRecord];
}

type Totals = Required<Omit<TokenUsageRecord, "model" | "models">>;

/** Of a session, sub-agents included. */
interface UsageTotals extends Totals {
  /** By the name Claude Code lists them under. */
  models: Map<string, Totals & { model: string }>;
}

function usageTotals(models: unknown, usd: unknown): UsageTotals | undefined {
  if (typeof models !== "object" || models === null) return undefined;
  const count = (value: unknown) =>
    typeof value === "number" && Number.isFinite(value) ? value : 0;
  const sum: UsageTotals = { ...NO_USAGE, usd: count(usd), models: new Map() };
  for (const [name, used] of Object.entries(models as Record<string, Record<string, unknown> | undefined>)) {
    const model = {
      // The name can be an alias, or end in the size of the context window.
      model: typeof used?.canonicalModel === "string" ? used.canonicalModel : name,
      inputTokens: count(used?.inputTokens) + count(used?.cacheCreationInputTokens),
      cachedInputTokens: count(used?.cacheReadInputTokens),
      outputTokens: count(used?.outputTokens),
      usd: count(used?.costUSD),
    };
    sum.models.set(name, model);
    sum.inputTokens += model.inputTokens;
    sum.cachedInputTokens += model.cachedInputTokens;
    sum.outputTokens += model.outputTokens;
  }
  return sum;
}

const allTokens = (usage: Totals): number =>
  usage.inputTokens + usage.cachedInputTokens + usage.outputTokens;

const NO_USAGE: UsageTotals = {
  inputTokens: 0, cachedInputTokens: 0, outputTokens: 0, usd: 0, models: new Map(),
};

function addedUsage(now: Totals, before: Totals): Omit<Totals, "usd"> & { usd?: number } {
  const usd = now.usd - before.usd;
  return {
    inputTokens: Math.max(0, now.inputTokens - before.inputTokens),
    cachedInputTokens: Math.max(0, now.cachedInputTokens - before.cachedInputTokens),
    outputTokens: Math.max(0, now.outputTokens - before.outputTokens),
    ...(usd > 0 ? { usd } : {}),
  };
}

interface PendingPermission {
  resolve: (result: PermissionResult) => void;
  toolName: string;
  input: Record<string, unknown>;
  /**
   * Permission updates sent when the user picks "always allow" for this
   * session; undefined when that choice must not be offered.
   */
  alwaysUpdates?: PermissionUpdate[];
  announcingRequest?: boolean;
  resolutionEventsPending?: ServerMessage[];
}

// PermissionResult is imported from @anthropic-ai/claude-agent-sdk

/**
 * Updates to send when the user always-allows a prompt, or undefined when
 * that choice must not be offered. The SDK's suggestions are the rules the
 * CLI itself would add; they are kept in the session so nothing is written to
 * settings files. File edits without suggestions switch to acceptEdits, which
 * is what Claude Code offers for them.
 */
export function alwaysUpdatesFor(
  toolName: string,
  options: {
    suggestions?: PermissionUpdate[];
    suppressAlwaysAllowRule?: boolean;
    autoModeUnchecked?: boolean;
  },
): PermissionUpdate[] | undefined {
  if (options.suppressAlwaysAllowRule || options.autoModeUnchecked) return undefined;
  const suggestions = Array.isArray(options.suggestions) ? options.suggestions : [];
  if (suggestions.length > 0) {
    return suggestions.map((update) => ({ ...update, destination: "session" }));
  }
  if (isFileEditToolName(toolName)) {
    return [{ type: "setMode", mode: "acceptEdits", destination: "session" }];
  }
  return undefined;
}

/**
 * The input shown to clients. When "always allow" is not offered, list the
 * decisions the app may show; the app already honors availableDecisions.
 */
function presentedPermissionInput(pending: PendingPermission): Record<string, unknown> {
  if (
    pending.alwaysUpdates
    || pending.toolName === "AskUserQuestion"
    || "availableDecisions" in pending.input
  ) {
    return { ...pending.input };
  }
  return { ...pending.input, availableDecisions: ["accept", "decline"] };
}

type ImageMediaType = "image/png" | "image/jpeg" | "image/gif" | "image/webp";

/** Image content block for SDK message */
interface ImageBlock {
  type: "image";
  source: {
    type: "base64";
    media_type: ImageMediaType;
    data: string;
  };
}

/** User message type for SDK's AsyncIterable prompt */
interface SDKUserMsg {
  type: "user";
  session_id: string;
  message: {
    role: "user";
    content: Array<
      | { type: "text"; text: string }
      | { type: "tool_result"; tool_use_id: string; content: string }
      | ImageBlock
    >;
  };
  parent_tool_use_id: null;
  /**
   * Claude Code delivery priority. `next` injects a message into the running
   * turn at the next safe point (between tool calls) without interrupting it.
   */
  priority?: "now" | "next" | "later";
}

export class SdkProcess extends EventEmitter<SdkProcessEvents> {
  /**
   * Set for agent sessions: the environment each launch gets, read from the
   * user's shell in the project directory. Unset for probes, which run on the
   * Bridge environment.
   */
  sessionEnvResolver: SessionEnvResolver | null = null;
  /** The attachments of this conversation, which the agent may read without asking. */
  attachmentDirectory?: string;
  private queryInstance: Query | null = null;
  private _status: ProcessStatus = "idle";
  private _sessionId: string | null = null;
  private pendingPermissions = new Map<string, PendingPermission>();
  private _permissionMode: PermissionMode | undefined;
  private _startLimits: StartLimits = {};
  private launchOptions: StartOptions = {};
  private permissionModeGeneration = 0;
  private permissionModeUpdates: Promise<void> = Promise.resolve();
  get permissionMode(): PermissionMode | undefined { return this._permissionMode; }
  private _modeBeforePlan: PermissionMode | undefined;
  /** The last mode other than plan; what a session returns to after a plan. */
  /** Limits the session started with; restarts carry them over. */
  get startLimits(): StartLimits {
    return { ...this._startLimits };
  }

  get modeBeforePlan(): PermissionMode | undefined { return this._modeBeforePlan; }
  private assignPermissionMode(mode: PermissionMode | undefined): void {
    this._permissionMode = mode;
    if (mode !== undefined && mode !== "plan") this._modeBeforePlan = mode;
  }
  private _model: string | undefined;
  get model(): string | undefined { return this._model; }
  private _settings: ClaudeSessionSettings = {};
  /** User-selected model/effort/fast mode (not the resolved model id). */
  get settings(): ClaudeSessionSettings { return { ...this._settings }; }
  private authClassification: ClaudeAuthClassification = "unknown";
  private authGeneration = 0;
  private authResolution: Promise<void> = Promise.resolve();
  private authResolutionPending = false;

  private initTimeoutId: ReturnType<typeof setTimeout> | null = null;
  private sessionEndEmitted = false;

  // User message channel
  private userMessageResolve: ((msg: SDKUserMsg) => void) | null = null;
  private stopped = false;
  private readonly readyWaiters = new Set<{
    resolve: () => void;
    reject: (error: Error) => void;
  }>();

  private pendingInputQueue: Array<{ text: string; images?: Array<{ base64: string; mimeType: string }> }> = [];
  /** Mid-turn messages waiting for the SDK to pull the next prompt. */
  private pendingSteerQueue: SDKUserMsg[] = [];
  private _projectPath: string | null = null;
  /** The skipped project settings were reported; a restart does not repeat it. */
  private projectTrustNoticeSent = false;
  private toolCallsSinceLastResult = 0;
  private fileEditsSinceLastResult = 0;
  private pendingAssistantError: ServerMessage | null = null;
  private pendingCompaction: ContextCompactionMessage | null = null;
  /**
   * Tool use ids that already received a tool_result. Frames from a subagent
   * whose Agent/Task call has returned belong to a background agent.
   */
  private completedToolUseIds = new Set<string>();
  /** Last cumulative query cost reported by a result (SDK total_cost_usd). */
  private lastCumulativeCostUsd: number | null = null;
  /**
   * A resumed session's total_cost_usd starts at the earlier turns' spend.
   * True until that starting total is known.
   */
  private costBaselinePending = false;
  /** Totals already recorded. Undefined until those of a resumed session are known. */
  private recordedUsage: UsageTotals | undefined;
  private usageGeneration = 0;
  private totalCostUsd: number | undefined;
  private contextUsage: { used: number; size: number } | undefined;
  /** Live background tasks from the SDK's background_tasks_changed level. */
  private _backgroundTasks: BackgroundTaskInfo[] = [];
  get backgroundTasks(): BackgroundTaskInfo[] {
    return this._backgroundTasks;
  }
  /** Times of the one-time wake-ups that the last Stop hook reported. */
  private wakeUps: number[] = [];
  /**
   * Whether Claude starts a turn later by itself (a self-paced `/loop`).
   * Only one-time wake-ups count: Claude Code loses a pending one when the
   * conversation is resumed in a new process, but continues recurring ones.
   */
  get waitsForWakeUp(): boolean {
    const now = Date.now();
    return this.isRunning && this.wakeUps.some((fireAt) => fireAt > now - WAKE_UP_GRACE_MS);
  }
  private taskProgressById = new Map<
    string,
    { summary?: string; lastToolName?: string }
  >();
  private taskSummaryDetail: string | null = null;
  private streamingToolBlock: {
    id: string;
    name: string;
    inputJsonBuffer: string;
  } | null = null;
  private activeToolProgress: {
    toolUseId: string;
    toolName: string;
    elapsedSeconds: number;
  } | null = null;
  private foregroundTaskSummary: {
    toolUseId?: string;
    summary?: string;
    description?: string;
    lastToolName?: string;
  } | null = null;
  private thinkingTokensEstimate: number | null = null;
  private isRequestingModel = false;
  private pendingRecapCommand = false;
  private lastEmittedActivityJson = "null";
  private launchStartedAt = 0;

  private usageLimitResetAt?: number;

  /**
   * Raw plan usage through this session's control channel. Works mid-turn.
   * Resolves to undefined when the session has no live query or the SDK no
   * longer exposes the experimental API.
   */
  async readPlanUsage(): Promise<unknown> {
    const query = this.queryInstance;
    if (!query || this.stopped) return undefined;
    const read = query.usage_EXPERIMENTAL_MAY_CHANGE_DO_NOT_RELY_ON_THIS_API_YET;
    if (typeof read !== "function") return undefined;
    return read.call(query, { skipBehaviors: true });
  }

  async readUsageLimitResetAt(): Promise<number | undefined> {
    const query = this.queryInstance;
    if (!query) throw new Error("Claude session is unavailable");
    const usage = await query.usage_EXPERIMENTAL_MAY_CHANGE_DO_NOT_RELY_ON_THIS_API_YET?.({ skipBehaviors: true });
    // API key, Bedrock and Vertex: plan limits do not apply, so a 429 there is
    // a transient rejection, not a window to wait for.
    if (usage && usage.rate_limits_available === false) return undefined;
    if (!usage?.rate_limits_available || !usage.rate_limits) throw new Error("Claude usage is unavailable");
    return claudeUsageResetAt(usage, this._model);
  }

  get status(): ProcessStatus {
    return this._status;
  }

  get isWaitingForInput(): boolean {
    return this.userMessageResolve !== null;
  }

  /** True while a turn is in progress and new prompts cannot start a turn. */
  get isTurnActive(): boolean {
    return (
      this._status === "running" ||
      this._status === "compacting" ||
      this._status === "waiting_approval"
    );
  }

  /**
   * Inject input into the running turn without interrupting it (Claude Code
   * `priority: "next"`). When no turn is active the input is sent normally.
   * Returns whether the input was steered into an active turn.
   */
  steerInput(
    text: string,
    images?: Array<{ base64: string; mimeType: string }>,
  ): boolean {
    if (!this.isTurnActive) {
      if (images && images.length > 0) this.dispatchInputWithImages(text, images);
      else this.dispatchInput(text);
      return false;
    }
    const message: SDKUserMsg = {
      ...this.buildUserMessage(text, images),
      priority: "next",
    };
    const resolve = this.userMessageResolve;
    if (resolve) {
      this.userMessageResolve = null;
      resolve(message);
    } else {
      this.pendingSteerQueue.push(message);
    }
    console.log(
      `[sdk-process] Steered input into running turn${images?.length ? ` with ${images.length} image(s)` : ""}`,
    );
    return true;
  }

  get sessionId(): string | null {
    return this._sessionId;
  }

  get isRunning(): boolean {
    return this.queryInstance !== null;
  }

  /**
   * Resolves once the session takes its first prompt: the SDK waits for input
   * and the auth source is classified. Claude Code reports `system/init` only
   * after a prompt, so there is no event to wait for instead. Rejects when the
   * session cannot start or stops first.
   */
  async waitUntilReady(): Promise<void> {
    if (!canStartClaudeSdk()) throw new Error(CLAUDE_OAUTH_OPT_IN_MESSAGE);
    if (!this.queryInstance) throw new Error("Claude session is not running");
    const query = this.queryInstance;
    if (!this.userMessageResolve) {
      await new Promise<void>((resolve, reject) => {
        this.readyWaiters.add({ resolve, reject });
      });
    }
    await this.authResolution;
    if (this.stopped || this.queryInstance !== query) {
      throw new Error("Claude session stopped before it was ready");
    }
    // The same step as the init timeout, without its delay.
    if (this._status === "starting") this.setStatus("idle");
  }

  private settleReadyWaiters(error?: Error): void {
    const waiters = [...this.readyWaiters];
    this.readyWaiters.clear();
    for (const { resolve, reject } of waiters) {
      if (error) reject(error);
      else resolve();
    }
  }

  start(projectPath: string, options?: StartOptions): void {
    if (this.queryInstance) {
      this.stop();
    }

    this._projectPath = projectPath;
    this.launchOptions = options ?? {};
    this._startLimits = {
      ...(options?.fallbackModel ? { fallbackModel: options.fallbackModel } : {}),
      ...(options?.maxTurns != null ? { maxTurns: options.maxTurns } : {}),
      ...(options?.maxBudgetUsd != null ? { maxBudgetUsd: options.maxBudgetUsd } : {}),
    };

    if (!existsSync(projectPath)) {
      try {
        mkdirSync(projectPath, { recursive: true });
      } catch (err) {
        throw new Error(`Cannot create project directory: ${projectPath} (${(err as NodeJS.ErrnoException).code ?? err})`);
      }
    }

    this.stopped = false;
    this._sessionId = null;
    this.authGeneration += 1;
    this.authClassification = "unknown";
    this.authResolution = Promise.resolve();
    this.authResolutionPending = false;
    this.sessionEndEmitted = false;
    this.denyAllPendingPermissions("Session restarted");
    this.permissionModeGeneration += 1;
    this.permissionModeUpdates = Promise.resolve();
    this.assignPermissionMode(resolvePermissionMode(
      this._permissionMode,
      options?.permissionMode,
    ));
    this.toolCallsSinceLastResult = 0;
    this.fileEditsSinceLastResult = 0;
    this.pendingAssistantError = null;
    this.completedToolUseIds.clear();
    this.taskProgressById.clear();
    this.resetLiveActivity(false);
    this.pendingRecapCommand = false;
    this.setBackgroundTasks([]);
    this.wakeUps = [];
    this.lastCumulativeCostUsd = null;
    this.costBaselinePending = Boolean(options?.sessionId || options?.continueMode);
    this.recordedUsage = this.costBaselinePending ? undefined : NO_USAGE;
    this.contextUsage = undefined;
    this.totalCostUsd = undefined;
    this.launchStartedAt = Date.now();
    if (options?.initialInput) {
      this.pendingInputQueue.push({ text: options.initialInput });
    }

    this.setStatus("starting");

    if (!canStartClaudeSdk()) {
      // Defer the failure until SessionManager has registered the process and
      // its listeners. This keeps the structured error visible to clients.
      queueMicrotask(() => {
        if (this.stopped) return;
        this.emitMessage({
          type: "error",
          message: CLAUDE_OAUTH_OPT_IN_MESSAGE,
          errorCode: CLAUDE_OAUTH_OPT_IN_ERROR_CODE,
        });
        this.stop();
        this.emit("exit", 1);
      });
      return;
    }

    // Delegate credential loading and refresh to the official Agent SDK.
    try {
      this.startSdkQuery(projectPath, options);
    } catch (err) {
      console.error("[sdk-process] SDK query start error:", err);
      this.stop();
      throw err;
    }
  }

  private startSdkQuery(projectPath: string, options?: StartOptions): void {
    // Project settings run commands when Claude Code starts, so they load
    // only for directories the user trusts (claude-project-trust.ts).
    const projectSettings = claudeProjectSettings(
      projectPath,
      options?.additionalDirectories,
    );
    console.log(`[sdk-process] Starting SDK query (cwd: ${projectPath}, mode: ${this._permissionMode ?? "default"}${options?.sessionId ? `, resume: ${options.sessionId}` : ""}${options?.continueMode && !options?.sessionId ? ", continue: true" : ""}, project settings: ${projectSettings.trusted ? "trusted" : "not trusted, user settings only"})`);
    this.reportSkippedProjectSettings(projectSettings);

    // In -p mode with --input-format stream-json, Claude CLI won't emit
    // system/init until the first user input. Set a fallback timeout to
    // transition to "idle" if init hasn't arrived, since the process IS
    // ready to accept input at that point.
    if (this.initTimeoutId) clearTimeout(this.initTimeoutId);
    this.initTimeoutId = setTimeout(() => {
      if (this._status === "starting") {
        console.log("[sdk-process] Init timeout: setting status to idle (process ready for input)");
        this.setStatus("idle");
      }
      this.initTimeoutId = null;
    }, 3000);

    const thinkingOptions = buildThinkingOptions(options?.model);
    const sessionEnv = this.sessionEnvResolver?.(projectPath);
    this.queryInstance = query({
      prompt: this.createUserMessageStream(),
      options: {
        cwd: projectPath,
        // The SDK replaces the CLI's whole environment with this one, so it
        // is passed only when the shell gave one.
        ...(sessionEnv && sessionEnv !== process.env ? { env: sessionEnv } : {}),
        // Without this the SDK sends an empty system prompt, so the session
        // misses the Claude Code instructions the `claude` CLI runs with.
        systemPrompt: {
          type: "preset",
          preset: "claude_code",
          ...(options?.systemPromptAppend
            ? { append: options.systemPromptAppend }
            : {}),
        },
        ...(options?.additionalDirectories?.length
          ? { additionalDirectories: options.additionalDirectories }
          : {}),
        // Read-only, unlike a working directory, where acceptEdits also edits.
        ...(this.attachmentDirectory
          ? { settings: { permissions: { allow: [claudeReadRule(this.attachmentDirectory)] } } }
          : {}),
        resume: options?.sessionId,
        ...(options?.newSessionId && !options.sessionId && !options.continueMode
          ? { sessionId: options.newSessionId }
          : {}),
        // With both flags the CLI ignores resume and loads the newest
        // conversation in the directory, which can be another session.
        continue: options?.sessionId ? undefined : options?.continueMode,
        permissionMode: this._permissionMode ?? "default",
        // Lets the app switch a running session to bypassPermissions. Claude
        // Code refuses this flag for root outside a sandbox, so skip it there.
        ...(canArmBypassPermissions() ? { allowDangerouslySkipPermissions: true } : {}),
        ...(options?.model ? { model: options.model } : {}),
        ...thinkingOptions,
        ...(thinkingOptions.thinking?.display
          ? {}
          : { extraArgs: { "thinking-display": "summarized" } }),
        ...(options?.effort ? { effort: options.effort } : {}),
        ...(options?.maxTurns != null ? { maxTurns: options.maxTurns } : {}),
        ...(options?.maxBudgetUsd != null ? { maxBudgetUsd: options.maxBudgetUsd } : {}),
        ...(options?.fallbackModel ? { fallbackModel: options.fallbackModel } : {}),
        ...(options?.forkSession != null ? { forkSession: options.forkSession } : {}),
        ...(options?.persistSession != null ? { persistSession: options.persistSession } : {}),
        hooks: {
          PostToolUse: [{
            hooks: [async (input) => {
              this.handlePostToolUseHook(input);
              return { continue: true };
            }],
          }],
          Stop: [{
            hooks: [async (input) => {
              this.wakeUps = oneTimeWakeUps(input);
              return { continue: true };
            }],
          }],
        },
        includePartialMessages: true,
        agentProgressSummaries: true,
        // The app stops background tasks with stopTask, so an interrupt
        // mid-turn ends only the turn instead of killing them.
        perTaskStopAffordance: true,
        canUseTool: this.handleCanUseTool.bind(this),
        ...(options?.sessionTools
          ? buildSessionToolServer(options.sessionTools)
          : {}),
        settingSources: projectSettings.settingSources,
        enableFileCheckpointing: true,
        ...(options?.resumeSessionAt ? { resumeSessionAt: options.resumeSessionAt } : {}),
        // Sends the inline sandbox setting over stdin, not as a `--settings`
        // flag. Set explicitly: leaving it unset is deprecated and the SDK
        // default is due to change from "argv" to this.
        settingsDelivery: "initialize",
        ...(options?.sandboxEnabled === true
          ? { sandbox: { enabled: true } }
          : options?.sandboxEnabled === false
            ? { sandbox: { enabled: false } }
            : {}),
        stderr: (data: string) => {
          // Capture CLI stderr for resume failure diagnostics
          const trimmed = data.trim();
          if (trimmed) {
            console.error(`[sdk-process:stderr] ${trimmed}`);
          }
        },
      },
    });

    this._settings = {
      ...(options?.model ? { model: options.model } : {}),
      ...(options?.effort ? { effort: options.effort } : {}),
      ...(options?.fastMode ? { fastMode: true } : {}),
      ...(options?.ultracode ? { ultracode: true } : {}),
    };
    if (this.costBaselinePending) this.seedCostBaseline(this.queryInstance);
    if (options?.fastMode) {
      this.queryInstance
        .applyFlagSettings({ fastMode: true })
        .catch((err) => {
          console.warn(`[sdk-process] Failed to enable fast mode: ${err}`);
          this._settings = { ...this._settings, fastMode: false };
        });
    }
    if (options?.ultracode) {
      // Claude Code rejects ultracode when the model or account cannot use
      // dynamic workflows; the session then continues without it.
      this.queryInstance
        .applyFlagSettings({ ultracode: true })
        .catch((err) => {
          console.warn(`[sdk-process] Failed to enable ultracode: ${err}`);
          this._settings = { ...this._settings, ultracode: false };
        });
    }

    const queryInstance = this.queryInstance;
    const authGeneration = this.authGeneration;
    this.authResolution = this.resolveAuthClassification(
      queryInstance,
      authGeneration,
    );

    // Background message processing
    this.processMessages(authGeneration, this.authResolution).catch((err) => {
      if (this.stopped || authGeneration !== this.authGeneration) {
        // Suppress errors from intentional stop (SDK bug: Bun API referenced on Node.js)
        return;
      }
      console.error("[sdk-process] Message processing error:", err);
      if (!this.flushPendingAssistantError()) {
        this.emitMessage({ type: "error", message: `SDK error: ${err instanceof Error ? err.message : String(err)}` });
      }
      this.stop();
      this.emit("exit", 1);
    });

    // Proactively fetch supported commands via SDK API (non-blocking)
    this.fetchSupportedCommands();
  }

  /** The directories whose trust decides which settings this session loads. */
  get settingsDirectories(): { cwd: string; additional: string[] } | undefined {
    return this._projectPath
      ? { cwd: this._projectPath, additional: this.launchOptions.additionalDirectories ?? [] }
      : undefined;
  }

  /** Whether reloadProjectSettings() would lose no work. */
  get canReloadProjectSettings(): boolean {
    return (
      this.queryInstance !== null &&
      !this.isTurnActive &&
      !this.hasInputQueue &&
      this._backgroundTasks.length === 0 &&
      // Claude Code could not resume a conversation it did not save.
      (this._sessionId === null || this.launchOptions.persistSession !== false)
    );
  }

  /**
   * Start Claude Code again in the same conversation, so that it reads the
   * project settings its directory is trusted for by now.
   */
  reloadProjectSettings(): void {
    if (!this._projectPath || !this.canReloadProjectSettings) {
      throw new Error("The session is busy");
    }
    const { model, effort, fastMode, ultracode, initialInput: _, ...launched } =
      this.launchOptions;
    const options: StartOptions = {
      ...launched,
      ...this._settings,
      permissionMode: this._permissionMode,
    };
    if (this._sessionId) {
      // The conversation exists now; how it was first reached is done.
      options.sessionId = this._sessionId;
      delete options.newSessionId;
      delete options.continueMode;
      delete options.forkSession;
      delete options.resumeSessionAt;
    }
    this.projectTrustNoticeSent = false;
    this.start(this._projectPath, options);
  }

  /** Tell the user once that the project's own configuration was left out. */
  private reportSkippedProjectSettings(settings: ClaudeProjectSettings): void {
    const notice = claudeProjectUntrustedNotice(settings);
    if (!notice || this.projectTrustNoticeSent) return;
    this.projectTrustNoticeSent = true;
    // Deferred like the opt-in error in start(): SessionManager registers
    // the session only after start() returns.
    queueMicrotask(() => {
      if (this.stopped) return;
      this.emitMessage({
        type: "error",
        message: notice,
        errorCode: CLAUDE_PROJECT_UNTRUSTED_ERROR_CODE,
      });
    });
  }

  stop(): void {
    if (this.initTimeoutId) {
      clearTimeout(this.initTimeoutId);
      this.initTimeoutId = null;
    }
    this.stopped = true;
    this.authGeneration += 1;
    this.authClassification = "unknown";
    this.authResolution = Promise.resolve();
    this.authResolutionPending = false;
    this.pendingInputQueue = [];
    this.pendingSteerQueue = [];
    if (this.queryInstance) {
      console.log("[sdk-process] Stopping query");
      this.queryInstance.close();
      this.queryInstance = null;
    }
    this.denyAllPendingPermissions("Session stopped");
    this.userMessageResolve = null;
    this.toolCallsSinceLastResult = 0;
    this.fileEditsSinceLastResult = 0;
    this.pendingAssistantError = null;

    // Emit session_end so listeners can re-persist metadata before cleanup.
    // processMessages() won't reach its session_end emit because close()
    // causes the iterator to throw and the error is suppressed.
    this.emitSessionEnd();

    // The CLI's background tasks end with its process.
    this.taskProgressById.clear();
    this.resetLiveActivity(true);
    this.setBackgroundTasks([]);
    this.setStatus("idle");
  }

  interrupt(): void {
    if (
      this.queryInstance &&
      !this.isTurnActive &&
      this._backgroundTasks.length > 0
    ) {
      // Between turns there is nothing to interrupt; stopping the session
      // means stopping the background work that keeps it busy.
      this.stopBackgroundTasks();
      return;
    }
    if (this.queryInstance) {
      console.log("[sdk-process] Interrupting query");
      // NOTE: Do NOT clear pendingInputQueue here — queued messages should
      // survive an interrupt so they are delivered on the next turn.
      this.queryInstance.interrupt().catch((err) => {
        console.error("[sdk-process] Interrupt error:", err);
      });
      // Unlike result, stop and restart, an interrupt does not move the
      // session to idle or starting by itself, so say here that the requests
      // are gone.
      const denied = [...this.pendingPermissions.keys()];
      this.denyAllPendingPermissions("Interrupted by user");
      if (denied.length > 0 && this._status === "waiting_approval") {
        this.setStatus("running");
      }
      for (const toolUseId of denied) {
        this.emitMessage({ type: "permission_resolved", toolUseId });
      }
    }
  }

  /**
   * Interrupt the running turn, never the background tasks: between turns
   * with tasks running this does nothing.
   */
  interruptTurn(): void {
    if (this.queryInstance && !this.isTurnActive && this._backgroundTasks.length > 0) {
      return;
    }
    this.interrupt();
  }

  stopBackgroundTasks(): void {
    const query = this.queryInstance;
    if (!query) return;
    for (const task of this._backgroundTasks) {
      console.log(`[sdk-process] Stopping background task ${task.taskId}`);
      query.stopTask(task.taskId).catch((err) => {
        console.error(`[sdk-process] stopTask(${task.taskId}) error:`, err);
      });
    }
  }

  /**
   * Returns true when the SDK async generator is blocked waiting for the
   * next user message (i.e. the agent is idle between turns).
   * When false, the agent is mid-turn and input will be queued.
   */
  get hasInputQueue(): boolean {
    return this.pendingInputQueue.length > 0;
  }

  /**
   * True while a steered input has not been handed to the SDK. One that is
   * left when its turn ends starts the next turn by itself.
   */
  get hasPendingSteer(): boolean {
    return this.pendingSteerQueue.length > 0;
  }

  dispatchInput(text: string): { queued: boolean; shouldInterrupt: boolean } {
    if (!this.queryInstance) return this.dropInputWithoutQuery();
    const shouldInterrupt =
      this._status === "running" || this._status === "compacting";
    const mustQueue = shouldInterrupt || this._status === "waiting_approval";
    if (mustQueue || !this.userMessageResolve) {
      // Queue the message. The async generator (createUserMessageStream)
      // drains pendingInputQueue on each iteration, so it will be
      // delivered once the SDK is ready for the next turn.
      this.pendingInputQueue.push({ text });
      console.log(`[sdk-process] Queued input (queue depth: ${this.pendingInputQueue.length})`);
      return { queued: true, shouldInterrupt };
    }
    const resolve = this.userMessageResolve;
    this.userMessageResolve = null;
    this.resolveUserMessage(resolve, text);
    return { queued: false, shouldInterrupt: false };
  }

  /**
   * Nothing reads the input stream once the query is gone. Queueing here
   * would report the input as accepted and hand it to the next start().
   */
  private dropInputWithoutQuery(): { queued: boolean; shouldInterrupt: boolean } {
    console.log("[sdk-process] Dropped input: no running query");
    return { queued: false, shouldInterrupt: false };
  }

  sendInput(text: string): boolean {
    return this.dispatchInput(text).queued;
  }

  /**
   * Send a message with one or more image attachments.
   * @param text - The text message
   * @param images - Array of base64-encoded image data with mime types
   */
  dispatchInputWithImages(
    text: string,
    images: Array<{ base64: string; mimeType: string }>,
  ): { queued: boolean; shouldInterrupt: boolean } {
    if (!this.queryInstance) return this.dropInputWithoutQuery();
    const shouldInterrupt =
      this._status === "running" || this._status === "compacting";
    const mustQueue = shouldInterrupt || this._status === "waiting_approval";
    if (mustQueue || !this.userMessageResolve) {
      this.pendingInputQueue.push({ text, images });
      console.log(`[sdk-process] Queued input with ${images.length} image(s) (queue depth: ${this.pendingInputQueue.length})`);
      return { queued: true, shouldInterrupt };
    }
    const resolve = this.userMessageResolve;
    this.userMessageResolve = null;

    const totalKB = images.reduce((sum, img) => sum + Math.round(img.base64.length / 1024), 0);
    console.log(`[sdk-process] Sending message with ${images.length} image(s) (${totalKB}KB base64 total)`);

    this.resolveUserMessage(resolve, text, images);
    return { queued: false, shouldInterrupt: false };
  }

  sendInputWithImages(
    text: string,
    images: Array<{ base64: string; mimeType: string }>,
  ): boolean {
    return this.dispatchInputWithImages(text, images).queued;
  }

  /**
   * Approve a pending permission request.
   * With the SDK, this actually blocks tool execution until approved.
   */
  approve(
    toolUseId?: string,
    updatedInput?: Record<string, unknown>,
  ): boolean {
    const id = toolUseId ?? this.firstPendingId();
    const pending = id ? this.pendingPermissions.get(id) : undefined;
    if (!pending) {
      console.log("[sdk-process] approve() called but no pending permission requests");
      return false;
    }

    const mergedInput = updatedInput
      ? { ...pending.input, ...updatedInput }
      : pending.input;

    this.resolvePendingPermission(id!, pending, {
      behavior: "allow",
      updatedInput: mergedInput,
    });
    return true;
  }

  /**
   * Approve a pending permission request and add a session-scoped allow rule.
   */
  approveAlways(toolUseId?: string): boolean {
    const id = toolUseId ?? this.firstPendingId();
    const pending = id ? this.pendingPermissions.get(id) : undefined;
    if (!pending) {
      console.log("[sdk-process] approveAlways() called but no pending permission requests");
      return false;
    }

    const updates = pending.alwaysUpdates;
    if (!updates) {
      // The CLI said a persistent rule would grant more than this call, or
      // offered no rule: allow this call only.
      console.log(`[sdk-process] approveAlways() for ${pending.toolName}: no session rule offered, allowing once`);
      this.resolvePendingPermission(id!, pending, {
        behavior: "allow",
        updatedInput: pending.input,
      });
      return true;
    }

    // The CLI owns rule matching. A setMode update really switches the
    // CLI's mode, so mirror it to clients.
    const modeUpdate = updates.find(
      (update): update is Extract<PermissionUpdate, { type: "setMode" }> =>
        update.type === "setMode",
    );
    if (modeUpdate && this._permissionMode !== modeUpdate.mode) {
      console.log(`[sdk-process] Permission mode changed: ${this._permissionMode} → ${modeUpdate.mode} (always-approved)`);
      this.assignPermissionMode(modeUpdate.mode as PermissionMode);
      this.emitMessage({
        type: "system",
        subtype: "set_permission_mode",
        permissionMode: modeUpdate.mode as PermissionMode,
        sessionId: this._sessionId ?? undefined,
      });
    }

    this.resolvePendingPermission(id!, pending, {
      behavior: "allow",
      updatedInput: pending.input,
      updatedPermissions: updates,
      decisionClassification: "user_permanent",
    });
    return true;
  }

  /**
   * Reject a pending permission request.
   * The SDK's canUseTool will return deny, which tells Claude the tool was rejected.
   */
  reject(toolUseId?: string, message?: string): boolean {
    const id = toolUseId ?? this.firstPendingId();
    const pending = id ? this.pendingPermissions.get(id) : undefined;
    if (!pending) {
      console.log("[sdk-process] reject() called but no pending permission requests");
      return false;
    }

    this.resolvePendingPermission(id!, pending, {
      behavior: "deny",
      message: message ?? "User rejected this action",
    });
    return true;
  }

  /**
   * Answer an AskUserQuestion tool call.
   * The SDK handles this through canUseTool with updatedInput.
   */
  answer(toolUseId: string, result: string): boolean {
    const pending = this.pendingPermissions.get(toolUseId);
    if (!pending || pending.toolName !== "AskUserQuestion") {
      console.log("[sdk-process] answer() called but no pending AskUserQuestion");
      return false;
    }

    const answers = buildAskUserAnswers(pending.input, result);
    this.resolvePendingPermission(toolUseId, pending, {
      behavior: "allow",
      updatedInput: {
        ...pending.input,
        answers,
      },
    }, {
      type: "tool_result",
      toolUseId,
      content: result,
      permissionOutcome: "answered",
    });
    return true;
  }

  /**
   * Update permission mode for the current session.
   * Idle changes are retained and applied when the next query starts.
   * Returns the mode Claude Code says is in effect, when it names one.
   */
  async setPermissionMode(mode: PermissionMode): Promise<PermissionMode | undefined> {
    const generation = this.permissionModeGeneration;
    let effective: PermissionMode | undefined;
    const update = this.permissionModeUpdates.then(async () => {
      if (generation !== this.permissionModeGeneration) return;

      const queryInstance = this.queryInstance;
      if (queryInstance) {
        effective = (await queryInstance.setPermissionMode(mode))?.mode as
          | PermissionMode
          | undefined;
        if (
          generation !== this.permissionModeGeneration ||
          queryInstance !== this.queryInstance
        ) {
          return;
        }
      }
      this.assignPermissionMode(mode);
      this.emitMessage({
        type: "system",
        subtype: "set_permission_mode",
        permissionMode: mode,
        sessionId: this._sessionId ?? undefined,
      });
    });
    this.permissionModeUpdates = update.catch(() => {});
    await update;
    return effective;
  }

  /**
   * Rewind files to their state at the specified user message.
   * Requires enableFileCheckpointing to be enabled (done in start()).
   */
  async rewindFiles(userMessageId: string, dryRun?: boolean): Promise<RewindFilesResult> {
    if (!this.queryInstance) {
      return { canRewind: false, error: "No active query instance" };
    }
    try {
      const result = await this.queryInstance.rewindFiles(userMessageId, { dryRun });
      return result as RewindFilesResult;
    } catch (err) {
      return { canRewind: false, error: err instanceof Error ? err.message : String(err) };
    }
  }

  /**
   * Change model, effort, fast mode or ultracode for subsequent responses.
   * Values that are undefined are left unchanged. Takes effect from the next
   * request; a running turn keeps its current model.
   */
  updateSettings(next: ClaudeSessionSettings): Promise<ClaudeSessionSettings> {
    const change = this.applySettings(next);
    this.settingsChange = Promise.allSettled([this.settingsChange, change]);
    return change;
  }

  /** A restart keeps the settings only once their change is confirmed. */
  private settingsChange: Promise<unknown> = Promise.resolve();

  async settingsSettled(): Promise<void> {
    let timer: NodeJS.Timeout | undefined;
    const late = new Promise<never>((_, reject) => {
      timer = setTimeout(
        () => reject(new Error("Claude has not confirmed the change of its settings.")),
        SETTINGS_CHANGE_TIMEOUT_MS,
      );
    });
    try {
      let change: Promise<unknown>;
      do {
        change = this.settingsChange;
        await Promise.race([change, late]);
        // Another change may have started meanwhile.
      } while (change !== this.settingsChange);
    } finally {
      clearTimeout(timer);
    }
  }

  private async applySettings(next: ClaudeSessionSettings): Promise<ClaudeSessionSettings> {
    const queryInstance = this.queryInstance;
    if (!queryInstance) throw new Error("No active Claude session.");
    const modelChanged =
      next.model !== undefined && next.model !== this._settings.model;
    if (modelChanged) {
      await queryInstance.setModel(next.model === "default" ? undefined : next.model);
      // The model is in effect even if a later flag update fails.
      this._settings = { ...this._settings, model: next.model };
    }
    const flags: {
      effortLevel?: ClaudeEffortLevel;
      fastMode?: boolean;
      ultracode?: boolean;
    } = {};
    if (next.effort !== undefined && (modelChanged || next.effort !== this._settings.effort)) {
      flags.effortLevel = next.effort;
    }
    if (next.fastMode !== undefined && next.fastMode !== (this._settings.fastMode ?? false)) {
      flags.fastMode = next.fastMode;
    }
    const ultracode = next.ultracode ?? this._settings.ultracode ?? false;
    // An effortLevel sent without an ultracode key turns ultracode off, so
    // keep it on explicitly whenever the model or effort changes.
    if (
      ultracode !== (this._settings.ultracode ?? false) ||
      (ultracode && (modelChanged || flags.effortLevel !== undefined))
    ) {
      flags.ultracode = ultracode;
    }
    if (Object.keys(flags).length > 0) {
      await queryInstance.applyFlagSettings(flags);
    }
    this._settings = {
      ...this._settings,
      ...(next.model !== undefined ? { model: next.model } : {}),
      ...(next.effort !== undefined ? { effort: next.effort } : {}),
      ...(next.fastMode !== undefined ? { fastMode: next.fastMode } : {}),
      ...(next.ultracode !== undefined ? { ultracode: next.ultracode } : {}),
    };
    return this.settings;
  }

  async listAvailableModels(): Promise<ClaudeModelMetadata[]> {
    if (!this.queryInstance) return [];
    const models = await this.queryInstance.supportedModels();
    return models
      .map(normalizeClaudeModelMetadata)
      .filter((model): model is ClaudeModelMetadata => model != null);
  }

  // ---- Private ----

  /**
   * Proactively fetch supported commands from the SDK.
   * This may resolve before the first user input, providing slash commands
   * without waiting for system/init.
   */
  private fetchSupportedCommands(): void {
    if (!this.queryInstance) return;

    const TIMEOUT_MS = 10_000;
    const timeoutPromise = new Promise<null>((resolve) => {
      setTimeout(() => resolve(null), TIMEOUT_MS);
    });

    Promise.race([
      this.queryInstance.supportedCommands(),
      timeoutPromise,
    ])
      .then((result) => {
        if (this.stopped || !result) return;
        const slashCommands = result.map((cmd) => cmd.name);
        // Build skill metadata from description field returned by the SDK.
        // This provides human-readable descriptions for custom skills
        // that are not in the client's hardcoded knownCommands map.
        const skillMetadata = result
          .filter((cmd) => cmd.description && cmd.description !== cmd.name)
          .map((cmd) => ({
            name: cmd.name,
            path: "",
            description: cmd.description,
            shortDescription: cmd.description,
            enabled: true,
            scope: "project" as const,
          }));
        const skills = skillMetadata.map((m) => m.name);
        const elapsedMs = Date.now() - this.launchStartedAt;
        console.log(
          `[sdk-process] supportedCommands() returned ${slashCommands.length} commands (${skills.length} with descriptions, ${elapsedMs}ms since start)`,
        );
        this.emitMessage({
          type: "system",
          subtype: "supported_commands",
          slashCommands,
          ...(skills.length > 0 ? { skills, skillMetadata } : {}),
        });
      })
      .catch((err) => {
        console.log(`[sdk-process] supportedCommands() failed (non-fatal): ${err instanceof Error ? err.message : String(err)}`);
      });
  }

  private firstPendingId(): string | undefined {
    const first = this.pendingPermissions.keys().next();
    return first.done ? undefined : first.value;
  }

  /**
   * Returns a snapshot of a pending permission request.
   * Used by the bridge to support Clear & Accept flows.
   */
  getPendingPermission(
    toolUseId?: string,
  ): { toolUseId: string; toolName: string; input: Record<string, unknown> } | undefined {
    const id = toolUseId ?? this.firstPendingId();
    const pending = id ? this.pendingPermissions.get(id) : undefined;
    if (!pending || !id) return undefined;
    return {
      toolUseId: id,
      toolName: pending.toolName,
      input: presentedPermissionInput(pending),
    };
  }

  getPendingPermissions(): Array<{
    toolUseId: string;
    toolName: string;
    input: Record<string, unknown>;
  }> {
    return [...this.pendingPermissions].map(([toolUseId, pending]) => ({
      toolUseId,
      toolName: pending.toolName,
      input: presentedPermissionInput(pending),
    }));
  }

  private async *createUserMessageStream(): AsyncGenerator<SDKUserMsg> {
    while (!this.stopped) {
      // A queued mid-turn input must wait for result so it cannot overtake
      // the interrupted turn. Once idle, each consumer request drains FIFO.
      const turnInProgress =
        this._status === "running" ||
        this._status === "compacting" ||
        this._status === "waiting_approval";
      const steered = this.pendingSteerQueue.shift();
      if (steered) {
        if (turnInProgress) {
          yield steered;
        } else {
          // The turn ended before the SDK pulled the steer; send it as a
          // normal prompt so it starts the next turn.
          const { priority: _priority, ...prompt } = steered;
          this.setStatus("running");
          yield prompt;
        }
        continue;
      }
      if (this.pendingInputQueue.length > 0 && !turnInProgress) {
        const { text, images } = this.pendingInputQueue.shift()!;
        console.log(`[sdk-process] Sending queued input${images ? ` with ${images.length} image(s)` : ""} (remaining: ${this.pendingInputQueue.length})`);
        this.setStatus("running");
        yield this.buildUserMessage(text, images);
        continue;
      }
      const msg = await new Promise<SDKUserMsg>((resolve) => {
        this.userMessageResolve = resolve;
        this.settleReadyWaiters();
      });
      if (this.stopped) break;
      yield msg;
    }
  }

  private async resolveAuthClassification(
    queryInstance: Query | null | undefined,
    generation: number,
  ): Promise<void> {
    if (!queryInstance) return;
    const initializationResult = (
      queryInstance as Partial<Pick<Query, "initializationResult">>
    ).initializationResult;
    if (typeof initializationResult !== "function") return;

    this.authResolutionPending = true;
    const initializationPromise = Promise.resolve().then(() =>
      initializationResult.call(queryInstance),
    );
    const settlement = (async () => {
      try {
        const initialization = await initializationPromise;
        if (generation !== this.authGeneration) return;
        this.authResolutionPending = false;
        this.applyAuthSource(
          initialization.account?.apiKeySource,
          generation,
        );
      } catch (error) {
        if (generation !== this.authGeneration) return;
        this.authResolutionPending = false;
        console.warn(
          `[sdk-process] Could not resolve Claude auth source: ${error instanceof Error ? error.message : String(error)}`,
        );
      }
    })();

    let timeoutId: ReturnType<typeof setTimeout> | undefined;
    try {
      const timeout = new Promise<false>((resolve) => {
        timeoutId = setTimeout(
          () => resolve(false),
          CLAUDE_AUTH_RESOLUTION_TIMEOUT_MS,
        );
      });
      const settledBeforeTimeout = await Promise.race([
        settlement.then(() => true as const),
        timeout,
      ]);
      if (!settledBeforeTimeout && generation === this.authGeneration) {
        console.warn("[sdk-process] Timed out resolving Claude auth source");
      }
    } finally {
      if (timeoutId) clearTimeout(timeoutId);
    }
  }

  private applyAuthSource(source: unknown, generation: number): boolean {
    if (generation !== this.authGeneration) return true;
    if (source === "oauth") {
      this.authClassification = "subscription";
    } else if (
      typeof source === "string" &&
      this.authClassification === "unknown"
    ) {
      this.authClassification = "api_key";
    }

    if (
      this.authClassification === "subscription" &&
      !isClaudeOAuthOptInEnabled()
    ) {
      console.log("[sdk-process] OAuth auth source requires explicit opt-in");
      this.emitMessage({
        type: "error",
        message: CLAUDE_OAUTH_OPT_IN_MESSAGE,
        errorCode: CLAUDE_OAUTH_OPT_IN_ERROR_CODE,
      });
      this.stop();
      this.emit("exit", 1);
      return false;
    }
    return true;
  }

  private async processMessages(
    authGeneration: number,
    authResolution: Promise<void>,
  ): Promise<void> {
    if (!this.queryInstance) return;

    for await (const message of this.queryInstance) {
      if (this.stopped || authGeneration !== this.authGeneration) break;

      if (
        message.type === "system" &&
        "subtype" in message &&
        (message as Record<string, unknown>).subtype === "init" &&
        !this.applyAuthSource(
          (message as Record<string, unknown>).apiKeySource,
          authGeneration,
        )
      ) {
        return;
      }

      this.recordCompletedToolUses(message);
      this.updateLiveActivityFromSdkMessage(message);
      if (
        message.type === "system" &&
        (message as Record<string, unknown>).subtype === "background_tasks_changed"
      ) {
        this.setBackgroundTasks(
          this.mergeTaskProgressIntoBackgroundTasks(
            backgroundTasksFromSdk((message as Record<string, unknown>).tasks),
          ),
        );
        continue;
      }
      const parentToolUseId = sdkParentToolUseId(message);
      if (parentToolUseId !== null) {
        // Subagent frames never drive the main turn state. Background agents
        // keep streaming after the main turn's result; treating those frames
        // as main activity marks an idle session as running, so new input is
        // queued behind an interrupt that has no turn to end.
        if (this.isForegroundSubagent(parentToolUseId)) {
          for (const subagentMsg of sdkMessageToServerMessages(message)) {
            this.emitMessage(subagentMsg);
          }
        }
        continue;
      }

      this.flushPendingCompaction(message);

      if (message.type === "user") {
        const localCmd = extractLocalCommandParts(message);
        if (localCmd.isRecapCommand) {
          this.pendingRecapCommand = true;
        }
        if (localCmd.stdout !== undefined) {
          const rawStdout = localCmd.stdout;
          const looksLikeRecap = /^(?:\x1b\[[0-9;]*m)*\s*(?:session\s+)?recap:/i.test(
            rawStdout,
          );
          if (this.pendingRecapCommand || looksLikeRecap) {
            this.pendingRecapCommand = false;
            const cleaned = stripRecapPrefix(rawStdout);
            if (cleaned) {
              this.emitMessage({
                type: "session_recap",
                content: cleaned,
                source: "recap_command",
                timestamp: new Date().toISOString(),
              });
            }
          }
        }
      }

      if (message.type === "rate_limit_event") {
        const info = message.rate_limit_info;
        if (isHardClaudeUsageRejection(info)) {
          this.usageLimitResetAt = futureResetAt(info.resetsAt) ?? futureResetAt(info.overageResetsAt);
          this.emit("usage_limit", this.usageLimitResetAt);
        } else {
          // Allowed again, or extra usage pays: a stored plan reset is stale.
          this.usageLimitResetAt = undefined;
        }
      }
      if (
        message.type === "assistant"
        && message.error === "rate_limit"
        // API keys have no plan window; their 429s are retried per send.
        && this.authClassification !== "api_key"
      ) {
        // Install the wait synchronously, before result/input_ready can drain it.
        this.emit("usage_limit");
        const query = this.queryInstance;
        if (!this.usageLimitResetAt || this.usageLimitResetAt <= Date.now()) {
          void this.readUsageLimitResetAt().then((reset) => {
            if (reset && !this.stopped && this.queryInstance === query) this.emit("usage_limit", reset);
          }).catch(() => { /* Unknown reset: keep the queue until usage can be read. */ });
        }
      }

      // A main-thread fallback starts a new attempt with its own outcome.
      if (message.type === "system" && message.subtype === "model_refusal_fallback" &&
          message.direction === "retry" && message.scope !== "local" && isRefusal(this.pendingAssistantError)) {
        this.pendingAssistantError = null;
      }

      // Convert SDK message to ServerMessages
      const convertedMsgs = sdkMessageToServerMessages(message);
      if (message.type === "result" && convertedMsgs.length === 0 && this.pendingAssistantError) {
        // An error result with only internal diagnostics, after a typed
        // assistant error: the turn still needs one failed result to end it
        // (app, push, auto-rename). The typed error supplies its text below.
        const raw = message as Record<string, unknown>;
        convertedMsgs.push({
          type: "result",
          subtype: "error",
          error: "Unknown error",
          cost: raw.total_cost_usd as number,
          duration: raw.duration_ms as number,
          sessionId: message.session_id,
          stopReason: raw.stop_reason as string | undefined,
          ...extractTokenUsage(raw.usage),
        });
      }
      if (message.type === "assistant" && this.pendingAssistantError === null) {
        this.pendingAssistantError = claudeAssistantErrorMessage(message);
      }
      if (message.type === "result") {
        this.recordUsage(message as unknown as Record<string, unknown>);
      }
      for (const rawServerMsg of convertedMsgs) {
        let serverMsg: ServerMessage | null = rawServerMsg;
        if (serverMsg.type === "context_compaction") {
          // Held until the following summary frame so it is emitted once.
          this.pendingCompaction = serverMsg;
          continue;
        }
        if (serverMsg.type === "result") {
          if (this.authClassification !== "subscription") {
            await authResolution;
          }
          if (this.stopped || authGeneration !== this.authGeneration) return;
          this.publishUsage(serverMsg.cost);
          serverMsg = this.withPerTurnCost(serverMsg);
          if (
            this.authClassification !== "api_key" ||
            this.authResolutionPending
          ) {
            const { cost: _estimatedApiCost, ...withoutCost } = serverMsg;
            serverMsg = withoutCost as ServerMessage;
          }
          if (this.toolCallsSinceLastResult > 0 || this.fileEditsSinceLastResult > 0) {
            serverMsg = {
              ...serverMsg,
              ...(this.toolCallsSinceLastResult > 0
                ? { toolCalls: this.toolCallsSinceLastResult }
                : {}),
              ...(this.fileEditsSinceLastResult > 0
                ? { fileEdits: this.fileEditsSinceLastResult }
                : {}),
            };
          }
          this.toolCallsSinceLastResult = 0;
          this.fileEditsSinceLastResult = 0;
        }

        if (serverMsg.type === "result" && serverMsg.subtype === "success" && isRefusal(this.pendingAssistantError)) {
          // Claude Code tried again and got an answer.
          this.pendingAssistantError = null;
        }
        if (message.type === "result" && this.pendingAssistantError) {
          const result = message as Record<string, unknown>;
          const hasRealResultError =
            serverMsg.type === "result" &&
            serverMsg.subtype === "error" &&
            Array.isArray(result.errors) &&
            result.errors.some(
              (error) =>
                typeof error === "string" &&
                !isInternalClaudeResultError(error),
            );
          if (!hasRealResultError || isRefusal(this.pendingAssistantError)) {
            const typedError = this.pendingAssistantError;
            this.flushPendingAssistantError();
            if (serverMsg.type === "result" && serverMsg.subtype === "error") {
              // The typed error line explains the failure; keep the result
              // as the turn's end marker with the same text.
              serverMsg = {
                ...serverMsg,
                error: typedError.type === "error" ? typedError.message : serverMsg.error,
              };
            }
          } else {
            this.pendingAssistantError = null;
          }
        }
        if (serverMsg) {
          this.emitMessage(serverMsg);
        }
      }
      // Extract session ID and model from system/init
      if (message.type === "system" && "subtype" in message && (message as Record<string, unknown>).subtype === "init") {
        if (this.initTimeoutId) {
          clearTimeout(this.initTimeoutId);
          this.initTimeoutId = null;
        }
        this._sessionId = message.session_id;
        const initModel = (message as Record<string, unknown>).model;
        if (typeof initModel === "string" && initModel) {
          this._model = initModel;
        }
        // The CLI emits init at the start of every turn in streaming-input
        // mode. Only the first one ends startup; later ones arrive after a
        // user message was sent, so the turn is already running.
        if (this._status === "starting") this.setStatus("idle");
      }

      // Detect permission mode changes from SDK status messages (SSOT).
      // When the CLI internally transitions (e.g. "Always allow" edits →
      // default → acceptEdits), the SDK emits a status message with the new
      // permissionMode.  Propagate the change to connected clients.
      if (message.type === "system" && "subtype" in message) {
        const sys = message as Record<string, unknown>;
        if (sys.subtype === "status" && typeof sys.permissionMode === "string") {
          const newMode = sys.permissionMode as PermissionMode;
          if (newMode !== this._permissionMode) {
            console.log(`[sdk-process] Permission mode changed: ${this._permissionMode} → ${newMode}`);
            this.assignPermissionMode(newMode);
            this.emitMessage({
              type: "system",
              subtype: "set_permission_mode",
              permissionMode: newMode,
              sessionId: this._sessionId ?? undefined,
            });
          }
        }
      }

      // Update status from message type
      this.updateStatusFromMessage(message);
    }

    this.flushPendingCompaction();
    await authResolution;
    if (this.stopped || authGeneration !== this.authGeneration) return;

    this.flushPendingAssistantError();

    // Query finished — CLI has completed shutdown including file writes.
    // Treat natural completion as the end of this auth generation so an
    // initializationResult that settles after the timeout cannot emit a
    // second, contradictory terminal event for an already-finished query.
    this.authGeneration += 1;
    this.authResolutionPending = false;
    this.authResolution = Promise.resolve();
    this.queryInstance = null;
    // Nothing of the finished query can be answered or delivered any more.
    // A request left behind is never settled, and a leftover resolver would
    // feed the next start()'s first input to this dead stream.
    this.denyAllPendingPermissions("Session ended");
    this.pendingInputQueue = [];
    this.pendingSteerQueue = [];
    this.userMessageResolve = null;

    // Emit session_end before exit so listeners can re-persist metadata
    // (e.g. customTitle) that the CLI may have overwritten during shutdown.
    this.emitSessionEnd();

    // The CLI's background tasks end with its process.
    this.taskProgressById.clear();
    this.resetLiveActivity(true);
    this.setBackgroundTasks([]);
    this.setStatus("idle");
    this.emit("exit", 0);
  }

  private flushPendingAssistantError(): boolean {
    if (!this.pendingAssistantError) return false;
    const message = this.pendingAssistantError;
    this.pendingAssistantError = null;
    this.emitMessage(message);
    return true;
  }

  /**
   * Core permission handler: called by SDK before each tool execution.
   * Returns a Promise that resolves when the user approves/rejects.
   */
  private async handleCanUseTool(
    toolName: string,
    input: Record<string, unknown>,
    options: {
      signal: AbortSignal;
      suggestions?: PermissionUpdate[];
      suppressAlwaysAllowRule?: boolean;
      autoModeUnchecked?: boolean;
      toolUseID: string;
    },
  ): Promise<PermissionResult> {
    // The CLI does all rule matching (permission mode, settings rules and
    // session rules added through "always allow"); anything reaching this
    // callback is a prompt the user must see.
    return this.waitForPermission(
      options.toolUseID,
      toolName,
      input,
      options.signal,
      toolName === "AskUserQuestion" ? undefined : alwaysUpdatesFor(toolName, options),
    );
  }

  private waitForPermission(
    toolUseId: string,
    toolName: string,
    input: Record<string, unknown>,
    signal: AbortSignal,
    alwaysUpdates?: PermissionUpdate[],
  ): Promise<PermissionResult> {
    // Already cancelled: answer without announcing a request nobody can act on.
    if (signal.aborted) {
      return Promise.resolve({
        behavior: "deny",
        message: "Permission request aborted",
      });
    }
    return new Promise<PermissionResult>((resolve) => {
      const pending: PendingPermission = {
        resolve,
        toolName,
        input,
        ...(alwaysUpdates ? { alwaysUpdates } : {}),
        announcingRequest: true,
      };
      this.pendingPermissions.set(toolUseId, pending);
      this.setStatus("waiting_approval");

      // Publish only after listeners can observe the pending request.
      this.emitMessage({
        type: "permission_request",
        toolUseId,
        toolName,
        input: presentedPermissionInput(pending),
      });
      pending.announcingRequest = false;
      for (const event of pending.resolutionEventsPending ?? []) {
        this.emitMessage(event);
      }

      // The SDK withdrew the request. Settle it the same way as a user
      // decision so the status and the client's card follow.
      signal.addEventListener("abort", () => {
        this.resolvePendingPermission(toolUseId, pending, {
          behavior: "deny",
          message: "Permission request timed out",
        });
      }, { once: true });
    });
  }

  /**
   * Settle every outstanding canUseTool promise with a deny and forget it.
   * The SDK awaits these promises without racing an abort, so dropping them
   * would leak the request. Emits no messages or status changes: result,
   * stop and restart move the session to idle or starting, which clears the
   * requests on clients, and interrupt() reports them itself.
   */
  private denyAllPendingPermissions(message: string): void {
    if (this.pendingPermissions.size === 0) return;
    const pending = [...this.pendingPermissions.values()];
    this.pendingPermissions.clear();
    for (const entry of pending) {
      entry.resolve({ behavior: "deny", message });
    }
  }

  private resolvePendingPermission(
    toolUseId: string,
    pending: PendingPermission,
    result: PermissionResult,
    answerEvent?: ServerMessage,
  ): void {
    if (this.pendingPermissions.get(toolUseId) !== pending) return;

    this.pendingPermissions.delete(toolUseId);
    pending.resolve(result);
    if (this.pendingPermissions.size === 0) {
      this.setStatus("running");
    }
    const events: ServerMessage[] = [
      { type: "permission_resolved", toolUseId },
      ...(answerEvent ? [answerEvent] : []),
    ];
    // Synchronous request listeners can answer before later listeners receive
    // the request. Keep both resolution and transcript events behind it.
    if (pending.announcingRequest) {
      pending.resolutionEventsPending = events;
    } else {
      for (const event of events) this.emitMessage(event);
    }
  }

  /**
   * total_cost_usd is a running total for the query() call, while clients
   * show and sum cost per result. Report the spend since the previous result;
   * a smaller total means the CLI reset it (e.g. /clear).
   */
  /**
   * Read the resumed session's starting total so the first result reports
   * only its own spend. Uses the SDK's experimental usage call, which answers
   * before the first turn.
   */
  private seedCostBaseline(query: Query): void {
    const read = query.usage_EXPERIMENTAL_MAY_CHANGE_DO_NOT_RELY_ON_THIS_API_YET;
    if (typeof read !== "function") return;
    Promise.resolve()
      .then(() => read.call(query, { skipBehaviors: true }))
      .then((usage) => {
        if (this.queryInstance !== query || !this.costBaselinePending) return;
        const total = usage?.session?.total_cost_usd;
        this.recordedUsage ??= usageTotals(usage?.session?.model_usage, total);
        if (typeof total !== "number" || !Number.isFinite(total) || total < 0) return;
        this.lastCumulativeCostUsd = total > 0 ? total : null;
        this.costBaselinePending = false;
        this.publishUsage(total);
      })
      .catch((err) => {
        console.log(`[sdk-process] Resume cost baseline unavailable: ${err instanceof Error ? err.message : String(err)}`);
      });
  }

  /**
   * Context window and total cost for the bar above the chat. The SDK answers
   * from the last response, without a request to the model.
   */
  private publishUsage(totalCostUsd: number | undefined): void {
    const query = this.queryInstance;
    const generation = ++this.usageGeneration;
    // Some error results carry no cost; the total has not changed then.
    if (typeof totalCostUsd === "number" && Number.isFinite(totalCostUsd) && totalCostUsd > 0) {
      this.totalCostUsd = totalCostUsd;
    }
    const read = query?.getContextUsage;
    void Promise.resolve()
      .then(() => (typeof read === "function" ? read.call(query, { detail: "summary" }) : undefined))
      .catch(() => undefined)
      .then((context) => {
        // Also when a later result has asked again.
        if (this.stopped || generation !== this.usageGeneration || this.queryInstance !== query) return;
        const used = context?.totalTokens;
        const size = context?.rawMaxTokens;
        if (typeof used === "number" && typeof size === "number" && used > 0 && size > 0) {
          this.contextUsage = { used, size };
        }
        const usd = this.totalCostUsd;
        if (usd === undefined && !this.contextUsage) return;
        this.emitMessage({
          type: "session_usage",
          ...(this.contextUsage ? { contextUsage: this.contextUsage } : {}),
          ...(usd !== undefined
            ? { cost: { usd, estimated: this.authClassification !== "api_key" } }
            : {}),
        });
      });
  }

  /** The totals of a result are for the whole session; record what is new. */
  private recordUsage(result: Record<string, unknown>): void {
    const total = usageTotals(result.modelUsage, result.total_cost_usd);
    // A crash can report zeros.
    if (!total || allTokens(total) === 0) return;
    const before = this.recordedUsage;
    this.recordedUsage = total;
    if (!before) return;
    // Less than before: /clear started the totals again.
    const from = allTokens(total) < allTokens(before) ? NO_USAGE : before;
    this.emit("token_usage", {
      ...addedUsage(total, from),
      models: [...total.models]
        .map(([name, now]) => ({ model: now.model, ...addedUsage(now, from.models.get(name) ?? NO_USAGE) }))
        .filter((used) => used.usd || used.inputTokens + used.cachedInputTokens + used.outputTokens > 0),
    });
  }

  private withPerTurnCost<T extends Extract<ServerMessage, { type: "result" }>>(
    msg: T,
  ): T {
    if (typeof msg.cost !== "number") return msg;
    const cumulative = msg.cost;
    if (!Number.isFinite(cumulative) || cumulative <= 0) return msg;
    if (this.costBaselinePending) {
      // The starting total is unknown: this total includes earlier turns,
      // so report no cost for this result and measure from here on.
      this.costBaselinePending = false;
      this.lastCumulativeCostUsd = cumulative;
      const { cost: _total, ...withoutCost } = msg;
      return withoutCost as T;
    }
    const previous = this.lastCumulativeCostUsd;
    this.lastCumulativeCostUsd = cumulative;
    const perTurn =
      previous !== null && cumulative >= previous
        ? cumulative - previous
        : cumulative;
    return { ...msg, cost: Math.round(perTurn * 1e6) / 1e6 };
  }

  private mergeTaskProgressIntoBackgroundTasks(
    tasks: BackgroundTaskInfo[],
  ): BackgroundTaskInfo[] {
    if (tasks.length === 0) return tasks;
    const activeIds = new Set(tasks.map((t) => t.taskId));
    for (const key of this.taskProgressById.keys()) {
      if (!activeIds.has(key)) this.taskProgressById.delete(key);
    }
    return tasks.map((task) => {
      const progress = this.taskProgressById.get(task.taskId);
      if (!progress) return task;
      return {
        ...task,
        ...(progress.summary ? { summary: progress.summary } : {}),
        ...(progress.lastToolName ? { lastToolName: progress.lastToolName } : {}),
      };
    });
  }

  private resetLiveActivity(emitClear: boolean): void {
    this.taskSummaryDetail = null;
    this.streamingToolBlock = null;
    this.activeToolProgress = null;
    this.foregroundTaskSummary = null;
    this.thinkingTokensEstimate = null;
    this.isRequestingModel = false;
    if (emitClear) {
      this.publishLiveActivity();
    } else {
      this.lastEmittedActivityJson = "null";
    }
  }

  private buildLiveActivityState(): AgentActivityState | null {
    if (this.streamingToolBlock) {
      const hint = extractStreamingToolHint(
        this.streamingToolBlock.inputJsonBuffer,
      );
      return {
        toolName: this.streamingToolBlock.name,
        toolUseId: this.streamingToolBlock.id,
        preparingTool: true,
        ...(hint ? { toolHint: hint } : {}),
        ...(this.taskSummaryDetail ? { summary: this.taskSummaryDetail } : {}),
      };
    }
    if (this.foregroundTaskSummary) {
      const text =
        this.foregroundTaskSummary.summary ??
        this.foregroundTaskSummary.description;
      if (text || this.foregroundTaskSummary.lastToolName) {
        return {
          ...(text ? { summary: text } : {}),
          ...(this.foregroundTaskSummary.lastToolName
            ? { toolName: this.foregroundTaskSummary.lastToolName }
            : {}),
          ...(this.activeToolProgress?.elapsedSeconds
            ? { elapsedSeconds: this.activeToolProgress.elapsedSeconds }
            : {}),
        };
      }
    }
    if (this.activeToolProgress) {
      return {
        toolName: this.activeToolProgress.toolName,
        toolUseId: this.activeToolProgress.toolUseId,
        ...(this.activeToolProgress.elapsedSeconds >= 1
          ? { elapsedSeconds: this.activeToolProgress.elapsedSeconds }
          : {}),
        ...(this.taskSummaryDetail ? { summary: this.taskSummaryDetail } : {}),
      };
    }
    if (
      this.thinkingTokensEstimate !== null &&
      this.thinkingTokensEstimate > 0
    ) {
      return {
        thinkingTokens: this.thinkingTokensEstimate,
        ...(this.taskSummaryDetail ? { summary: this.taskSummaryDetail } : {}),
      };
    }
    if (this.taskSummaryDetail) {
      return { summary: this.taskSummaryDetail };
    }
    if (this.isRequestingModel) {
      return { phase: "requesting" };
    }
    return null;
  }

  private publishLiveActivity(): void {
    const activity = this.buildLiveActivityState();
    const serialized = JSON.stringify(activity);
    if (serialized === this.lastEmittedActivityJson) return;
    this.lastEmittedActivityJson = serialized;
    this.emitMessage({ type: "agent_activity", activity });
  }

  private updateLiveActivityFromSdkMessage(msg: SDKMessage): void {
    const parentId = sdkParentToolUseId(msg);
    if (parentId !== null && !this.isForegroundSubagent(parentId)) {
      return;
    }

    switch (msg.type) {
      case "system": {
        const sys = msg as Record<string, unknown>;
        if (sys.subtype === "task_summary") {
          const detail =
            typeof sys.detail === "string" && sys.detail.trim()
              ? sys.detail.trim()
              : null;
          this.taskSummaryDetail = detail;
          this.publishLiveActivity();
          return;
        }
        if (sys.subtype === "thinking_tokens") {
          const estimated = toFiniteNumber(sys.estimated_tokens);
          if (estimated !== undefined && estimated > 0) {
            this.isRequestingModel = false;
            // Quantize to 50-token steps to keep live frames compact.
            this.thinkingTokensEstimate = Math.max(
              50,
              Math.round(estimated / 50) * 50,
            );
            this.publishLiveActivity();
          }
          return;
        }
        if (sys.subtype === "status") {
          if (sys.status === "requesting") {
            this.isRequestingModel = true;
            this.publishLiveActivity();
          } else if (sys.status === "compacting" || sys.status === null) {
            this.isRequestingModel = false;
            this.publishLiveActivity();
          }
          return;
        }
        if (sys.subtype === "task_progress") {
          const taskId =
            typeof sys.task_id === "string" ? sys.task_id : undefined;
          const toolUseId =
            typeof sys.tool_use_id === "string" ? sys.tool_use_id : undefined;
          const summary =
            typeof sys.summary === "string" && sys.summary.trim()
              ? sys.summary.trim()
              : undefined;
          const description =
            typeof sys.description === "string" && sys.description.trim()
              ? sys.description.trim()
              : undefined;
          const lastToolName =
            typeof sys.last_tool_name === "string" && sys.last_tool_name.trim()
              ? sys.last_tool_name.trim()
              : undefined;
          if (taskId) {
            this.taskProgressById.set(taskId, { summary, lastToolName });
            if (this._backgroundTasks.some((t) => t.taskId === taskId)) {
              this.setBackgroundTasks(
                this.mergeTaskProgressIntoBackgroundTasks(
                  this._backgroundTasks,
                ),
              );
            }
          }
          const isBackgroundTask =
            taskId !== undefined &&
            this._backgroundTasks.some((t) => t.taskId === taskId);
          if (
            !isBackgroundTask &&
            (!toolUseId || !this.completedToolUseIds.has(toolUseId))
          ) {
            this.foregroundTaskSummary = {
              toolUseId,
              summary,
              description,
              lastToolName,
            };
            this.publishLiveActivity();
          }
          return;
        }
        if (sys.subtype === "task_notification") {
          const taskId =
            typeof sys.task_id === "string" ? sys.task_id : undefined;
          const toolUseId =
            typeof sys.tool_use_id === "string" ? sys.tool_use_id : undefined;
          if (taskId) this.taskProgressById.delete(taskId);
          if (
            this.foregroundTaskSummary &&
            toolUseId &&
            this.foregroundTaskSummary.toolUseId === toolUseId
          ) {
            this.foregroundTaskSummary = null;
            this.publishLiveActivity();
          }
          return;
        }
        return;
      }

      case "tool_progress": {
        const tp = msg as Record<string, unknown>;
        const toolUseId =
          typeof tp.tool_use_id === "string" ? tp.tool_use_id : "";
        const toolName =
          typeof tp.tool_name === "string" ? tp.tool_name : "";
        const elapsed = toFiniteNumber(tp.elapsed_time_seconds) ?? 0;
        if (toolUseId && toolName && !this.completedToolUseIds.has(toolUseId)) {
          const parentTool =
            typeof tp.parent_tool_use_id === "string" && tp.parent_tool_use_id
              ? tp.parent_tool_use_id
              : null;
          if (parentTool && !this.isForegroundSubagent(parentTool)) {
            return;
          }
          this.isRequestingModel = false;
          this.streamingToolBlock = null;
          this.thinkingTokensEstimate = null;
          this.activeToolProgress = {
            toolUseId,
            toolName,
            elapsedSeconds: Math.max(0, Math.floor(elapsed)),
          };
          this.publishLiveActivity();
        }
        return;
      }

      case "stream_event": {
        // Subagent stream events should not overwrite main-thread streaming tool state
        // unless no foreground task summary is active.
        if (parentId !== null) return;
        const stream = msg as unknown as { event?: Record<string, unknown> };
        const event = stream.event;
        if (!event || typeof event !== "object") return;
        this.isRequestingModel = false;
        if (event.type === "content_block_start") {
          const block = event.content_block as
            | Record<string, unknown>
            | undefined;
          const blockType = typeof block?.type === "string" ? block.type : "";
          if (blockType === "tool_use" || blockType === "server_tool_use") {
            const id = typeof block?.id === "string" ? block.id : "";
            const rawName = typeof block?.name === "string" ? block.name : "";
            const name =
              blockType === "server_tool_use" && rawName === "web_search"
                ? "WebSearch"
                : rawName;
            if (name) {
              this.thinkingTokensEstimate = null;
              this.streamingToolBlock = { id, name, inputJsonBuffer: "" };
              this.publishLiveActivity();
            }
          } else if (blockType === "text" || blockType === "thinking") {
            if (blockType === "text") {
              this.thinkingTokensEstimate = null;
              this.publishLiveActivity();
            }
          }
          return;
        }
        if (event.type === "content_block_delta") {
          const delta = event.delta as Record<string, unknown> | undefined;
          if (!delta) return;
          if (delta.type === "thinking_delta" && delta.thinking) {
            if (this.thinkingTokensEstimate !== null) {
              this.thinkingTokensEstimate = null;
              this.publishLiveActivity();
            }
            return;
          }
          if (delta.type === "text_delta" && delta.text) {
            if (this.thinkingTokensEstimate !== null) {
              this.thinkingTokensEstimate = null;
              this.publishLiveActivity();
            }
            return;
          }
          if (
            delta.type === "input_json_delta" &&
            typeof delta.partial_json === "string" &&
            this.streamingToolBlock &&
            this.streamingToolBlock.inputJsonBuffer.length < 1024
          ) {
            this.streamingToolBlock.inputJsonBuffer += delta.partial_json.slice(
              0,
              1024 - this.streamingToolBlock.inputJsonBuffer.length,
            );
            this.publishLiveActivity();
          }
          return;
        }
        if (event.type === "content_block_stop") {
          if (this.streamingToolBlock) {
            this.streamingToolBlock = null;
            this.publishLiveActivity();
          }
        }
        return;
      }

      case "assistant": {
        this.isRequestingModel = false;
        this.thinkingTokensEstimate = null;
        if (parentId === null && this.streamingToolBlock) {
          this.streamingToolBlock = null;
        }
        this.publishLiveActivity();
        return;
      }

      case "user": {
        if (
          this.activeToolProgress &&
          this.completedToolUseIds.has(this.activeToolProgress.toolUseId)
        ) {
          this.activeToolProgress = null;
        }
        if (
          this.foregroundTaskSummary?.toolUseId &&
          this.completedToolUseIds.has(this.foregroundTaskSummary.toolUseId)
        ) {
          this.foregroundTaskSummary = null;
        }
        this.publishLiveActivity();
        return;
      }

      case "result": {
        this.resetLiveActivity(true);
        return;
      }

      default:
        return;
    }
  }

  private setBackgroundTasks(tasks: BackgroundTaskInfo[]): void {
    if (JSON.stringify(tasks) === JSON.stringify(this._backgroundTasks)) return;
    this._backgroundTasks = tasks;
    this.emitMessage({ type: "background_tasks", tasks });
  }

  private recordCompletedToolUses(msg: SDKMessage): void {
    if (msg.type !== "user") return;
    const content = (msg as { message?: { content?: unknown } }).message?.content;
    if (!Array.isArray(content)) return;
    for (const block of content) {
      if (!block || typeof block !== "object") continue;
      const candidate = block as Record<string, unknown>;
      if (
        candidate.type === "tool_result" &&
        typeof candidate.tool_use_id === "string"
      ) {
        this.completedToolUseIds.add(candidate.tool_use_id);
      }
    }
  }

  /**
   * A subagent is foreground while the main turn is active and its Agent/Task
   * call has not returned yet. Backgrounded agents return a placeholder
   * tool_result immediately and report completion via task_notification.
   */
  private isForegroundSubagent(parentToolUseId: string): boolean {
    if (this.completedToolUseIds.has(parentToolUseId)) return false;
    return (
      this._status === "running" ||
      this._status === "waiting_approval" ||
      this._status === "compacting"
    );
  }

  private updateStatusFromMessage(msg: SDKMessage): void {
    switch (msg.type) {
      case "system": {
        const system = msg as Record<string, unknown>;
        // Like assistant and user frames, a status frame must not take the
        // session out of waiting_approval: clients drop a request they are
        // not told is still waiting.
        if (system.subtype === "status" && this.pendingPermissions.size === 0) {
          if (system.status === "compacting") {
            this.setStatus("compacting");
          } else if (system.status === "requesting") {
            this.setStatus("running");
          } else if (system.status === null && this._status === "compacting") {
            this.setStatus("running");
          }
        }
        break;
      }
      case "assistant":
        if (this.pendingPermissions.size === 0) {
          this.setStatus("running");
        }
        break;
      case "user":
        if (isClaudeLocalCommandFrame(msg)) break;
        if (this.pendingPermissions.size === 0) {
          this.setStatus("running");
        }
        break;
      case "result":
        this.denyAllPendingPermissions("Turn ended before a response");
        this.setStatus("idle");
        this.deliverQueuedInputIfWaiting();
        if (!this.stopped && this.queryInstance && !this.isTurnActive) {
          this.emit("input_ready");
        }
        break;
    }
  }

  private buildUserMessage(
    text: string,
    images?: Array<{ base64: string; mimeType: string }>,
  ): SDKUserMsg {
    const content: SDKUserMsg["message"]["content"] = [];
    if (images) {
      for (const image of images) {
        content.push({
          type: "image",
          source: {
            type: "base64",
            media_type: image.mimeType as ImageMediaType,
            data: image.base64,
          },
        });
      }
    }
    // The API refuses an empty text.
    if (text.trim() || content.length === 0) content.push({ type: "text", text });
    return {
      type: "user",
      session_id: this._sessionId ?? "",
      message: { role: "user", content },
      parent_tool_use_id: null,
    };
  }

  private deliverQueuedInputIfWaiting(): void {
    const resolve = this.userMessageResolve;
    const queued = this.pendingInputQueue[0];
    if (!resolve || !queued) return;

    this.userMessageResolve = null;
    this.pendingInputQueue.shift();
    this.resolveUserMessage(resolve, queued.text, queued.images);
  }

  private resolveUserMessage(
    resolve: (message: SDKUserMsg) => void,
    text: string,
    images?: Array<{ base64: string; mimeType: string }>,
  ): void {
    if (/^\/recap(?:\s|$)/i.test(text.trim())) {
      this.pendingRecapCommand = true;
    }
    this.setStatus("running");
    resolve(this.buildUserMessage(text, images));
  }

  private handlePostToolUseHook(input: unknown): void {
    if (!input || typeof input !== "object" || Array.isArray(input)) {
      return;
    }
    const hookInput = input as Record<string, unknown>;
    const toolName = hookInput.tool_name;
    if (typeof toolName !== "string" || toolName.length === 0) {
      return;
    }
    this.toolCallsSinceLastResult += 1;
    if (isFileEditToolName(toolName)) {
      this.fileEditsSinceLastResult += 1;
    }
  }

  private setStatus(status: ProcessStatus): void {
    if (this._status !== status) {
      this._status = status;
      this.emit("status", status);
      this.emitMessage({ type: "status", status });
    }
  }

  /** Emit session_end at most once per session lifecycle. */
  private emitSessionEnd(): void {
    this.settleReadyWaiters(
      new Error("Claude session stopped before it was ready"),
    );
    if (this.sessionEndEmitted) return;
    this.sessionEndEmitted = true;
    this.emit("session_end");
  }

  /**
   * Emits a held compaction boundary. Claude follows `compact_boundary` with
   * a synthetic user frame whose string content is the summary prompt; that
   * frame supplies [ContextCompactionMessage.summary].
   */
  private flushPendingCompaction(next?: SDKMessage): void {
    const pending = this.pendingCompaction;
    if (!pending) return;
    this.pendingCompaction = null;
    const summary = next ? claudeCompactSummaryFromSdkMessage(next) : undefined;
    this.emitMessage(summary ? { ...pending, summary } : pending);
  }

  private emitMessage(msg: ServerMessage): void {
    this.emit("message", msg);
  }
}
