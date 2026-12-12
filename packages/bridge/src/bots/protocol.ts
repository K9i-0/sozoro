import { z } from "zod";
import type { Provider } from "../parser.js";

const id = z.string().min(1).max(128);
const botId = z.uuid();
const provider = z.enum(["antigravity", "codex"]);
const prompt = z.string().trim().min(1).max(12_000);
const version = z.number().int().positive();
const config = z.strictObject({
  name: z.string().trim().min(1).max(60),
  provider,
  model: z.string().trim().max(160).default(""),
  // An empty string explicitly restores the default. Older clients omit the key.
  effort: z.string().trim().max(64).optional(),
  projectIds: z.array(id).max(64),
  role: z.string().max(12_000).default(""),
  memory: z.string().max(24_000).default(""),
});

export const iconInput = z.discriminatedUnion("kind", [
  z.strictObject({ kind: z.literal("host"), petId: id }),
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

export const actionSpec = z.discriminatedUnion("kind", [
  z.strictObject({
    kind: z.literal("start"), projectId: id, provider, prompt,
    useWorktree: z.boolean(),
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
]);

const selected = z.array(id).max(32);
const share = { targets: selected, shareClaude: selected.default([]) };
export const commandSchema = z.discriminatedUnion("op", [
  z.strictObject({ op: z.literal("list") }),
  z.strictObject({ op: z.literal("notifications"), enabled: z.boolean() }),
  z.strictObject({ op: z.literal("pets") }),
  z.strictObject({ op: z.literal("preview"), icon: iconInput }),
  z.strictObject({ op: z.literal("create"), config, icon: iconInput.optional() }),
  z.strictObject({ op: z.literal("get"), botId }),
  z.strictObject({ op: z.literal("icon"), botId, revision: id }),
  z.strictObject({ op: z.literal("update"), botId, version, config, icon: iconInput.optional(),
    forget: z.array(z.uuid()).max(64).optional() }),
  z.strictObject({ op: z.literal("delete"), botId, version }),
  z.strictObject({ op: z.literal("reset"), botId, version }),
  z.strictObject({ op: z.literal("read"), botId, messageId: id }),
  z.strictObject({ op: z.literal("chat"), botId, text: prompt, messageId: id, shareClaude: selected.default([]) }),
  z.strictObject({ op: z.literal("interrupt"), botId }),
  z.strictObject({ op: z.literal("propose"), botId, action: actionSpec }),
  z.strictObject({ op: z.literal("execute"), botId, operationId: id, action: actionSpec,
    expected: z.strictObject({
      roots: z.array(z.string().max(4096)).max(128).optional(),
      provider: provider.optional(), projectId: id.optional(), conversationId: id.optional(),
    }).optional(),
  }),
  z.strictObject({ op: z.literal("cancel"), botId, operationId: id }),
  z.strictObject({ op: z.literal("call"), botId, callId: id, ...share, sdp: z.string().min(1).max(96_000) }),
  z.strictObject({ op: z.literal("targets"), botId, callId: id, ...share }),
  z.strictObject({ op: z.literal("hangup"), botId, callId: id }),
]);

export type BotCommand = z.infer<typeof commandSchema>;
export type BotConfig = z.infer<typeof config>;
export type BotAction = z.infer<typeof actionSpec>;
export type WatchSpec = z.infer<typeof watchSpec>;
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
}

export interface BotMessage {
  id: string;
  at: number;
  role: "user" | "assistant" | "reply" | "failure" | "watch" | "voice";
  text: string;
  sources?: BotSource[];
  remembered?: string[];
  speaker?: "user" | "assistant";
  operationId?: string;
  watchId?: string;
}

export interface BotOperation {
  id: string;
  botId: string;
  action: BotAction;
  status: "proposed" | "cancelled" | "expired" | "starting" | "queued" |
    "sent" | "deferred" | "reply" | "failure" | "unknown" | "done";
  createdAt: number;
  updatedAt: number;
  expiresAt?: number;
  /** Snapshot of what the user was shown. Revalidate before execution. */
  roots?: string[];
  projectName?: string;
  target?: BotSource;
  worktreePath?: string;
  error?: string;
  reportId?: string;
  reply?: string;
  /** Bridge-generated, never the public client call id. */
  callId?: string;
  muted?: boolean;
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

export interface BotNote {
  id: string;
  text: string;
  projectId?: string;
  roots?: string[];
}

export interface BotRecord extends BotConfig {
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
  unread?: string;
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
