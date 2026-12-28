import { existsSync } from "node:fs";
import { acpProvider, acpProviderIds, isAcpProvider } from "../acp-provider-registry.js";
import type { AcpProviderId } from "../acp-provider.js";
import { readAntigravityTranscriptFile } from "../antigravity-sessions.js";
import { readCopilotTranscript } from "../copilot-sessions.js";
import type { Provider } from "../parser.js";
import type { SessionTranscriptEntry } from "../session-messaging.js";
import {
  getAllRecentSessions,
  getCodexSessionHistory,
  getSessionHistory,
  type SessionHistoryMessage,
} from "../sessions-index.js";
import type { BridgeWebSocketServer } from "../websocket.js";
import { getCodexThreadHistory } from "../websocket/session-history.js";
import {
  BotError,
  type BotOperation,
  type BotPastSession,
  type BotRecord,
  type BotSource,
  requireBot,
} from "./protocol.js";
import { type BotProject, type BotScope, sameRoots, workerProjectName } from "./scope.js";
import { type BotStore, waitingForReply } from "./store.js";

export interface PastSessionQuery {
  projectId?: string;
  provider?: Provider;
  query?: string;
  incompleteOnly?: boolean;
  limit?: number;
}

export interface PastSessionReadResult {
  session: BotPastSession;
  source: BotSource;
  messages: SessionTranscriptEntry[];
  transcriptAvailable: boolean;
  handoffContext: {
    projectId: string;
    projectName: string;
    provider: Provider;
    conversationId?: string;
    worktreePath?: string;
    originalPrompt?: string;
    lastOperationStatus?: BotOperation["status"];
    interruptedReason?: BotOperation["interruptedReason"];
    lastReplyPreview?: string;
  };
}

interface ProviderHistoryRow {
  provider: Provider;
  conversationId: string;
  projectPath: string;
  worktreePath?: string;
  name?: string;
  summary?: string;
  firstPrompt?: string;
  lastPrompt?: string;
  lastAssistantText?: string;
  updatedAt: number;
}

function parseTimestamp(value: unknown): number {
  if (typeof value === "number" && Number.isFinite(value)) return value;
  if (typeof value === "string") {
    const parsed = Date.parse(value);
    if (Number.isFinite(parsed)) return parsed;
  }
  return 0;
}

function historyMessageText(msg: SessionHistoryMessage): string {
  if (typeof msg.content === "string") return msg.content.trim();
  if (!Array.isArray(msg.content)) return "";
  const parts: string[] = [];
  for (const block of msg.content) {
    if (!block || typeof block !== "object") continue;
    if (block.type === "text" && typeof block.text === "string" && block.text.trim()) {
      parts.push(block.text.trim());
    }
  }
  return parts.join("\n").trim();
}

function historyToTranscript(messages: SessionHistoryMessage[], limit: number): SessionTranscriptEntry[] {
  const entries: SessionTranscriptEntry[] = [];
  for (const msg of messages) {
    if ((msg.role !== "user" && msg.role !== "assistant") || msg.isMeta) continue;
    const text = historyMessageText(msg);
    if (!text) continue;
    entries.push({
      role: msg.role,
      text: text.slice(0, 1500),
    });
  }
  return entries.slice(-limit);
}

/** A conversation as its CLI has stored it. */
async function storedHistory(
  server: BridgeWebSocketServer, provider: Provider, conversationId: string, cwd: string,
): Promise<SessionHistoryMessage[]> {
  switch (provider) {
    case "codex": return getCodexThreadHistory(server, conversationId, cwd);
    case "claude": return getSessionHistory(conversationId);
    case "antigravity": return readAntigravityTranscriptFile(conversationId, { cwd });
    case "copilot": return readCopilotTranscript(conversationId, cwd);
  }
}

