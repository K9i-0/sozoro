import { z } from "zod";
import type { Provider } from "../parser.js";

const id = z.string().min(1).max(128);
const botId = z.uuid();
/** What a bot itself runs on. */
const provider = z.enum(["antigravity", "codex", "copilot"]);
/** What a bot can start, resume and message. */
const workerProvider = z.enum(["antigravity", "codex", "claude", "copilot"]);
/** Registering a new CLI does not authorize it to run as a worker. */
export type WorkerProvider = z.infer<typeof workerProvider>;
export const WORKER_PROVIDERS: readonly WorkerProvider[] = workerProvider.options;
export function isWorkerProvider(value: unknown): value is WorkerProvider {
  return workerProvider.options.some((provider) => provider === value);
}
const maxFileBytes = 20 * 1024 * 1024;
const encodedFile = z.string().min(4).max(Math.ceil(maxFileBytes / 3) * 4).refine(value =>
  value.length % 4 === 0 && !/[^A-Za-z0-9+/]/.test(value.replace(/={1,2}$/, "")) &&
  Buffer.byteLength(value, "base64") <= maxFileBytes);
const images = z.array(z.strictObject({
  base64: encodedFile, mimeType: z.enum(["image/png", "image/jpeg", "image/webp", "image/gif"]),
})).min(1).max(5).refine(files =>
  files.reduce((sum, file) => sum + Buffer.byteLength(file.base64, "base64"), 0) <= 25 * 1024 * 1024);
const attachments = z.array(z.strictObject({
  base64: encodedFile, mimeType: z.string().max(128), name: z.string().max(512),
})).min(1).max(5);
export interface BotFiles {
  images?: z.infer<typeof images>;
  attachments?: z.infer<typeof attachments>;
}
const prompt = z.string().trim().min(1).max(12_000);
const version = z.number().int().positive();
const botPermissionMode = z.enum(["", "autoReview", "fullAccess", "auto", "bypassPermissions"]);
const codexWorkerPermissionMode = z.enum(["", "default", "autoReview", "fullAccess"]);
const antigravityWorkerPermissionMode = z.enum(["", "default", "acceptEdits", "auto", "bypassPermissions"]);
const codexWorkerSettings = z.strictObject({
  model: z.string().trim().max(160).optional(),
  effort: z.string().trim().max(64).optional(),
  permissionMode: codexWorkerPermissionMode.optional(),
});
const antigravityWorkerSettings = z.strictObject({
  model: z.string().trim().max(160).optional(),
  effort: z.string().trim().max(64).optional(),
  permissionMode: antigravityWorkerPermissionMode.optional(),
});
const claudeWorkerPermissionMode = z.enum(["", "default", "acceptEdits", "auto", "bypassPermissions"]);
const claudeWorkerSettings = z.strictObject({
  model: z.string().trim().max(160).optional(),
  effort: z.string().trim().max(64).optional(),
  permissionMode: claudeWorkerPermissionMode.optional(),
});
// Copilot has no mode that accepts edits only.
const copilotWorkerPermissionMode = z.enum(["", "default", "auto", "bypassPermissions"]);
export const copilotWorkerSettings = z.strictObject({
  model: z.string().trim().max(160).optional(),
  effort: z.string().trim().max(64).optional(),
  permissionMode: copilotWorkerPermissionMode.optional(),
});
const workerSettings = z.strictObject({
  claude: claudeWorkerSettings.optional(),
  copilot: copilotWorkerSettings.optional(),
  codex: codexWorkerSettings.optional(),
  antigravity: antigravityWorkerSettings.optional(),
});
// Require a complete snapshot. A partial write must not reset a permission.
const workerDefaultsVersion = z.number().int().nonnegative();
export const workerDefaultsSchema = z.strictObject({
  version: workerDefaultsVersion,
  codex: codexWorkerSettings.required(),
  antigravity: antigravityWorkerSettings.required(),
});
export type BotWorkerDefaults = z.infer<typeof workerDefaultsSchema>;
/** What bots and sessions share, saved in `workers.json`. */
export const sharedWorkerDefaultsSchema = workerDefaultsSchema.extend({
  claude: claudeWorkerSettings.required(),
  copilot: copilotWorkerSettings.required(),
  autoCloseWorkers: z.boolean(),
});
export type SharedWorkerDefaults = z.infer<typeof sharedWorkerDefaultsSchema>;
/** Apps from before Claude or Copilot workers leave the newer fields out. */
export const workerDefaultsInputSchema = sharedWorkerDefaultsSchema.partial({
  claude: true, copilot: true, autoCloseWorkers: true,
});
export type WorkerDefaultsInput = z.infer<typeof workerDefaultsInputSchema>;
const config = z.strictObject({
  name: z.string().trim().min(1).max(60),
  provider,
  model: z.string().trim().max(160).default(""),
  // An empty string explicitly restores the default. Older clients omit the key.
  effort: z.string().trim().max(64).optional(),
  permissionMode: botPermissionMode.optional(),
  workerSettings: workerSettings.optional(),
  projectIds: z.array(id).max(64),
  autoCloseWorkers: z.boolean().optional(),
  sozoroAssistant: z.boolean().optional(),
  role: z.string().max(12_000).default(""),
  // Omitted by older clients -> preserved on update, "" on create. "" clears.
  persona: z.string().max(12_000).optional(),
  memory: z.string().max(24_000).default(""),
});

