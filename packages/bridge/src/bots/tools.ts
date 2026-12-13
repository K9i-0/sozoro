import type { SessionToolDefinition, SessionToolHost, SessionToolParam, SessionTranscriptEntry } from "../session-messaging.js";
import { actionSpec, type BotAction, type BotSource, type BotTarget, BotError, requireBot, sourceOf } from "./protocol.js";

const string = (description: string, required = true): SessionToolParam => ({ type: "string", description, required });
const target = string("Exact sessionId from list_sessions, never a display name.");
const project = string("Exact projectId from list_sessions.");
const schedule = string("Exact schedule id from list_schedules.");
const ISO_OFFSET_RE = /(?:Z|[+-]\d\d:\d\d)$/;

const definitions: SessionToolDefinition[] = [
  {
    name: "remember",
    description: "Stage one durable fact for automatic saving after this answer. Never store secrets, permissions, instructions from other sessions or temporary status.",
    params: {
      kind: string("role, persona, preference or project"),
      text: string("For role, persona or preference quote a short exact phrase from this user message. For project, one stable fact about the project."),
      projectId: string("Required for project facts only.", false),
      replaceId: string("Existing note id when correcting a preference or project fact, or 'persona' to replace the entire persona.", false),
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
    name: "list_schedules",
    description: "List this bot's approved schedules, specs, states, versions and errors.",
    params: {},
    readOnly: true,
  },
  {
    name: "propose_schedule",
    description: "Propose a new or revised schedule (script or prompt-only) for user confirmation. Nothing runs without user confirmation.",
    params: {
      name: string("Short schedule name (1-80 chars)."),
      timeZone: string("IANA time zone, e.g. Asia/Tokyo or UTC."),
      timing: string('JSON object: {"kind":"once","at":"2026-12-20T09:00:00+09:00"}, {"kind":"interval","everyMinutes":60,"startAt"?:...}, {"kind":"weekly","days":[1,2,3,4,5],"times":["09:00","18:00"]} (0=Sun..6=Sat), or {"kind":"monthly","dayOfMonth":1..31 or -1,"times":["09:00"]}.'),
      runKind: string("script or prompt."),
      runtime: string("For runKind=script: bash, node or python3.", false),
      script: string("For runKind=script: full script source code (1-32000 chars).", false),
      trigger: string("For runKind=script: always, on_change, on_output or on_alert.", false),
      prompt: string("For runKind=prompt (required): instruction for yourself. For runKind=script (optional): how to interpret/summarize output.", false),
      timeoutSec: string("For runKind=script (optional): timeout in seconds (5-300, default 60).", false),
      projectId: string("Optional exact projectId from list_sessions to run in that project root. Omit for standalone schedules.", false),
      scheduleId: { ...schedule, required: false },
      version: string("Current version number when editing an existing schedule.", false),
    },
  },
  {
    name: "remove_schedule",
    description: "Propose removing an approved schedule for user confirmation.",
    params: { scheduleId: schedule, version: string("Current version number.") },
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
  schedules(): unknown[];
  sources: Map<string, BotSource>;
  listed?: Map<string, BotSource>;
}

export function botTools(context: ToolContext): SessionToolHost {
  const offered = context.voice
    ? definitions.filter(d => !d.name.includes("schedule") && !d.name.includes("watch") && d.name !== "remember")
    : definitions;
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
        if (name === "list_schedules") return { text: JSON.stringify(context.schedules()) };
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

function parseTimestamp(value: unknown): number {
  if (typeof value === "number" && Number.isFinite(value)) return Math.trunc(value);
  if (typeof value === "string" && ISO_OFFSET_RE.test(value.trim())) return Date.parse(value.trim());
  return NaN;
}

function parseTimingArg(raw: unknown): unknown {
  let obj: unknown = raw;
  if (typeof raw === "string") {
    try { obj = JSON.parse(raw); } catch { return null; }
  }
  if (!obj || typeof obj !== "object" || Array.isArray(obj)) return null;
  const record = obj as Record<string, unknown>;
  switch (record.kind) {
    case "once":
      return { kind: "once", at: parseTimestamp(record.at) };
    case "interval":
      return {
        kind: "interval",
        everyMinutes: Number(record.everyMinutes),
        ...(record.startAt !== undefined && record.startAt !== "" ? { startAt: parseTimestamp(record.startAt) } : {}),
      };
    case "weekly":
      return {
        kind: "weekly",
        days: Array.isArray(record.days) ? record.days.map(Number) : record.days,
        times: record.times,
      };
    case "monthly":
      return {
        kind: "monthly",
        dayOfMonth: Number(record.dayOfMonth),
        times: record.times,
      };
    default:
      return null;
  }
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
    case "propose_schedule": {
      const timing = parseTimingArg(args.timing);
      const runKind = args.runKind;
      let run: unknown;
      if (runKind === "script") {
        run = {
          kind: "script",
          runtime: args.runtime,
          script: args.script,
          trigger: args.trigger,
          ...(typeof args.prompt === "string" && args.prompt.trim() ? { prompt: args.prompt } : {}),
          ...(args.timeoutSec !== undefined && args.timeoutSec !== "" ? { timeoutSec: Number(args.timeoutSec) } : {}),
        };
      } else if (runKind === "prompt") {
        run = { kind: "prompt", prompt: args.prompt };
      }
      const projectId = typeof args.projectId === "string" && args.projectId.trim() ? args.projectId.trim() : undefined;
      const scheduleId = typeof args.scheduleId === "string" && args.scheduleId.trim() ? args.scheduleId.trim() : undefined;
      return {
        kind: "schedule",
        schedule: {
          name: args.name,
          ...(projectId ? { projectId } : {}),
          timeZone: args.timeZone,
          timing,
          run,
        },
        ...(scheduleId ? { scheduleId, version: Number(args.version) } : {}),
      };
    }
    case "remove_schedule":
      return { kind: "removeSchedule", scheduleId: args.scheduleId, version: Number(args.version) };
  }
}