/** Require a saved prompt and answer for this turn, even on resumed threads. */
export async function hasSavedWorkerTurn(
  server: BridgeWebSocketServer, provider: Provider, conversationId: string, cwd: string, marker: string,
): Promise<boolean> {
  if (!existsSync(cwd)) return false;
  const history = await storedHistory(server, provider, conversationId, cwd);
  let answered = false;
  for (let i = history.length - 1; i >= 0; i--) {
    const msg = history[i];
    if (msg.isMeta) continue;
    if (msg.role === "assistant" && historyMessageText(msg)) answered = true;
    if (msg.role === "user") return answered && historyMessageText(msg).includes(` ${marker}]`);
  }
  return false;
}

function checkRestorable(
  project: BotProject,
  conversationId?: string,
  worktreePath?: string,
  rootPath?: string,
): { restorable: boolean; unrecoverableReason?: string } {
  if (!conversationId) {
    return { restorable: false, unrecoverableReason: "conversation_id_missing" };
  }
  const effectivePath = worktreePath && (rootPath || existsSync(worktreePath))
    ? worktreePath : rootPath ?? project.roots[0];
  if (!effectivePath || !existsSync(effectivePath)) {
    return { restorable: false, unrecoverableReason: "workspace_missing" };
  }
  return { restorable: true };
}

function operationProvider(op: BotOperation): Provider | undefined {
  const provider = op.target?.provider ?? (op.action.kind === "start" || op.action.kind === "resume" ? op.action.provider : undefined);
  return provider;
}

function operationProjectId(op: BotOperation): string | undefined {
  return op.target?.projectId ?? (op.action.kind === "start" || op.action.kind === "resume" ? op.action.projectId : undefined);
}

function operationConversationId(op: BotOperation): string | undefined {
  return op.target?.conversationId ?? (op.action.kind === "resume" ? op.action.conversationId : undefined);
}

function operationPrompt(op: BotOperation): string | undefined {
  if ("prompt" in op.action && typeof op.action.prompt === "string" && op.action.prompt.trim()) {
    return op.action.prompt.trim();
  }
  return undefined;
}

function findLiveSession(
  server: BridgeWebSocketServer,
  provider: Provider,
  conversationId?: string,
): { id: string; status: string; name?: string; lastMessage?: string; worktreePath?: string } | undefined {
  if (!conversationId) return undefined;
  for (const summary of server.sessionManager.list()) {
    const info = server.sessionManager.get(summary.id);
    if (!info || !info.process.isRunning || info.status === "starting") continue;
    if (info.provider === provider && info.claudeSessionId === conversationId) {
      return {
        id: info.id,
        status: info.status,
        name: info.name,
        lastMessage: summary.lastMessage,
        worktreePath: info.worktreePath,
      };
    }
  }
  return undefined;
}

/**
 * Synchronously recovers all in-scope past/interrupted sessions known to this
 * bot's durable operation ledger. Works immediately after Bridge restart even
 * before provider indexes finish warming up.
 */