export const iconInput = z.discriminatedUnion("kind", [
  z.strictObject({ kind: z.literal("host"), petId: id, scope: z.string().length(64).optional() }),
  z.strictObject({
    kind: z.enum(["pet", "image"]),
    data: z.string().min(1).max(8 * 1024 * 1024),
  }),
  z.strictObject({ kind: z.literal("default") }),
]);

export const watchSpec = z.strictObject({
  name: z.string().trim().min(1).max(80),
  projectId: id,
  check: z.enum(["issues", "pulls", "checks", "disk", "worktrees", "codexVersion"]),
  mode: z.enum(["once", "condition", "change"]),
  at: z.number().int().positive(),
  timeZone: z.string().min(1).max(80),
  intervalMinutes: z.number().int().min(5).max(43_200),
  thresholdGB: z.number().int().min(1).max(100_000).optional(),
});

const scheduleTimeOfDay = z.string().regex(/^(?:[01]\d|2[0-3]):[0-5]\d$/);
const scheduleTimes = z.array(scheduleTimeOfDay).min(1).max(12)
  .refine(times => new Set(times).size === times.length, "duplicate_times");
const scheduleDays = z.array(z.number().int().min(0).max(6)).min(1).max(7)
  .refine(days => new Set(days).size === days.length, "duplicate_days");

export const scheduleTiming = z.discriminatedUnion("kind", [
  z.strictObject({ kind: z.literal("once"), at: z.number().int().positive() }),
  z.strictObject({
    kind: z.literal("interval"),
    everyMinutes: z.number().int().min(5).max(43_200),
    startAt: z.number().int().positive().optional(),
  }),
  z.strictObject({
    kind: z.literal("weekly"),
    days: scheduleDays,
    times: scheduleTimes,
  }),
  z.strictObject({
    kind: z.literal("monthly"),
    dayOfMonth: z.number().int().refine(day => day === -1 || (day >= 1 && day <= 31)),
    times: scheduleTimes,
  }),
]);

export const scheduleRuntime = z.enum(["bash", "node", "python3"]);
export const scheduleTrigger = z.enum(["always", "on_change", "on_output", "on_alert"]);

export const scheduleRun = z.discriminatedUnion("kind", [
  z.strictObject({
    kind: z.literal("script"),
    runtime: scheduleRuntime,
    script: z.string().min(1).max(32_000).refine(value => value.trim().length > 0),
    prompt: z.string().max(4_000).optional(),
    trigger: scheduleTrigger,
    timeoutSec: z.number().int().min(5).max(300).optional(),
  }),
  z.strictObject({
    kind: z.literal("prompt"),
    prompt: z.string().trim().min(1).max(4_000),
  }),
]);

export const scheduleSpec = z.strictObject({
  name: z.string().trim().min(1).max(80),
  projectId: id.optional(),
  timeZone: z.string().min(1).max(80),
  timing: scheduleTiming,
  run: scheduleRun,
});

export const scheduleContextSchema = z.discriminatedUnion("mode", [
  z.strictObject({ mode: z.literal("create") }),
  z.strictObject({ mode: z.literal("edit"), scheduleId: id }),
]);

