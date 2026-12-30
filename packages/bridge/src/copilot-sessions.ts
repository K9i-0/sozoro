import { existsSync, realpathSync } from "node:fs";
import { tmpdir } from "node:os";
import { isRecord, stringOr } from "./acp-protocol.js";
import type { AcpCatalog, AcpRecentSession } from "./acp-provider.js";
import { AcpRpcClient, buildAcpInitializeParams, type AcpTransport } from "./acp-transport.js";
import {
  buildCopilotCatalog,
  parseCopilotConfig,
  rememberCopilotEfforts,
  replaceCopilotEfforts,
} from "./copilot-config.js";
import { acpTranscriptRow } from "./acp-transcript.js";
import {
  COPILOT_AUTH_REQUIRED_MESSAGE,
  CopilotProcess,
  createCopilotTransport,
  isCopilotAuthError,
  titleWithoutInitialContext,
} from "./copilot-process.js";
import type { ClientMessage } from "./parser.js";
import {
  withRecentSessionMetadataSearchMatch,
  type RecentSessionSearchMatch,
} from "./recent-session-search.js";
import type { BridgeWebSocketServer } from "./websocket.js";
import { normalizeWorktreePath, type SessionHistoryMessage } from "./sessions-index.js";

type JsonObject = Record<string, unknown>;
type AcpRequest = (method: string, params: JsonObject) => Promise<JsonObject>;
type RecentRequest = Extract<ClientMessage, { type: "list_recent_sessions" }>;

const TASK_TIMEOUT_MS = 20_000;
const TRANSCRIPT_TIMEOUT_MS = 60_000;
const MAX_PAGES = 20;
const LIST_TTL_MS = 15_000;
/**
 * Models follow the account and the CLI does not say which one is signed in,
 * so a client that asks gets a recent answer. The session list may show an
 * older one meanwhile.
 */
const CATALOG_TTL_MS = 10 * 60_000;
const CATALOG_SHOWN_MS = 6 * 60 * 60_000;

interface ShortLivedOptions {
  createTransport?: () => AcpTransport;
  timeoutMs?: number;
}

/**
 * Runs `task` against a `copilot --acp` process of its own. It must not send a
 * prompt: that would spend the user's AI credits.
 */
async function withShortLivedCopilot<T>(
  options: ShortLivedOptions,
  task: (request: AcpRequest, initialized: JsonObject) => Promise<T>,
): Promise<T> {
  const transport = (options.createTransport ?? createCopilotTransport)();
  const rpc = new AcpRpcClient(transport, { agentName: "GitHub Copilot" });
  let timer: NodeJS.Timeout | undefined;
  // A transport error also closes the client, which rejects its requests.
  transport.on("error", () => {});
  try {
    return await Promise.race([
      (async () => {
        const request: AcpRequest = (method, params) => rpc.request(method, params, 0);
        transport.start(tmpdir());
        return task(request, await request("initialize", buildAcpInitializeParams()));
      })(),
      new Promise<never>((_, reject) => {
        timer = setTimeout(
          () => reject(new Error("GitHub Copilot did not answer in time")),
          options.timeoutMs ?? TASK_TIMEOUT_MS,
        );
        timer.unref();
      }),
    ]);
  } catch (err) {
    throw isCopilotAuthError(err) ? new Error(COPILOT_AUTH_REQUIRED_MESSAGE) : err;
  } finally {
    clearTimeout(timer);
    rpc.stop();
  }
}

/** ACP lets a client call an optional method only when the agent lists it. */
function supportsSession(initialized: JsonObject, capability: "list" | "close"): boolean {
  const { agentCapabilities } = initialized;
  const session = isRecord(agentCapabilities) ? agentCapabilities.sessionCapabilities : undefined;
  return isRecord(session) && isRecord(session[capability]);
}

/**
 * What a new session offers. Copilot lists the effort levels of the current
 * model only, so an empty session is switched through all of them; the choice
 * belongs to that session and does not touch the user's default.
 */
