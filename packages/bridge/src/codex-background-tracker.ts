import type { BackgroundTaskInfo } from "./parser.js";

/**
 * Tracks live Codex background work: unified-exec terminals and child agent
 * threads.
 *
 * Codex app-server has no dedicated background-task event: a thread goes idle
 * when its turn completes even while a unified-exec terminal or child agent
 * keeps running, and during a turn a yielded terminal or spawned subagent runs
 * alongside the main turn. We derive the live set from item, child-thread, and
 * `thread/backgroundTerminals/list` signals:
 *
 * - Unified-exec terminals (`commandExecution` with `source: unifiedExecStartup`
 *   and a `processId`) start as foreground so normal synchronous commands do not
 *   flicker in the background bar. Once the model moves on to another item,
 *   interacts with the terminal, or finishes the turn while the command is still
 *   running, it is reported as `codex_terminal` until `item/completed`.
 * - Child agents are registered from `subAgentActivity` (multi-agent v2),
 *   `collabAgentToolCall` (multi-agent v1), and child `thread/started`
 *   notifications, and reported as `codex_agent` while active — including during
 *   the turn that spawned them. Child-thread notifications are consumed so they
 *   never drive the parent session's status, while live tool/commentary activity
 *   feeds `lastToolName` and `summary`.
 */
interface TrackedTerminal {
  turnId: string | null;
  command: string;
  detached: boolean;
}

interface TrackedChildAgent {
  active: boolean;
  /**
   * Multi-agent v2 emits an initial `thread/status/changed: idle` right after
   * `subAgentActivity(started)` and immediately before `active` / `turn/started`.
   * Ignore idle transitions until the child has actually started running.
   */
  seenTurnOrActive: boolean;
  nickname?: string;
  role?: string;
  summary?: string;
  lastToolName?: string;
}

export interface SeededBackgroundTerminal {
  itemId: string;
  command?: string | null;
}

const MAX_DESCRIPTION_LENGTH = 200;

/** Items that do not mean the model has moved past an in-flight command. */
const NON_PROGRESS_ITEM_TYPES = new Set([
  "usermessage",
  "user",
  "userinput",
  "contextcompaction",
  "hookprompt",
]);

const SHELL_WRAPPER_RE = /^\/(?:usr\/)?bin\/(?:zsh|bash|sh)\s+-\S*c\s+([\s\S]+)$/;

export class CodexBackgroundTracker {
  private readonly terminals = new Map<string, TrackedTerminal>();
  private readonly children = new Map<string, TrackedChildAgent>();
  private activeTurnId: string | null = null;

  constructor(private readonly ownThreadId: () => string | null) {}