const paths = z.array(z.string().min(1).max(4096)).min(1).max(128);
export const projectSelection = z.strictObject({ id, roots: paths, name: z.string().max(4096) });
export const projectAction = z.strictObject({
  kind: z.literal("project"),
  projectId: id.optional(),
  name: z.string().trim().min(1).max(100).regex(/^[^\p{Cc}\p{Cf}]+$/u),
  roots: paths,
  storedPaths: paths,
  previous: projectSelection.optional(),
  affected: z.array(z.strictObject({ id, name: z.string(), schedules: z.array(z.string()) })),
  selected: z.array(projectSelection).max(32),
});
export type ProjectAction = z.infer<typeof projectAction>;

export const actionSpec = z.discriminatedUnion("kind", [
  projectAction,
  z.strictObject({
    kind: z.literal("start"), projectId: id, provider: workerProvider, prompt,
    useWorktree: z.boolean(),
    rootPath: z.string().min(1).max(4096).optional(),
    workerName: z.string().trim().min(1).max(80).regex(/^[^\p{Cc}\p{Cf}\p{Zl}\p{Zp}]+$/u).optional(),
    model: z.string().trim().min(1).max(160).optional(),
    effort: z.string().trim().min(1).max(64).optional(),
  }),
  z.strictObject({
    kind: z.literal("resume"), projectId: id, provider: workerProvider, conversationId: id,
    prompt: prompt.optional(), sourceOperationId: id.optional(),
  }),
  z.strictObject({ kind: z.enum(["send", "supplement"]), targetId: id, prompt }),
  z.strictObject({ kind: z.literal("stop"), targetId: id }),
  z.strictObject({
    kind: z.literal("watch"), watch: watchSpec,
    watchId: id.optional(), version: version.optional(),
  }),
  z.strictObject({
    kind: z.enum(["pauseWatch", "resumeWatch", "removeWatch"]),
    watchId: id, version,
  }),
  z.strictObject({
    kind: z.literal("schedule"), schedule: scheduleSpec,
    scheduleId: id.optional(), version: version.optional(),
  }),
  z.strictObject({
    kind: z.enum(["pauseSchedule", "resumeSchedule", "removeSchedule"]),
    scheduleId: id, version,
  }),
]);

const selected = z.array(id).max(32);
// `shareClaude` comes from apps that had to share Claude sessions one by one.
// Bots see those of their projects now, so it is accepted and ignored.
const share = { targets: selected, shareClaude: selected.optional() };
export const commandSchema = z.discriminatedUnion("op", [
  z.strictObject({ op: z.literal("list") }),
  z.strictObject({ op: z.literal("workerDefaults") }),
  z.strictObject({ op: z.literal("setWorkerDefaults"), workerDefaults: workerDefaultsInputSchema,
    confirmFullAccess: z.literal(true).optional() }),
  z.strictObject({ op: z.literal("notifications"), enabled: z.boolean() }),
  z.strictObject({ op: z.literal("pets"), thumbnail: z.strictObject({ petId: id, scope: z.string().length(64) }).optional() }),
  z.strictObject({ op: z.literal("preview"), icon: iconInput }),
  z.strictObject({ op: z.literal("create"), config, icon: iconInput.optional(), workerDefaultsVersion: workerDefaultsVersion.optional() }),
  z.strictObject({ op: z.literal("get"), botId }),
  z.strictObject({ op: z.literal("icon"), botId, revision: id }),
  z.strictObject({ op: z.literal("update"), botId, version, config, icon: iconInput.optional(),
    workerDefaultsVersion: workerDefaultsVersion.optional(),
    forget: z.array(z.uuid()).max(64).optional() }),
  z.strictObject({ op: z.literal("reorder"), botId, beforeId: botId.nullable() }),
  z.strictObject({ op: z.literal("delete"), botId, version }),
  z.strictObject({ op: z.literal("reset"), botId, version }),
  z.strictObject({ op: z.literal("dismissIssue"), botId, token: id, operationId: id.optional() }),
  z.strictObject({ op: z.literal("read"), botId, messageId: id }),
  z.strictObject({
    op: z.literal("chat"), botId, text: prompt, messageId: id,
    images: images.optional(), attachments: attachments.optional(),
    shareClaude: selected.optional(),
    selectedProjects: z.array(projectSelection).max(32).optional(),
    device: z.strictObject({
      theme: z.enum(["light", "dark", "system"]),
      display: z.enum(["stories", "tabs", "hidden"]),
      applied: z.enum(["theme", "display"]).optional(),
    }).optional(),
    scheduleContext: scheduleContextSchema.optional(),
  }),
  z.strictObject({ op: z.literal("interrupt"), botId }),
  z.strictObject({
    op: z.literal("dryRunSchedule"), botId,
    operationId: id.optional(), scheduleId: id.optional(), spec: scheduleSpec.optional(),
  }),
  z.strictObject({ op: z.literal("propose"), botId, action: actionSpec }),
  z.strictObject({ op: z.literal("execute"), botId, operationId: id, action: actionSpec,
    expected: z.strictObject({
      imageCount: z.number().int().min(1).max(5).optional(),
      roots: z.array(z.string().max(4096)).max(128).optional(),
      provider: workerProvider.optional(), projectId: id.optional(), conversationId: id.optional(),
    }).optional(),
  }),
  z.strictObject({ op: z.literal("cancel"), botId, operationId: id }),
  z.strictObject({ op: z.literal("call"), botId, callId: id, ...share, sdp: z.string().min(1).max(96_000) }),
  z.strictObject({ op: z.literal("targets"), botId, callId: id, ...share }),
  z.strictObject({ op: z.literal("hangup"), botId, callId: id }),
]);