export function fetchCopilotCatalog(options: ShortLivedOptions = {}): Promise<AcpCatalog> {
  return withShortLivedCopilot(options, async (request, initialized) => {
    const session = await request("session/new", { cwd: tmpdir(), mcpServers: [] });
    const state = parseCopilotConfig(session.configOptions);
    if (!state) throw new Error("GitHub Copilot did not report its models");
    // Kept apart from what running sessions report, perhaps for another account.
    const efforts = new Map<string, readonly string[]>();
    rememberCopilotEfforts(state.config, efforts);
    const { sessionId } = session;
    for (const model of state.config.baseModels) {
      if (model.id === state.config.baseModel) continue;
      // A model the plan cannot use is refused; it is listed without levels.
      const switched = await request("session/set_config_option", {
        sessionId, configId: "model", value: model.id,
      }).catch(() => undefined);
      const config = parseCopilotConfig(switched?.configOptions)?.config;
      if (config?.baseModel === model.id) rememberCopilotEfforts(config, efforts);
    }
    if (supportsSession(initialized, "close")) {
      await request("session/close", { sessionId }).catch(() => {
        // Best effort: a session without a prompt is not listed anyway.
      });
    }
    const agentInfo = isRecord(initialized.agentInfo) ? initialized.agentInfo : {};
    replaceCopilotEfforts(efforts);
    return buildCopilotCatalog(state, stringOr(agentInfo.version) || undefined, efforts);
  });
}

export interface CopilotSessionEntry {
  sessionId: string;
  projectPath: string;
  title?: string;
  updatedAt?: string;
}

/** Stored conversations, including those started in a terminal. */
export function listCopilotSessions(
  options: ShortLivedOptions = {},
): Promise<CopilotSessionEntry[]> {
  return withShortLivedCopilot(options, async (request, initialized) => {
    const entries: CopilotSessionEntry[] = [];
    if (!supportsSession(initialized, "list")) return entries;
    let cursor: string | undefined;
    for (let page = 0; page < MAX_PAGES; page++) {
      const result = await request("session/list", cursor ? { cursor } : {});
      for (const item of Array.isArray(result.sessions) ? result.sessions : []) {
        if (!isRecord(item)) continue;
        const sessionId = stringOr(item.sessionId);
        const projectPath = stringOr(item.cwd);
        const title = titleWithoutInitialContext(stringOr(item.title)).trim();
        const updatedAt = stringOr(item.updatedAt);
        if (!sessionId || !projectPath) continue;
        entries.push({
          sessionId,
          projectPath,
          ...(title ? { title } : {}),
          ...(updatedAt ? { updatedAt } : {}),
        });
      }
      cursor = stringOr(result.nextCursor) || undefined;
      if (!cursor) break;
    }
    return entries;
  });
}

/**
 * A stored conversation, from what `session/load` replays: the only way ACP
 * offers to read one. It costs no AI credits and leaves the session as it is,
 * also when another process has it open.
 */
export async function readCopilotTranscript(
  sessionId: string,
  cwd: string,
  options: ShortLivedOptions = {},
): Promise<SessionHistoryMessage[]> {
  const rows: SessionHistoryMessage[] = [];
  const copilot = new CopilotProcess(options);
  copilot.on("message", (message) => {
    const row = acpTranscriptRow(message);
    if (row) rows.push(row);
  });
  // Stopping it rejects the wait.
  const timer = setTimeout(() => copilot.stop(), options.timeoutMs ?? TRANSCRIPT_TIMEOUT_MS);
  try {
    copilot.start(cwd, { sessionId });
    await copilot.waitUntilReady();
    return rows;
  } finally {
    clearTimeout(timer);
    copilot.stop();
  }
}

