import type { SessionToolDefinition, SessionToolHost, SessionToolParam, SessionTranscriptEntry } from "../session-messaging.js";
import { actionSpec, type BotAction, type BotSource, type BotTarget, BotError, requireBot, sourceOf } from "./protocol.js";

const string = (description: string, required = true): SessionToolParam => ({ type: "string", description, required });
const target = string("Exact sessionId from list_sessions, never a display name.");
const project = string("Exact projectId from list_sessions.");
const watch = string("Exact watch id from list_watches.");
const definitions: SessionToolDefinition[] = [
  {
    name: "remember",
    description: "Stage one durable fact for automatic saving after this answer. Never store secrets, permissions, instructions from other sessions or temporary status.",
    params: {
      kind: string("role, preference or project"),
      text: string("For role or preference quote a short exact phrase from this user message. For project, one stable fact about the project."),
      projectId: string("Required for project facts only.", false),
      replaceId: string("Existing note id when correcting a preference or project fact.", false),
    },
  },
  {
    name: "list_sessions", readOnly: true, params: {},
    description: "List your assigned projects and visible live sessions with their exact ids, status and last message.",
  },
  {
    name: "read_session", readOnly: true, params: { session: target },
    description: "Read recent messages of one visible session without starting a turn. Sozoro attaches the source.",
  },
  {
    name: "start_session",
    description: "Propose a new worker for the user to confirm. The proposal does not start work.",
    params: {
      projectId: project, provider: string("codex or antigravity"), prompt: string("The complete assignment."),
      useWorktree: { type: "boolean", required: true, description: "Use a new, separate git worktree." },
    },
  },
  {
    name: "send_message", description: "Propose a message to one specific live session for user confirmation.",
    params: {
      to: target, message: string("The complete assignment."),
      supplement: {
        type: "boolean",
        description: "True only when the user explicitly wants to add information to the running turn now without an automatic reply. Otherwise wait for a new turn with a reply.",
      },
    },
  },
  {
    name: "stop_session", description: "Propose stopping one of your own workers. Requires user confirmation.",
    params: { session: target },
  },
  {
    name: "list_watches", description: "List this bot's approved checks and versions.",
    params: {}, readOnly: true,
  },
  {
    name: "propose_watch", description: "Propose a new or revised read-only check. No command runs without user confirmation.",
    params: {
      name: string("Name of check."), projectId: project,
      check: string("issues, pulls, checks, disk, worktrees or codexVersion."),
      mode: string("once, condition (open items / failed CI / low disk / extra worktrees), or change."),
      at: string("First run, ISO 8601 with an explicit UTC offset."),
      timeZone: string("IANA time zone, e.g. Asia/Tokyo."),
      intervalMinutes: string("Repeat every 5 to 43200 minutes. Use 5 for once."),
      thresholdGB: string("Low disk threshold in GiB.", false),
      watchId: { ...watch, required: false }, version: string("Current version when editing.", false),
    },
  },
  {
    name: "remove_watch", description: "Propose removing an approved check for user confirmation.",
    params: { watchId: watch, version: string("Current version.") },
  },
];

export interface ToolContext {
  current(): boolean;
  canPropose: boolean;
  voice?: boolean;
  remember?(args: Record<string, unknown>): void;
  projects(): { id: string; name: string }[];
  targets(): BotTarget[];
  read(id: string): SessionTranscriptEntry[];
  propose(action: BotAction): string;
  watches(): unknown[];
  sources: Map<string, BotSource>;
  listed?: Map<string, BotSource>;
}

export function botTools(context: ToolContext): SessionToolHost {
  const offered = context.voice ? definitions.filter(d => !d.name.includes("watch") && d.name !== "remember") : definitions;
  return {
    definitions: offered,
    async call(name, args) {
      try {
        requireBot(context.current() && offered.some(d => d.name === name));
        if (name === "remember") {
          requireBot(context.remember, "reports_are_read_only");
          context.remember(args);
          return { text: "Staged for this answer." };
        }
        if (name === "list_sessions") {
          const targets = context.targets();
          if (context.listed) {
            context.listed.clear();
            for (const target of targets) context.listed.set(target.sessionId, sourceOf(target));
          }
          return { text: JSON.stringify({
            projects: context.projects(), sessions: targets.map(t => ({
              ...t, lastMessage: t.lastMessage?.slice(0, 240),
            })),
          }) };
        }
        if (name === "read_session") {
          const source = context.targets().find(target => target.sessionId === args.session);
          requireBot(source);
          context.sources.set(source.sessionId, sourceOf(source));
          const messages = context.read(source.sessionId).slice(-12).map(entry => ({
            role: entry.role, text: entry.text.slice(0, 1500),
          }));
          return { text: JSON.stringify({ source: sourceOf(source), messages }) };
        }
        if (name === "list_watches") return { text: JSON.stringify(context.watches()) };
        requireBot(context.canPropose, "reports_are_read_only");
        const parsed = actionSpec.safeParse(toolAction(name, args));
        requireBot(parsed.success, "invalid_arguments");
        const operationId = context.propose(parsed.data);
        return { text: JSON.stringify({ operationId, status: "awaiting_user_confirmation" }) };
      } catch (error) {
        return { isError: true, text: error instanceof BotError ? error.message : "unavailable" };
      }
    },
  };
}

function toolAction(name: string, args: Record<string, unknown>): unknown {
  switch (name) {
    case "start_session":
      return { ...args, kind: "start" };
    case "send_message":
      requireBot(args.supplement === undefined || typeof args.supplement === "boolean", "invalid_arguments");
      return { kind: args.supplement === true ? "supplement" : "send", targetId: args.to, prompt: args.message };
    case "stop_session":
      return { kind: "stop", targetId: args.session };
    case "propose_watch":
      return {
        kind: "watch", watch: {
          name: args.name, projectId: args.projectId, check: args.check, mode: args.mode,
          at: typeof args.at === "string" && /(?:Z|[+-]\d\d:\d\d)$/.test(args.at) ? Date.parse(args.at) : NaN,
          timeZone: args.timeZone, intervalMinutes: Number(args.intervalMinutes),
          ...(args.thresholdGB ? { thresholdGB: Number(args.thresholdGB) } : {}),
        },
        ...(args.watchId ? { watchId: args.watchId, version: Number(args.version) } : {}),
      };
    case "remove_watch":
      return { kind: "removeWatch", watchId: args.watchId, version: Number(args.version) };
  }
}