export type BotCommand = z.infer<typeof commandSchema>;
export type BotConfig = z.infer<typeof config>;
export type BotPermissionMode = "autoReview" | "fullAccess" | "auto" | "bypassPermissions";
export type CodexWorkerPermissionMode = "default" | "autoReview" | "fullAccess";
export type AntigravityWorkerPermissionMode = "default" | "acceptEdits" | "auto" | "bypassPermissions";
export type ClaudeWorkerPermissionMode = "default" | "acceptEdits" | "auto" | "bypassPermissions";
export type CopilotWorkerPermissionMode = "default" | "auto" | "bypassPermissions";
export interface BotWorkerSettings {
  claude?: {
    model?: string;
    effort?: string;
    permissionMode?: ClaudeWorkerPermissionMode;
  };
  codex?: {
    model?: string;
    effort?: string;
    permissionMode?: CodexWorkerPermissionMode;
  };
  antigravity?: {
    model?: string;
    effort?: string;
    permissionMode?: AntigravityWorkerPermissionMode;
  };
  copilot?: {
    model?: string;
    effort?: string;
    permissionMode?: CopilotWorkerPermissionMode;
  };
}
export type BotAction = z.infer<typeof actionSpec>;
export type WatchSpec = z.infer<typeof watchSpec>;
export type ScheduleTiming = z.infer<typeof scheduleTiming>;
export type ScheduleRuntime = z.infer<typeof scheduleRuntime>;
export type ScheduleTrigger = z.infer<typeof scheduleTrigger>;
export type ScheduleRun = z.infer<typeof scheduleRun>;
export type ScheduleSpec = z.infer<typeof scheduleSpec>;
export type ScheduleContext = z.infer<typeof scheduleContextSchema>;
export type BotIconInput = z.infer<typeof iconInput>;

export type BotRequest = {
  type: "bot_request";
  requestId: string;
  command: BotCommand;
};

export type BotResponse =
  | { type: "bot_response"; requestId: string; botId?: string; result?: Record<string, unknown>; error?: string }
  | { type: "bot_update"; botId: string; callId?: string; reason?: string };

export interface BotSource {
  sessionId: string;
  provider: Provider;
  conversationId?: string;
  name: string;
  projectName: string;
  projectId: string;
  checkedAt: number;
}

export interface BotTarget extends BotSource {
  status: string;
  lastMessage?: string;
  owned: boolean;
  canSend: boolean;
  previouslyAuthorized?: boolean;
}

export interface BotPastSession {
  provider: Provider;
  conversationId?: string;
  projectId: string;
  projectName: string;
  name: string;
  worktreePath?: string;
  liveSessionId?: string;
  liveStatus?: string;
  owned: boolean;
  previouslyAuthorized: boolean;
  state: "live" | "interrupted" | "completed" | "stopped";
  originalPrompt?: string;
  lastOperationId?: string;
  lastOperationStatus?: BotOperation["status"];
  issueDismissed?: true;
  interruptedReason?: "bridge_restart" | "bot_disabled";
  summary?: string;
  lastMessage?: string;
  updatedAt: number;
  restorable: boolean;
  unrecoverableReason?: string;
}

export type SchedulePauseReason =
  | "path_missing"
  | "path_not_allowed"
  | "project_removed"
  | "project_unassigned"
  | "roots_changed"
  | "scope_changed";

export interface SchedulePauseDetail {
  reason: SchedulePauseReason;
  projectName?: string;
  paths?: string[];
}

