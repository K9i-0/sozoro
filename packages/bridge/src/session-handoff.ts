import { randomUUID } from "node:crypto";
import { mkdir, readdir, stat, unlink, writeFile } from "node:fs/promises";
import { homedir } from "node:os";
import { join } from "node:path";
import type { Provider } from "./parser.js";
import { providerLabel } from "./acp-provider-registry.js";
import {
  attachedOnlyText,
  type SessionHistoryContentItem,
  type SessionHistoryMessage,
} from "./sessions-index.js";

/**
 * Text of a session handoff: the prompt that asks the source agent for a
 * note, the first prompt of the target session, and the transcript file the
 * target can read on demand. See docs/session-handoff.md.
 */

/** First characters of every handoff prompt. The app keys its card on it. */
export const HANDOFF_MARKER = "[sozoro handoff";
const LEGACY_HANDOFF_MARKER = "[ccpocket handoff";

const NOTE_LIMIT = 12_000;
const RECENT_TOTAL_LIMIT = 12_000;
const RECENT_MESSAGE_LIMIT = 2_000;
const ORIGINAL_REQUEST_LIMIT = 2_000;
const INSTRUCTION_LIMIT = 4_000;
/** A longer queued message is also saved as a file; see `queuedMessageFiles`. */
const QUEUED_TEXT_LIMIT = 12_000;
const TRANSCRIPT_ITEM_LIMIT = 4_000;
const TITLE_LIMIT = 60;
const QUEUED_FILE_PREFIX = "queued-";
const TRANSCRIPT_RETENTION_MS = 30 * 24 * 60 * 60_000;

export function handoffAgentName(provider: Provider): string {
  return provider === "claude" ? "Claude Code" : providerLabel(provider);
}

function truncate(text: string, limit: number): string {
  if (text.length <= limit) return text;
  const omitted = text.length - limit;
  return `${text.slice(0, limit)}\n… (${omitted} more characters omitted)`;
}

function contentItems(
  message: SessionHistoryMessage,
): SessionHistoryContentItem[] {
  const { content } = message;
  if (typeof content === "string") {
    const text = message.role === "user" && !content.trim() ? attachedOnlyText(message) : content;
    return [{ type: "text", text }];
  }
  return Array.isArray(content) ? content : [];
}

/** The prose of a message: text blocks only, no thinking and no tool calls. */
export function handoffMessageText(message: SessionHistoryMessage): string {
  return contentItems(message)
    .filter((item) => item.type === "text" && typeof item.text === "string")
    .map((item) => item.text as string)
    .join("\n")
    .trim();
}

/**
 * Title for the target when the source has no name: the start of the first
 * request, which is what the source was listed under.
 */
export function handoffSessionTitle(
  history: readonly SessionHistoryMessage[],
): string | undefined {
  const first = history.find(isUserRequest);
  if (!first) return undefined;
  const line = handoffMessageText(first)
    .split("\n")
    .map((part) => part.trim())
    .find((part) => part.length > 0);
  if (!line) return undefined;
  return line.length > TITLE_LIMIT ? `${line.slice(0, TITLE_LIMIT)}…` : line;
}

/** A prompt the Bridge wrote for an earlier handoff of the same task. */
function isHandoffPrompt(message: SessionHistoryMessage): boolean {
  if (message.role !== "user") return false;
  const text = handoffMessageText(message);
  return text.startsWith(HANDOFF_MARKER) || text.startsWith(LEGACY_HANDOFF_MARKER);
}

/** A request typed by the user, as opposed to a Bridge-written prompt. */
function isUserRequest(message: SessionHistoryMessage): boolean {
  return (
    message.role === "user" &&
    isConversationMessage(message) &&
    !isHandoffPrompt(message)
  );
}

function isConversationMessage(message: SessionHistoryMessage): boolean {
  if (message.role !== "user" && message.role !== "assistant") return false;
  if (message.isMeta === true) return false;
  return handoffMessageText(message).length > 0;
}

/** Prompt sent to the source agent to make it write the handoff note. */
export function buildHandoffNoteRequest(target: Provider): string {
  const name = handoffAgentName(target);
  return [
    `${HANDOFF_MARKER}] This session is being handed over to ${name}, another coding agent. It continues in the same working directory, and this session stops after your reply.`,
    "",
    `Write a handoff note for ${name}. Do not use tools and do not change files; write from what you already know. Cover:`,
    "- the goal, and the user's requirements and preferences",
    "- what is done, with the files that changed",
    "- what is in progress or left half-finished",
    "- what remains, in order",
    "- decisions made and why, and approaches that failed",
    "- how to build, run and verify the work",
    "",
    "Reply with the note only, in the language the user has been using.",
  ].join("\n");
}