/** Names a stored conversation; see CopilotProcess.rename(). */
export async function renameCopilotSession(
  sessionId: string,
  cwd: string,
  name: string,
  options: ShortLivedOptions = {},
): Promise<boolean> {
  const copilot = new CopilotProcess(options);
  // Stopping it settles the name.
  const timer = setTimeout(() => copilot.stop(), options.timeoutMs ?? TRANSCRIPT_TIMEOUT_MS);
  try {
    // A removed worktree, say. The conversation keeps its own folder.
    copilot.start(existsSync(cwd) ? cwd : tmpdir(), { sessionId });
    await copilot.waitUntilReady();
    return await copilot.rename(name);
  } catch (err) {
    console.warn(`[copilot] Could not rename a session: ${err instanceof Error ? err.message : err}`);
    return false;
  } finally {
    clearTimeout(timer);
    copilot.stop();
  }
}

/** Recent-session row in the shape the session list sends to clients. */
export interface CopilotRecentSession extends AcpRecentSession {
  provider: "copilot";
  firstPrompt: string;
  created: string;
  gitBranch: string;
  resumeCwd?: string;
  isSidechain: false;
  searchMatch?: RecentSessionSearchMatch;
}

function realPath(path: string): string {
  try {
    return realpathSync(path);
  } catch {
    return path;
  }
}

export function copilotRecentSessions(
  entries: CopilotSessionEntry[],
  filter: {
    projectPath?: string;
    searchQuery?: string;
    archivedSessionIds?: ReadonlySet<string>;
    worktrees?: ReadonlyMap<string, { projectPath: string; worktreeBranch: string }>;
  } = {},
): CopilotRecentSession[] {
  const query = filter.searchQuery?.trim();
  // A terminal session records the resolved folder, the app may use a symlink.
  const requested = filter.projectPath;
  const resolved = new Map<string, string>();
  const resolve = (path: string): string => {
    const known = resolved.get(path) ?? realPath(path);
    resolved.set(path, known);
    return known;
  };
  const requestedReal = requested && resolve(requested);
  const rows: CopilotRecentSession[] = [];
  for (const entry of entries) {
    if (filter.archivedSessionIds?.has(entry.sessionId)) continue;
    const worktree = filter.worktrees?.get(entry.sessionId);
    let projectPath = worktree?.projectPath ?? normalizeWorktreePath(entry.projectPath);
    const isWorktree = projectPath !== entry.projectPath;
    if (requested && projectPath !== requested) {
      if (resolve(projectPath) !== requestedReal) continue;
      projectPath = requested;
    }
    const modified = entry.updatedAt ?? new Date(0).toISOString();
    const row = withRecentSessionMetadataSearchMatch<CopilotRecentSession>({
      provider: "copilot",
      sessionId: entry.sessionId,
      projectPath,
      ...(entry.title ? { name: entry.title } : {}),
      firstPrompt: entry.title ?? "",
      created: modified,
      modified,
      gitBranch: worktree?.worktreeBranch ?? "",
      ...(isWorktree && existsSync(entry.projectPath) ? { resumeCwd: entry.projectPath } : {}),
      isSidechain: false,
    }, query);
    if (!query || row.searchMatch) rows.push(row);
  }
  return rows.sort((a, b) => b.modified.localeCompare(a.modified));
}

/** What one Bridge has read from the CLI. */
export class CopilotCache {
  private catalogRead: Promise<AcpCatalog> | undefined;
  private lastCatalog: { at: number; value: AcpCatalog } | undefined;
  /** Names being stored, which the CLI does not list yet. */
  private readonly newNames = new Map<string, { name: string }>();
  private lastRename: Promise<unknown> = Promise.resolve();
  private listRead: { at: number; value: Promise<CopilotSessionEntry[]> } | undefined;

  constructor(
    private readonly readCatalog: () => Promise<AcpCatalog> = fetchCopilotCatalog,
    private readonly readSessions: () => Promise<CopilotSessionEntry[]> = listCopilotSessions,
    private readonly storeName: typeof renameCopilotSession = renameCopilotSession,
  ) {}

  cachedCatalog(maxAgeMs = CATALOG_SHOWN_MS): AcpCatalog | undefined {
    const last = this.lastCatalog;
    return last && Date.now() - last.at < maxAgeMs ? last.value : undefined;
  }