  /**
   * Observe a notification. Returns true when it belongs to a child agent
   * thread: the caller must not treat it as its own thread's activity.
   */
  observe(method: string, params: Record<string, unknown>): boolean {
    const ownThreadId = this.ownThreadId();
    if (!ownThreadId) return false;

    if (method === "thread/started") {
      const thread = asRecord(params.thread);
      const id = stringValue(thread?.id);
      if (!id || id === ownThreadId) return false;
      const parentId = stringValue(thread?.parentThreadId);
      if (parentId !== ownThreadId && !(parentId && this.children.has(parentId))) {
        return this.children.has(id);
      }
      const existing = this.children.get(id);
      const nickname = stringValue(thread?.agentNickname) ?? existing?.nickname;
      const role = stringValue(thread?.agentRole) ?? existing?.role;
      this.children.set(id, {
        active: true,
        seenTurnOrActive: true,
        ...(nickname ? { nickname } : {}),
        ...(role ? { role } : {}),
        ...(existing?.summary ? { summary: existing.summary } : {}),
        ...(existing?.lastToolName ? { lastToolName: existing.lastToolName } : {}),
      });
      return true;
    }

    const threadId = notificationThreadId(params);
    if (threadId && threadId !== ownThreadId) {
      const child = this.children.get(threadId);
      if (!child) return false;
      this.observeChild(threadId, child, method, params);
      return true;
    }

    switch (method) {
      case "turn/started":
        this.activeTurnId = stringValue(asRecord(params.turn)?.id) ?? "";
        break;
      case "turn/completed":
        this.activeTurnId = null;
        for (const terminal of this.terminals.values()) {
          terminal.detached = true;
        }
        break;
      case "item/commandExecution/terminalInteraction": {
        const itemId = stringValue(params.itemId);
        const terminal = itemId ? this.terminals.get(itemId) : undefined;
        if (terminal) terminal.detached = true;
        break;
      }
      case "item/started": {
        const item = asRecord(params.item);
        const itemType = normalize(item?.type);
        const itemId = stringValue(item?.id);
        const turnId = stringValue(params.turnId) ?? this.activeTurnId;
        if (
          itemType &&
          !NON_PROGRESS_ITEM_TYPES.has(itemType) &&
          this.isCurrentTurn(turnId)
        ) {
          this.markOtherTerminalsDetached(itemId);
        }
        if (itemType === "subagentactivity") {
          this.observeSubAgentActivity(item, ownThreadId);
          break;
        }
        if (itemType === "collabagenttoolcall") {
          this.observeCollabAgentToolCall(item, ownThreadId);
          break;
        }
        if (!isCommandExecution(item)) break;
        if (!itemId) break;
        if (normalize(item?.source) !== "unifiedexecstartup") break;
        if (!stringValue(item?.processId)) break;
        this.terminals.set(itemId, {
          turnId,
          command: extractTerminalCommand(item),
          detached: !this.isCurrentTurn(turnId),
        });
        break;
      }
      case "item/completed": {
        const item = asRecord(params.item);
        const itemType = normalize(item?.type);
        if (itemType === "subagentactivity") {
          this.observeSubAgentActivity(item, ownThreadId);
          break;
        }
        if (itemType === "collabagenttoolcall") {
          this.observeCollabAgentToolCall(item, ownThreadId);
          break;
        }
        if (!isCommandExecution(item)) break;
        const itemId = stringValue(item?.id);
        if (itemId) this.terminals.delete(itemId);
        break;
      }
    }
    return false;
  }

  /**
   * Seed terminals discovered from `thread/backgroundTerminals/list` (e.g.
   * right after `thread/resume` on an idle thread). Existing tracked terminals
   * are kept intact.
   */
  seedTerminals(entries: ReadonlyArray<SeededBackgroundTerminal>): void {
    for (const entry of entries) {
      const itemId = stringValue(entry.itemId);
      if (!itemId || this.terminals.has(itemId)) continue;
      this.terminals.set(itemId, {
        turnId: null,
        command: stringValue(entry.command) ?? "",
        detached: true,
      });
    }
  }

  /** Live background work (detached terminals and active child agents). */
  tasks(): BackgroundTaskInfo[] {
    const tasks: BackgroundTaskInfo[] = [];
    for (const [itemId, terminal] of this.terminals) {
      if (!terminal.detached && this.isCurrentTurn(terminal.turnId)) continue;
      tasks.push({
        taskId: itemId,
        taskType: "codex_terminal",
        ...(terminal.command
          ? { description: truncate(terminal.command) }
          : {}),
      });
    }
    for (const [threadId, child] of this.children) {
      if (!child.active) continue;
      const label = child.nickname ?? child.role;
      tasks.push({
        taskId: threadId,
        taskType: "codex_agent",
        ...(label ? { description: truncate(label) } : {}),
        ...(child.role ? { subagentType: child.role } : {}),
        ...(child.summary ? { summary: truncate(child.summary) } : {}),
        ...(child.lastToolName ? { lastToolName: child.lastToolName } : {}),
      });
    }
    return tasks;
  }

  reset(): void {
    this.terminals.clear();
    this.children.clear();
    this.activeTurnId = null;
  }

  private isCurrentTurn(turnId: string | null): boolean {
    return this.activeTurnId !== null && turnId === this.activeTurnId;
  }

  private markOtherTerminalsDetached(currentItemId: string | null): void {
    for (const [id, terminal] of this.terminals) {
      if (id !== currentItemId) {
        terminal.detached = true;
      }
    }
  }