export interface HandoffPromptInput {
  source: Provider;
  target: Provider;
  /** Conversation of the source session, without the note request. */
  history: readonly SessionHistoryMessage[];
  /** Note written by the source agent, when it could write one. */
  note?: string;
  /** What the user wants the target to do; defaults to "continue". */
  instruction?: string;
  /** Saved full transcript, when writing it succeeded. */
  transcriptPath?: string;
  /** A message the source had queued and never received. */
  queued?: { text: string; files: readonly string[] };
  /** Set when the source session is not stopped. */
  keptSource?: {
    usageLimited: boolean;
    /** Its id for the session tools; left out when messaging is off. */
    sessionId?: string;
  };
}

/** First prompt of the target session. */
export function buildHandoffPrompt(input: HandoffPromptInput): string {
  const sourceName = handoffAgentName(input.source);
  const targetName = handoffAgentName(input.target);
  const conversation = input.history.filter(isConversationMessage);
  const lines: string[] = [
    `${HANDOFF_MARKER}: ${sourceName} → ${targetName}]`,
    "",
    `You are taking over a task from another coding agent (${sourceName}). ${input.keptSource ? "That session stays open, but it no longer works on this task." : "That session has been stopped."} You work in the same directory, so every change it made is already on disk. Do not start over.`,
    "",
    "## What to do now",
    "",
    input.instruction?.trim()
      ? truncate(input.instruction.trim(), INSTRUCTION_LIMIT)
      : "Continue the task from where the previous agent stopped. If the next step is not clear from the context below, say what you understand and ask.",
    "",
    "Check the working tree yourself before you act (for example `git status` and `git diff`). The previous agent may have stopped in the middle of an edit, and the context below may not mention everything.",
  ];

  if (input.queued) {
    lines.push(
      "",
      "## Message that was still waiting",
      "",
      `The user had also sent this, but ${sourceName} never received it. It is now yours to handle${input.instruction?.trim() ? ", together with what is asked above" : " as the next step"}:`,
    );
    if (input.queued.text.trim()) {
      lines.push("", truncate(input.queued.text.trim(), QUEUED_TEXT_LIMIT));
    }
    if (input.queued.files.length > 0) {
      lines.push("", "Attached files:", "", ...input.queued.files.map((file) => `- ${file}`));
    }
  }

  const note = input.note?.trim();
  if (note) {
    lines.push(
      "",
      `## Handoff note from ${sourceName}`,
      "",
      truncate(note, NOTE_LIMIT),
    );
  }

  // Newest first until the budget is used, then restored to reading order.
  const recent: SessionHistoryMessage[] = [];
  let used = 0;
  for (let index = conversation.length - 1; index >= 0; index -= 1) {
    const message = conversation[index];
    const length = Math.min(
      handoffMessageText(message).length,
      RECENT_MESSAGE_LIMIT,
    );
    if (recent.length > 0 && used + length > RECENT_TOTAL_LIMIT) break;
    recent.unshift(message);
    used += length;
  }

  const firstUser = conversation.find(isUserRequest);
  if (firstUser && !recent.includes(firstUser)) {
    lines.push(
      "",
      "## Original request",
      "",
      truncate(handoffMessageText(firstUser), ORIGINAL_REQUEST_LIMIT),
    );
  }

  if (recent.length > 0) {
    lines.push(
      "",
      "## Recent conversation",
      "",
      recent.length < conversation.length
        ? `The last ${recent.length} of ${conversation.length} messages, oldest first. Tool calls are left out and long messages are shortened.`
        : "The whole conversation, oldest first. Tool calls are left out and long messages are shortened.",
    );
    for (const message of recent) {
      // The task was handed over before. The note covers what that prompt
      // said, so it is not repeated; without a note it is the context.
      const earlierHandoff = Boolean(note) && isHandoffPrompt(message);
      lines.push(
        "",
        `### ${message.role === "user" ? "User" : sourceName}`,
        "",
        earlierHandoff
          ? `(${sourceName} itself took this task over from another agent here. That handoff prompt is in the full transcript.)`
          : truncate(handoffMessageText(message), RECENT_MESSAGE_LIMIT),
      );
    }
  } else if (!note) {
    lines.push(
      "",
      "No earlier conversation could be read from the previous session.",
    );
  }

  if (input.transcriptPath) {
    lines.push(
      "",
      "## Full transcript",
      "",
      "The whole conversation, including tool calls and their results, is saved here:",
      "",
      input.transcriptPath,
      "",
      "Read it when you need a detail that is not above.",
    );
  }

  if (input.keptSource?.sessionId) {
    lines.push(
      "",
      "## Previous session",
      "",
      `The ${sourceName} session is still open with the id ${input.keptSource.sessionId}. If you have the \`read_session\` tool, it shows the latest messages there without starting a turn.`,
      input.keptSource.usageLimited
        ? "It has reached its usage limit, so do not message it or wait for an answer from it."
        : "Message it only for something you cannot find out yourself, and do not give it work on this task: you would both edit the same files.",
    );
  }
  return lines.join("\n");
}