export function ledgerPastSessions(
  server: BridgeWebSocketServer,
  store: BotStore,
  scope: BotScope,
  bot: BotRecord,
): BotPastSession[] {
  const projects = scope.projects(bot);
  if (!projects.length) return [];
  const projectsById = new Map(projects.map(p => [p.id, p]));
  const grouped = new Map<string, {
    provider: Provider;
    conversationId?: string;
    project: BotProject;
    ops: BotOperation[];
  }>();

  for (const op of store.operations) {
    if (op.botId !== bot.id) continue;
    if (op.status === "proposed" || op.status === "cancelled" || op.status === "expired") continue;
    if (op.action.kind !== "start" && op.action.kind !== "send" && op.action.kind !== "resume") continue;
    const provider = operationProvider(op);
    const projectId = operationProjectId(op);
    if (!provider || !projectId) continue;
    const project = projectsById.get(projectId);
    if (!project) continue;
    if (op.roots && !sameRoots(op.roots, project.roots)) continue;
    const conversationId = operationConversationId(op);
    if (conversationId && store.privateThreads.has(conversationId)) continue;

    const key = conversationId ? `${provider}:${conversationId}` : `op:${op.id}`;
    const entry = grouped.get(key) ?? { provider, conversationId, project, ops: [] };
    entry.ops.push(op);
    grouped.set(key, entry);
  }

  const results: BotPastSession[] = [];
  for (const { provider, conversationId, project, ops } of grouped.values()) {
    ops.sort((a, b) => a.createdAt - b.createdAt);
    const latest = ops[ops.length - 1];
    const startOp = ops.find(op => op.action.kind === "start");
    const rootPath = latest.workerRoot ?? (conversationId ? scope.workerRoot(provider, conversationId) : undefined);
    const lastWithPrompt = [...ops].reverse().find(op => operationPrompt(op));
    const lastWithReply = [...ops].reverse().find(op => typeof op.reply === "string" && op.reply.trim());
    const worktreePath = [...ops].reverse().find(op => op.worktreePath)?.worktreePath;
    const live = findLiveSession(server, provider, conversationId);
    const owned = Boolean(
      startOp ||
      (conversationId && store.worker(provider, conversationId)?.botId === bot.id),
    );
    const state: BotPastSession["state"] = live
      ? "live"
      : latest.status === "unknown" || latest.status === "failure" || waitingForReply(latest)
        ? "interrupted"
        : "completed";
    const restorableCheck = live
      ? { restorable: true }
      : checkRestorable(project, conversationId, worktreePath, rootPath);
    const name = live?.name?.trim() ||
      [...ops].reverse().find(op => op.target?.name?.trim())?.target?.name?.trim() ||
      `${provider}-${conversationId?.slice(0, 8) ?? latest.id.slice(0, 8)}`;
    const originalPrompt = operationPrompt(lastWithPrompt ?? latest)?.slice(0, 400);
    const lastMessage = (live?.lastMessage ?? lastWithReply?.reply ?? latest.error)?.slice(0, 300);

    results.push({
      provider,
      ...(conversationId ? { conversationId } : {}),
      projectId: project.id,
      projectName: workerProjectName(project.name, rootPath),
      name,
      ...(live?.worktreePath ?? worktreePath ? { worktreePath: live?.worktreePath ?? worktreePath } : {}),
      ...(live ? { liveSessionId: live.id, liveStatus: live.status } : {}),
      owned,
      previouslyAuthorized: true,
      state,
      ...(originalPrompt ? { originalPrompt } : {}),
      lastOperationId: latest.id,
      lastOperationStatus: latest.status,
      ...(latest.issueDismissed ? { issueDismissed: true } : {}),
      ...(latest.interruptedReason ? { interruptedReason: latest.interruptedReason } : {}),
      ...(lastMessage ? { lastMessage } : {}),
      updatedAt: latest.updatedAt,
      ...restorableCheck,
    });
  }

  return results;
}