  private observeSubAgentActivity(
    item: Record<string, unknown> | undefined,
    ownThreadId: string,
  ): void {
    const agentThreadId = stringValue(item?.agentThreadId);
    if (!agentThreadId || agentThreadId === ownThreadId) return;
    const kind = normalize(item?.kind);
    const label = agentPathLabel(item?.agentPath);

    if (kind === "started" || kind === "interacted") {
      const existing = this.children.get(agentThreadId);
      const nickname = existing?.nickname ?? label ?? undefined;
      this.children.set(agentThreadId, {
        active: true,
        seenTurnOrActive: kind === "started" ? false : (existing?.seenTurnOrActive ?? false),
        ...(nickname ? { nickname } : {}),
        ...(existing?.role ? { role: existing.role } : {}),
        ...(existing?.summary ? { summary: existing.summary } : {}),
        ...(existing?.lastToolName ? { lastToolName: existing.lastToolName } : {}),
      });
      return;
    }

    if (kind === "completed" || kind === "interrupted") {
      const existing = this.children.get(agentThreadId);
      if (existing) {
        existing.active = false;
        existing.summary = undefined;
        existing.lastToolName = undefined;
      }
    }
  }

  private observeCollabAgentToolCall(
    item: Record<string, unknown> | undefined,
    ownThreadId: string,
  ): void {
    const tool = normalize(item?.tool);
    const callStatus = normalize(item?.status);
    const states = asRecord(item?.agentsStates);
    const handledIds = new Set<string>();

    if (states) {
      for (const [agentId, rawState] of Object.entries(states)) {
        if (!agentId || agentId === ownThreadId) continue;
        const status = normalize(asRecord(rawState)?.status);
        if (!status) continue;
        handledIds.add(agentId);
        if (status === "shutdown") {
          this.children.delete(agentId);
        } else if (status === "pendinginit" || status === "running") {
          this.activateChild(agentId);
        } else if (
          status === "completed" ||
          status === "errored" ||
          status === "interrupted"
        ) {
          this.deactivateChild(agentId);
        }
      }
    }

    const receivers = Array.isArray(item?.receiverThreadIds)
      ? item.receiverThreadIds
      : [];
    for (const rawId of receivers) {
      const agentId = stringValue(rawId);
      if (!agentId || agentId === ownThreadId || handledIds.has(agentId)) {
        continue;
      }
      if (tool === "closeagent") {
        this.children.delete(agentId);
      } else if (tool === "interruptagent") {
        this.deactivateChild(agentId);
      } else if (
        callStatus !== "failed" &&
        (tool === "spawnagent" ||
          tool === "sendinput" ||
          tool === "resumeagent" ||
          tool === "followuptask")
      ) {
        this.activateChild(agentId);
      }
    }
  }

  private activateChild(agentThreadId: string): void {
    const existing = this.children.get(agentThreadId);
    if (existing) {
      existing.active = true;
      return;
    }
    this.children.set(agentThreadId, {
      active: true,
      seenTurnOrActive: false,
    });
  }

  private deactivateChild(agentThreadId: string): void {
    const existing = this.children.get(agentThreadId);
    if (!existing) return;
    existing.active = false;
    existing.summary = undefined;
    existing.lastToolName = undefined;
  }

  private observeChild(
    threadId: string,
    child: TrackedChildAgent,
    method: string,
    params: Record<string, unknown>,
  ): void {
    switch (method) {
      case "thread/status/changed": {
        const status = normalize(asRecord(params.status)?.type);
        if (status === "active") {
          child.active = true;
          child.seenTurnOrActive = true;
        } else if (child.seenTurnOrActive) {
          child.active = false;
          child.summary = undefined;
          child.lastToolName = undefined;
        }
        break;
      }
      case "turn/started":
        child.active = true;
        child.seenTurnOrActive = true;
        break;
      case "turn/completed":
        child.active = false;
        child.summary = undefined;
        child.lastToolName = undefined;
        break;
      case "thread/closed":
        this.children.delete(threadId);
        break;
      case "item/started": {
        const item = asRecord(params.item);
        const ownThreadId = this.ownThreadId();
        if (ownThreadId) {
          const itemType = normalize(item?.type);
          if (itemType === "subagentactivity") {
            this.observeSubAgentActivity(item, ownThreadId);
          } else if (itemType === "collabagenttoolcall") {
            this.observeCollabAgentToolCall(item, ownThreadId);
          }
        }
        updateChildActivityFromItemStarted(child, item);
        break;
      }
      case "item/completed": {
        const item = asRecord(params.item);
        const ownThreadId = this.ownThreadId();
        if (ownThreadId) {
          const itemType = normalize(item?.type);
          if (itemType === "subagentactivity") {
            this.observeSubAgentActivity(item, ownThreadId);
          } else if (itemType === "collabagenttoolcall") {
            this.observeCollabAgentToolCall(item, ownThreadId);
          }
        }
        updateChildActivityFromItemCompleted(child, item);
        break;
      }
    }
  }
}