function transcriptBlock(label: string, body: string): string[] {
  return ["", `### ${label}`, "", truncate(body, TRANSCRIPT_ITEM_LIMIT)];
}

/** Markdown of the whole conversation, for the target to read on demand. */
export function renderHandoffTranscript(
  source: Provider,
  history: readonly SessionHistoryMessage[],
): string {
  const sourceName = handoffAgentName(source);
  const lines: string[] = [
    `# ${sourceName} session transcript`,
    "",
    "Saved by Sozoro for a session handoff. Thinking is left out and long tool input and output are shortened.",
  ];
  for (const message of history) {
    if (message.role === "compaction") {
      const summary = message.compaction?.summary?.trim();
      lines.push(
        ...transcriptBlock(
          "Context compaction",
          summary || "Earlier context was compacted here.",
        ),
      );
      continue;
    }
    if (message.role === "recap") {
      const recap = message.recap?.content?.trim();
      if (recap) lines.push(...transcriptBlock("Recap", recap));
      continue;
    }
    if (message.role === "tool_result") {
      const text = handoffMessageText(message);
      lines.push(
        ...transcriptBlock(
          `Tool result${message.toolName ? `: ${message.toolName}` : ""}`,
          text || "(no text output)",
        ),
      );
      continue;
    }
    if (message.isMeta === true) continue;
    const label = message.role === "user" ? "User" : sourceName;
    for (const item of contentItems(message)) {
      if (item.type === "text" && item.text?.trim()) {
        lines.push(...transcriptBlock(label, item.text.trim()));
      } else if (item.type === "tool_use") {
        let input = "";
        try {
          input = JSON.stringify(item.input ?? {}, null, 2);
        } catch {
          input = "(input could not be shown)";
        }
        lines.push(
          ...transcriptBlock(`Tool call: ${item.name ?? "unknown"}`, input),
        );
      }
    }
  }
  return `${lines.join("\n")}\n`;
}

export function handoffTranscriptDir(): string {
  return join(homedir(), ".ccpocket", "handoffs");
}

/**
 * Save the transcript and return its path. Files older than 30 days are
 * removed on the way; they only matter while the target session is in use.
 */
export async function writeHandoffTranscript(options: {
  source: Provider;
  target: Provider;
  history: readonly SessionHistoryMessage[];
  dir?: string;
  now?: Date;
}): Promise<string> {
  const dir = options.dir ?? handoffTranscriptDir();
  const now = options.now ?? new Date();
  await mkdir(dir, { recursive: true, mode: 0o700 });
  await pruneHandoffTranscripts(dir, now);
  const stamp = now.toISOString().replace(/[:.]/g, "-");
  const suffix = Math.random().toString(36).slice(2, 8);
  const path = join(
    dir,
    `${stamp}-${options.source}-to-${options.target}-${suffix}.md`,
  );
  await writeFile(path, renderHandoffTranscript(options.source, options.history), {
    encoding: "utf8",
    mode: 0o600,
  });
  return path;
}

/** What of a queued message has to be saved as files for the target. */
export function queuedMessageFiles(queued: {
  text: string;
  images?: ReadonlyArray<{ base64: string; mimeType: string }>;
  attachments?: ReadonlyArray<{ base64: string; mimeType: string; name?: string }>;
}): Array<{ base64: string; mimeType: string; name?: string }> {
  return [
    // It is in no history, so a shortened text would be lost for good.
    ...(queued.text.trim().length > QUEUED_TEXT_LIMIT
      ? [{
          base64: Buffer.from(queued.text, "utf8").toString("base64"),
          mimeType: "text/markdown",
          name: "message.md",
        }]
      : []),
    ...(queued.images ?? []),
    ...(queued.attachments ?? []),
  ];
}

/**
 * Save the images and media of a queued message, so that the target can open
 * them: its first prompt is text only.
 */
export async function writeHandoffFiles(
  files: ReadonlyArray<{ base64: string; mimeType: string; name?: string }>,
  dir = handoffTranscriptDir(),
): Promise<string[]> {
  if (files.length === 0) return [];
  await mkdir(dir, { recursive: true, mode: 0o700 });
  const paths: string[] = [];
  for (const file of files) {
    const subtype = file.mimeType.split("/")[1]?.match(/^[a-z0-9]+/i)?.[0];
    const extension = file.name?.match(/\.[a-z0-9]{1,8}$/i)?.[0] ?? `.${subtype ?? "bin"}`;
    const path = join(dir, `${QUEUED_FILE_PREFIX}${randomUUID()}${extension}`);
    await writeFile(path, Buffer.from(file.base64, "base64"), { mode: 0o600 });
    paths.push(path);
  }
  return paths;
}