async function fetchProviderHistory(
  server: BridgeWebSocketServer,
  providerFilter?: Provider,
): Promise<ProviderHistoryRow[]> {
  const archivedSessionIds = server.archiveStore?.archivedIds?.() ?? new Set<string>();
  const rows: ProviderHistoryRow[] = [];

  const loadCodex = async () => {
    if (providerFilter && providerFilter !== "codex") return;
    try {
      const listing = typeof server.listRecentCodexSessions === "function"
        ? await server.listRecentCodexSessions({
            type: "list_recent_sessions",
            provider: "codex",
            limit: 60,
            offset: 0,
          })
        : await getAllRecentSessions({
            provider: "codex",
            limit: 60,
            offset: 0,
            archivedSessionIds,
          });
      for (const raw of listing.sessions ?? []) {
        const item = raw as Record<string, unknown> | null;
        if (!item || item.provider !== "codex" || typeof item.sessionId !== "string" || typeof item.projectPath !== "string") {
          continue;
        }
        if (archivedSessionIds.has(item.sessionId)) continue;
        rows.push({
          provider: "codex",
          conversationId: item.sessionId,
          projectPath: item.projectPath,
          worktreePath: typeof item.resumeCwd === "string" && item.resumeCwd !== item.projectPath
            ? item.resumeCwd
            : undefined,
          name: typeof item.name === "string" ? item.name : undefined,
          summary: typeof item.summary === "string" ? item.summary : undefined,
          firstPrompt: typeof item.firstPrompt === "string" ? item.firstPrompt : undefined,
          lastPrompt: typeof item.lastPrompt === "string" ? item.lastPrompt : undefined,
          updatedAt: parseTimestamp(item.modified ?? item.created),
        });
      }
    } catch {
      // Provider history is best-effort; ledger entries remain available.
    }
  };

  const loadClaude = async () => {
    if (providerFilter && providerFilter !== "claude") return;
    try {
      const listing = await getAllRecentSessions({
        provider: "claude",
        limit: 60,
        offset: 0,
        archivedSessionIds,
      });
      for (const item of listing.sessions) {
        if (item.provider !== "claude" || item.isSidechain || archivedSessionIds.has(item.sessionId)) continue;
        rows.push({
          provider: "claude",
          conversationId: item.sessionId,
          projectPath: item.projectPath,
          worktreePath: item.resumeCwd && item.resumeCwd !== item.projectPath ? item.resumeCwd : undefined,
          name: item.name,
          summary: item.summary,
          firstPrompt: item.firstPrompt,
          lastPrompt: item.lastPrompt,
          updatedAt: parseTimestamp(item.modified ?? item.created),
        });
      }
    } catch {
      // Best-effort; ledger entries remain available.
    }
  };

  const loadAcp = async (provider: AcpProviderId) => {
    if (providerFilter && providerFilter !== provider) return;
    try {
      const entries = await acpProvider(provider).listRecent(server, {
        type: "list_recent_sessions",
        provider,
        limit: 60,
        offset: 0,
      });
      for (const item of entries ?? []) {
        if (!item || typeof item.sessionId !== "string" || typeof item.projectPath !== "string") continue;
        if (archivedSessionIds.has(item.sessionId)) continue;
        rows.push({
          provider,
          conversationId: item.sessionId,
          projectPath: item.projectPath,
          worktreePath: item.resumeCwd && item.resumeCwd !== item.projectPath
            ? item.resumeCwd
            : undefined,
          name: item.name,
          summary: item.summary,
          firstPrompt: item.firstPrompt,
          lastPrompt: item.lastPrompt,
          updatedAt: parseTimestamp(item.modified),
        });
      }
    } catch {
      // Best-effort; ledger entries remain available.
    }
  };

  await Promise.all([loadClaude(), loadCodex(), ...acpProviderIds.map(loadAcp)]);
  return rows;
}

export function needsInterruptionReview(item: BotPastSession) {
  return item.state === "interrupted" && !item.issueDismissed;
}

function stateRank(state: BotPastSession["state"]): number {
  switch (state) {
    case "interrupted": return 0;
    case "live": return 1;
    case "stopped": return 2;
    case "completed": return 3;
  }
}