export interface BotMessageSchedulePause extends SchedulePauseDetail {
  schedules: Array<{ id: string; name: string }>;
}

export interface BotMessage {
  imageCount?: number;
  fileNames?: string[];
  fileDigest?: string;
  id: string;
  at: number;
  role: "user" | "assistant" | "reply" | "failure" | "watch" | "voice";
  text: string;
  sources?: BotSource[];
  remembered?: string[];
  speaker?: "user" | "assistant";
  interruptedReason?: BotOperation["interruptedReason"];
  operationId?: string;
  watchId?: string;
  scheduleId?: string;
  schedulePause?: BotMessageSchedulePause;
}

export interface BotOperation {
  imageCount?: number;
  imageDigest?: string;
  id: string;
  botId: string;
  action: BotAction;
  status: "proposed" | "cancelled" | "expired" | "starting" | "queued" |
    "sent" | "deferred" | "reply" | "failure" | "unknown" | "done";
  createdAt: number;
  updatedAt: number;
  expiresAt?: number;
  /** Full assignment snapshot for revalidation, even for a single-root worker. */
  roots?: string[];
  workerRoot?: string;
  projectName?: string;
  target?: BotSource;
  worktreePath?: string;
  error?: string;
  reportId?: string;
  reply?: string;
  /** Bridge-generated, never the public client call id. */
  callId?: string;
  muted?: boolean;
  executionMode?: "manual" | "auto";
  providerReview?: true;
  interruptedReason?: "bridge_restart" | "bot_disabled";
  issueDismissed?: true;
  previousStatus?: BotOperation["status"];
  reconnected?: boolean;
}

export interface BotWatch {
  id: string;
  version: number;
  spec: WatchSpec;
  roots: string[];
  nextAt: number;
  state: "active" | "paused" | "missed" | "done";
  lastRun?: number;
  lastValue?: string;
  pending?: string;
  latest?: string;
  error?: string;
}

export interface BotSchedule {
  id: string;
  version: number;
  spec: ScheduleSpec;
  roots?: string[];
  nextAt: number;
  state: "active" | "paused" | "missed" | "done";
  scriptHash?: string;
  lastRun?: number;
  lastSuccess?: number;
  consecutiveFailures?: number;
  failureNotified?: boolean;
  lastValue?: string;
  lastOutputPreview?: string;
  pending?: string;
  latest?: string;
  error?: string;
  pauseDetail?: SchedulePauseDetail;
}

export interface BotScheduleView {
  id: string;
  version: number;
  spec: ScheduleSpec;
  roots: string[];
  nextAt: number;
  state: "active" | "paused" | "missed" | "done";
  lastRun?: number;
  lastSuccess?: number;
  consecutiveFailures?: number;
  pending: boolean;
  error?: string;
  pauseDetail?: SchedulePauseDetail;
  lastOutputPreview?: string;
}

export interface ScheduleDryRunResult {
  ok: boolean;
  exitCode: number | null;
  stdout: string;
  stderr: string;
  durationMs: number;
  error?: string;
  truncated?: boolean;
}

export interface BotNote {
  id: string;
  text: string;
  projectId?: string;
  roots?: string[];
}

export interface BotRecord extends Omit<BotConfig, "permissionMode" | "workerSettings"> {
  permissionMode?: BotPermissionMode;
  workerSettings?: BotWorkerSettings;
  notes?: BotNote[];
  offlineNotes?: BotNote[];
  folders?: string[];
  id: string;
  version: number;
  conversationId?: string;
  /** Apply fresh defaults once instead of inheriting the previous thread's model. */
  restoreModelDefaults?: true;
  toolVersion?: number;
  scopeKey?: string;
  icon?: { kind: "pet" | "image"; revision: string };
  updatedAt: number;
  messages: BotMessage[];
  watches: BotWatch[];
  schedules: BotSchedule[];
  unread?: string;
  unreadWorkerFailure?: string;
  errorId?: string;
  interruptedReason?: BotOperation["interruptedReason"];
  error?: string;
  busy?: boolean;
  limitedUntil?: number;
}

export function sourceOf(target: BotSource): BotSource {
  const { sessionId, provider, conversationId, name, projectId, projectName, checkedAt } = target;
  return { sessionId, provider, conversationId, name, projectId, projectName, checkedAt };
}

export class BotError extends Error {}
export function requireBot(value: unknown, code = "unavailable"): asserts value {
  if (!value) throw new BotError(code);
}