async function pruneHandoffTranscripts(dir: string, now: Date): Promise<void> {
  let names: string[];
  try {
    names = await readdir(dir);
  } catch {
    return;
  }
  await Promise.all(
    names
      .filter((name) => name.endsWith(".md") || name.startsWith(QUEUED_FILE_PREFIX))
      .map(async (name) => {
        const path = join(dir, name);
        try {
          const info = await stat(path);
          if (now.getTime() - info.mtimeMs > TRANSCRIPT_RETENTION_MS) {
            await unlink(path);
          }
        } catch {
          // Another handoff may have removed it already.
        }
      }),
  );
}

/**
 * Permission mode of a session in terms every provider has a word for.
 * Plan mode and custom Codex permissions have no such word.
 */
export type HandoffMode = "default" | "acceptEdits" | "auto" | "fullAccess";

export function handoffModeOfSource(source: {
  provider: Provider;
  /** Claude and ACP providers. */
  permissionMode?: string;
  /** Antigravity keeps the mode that plan mode replaced. */
  modeBeforePlan?: string;
  /** Codex, derived from its approval and sandbox settings. */
  codexPermissionsMode?: string;
}): HandoffMode | undefined {
  if (source.provider === "codex") {
    switch (source.codexPermissionsMode) {
      case "default":
        return "default";
      case "autoReview":
        return "auto";
      case "fullAccess":
        return "fullAccess";
      default:
        return undefined;
    }
  }
  const mode =
    source.permissionMode === "plan"
      ? source.modeBeforePlan
      : source.permissionMode;
  switch (mode) {
    case "default":
    case "acceptEdits":
    case "auto":
      return mode;
    case "bypassPermissions":
      return "fullAccess";
    default:
      return undefined;
  }
}

/**
 * Fields to replace the remembered mode. Returning undefined retains the
 * Protocol 1 fallback. An empty object clears all mode fields so a new ACP
 * agent can use its own default when no advertised choice matches.
 */
export function handoffModeFields(
  target: Provider,
  mode: HandoffMode | undefined,
  available: {
    codexAutoReview: boolean;
    acpModes?: readonly string[];
    rememberedMode?: unknown;
  },
): Record<string, unknown> | undefined {
  if (target === "codex") {
    if (!mode || mode === "acceptEdits") return undefined;
    if (mode === "auto") {
      return available.codexAutoReview
        ? { codexPermissionsMode: "autoReview" }
        : undefined;
    }
    return { codexPermissionsMode: mode };
  }
  const permissionMode = mode === "fullAccess" ? "bypassPermissions" : mode;
  const { acpModes, rememberedMode } = available;
  if (target === "claude" || (target === "antigravity" && !acpModes)) {
    return permissionMode ? { permissionMode } : undefined;
  }
  if (permissionMode && acpModes?.includes(permissionMode)) return { permissionMode };
  if (target === "antigravity") return undefined;
  return typeof rememberedMode === "string" && acpModes?.includes(rememberedMode)
    ? { permissionMode: rememberedMode }
    : {};
}

/** Options of `start` that come from the source session, never the app. */
const START_KEYS_FROM_SOURCE = [
  "type",
  "projectPath",
  "projectId",
  "projectName",
  "workspaceKind",
  "provider",
  "sessionId",
  "continue",
  "forkSession",
  "initialPrompt",
  "requestId",
  "useWorktree",
  "worktreeBranch",
  "existingWorktreePath",
  "additionalWritableRoots",
  // A Codex profile belongs to a project and replaces the mode settings.
  "profile",
  "autoRename",
] as const;

/** Options of `start` that choose the permission mode. */
const START_MODE_KEYS = [
  "permissionMode",
  "executionMode",
  "planMode",
  "approvalPolicy",
  "approvalsReviewer",
  "codexPermissionsMode",
] as const;

/**
 * The app's remembered start options with the mode replaced by the source's
 * counterpart. Without a counterpart the remembered mode stays.
 */
export function handoffStartOptions(
  target: Provider,
  remembered: Record<string, unknown> | undefined,
  modeFields: Record<string, unknown> | undefined,
): Record<string, unknown> {
  const options: Record<string, unknown> = { ...(remembered ?? {}) };
  for (const key of START_KEYS_FROM_SOURCE) delete options[key];
  if (!modeFields) return options;
  for (const key of START_MODE_KEYS) delete options[key];
  // For Codex `sandboxMode` is part of the permission mode; for Claude it is
  // the separate sandbox switch.
  if (target === "codex") delete options.sandboxMode;
  return { ...options, ...modeFields };
}