export async function listBotPastSessions(
  server: BridgeWebSocketServer,
  store: BotStore,
  scope: BotScope,
  bot: BotRecord,
  options: PastSessionQuery = {},
): Promise<BotPastSession[]> {
  const projects = scope.projects(bot);
  if (!projects.length) return [];
  if (options.projectId && !projects.some(p => p.id === options.projectId)) {
    throw new BotError("scope_changed");
  }

  const byKey = new Map<string, BotPastSession>();
  const unkeyed: BotPastSession[] = [];
  for (const item of ledgerPastSessions(server, store, scope, bot)) {
    if (item.conversationId) byKey.set(`${item.provider}:${item.conversationId}`, item);
    else unkeyed.push(item);
  }

  const providerRows = await fetchProviderHistory(server, options.provider);
  for (const row of providerRows) {
    if (store.privateThreads.has(row.conversationId)) continue;
    const assignment = server.workspaceStore?.getAssignment?.(row.provider, row.conversationId);
    const wt = server.worktreeStore?.get?.(row.conversationId);
    const effectiveProjectPath = wt?.projectPath ?? row.projectPath;
    const effectiveWorktreePath = wt?.worktreePath ?? row.worktreePath;
    const project = scope.matchProject(
      bot,
      effectiveProjectPath,
      assignment?.rootPaths ?? [],
      assignment?.projectId,
      effectiveWorktreePath && existsSync(effectiveWorktreePath) ? effectiveWorktreePath : undefined,
    );
    if (!project) continue;

    const key = `${row.provider}:${row.conversationId}`;
    const existing = byKey.get(key);
    const summaryText = (row.summary ?? row.firstPrompt)?.slice(0, 240);
    const lastText = (row.lastAssistantText ?? row.lastPrompt ?? row.summary)?.slice(0, 300);
    if (existing) {
      if (row.name?.trim() && !existing.liveSessionId) {
        existing.name = row.name.trim();
      }
      if (summaryText && !existing.summary) existing.summary = summaryText;
      if (lastText && !existing.lastMessage) existing.lastMessage = lastText;
      if (effectiveWorktreePath && !existing.worktreePath) existing.worktreePath = effectiveWorktreePath;
      if (row.updatedAt > existing.updatedAt) existing.updatedAt = row.updatedAt;
      continue;
    }

    const live = findLiveSession(server, row.provider, row.conversationId);
    const owned = store.worker(row.provider, row.conversationId)?.botId === bot.id;
    const previouslyAuthorized = owned || scope.previouslyAuthorized(bot, row.provider, row.conversationId, project.id);
    const restorableCheck = live
      ? { restorable: true }
      : checkRestorable(project, row.conversationId, effectiveWorktreePath);
    byKey.set(key, {
      provider: row.provider,
      conversationId: row.conversationId,
      projectId: project.id,
      projectName: project.name,
      name: live?.name?.trim() || row.name?.trim() || `${row.provider}-${row.conversationId.slice(0, 8)}`,
      ...(live?.worktreePath ?? effectiveWorktreePath ? { worktreePath: live?.worktreePath ?? effectiveWorktreePath } : {}),
      ...(live ? { liveSessionId: live.id, liveStatus: live.status } : {}),
      owned,
      previouslyAuthorized,
      state: live ? "live" : "stopped",
      ...(summaryText ? { summary: summaryText } : {}),
      ...(lastText ? { lastMessage: lastText } : {}),
      updatedAt: row.updatedAt,
      ...restorableCheck,
    });
  }

  const query = options.query?.trim().toLowerCase();
  const limit = Math.min(50, Math.max(1, options.limit ?? 20));
  const merged = [...byKey.values(), ...unkeyed].filter(item => {
    if (options.projectId && item.projectId !== options.projectId) return false;
    if (options.provider && item.provider !== options.provider) return false;
    if (options.incompleteOnly) {
      const isIncomplete = needsInterruptionReview(item) ||
        (item.state === "live" && item.liveStatus !== "idle");
      if (!isIncomplete) return false;
    }
    if (query) {
      const haystack = [
        item.name,
        item.projectName,
        item.conversationId ?? "",
        item.originalPrompt ?? "",
        item.summary ?? "",
        item.lastMessage ?? "",
      ].join("\n").toLowerCase();
      if (!haystack.includes(query)) return false;
    }
    return true;
  });

  merged.sort((a, b) => {
    const rankDiff = stateRank(a.state) - stateRank(b.state);
    if (rankDiff !== 0) return rankDiff;
    return b.updatedAt - a.updatedAt;
  });

  return merged.slice(0, limit);
}