function updateChildActivityFromItemStarted(
  child: TrackedChildAgent,
  item: Record<string, unknown> | undefined,
): void {
  if (!item) return;
  switch (normalize(item.type)) {
    case "commandexecution": {
      child.lastToolName = "Bash";
      const command = extractTerminalCommand(item);
      if (command) child.summary = truncate(firstLine(command));
      break;
    }
    case "filechange": {
      child.lastToolName = "FileChange";
      const changes = Array.isArray(item.changes) ? item.changes : [];
      const firstPath = stringValue(asRecord(changes[0])?.path);
      if (firstPath) child.summary = truncate(firstPath);
      break;
    }
    case "mcptoolcall": {
      const server = stringValue(item.server) ?? "mcp";
      const tool = stringValue(item.tool) ?? "unknown";
      child.lastToolName = `mcp:${server}/${tool}`;
      break;
    }
    case "dynamictoolcall": {
      child.lastToolName = stringValue(item.tool) ?? "DynamicTool";
      break;
    }
    case "websearch": {
      child.lastToolName = "WebSearch";
      const query = stringValue(item.query);
      if (query) child.summary = truncate(firstLine(query));
      break;
    }
    case "imagegeneration": {
      child.lastToolName = "ImageGeneration";
      break;
    }
    case "collabagenttoolcall":
    case "subagentactivity": {
      child.lastToolName = "SubAgent";
      break;
    }
  }
}

function updateChildActivityFromItemCompleted(
  child: TrackedChildAgent,
  item: Record<string, unknown> | undefined,
): void {
  if (!item) return;
  if (normalize(item.type) === "agentmessage") {
    const phase = normalize(item.phase);
    if (phase === "commentary") {
      const text = stringValue(item.text);
      if (text) child.summary = truncate(firstLine(text));
    }
  }
}

function extractTerminalCommand(item: Record<string, unknown> | undefined): string {
  const raw = stringValue(item?.command) ?? "";
  if (!raw) return "";
  const match = SHELL_WRAPPER_RE.exec(raw);
  if (!match) return raw;
  const actions = Array.isArray(item?.commandActions) ? item.commandActions : [];
  if (actions.length === 1) {
    const actionCmd = stringValue(asRecord(actions[0])?.command);
    if (actionCmd) return actionCmd;
  }
  return stripOuterQuotes(match[1].trim());
}

function stripOuterQuotes(text: string): string {
  if (text.length >= 2) {
    const first = text[0];
    const last = text[text.length - 1];
    if ((first === "'" && last === "'") || (first === '"' && last === '"')) {
      return text.slice(1, -1);
    }
  }
  return text;
}

function agentPathLabel(value: unknown): string | null {
  const raw = stringValue(value);
  if (!raw) return null;
  const stripped = raw
    .replace(/^\/+/, "")
    .replace(/^root\//, "")
    .replace(/\/+$/, "");
  return stripped.length > 0 ? stripped : null;
}

function firstLine(text: string): string {
  for (const line of text.split(/\r?\n/)) {
    const trimmed = line.trim();
    if (trimmed) return trimmed;
  }
  return text.trim();
}

function isCommandExecution(item: Record<string, unknown> | undefined): boolean {
  return normalize(item?.type) === "commandexecution";
}

function notificationThreadId(params: Record<string, unknown>): string | null {
  const direct = stringValue(params.threadId);
  if (direct) return direct;
  const thread = stringValue(asRecord(params.thread)?.id);
  if (thread) return thread;
  return stringValue(asRecord(params.turn)?.threadId);
}

function asRecord(value: unknown): Record<string, unknown> | undefined {
  return value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : undefined;
}

function stringValue(value: unknown): string | null {
  return typeof value === "string" && value.length > 0 ? value : null;
}

function normalize(value: unknown): string {
  return typeof value === "string"
    ? value.replace(/[_\s-]/g, "").toLowerCase()
    : "";
}

function truncate(text: string): string {
  return text.length > MAX_DESCRIPTION_LENGTH
    ? `${text.slice(0, MAX_DESCRIPTION_LENGTH - 1)}…`
    : text;
}