  catalog(): Promise<AcpCatalog> {
    const cached = this.cachedCatalog(CATALOG_TTL_MS);
    if (cached) return Promise.resolve(cached);
    this.catalogRead ??= this.readCatalog()
      .then(
        (value) => {
          this.lastCatalog = { at: Date.now(), value };
          return value;
        },
        (err: unknown) => {
          // Signed out, say: the old models are no longer on offer.
          this.lastCatalog = undefined;
          throw err;
        },
      )
      .finally(() => {
        this.catalogRead = undefined;
      });
    return this.catalogRead;
  }

  async sessions(): Promise<CopilotSessionEntry[]> {
    const entries = await this.storedSessions();
    if (this.newNames.size === 0) return entries;
    return entries.map((entry) => {
      const title = this.newNames.get(entry.sessionId)?.name;
      return title ? { ...entry, title } : entry;
    });
  }

  /**
   * The list shows the new name at once: a client asks for it right away.
   * Names are stored one after the other, so that the last one stays.
   */
  rename(sessionId: string, name: string): Promise<boolean> {
    const newName = { name };
    this.newNames.set(sessionId, newName);
    const stored = this.lastRename.then(() => this.storeNewName(sessionId, newName));
    this.lastRename = stored.catch(() => {});
    return stored;
  }

  private async storeNewName(sessionId: string, newName: { name: string }): Promise<boolean> {
    // A newer name is on its way.
    if (this.newNames.get(sessionId) !== newName) return false;
    try {
      const find = async () => (await this.storedSessions()).find((item) => item.sessionId === sessionId);
      let entry = await find();
      if (!entry) {
        // The list can be older than the conversation.
        this.forgetSessions();
        entry = await find();
      }
      return entry ? await this.storeName(sessionId, entry.projectPath, newName.name) : false;
    } finally {
      if (this.newNames.get(sessionId) === newName) this.newNames.delete(sessionId);
      this.forgetSessions();
    }
  }

  private storedSessions(): Promise<CopilotSessionEntry[]> {
    if (!this.listRead || Date.now() - this.listRead.at > LIST_TTL_MS) {
      this.listRead = {
        at: Date.now(),
        // The other providers' sessions are listed regardless.
        value: this.readSessions().catch((err: unknown) => {
          console.warn(
            `[ws] Failed to list GitHub Copilot sessions: ${err instanceof Error ? err.message : err}`,
          );
          return [];
        }),
      };
    }
    return this.listRead.value;
  }

  forgetSessions(): void {
    this.listRead = undefined;
  }
}

const caches = new WeakMap<BridgeWebSocketServer, CopilotCache>();

function cacheOf(server: BridgeWebSocketServer): CopilotCache {
  let cache = caches.get(server);
  if (!cache) caches.set(server, (cache = new CopilotCache()));
  return cache;
}

export function cachedCopilotCatalog(server: BridgeWebSocketServer): AcpCatalog | undefined {
  return cacheOf(server).cachedCatalog();
}

export function forgetCopilotSessions(server: BridgeWebSocketServer): void {
  cacheOf(server).forgetSessions();
}

export function renameStoredCopilotSession(
  server: BridgeWebSocketServer,
  sessionId: string,
  name: string,
): Promise<boolean> {
  return cacheOf(server).rename(sessionId, name);
}

/** Not taken from a running session: that one reports its own model, not the default. */
export function copilotCatalog(server: BridgeWebSocketServer): Promise<AcpCatalog> {
  return cacheOf(server).catalog();
}

export async function listRecentCopilotSessions(
  server: BridgeWebSocketServer,
  request: RecentRequest,
): Promise<CopilotRecentSession[]> {
  if (!server.isAcpAvailable("copilot")) return [];
  return copilotRecentSessions(await cacheOf(server).sessions(), {
    projectPath: request.projectPath,
    searchQuery: request.searchQuery,
    archivedSessionIds: server.archiveStore.archivedIds(),
    worktrees: server.worktreeStore.getAll(),
  });
}