export async function resolveBotPastSession(
  server: BridgeWebSocketServer,
  store: BotStore,
  scope: BotScope,
  bot: BotRecord,
  provider: Provider,
  conversationId: string,
  projectId?: string,
): Promise<BotPastSession | undefined> {
  if (store.privateThreads.has(conversationId)) return undefined;
  const ledger = ledgerPastSessions(server, store, scope, bot).find(
    item => item.provider === provider && item.conversationId === conversationId &&
      (!projectId || item.projectId === projectId),
  );
  if (ledger) return ledger;

  const live = findLiveSession(server, provider, conversationId);
  if (live) {
    const target = scope.targets(bot).find(t => t.sessionId === live.id);
    if (target && (!projectId || target.projectId === projectId)) {
      return {
        provider,
        conversationId,
        projectId: target.projectId,
        projectName: target.projectName,
        name: target.name,
        ...(live.worktreePath ? { worktreePath: live.worktreePath } : {}),
        liveSessionId: target.sessionId,
        liveStatus: target.status,
        owned: target.owned,
        previouslyAuthorized: Boolean(target.previouslyAuthorized),
        state: "live",
        lastMessage: target.lastMessage?.slice(0, 300),
        updatedAt: target.checkedAt,
        restorable: true,
      };
    }
  }

  const all = await listBotPastSessions(server, store, scope, bot, { provider, projectId, limit: 50 });
  return all.find(item => item.provider === provider && item.conversationId === conversationId);
}

export async function readBotPastSession(
  server: BridgeWebSocketServer,
  store: BotStore,
  scope: BotScope,
  bot: BotRecord,
  provider: Provider,
  conversationId: string,
  limit = 12,
): Promise<PastSessionReadResult> {
  requireBot(!store.privateThreads.has(conversationId), "scope_changed");
  const session = await resolveBotPastSession(server, store, scope, bot, provider, conversationId);
  requireBot(session, "scope_changed");

  const project = scope.project(bot, session.projectId, false);
  const cwd = scope.resumeRoot(provider, conversationId, project) ?? project.roots[0];
  const clampedLimit = Math.min(30, Math.max(1, limit));
  let messages: SessionTranscriptEntry[] = [];
  let transcriptAvailable = false;

  if (session.liveSessionId) {
    messages = server.sessionManager.sessionMessengerHost().recent(session.liveSessionId, clampedLimit).map(entry => ({
      role: entry.role,
      text: entry.text.slice(0, 1500),
    }));
    transcriptAvailable = messages.length > 0;
  }

  if (!transcriptAvailable) {
    try {
      const raw = provider === "codex" && typeof server.getActiveCodexProcess !== "function"
        ? await getCodexSessionHistory(conversationId)
        : await storedHistory(server, provider, conversationId,
          isAcpProvider(provider) ? session.worktreePath ?? cwd : cwd);
      messages = historyToTranscript(raw, clampedLimit);
      transcriptAvailable = messages.length > 0;
    } catch {
      transcriptAvailable = false;
    }
  }

  const latestOp = store.latestForConversation(bot.id, provider, conversationId);
  const source: BotSource = {
    sessionId: session.liveSessionId ?? conversationId,
    provider,
    conversationId,
    name: session.name,
    projectId: session.projectId,
    projectName: session.projectName,
    checkedAt: Date.now(),
  };

  return {
    session,
    source,
    messages,
    transcriptAvailable,
    handoffContext: {
      projectId: session.projectId,
      projectName: session.projectName,
      provider,
      conversationId,
      ...(session.worktreePath ? { worktreePath: session.worktreePath } : {}),
      ...(session.originalPrompt ? { originalPrompt: session.originalPrompt } : {}),
      ...(latestOp?.status ? { lastOperationStatus: latestOp.status } : {}),
      ...(latestOp?.interruptedReason ? { interruptedReason: latestOp.interruptedReason } : {}),
      ...(latestOp?.reply ? { lastReplyPreview: latestOp.reply.slice(0, 500) } : {}),
    },
  };
}
