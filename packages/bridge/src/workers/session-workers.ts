import { randomUUID } from "node:crypto";
import { existsSync, statSync } from "node:fs";
import { basename, isAbsolute } from "node:path";
import { isAcpProvider } from "../acp-provider-registry.js";
import { hasSavedWorkerTurn } from "../bots/past-sessions.js";
import { BotError, isWorkerProvider, type WorkerProvider } from "../bots/protocol.js";
import {
  botModelEfforts,
  modelForEffort,
  settleClaudeAutoMode,
  verifyLaunchedWorker,
  workerCatalog,
} from "../bots/worker-settings.js";
import type { Provider } from "../parser.js";
import { resolvePlatformPath } from "../path-utils.js";
import { canStartClaudeSdk, SdkProcess } from "../sdk-process.js";
import type { SessionInfo } from "../session.js";
import {
  SESSION_MESSAGE_MAX_LENGTH,
  sessionMessageName,
  type SessionToolResult,
  type SessionWorkerHost,
} from "../session-messaging.js";
import type { BridgeWebSocketServer } from "../websocket.js";
import { isPathAllowed } from "../websocket/file-access.js";
import { stopSessionAndNotify } from "../websocket/handlers/session-catalog.js";
import { persistSessionName } from "../websocket/handlers/session-handoff.js";
import {
  createSessionWorker,
  type SessionWorkerLaunch,
} from "../websocket/handlers/session-start.js";
import { errorMessageOf } from "../websocket/shared.js";
import { normalizeWorkspaceRoots, workspaceForRuntimeSession } from "../websocket/workspaces.js";
import { mainCheckoutOf, worktreesRoot } from "../worktree.js";
import { holdsHookApprovals, isBridgeDataPath } from "../worktree-hook-trust.js";
import { maxWorkers } from "./limits.js";
import {
  applyWorkerPolicyToolCall,
  buildWorkerContext,
} from "./worker-context.js";
import { projectScopeKey } from "./worker-policy.js";
import type { WorkerOrigin } from "./worker-origin.js";
import type { WorkerRecord, WorkerStore } from "./worker-store.js";

const READY_TIMEOUT_MS = 120_000;
export const AUTO_CLOSE_DELAY_MS = 60_000;
const NAME_MAX_LENGTH = 80;
const PROJECTS_MAX = 40;

/** Used unless the shared worker settings name another mode. */
const DEFAULT_PERMISSION_MODES: Record<WorkerProvider, string> = {
  claude: "auto",
  codex: "autoReview",
  antigravity: "auto",
  copilot: "auto",
};

/** An error whose text is meant for the agent that called the tool. */
class WorkerStartError extends Error {}

function check(condition: unknown, message: string): asserts condition {
  if (!condition) throw new WorkerStartError(message);
}

const ERROR_TEXTS: Record<string, string> = {
  auto_unavailable:
    "Auto mode is not available for this agent. The user can choose another permission mode in the shared worker settings.",
  unsupported_model: "The agent did not accept the model.",
  unsupported_effort: "The agent did not accept the effort for this model.",
  worker_failed: "The worker did not start with the permission mode of the shared worker settings.",
  invalid_store: "The list of workers cannot be written on the Bridge machine.",
};

function describe(error: unknown): string {
  return error instanceof BotError
    ? (ERROR_TEXTS[error.message] ?? "The worker could not start.")
    : errorMessageOf(error);
}

type Parent = WorkerRecord["parent"];

/**
 * Workers that ordinary sessions start with `start_worker`
 * (docs/session-messaging.md). Workers of bots are in `bots/operations.ts`;
 * both share the limit and the settings.
 */
export class SessionWorkers implements SessionWorkerHost {
  /** Starts that have no visible session yet, by a key of their own. */
  private readonly starting = new Map<string, { name: string; sessionId?: string }>();
  /** Codex rewinds whose new thread has no id yet, by session. */
  private readonly renumbered = new WeakMap<SessionInfo, string>();

  constructor(
    private readonly server: BridgeWebSocketServer,
    private readonly store: WorkerStore,
    private readonly launch: typeof createSessionWorker = createSessionWorker,
  ) {}

  // ---- Origin ----

  isWorker(sessionId: string): boolean {
    return this.server.sessionManager.isWorker(sessionId);
  }

  parentOnly(sessionId: string): boolean {
    const session = this.server.sessionManager.get(sessionId);
    return !!session && this.recordOf(session)?.parentOnly === true;
  }

  get closesCompleted(): boolean {
    return this.store.defaults.autoCloseWorkers;
  }

  private recordOf(session: SessionInfo): WorkerRecord | undefined {
    // Keep the original restrictions until the new id has been recorded.
    const id = this.renumbered.get(session) ?? session.claudeSessionId;
    return id ? this.store.worker(session.provider, id) : undefined;
  }

  originOf(session: SessionInfo): WorkerOrigin | undefined {
    const record = this.recordOf(session);
    return record && this.originFrom(record.parent);
  }

  /** For a conversation in the history, running or not. */
  recordedOrigin(provider: Provider, conversationId: string): WorkerOrigin | undefined {
    const record = this.store.worker(provider, conversationId);
    return record && this.originFrom(record.parent);
  }

  private originFrom(parent: Parent): WorkerOrigin {
    const live = this.server.sessionManager
      .list()
      .find((session) => isConversation(session, parent));
    const name = live?.name?.trim() || parent.name;
    return {
      kind: "session",
      ...(live ? { sessionId: live.id } : {}),
      provider: parent.provider,
      ...(parent.conversationId ? { conversationId: parent.conversationId } : {}),
      ...(name ? { name } : {}),
    };
  }

  /**
   * Runtime ids last only until the Bridge or the session restarts, so
   * ownership goes by the conversations.
   */
  owns(sessionId: string, workerId: string): boolean {
    const session = this.server.sessionManager.get(sessionId);
    const worker = this.server.sessionManager.get(workerId);
    const parent = worker && this.recordOf(worker)?.parent;
    return Boolean(session && parent && isConversation(session, parent));
  }

  /** A worker goes on in another conversation: it stays the same worker. */
  continueAs(conversationId: string, session: SessionInfo): void {
    if (!this.store.worker(session.provider, conversationId)) return;
    this.renumbered.set(session, conversationId);
    this.sessionUpdated(session);
  }

  sessionUpdated(session: SessionInfo | undefined): void {
    const previous = session && this.renumbered.get(session);
    if (!previous || !session.claudeSessionId) return;
    try {
      this.store.move(session.provider, previous, session.claudeSessionId);
      this.renumbered.delete(session);
    } catch (error) {
      console.error("[workers] Could not record the new id of a worker:", error);
    }
  }

  // ---- Limit ----

  /** Session workers that are starting, busy or part of an open exchange. */
  activeWorkerIds(): Set<string> {
    const manager = this.server.sessionManager;
    const active = new Set<string>();
    for (const [key, { sessionId }] of this.starting) active.add(sessionId ?? key);
    for (const summary of manager.list()) {
      const session = manager.get(summary.id);
      if (!session || !this.recordOf(session)) continue;
      if (
        session.status !== "idle" ||
        session.backgroundTasks?.length ||
        summary.waitingForBackground ||
        manager.sessionMessenger?.hasPendingExchange(session.id)
      ) {
        active.add(session.id);
      }
    }
    return active;
  }

  private checkLimit(): void {
    const active = this.activeWorkerIds();
    for (const id of this.server.bots.operations.activeWorkerIds()) active.add(id);
    const limit = maxWorkers();
    check(
      active.size < limit,
      `${active.size} workers are already busy under this Bridge, and the limit is ${limit}. Wait for one to finish, or stop one that is no longer needed.`,
    );
  }

  // ---- start_worker ----

  async start(
    parentId: string,
    args: Record<string, unknown>,
  ): Promise<SessionToolResult> {
    const key = `starting:${randomUUID()}`;
    try {
      return await this.startWorker(key, parentId, args);
    } catch (error) {
      if (!(error instanceof WorkerStartError) || error.cause) {
        console.error(`[workers] Session ${parentId} could not start a worker:`, error);
      }
      return { text: `No worker was started. ${describe(error)}`, isError: true };
    } finally {
      this.starting.delete(key);
    }
  }

  private async startWorker(
    key: string,
    parentId: string,
    args: Record<string, unknown>,
  ): Promise<SessionToolResult> {
    const manager = this.server.sessionManager;
    const parent = manager.get(parentId);
    check(parent, "This session is not running any more.");
    check(!this.isWorker(parentId), "Workers cannot start nested workers.");
    check(
      this.store.available,
      "The list of workers on the Bridge machine is unreadable. Its user has to repair or remove it and restart the Bridge.",
    );

    const provider = providerOf(args.provider);
    const prompt = text(args.prompt);
    check(prompt, 'Give the task as "prompt".');
    check(
      prompt.length <= SESSION_MESSAGE_MAX_LENGTH,
      `The prompt has ${prompt.length} characters; the limit is ${SESSION_MESSAGE_MAX_LENGTH}. Write the details to a file and name it in the prompt.`,
    );
    const requestedName = nameOf(args.name);
    const useWorktree = args.use_worktree === true;
    const worktreeBranch = text(args.worktree_branch);
    check(
      useWorktree || !worktreeBranch,
      "worktree_branch works only together with use_worktree: true.",
    );
    check(
      !worktreeBranch || isBranchName(worktreeBranch),
      `"${worktreeBranch}" is not a valid branch name.`,
    );
    check(
      provider !== "claude" || canStartClaudeSdk(),
      "Claude is not set up for Sozoro on the Bridge machine.",
    );

    // Reserved before the first await: parallel calls must not pass the
    // limit together or take the same name.
    this.checkLimit();
    const reservation: { name: string; sessionId?: string } = {
      name: this.workerName(parent, requestedName),
    };
    this.starting.set(key, reservation);

    const project = text(args.project);
    const cross = project && this.namedPlace(project).projectPath !== parent.projectPath;
    const place = await this.resolvePlace(parent, project, useWorktree);
    const reviewMode = this.permissionMode(provider);
    const describePair = () => {
      const workspace = workspaceForRuntimeSession(this.server, parent);
      const endpoint = (projectId: string | undefined, paths: string[]) => {
        const roots = paths.map(path => {
          const real = this.server.bots.scope.allowedPath(path);
          check(real && this.allowedDirectory(path), "Project is no longer available.");
          return real;
        });
        const registered = this.registeredProjects().find(p => p.id === projectId &&
          JSON.stringify(p.roots.map(path => this.server.bots.scope.allowedPath(path))) === JSON.stringify(roots));
        return { projectId: registered?.id ?? "", roots };
      };
      return {
        source: endpoint(workspace?.projectId, workspace?.rootPaths ?? [parent.projectPath, ...(parent.additionalRoots ?? [])]),
        target: endpoint(place.workspace?.projectId, place.workspace?.rootPaths ?? [place.projectPath]),
      };
    };
    const pair = cross ? describePair() : undefined;
    const persistent = !!(pair?.source.projectId && pair.target.projectId);
    let remember = false;
    let granted = false;
    if (pair) {
      check(parent.claudeSessionId, "Wait for the parent conversation to be ready.");
      granted = persistent && this.server.workerApprovals.allows(pair);
      if (!granted) {
        const choice = await this.server.workerApprovals.ask({
          kind: "launch", requester: displayName(parent) + " · " + parentId,
          ...pair, provider, prompt, useWorktree, worktreeBranch,
          permissionMode: reviewMode,
        }, persistent);
        check(
          choice === "once" || (persistent && choice === "always"),
          "Worker launch denied or expired. Open an updated Sozoro app to review.",
        );
        remember = persistent && choice === "always";
      }
    }
    const projectKeys = this.projectKeysForPlace(place.workspace?.projectId, place.projectPath);
    const policy = this.server.workerPolicyStore.resolve({ projectKeys });
    check(
      !policy.disabledProviders.includes(provider),
      `Provider "${provider}" is disabled for workers by your worker policy.`,
    );
    const settings = await this.resolveSettings(
      provider,
      text(args.model),
      text(args.effort),
      place.projectPath,
    );
    if (isAcpProvider(provider)) await manager.prepareWorkerRelay();
    check(manager.get(parentId) === parent, "This session was stopped.");

    if (pair) {
      const fresh = await this.resolvePlace(parent, project, useWorktree);
      check(manager.get(parentId) === parent && !this.isWorker(parentId) &&
        settings.permissionMode === reviewMode && this.permissionMode(provider) === reviewMode &&
        JSON.stringify(fresh) === JSON.stringify(place) &&
        JSON.stringify(describePair()) === JSON.stringify(pair) &&
        (!granted || this.server.workerApprovals.allows(pair)) &&
        !this.server.workerPolicyStore.resolve({projectKeys}).disabledProviders.includes(provider),
        "Worker launch context changed.");
      if (remember) this.server.workerApprovals.remember(pair);
    }
    const session = await this.launch(this.server, {
      provider,
      ...place,
      useWorktree,
      ...(worktreeBranch ? { worktreeBranch } : {}),
      ...settings,
    });
    reservation.sessionId = session.id;
    const { name } = reservation;
    // Hidden until the first message is on its way: no client or other
    // session can start the first turn.
    manager.renameSession(session.id, name);
    try {
      await this.whenReady(session, settings.permissionMode);
      check(
        manager.get(session.id) === session && session.claudeSessionId,
        "The worker stopped while it was starting.",
      );
      check(manager.get(parentId) === parent, "This session was stopped.");
      check(
        this.permissionMode(provider) === settings.permissionMode,
        "The user changed the shared worker settings meanwhile.",
      );
      verifyLaunchedWorker(session, settings.permissionMode, settings);
      this.store.record({
        provider,
        conversationId: session.claudeSessionId,
        name,
        createdAt: Date.now(),
        ...(pair ? { parentOnly: true } : {}),
        parent: {
          provider: parent.provider,
          ...(parent.claudeSessionId ? { conversationId: parent.claudeSessionId } : {}),
          ...(parent.name?.trim() ? { name: parent.name.trim() } : {}),
        },
      });
      manager.releaseDeferredProcessMessages(session.id);
      check(
        manager.sessionMessenger?.startAssignment(
          parentId,
          session.id,
          prompt,
          randomUUID(),
        ),
        "The worker did not take its first message.",
      );
    } catch (error) {
      if (manager.summary(session.id)) stopSessionAndNotify(this.server, session.id);
      else this.server.destroySession(session.id);
      if (!useWorktree || !session.worktreePath) throw error;
      throw new WorkerStartError(
        `${describe(error)} The new worktree ${session.worktreePath} was left in place.`,
        { cause: error },
      );
    }
    void persistSessionName(this.server, session.id, name);
    this.server.broadcastSessionList();
    return {
      text: [
        `Started the worker "${sessionMessageName(name)}" (id ${session.id}; ${provider}). It is working on your prompt now.`,
        `Directory: ${session.worktreePath ?? session.projectPath}${session.worktreePath && session.worktreeBranch ? ` (worktree, branch ${session.worktreeBranch})` : ""}`,
        "Its final message arrives here as a new message. Do not wait or poll for it: carry on with other work or end your turn. Use send_message for more instructions, read_session to look at its progress and stop_worker to stop it.",
      ].join("\n"),
    };
  }

  private async whenReady(session: SessionInfo, permissionMode: string): Promise<void> {
    const manager = this.server.sessionManager;
    await withTimeout(session.process.waitUntilReady(), "The worker did not become ready in time.");
    if (session.process instanceof SdkProcess && permissionMode === "auto") {
      await withTimeout(
        settleClaudeAutoMode(session.process),
        "The worker did not confirm its permission mode in time.",
      );
    }
    // Codex publishes its thread id after asynchronous work of its own.
    while (manager.hasPendingMessages(session.id)) {
      await manager.waitForPendingMessages(session.id);
    }
  }

  private permissionMode(provider: WorkerProvider): string {
    return (
      this.store.defaults[provider].permissionMode ||
      DEFAULT_PERMISSION_MODES[provider]
    );
  }

  /** The arguments, then the shared settings, then the agent's own default. */
  private async resolveSettings(
    provider: WorkerProvider,
    requestedModel: string | undefined,
    requestedEffort: string | undefined,
    projectPath: string,
  ): Promise<{ model?: string; effort?: string; permissionMode: string }> {
    const defaults = this.store.defaults[provider];
    const model = requestedModel || defaults.model || undefined;
    const permissionMode = this.permissionMode(provider);
    // A pair saved together was validated then, and stays usable while the
    // list of models is not available.
    const inherits = !requestedModel || requestedModel === defaults.model;
    if (!requestedModel && !requestedEffort) {
      return {
        ...(model ? { model } : {}),
        ...(modelForEffort(provider, model) && defaults.effort ? { effort: defaults.effort } : {}),
        permissionMode,
      };
    }
    const listed = modelForEffort(provider, model);
    check(
      listed,
      'Give the "model" too: whether the effort works depends on it, and the user has set no default model.',
    );
    const { efforts, models } = await this.modelEfforts(provider, listed, projectPath);
    if (requestedModel) {
      check(
        efforts,
        `The model "${requestedModel}" is not available for ${provider}.${models.length ? ` Available: ${models.join(", ")}.` : ""}`,
      );
    }
    if (requestedEffort) {
      check(
        efforts?.includes(requestedEffort),
        `The effort "${requestedEffort}" is not available for the model "${listed}".${efforts?.length ? ` Available: ${efforts.join(", ")}.` : ""}`,
      );
    }
    const effort =
      requestedEffort ||
      (defaults.effort && (inherits || efforts?.includes(defaults.effort))
        ? defaults.effort
        : undefined);
    return {
      ...(model ? { model } : {}),
      ...(effort ? { effort } : {}),
      permissionMode,
    };
  }

  private async modelEfforts(
    provider: Provider,
    model: string,
    projectPath: string,
  ): Promise<{ efforts: string[] | undefined; models: string[] }> {
    const { server } = this;
    if (isAcpProvider(provider)) {
      const catalog = await workerCatalog(server, provider);
      return {
        efforts: botModelEfforts(server, provider, model, catalog),
        models: (catalog?.modelOptions.length ? catalog.modelOptions : (catalog?.models ?? []))
          .map(({ id }) => id),
      };
    }
    // The lists hold built-in models until a client or a session needed them.
    if (provider === "claude" && !server.claudeModels.includes(model)) {
      await server.refreshClaudeModels(projectPath);
    } else if (
      provider === "codex" &&
      (!server.codexModels.includes(model) || server.codexFallbackEffortModels.includes(model))
    ) {
      await server.refreshCodexMetadata(projectPath);
    }
    return {
      efforts: botModelEfforts(server, provider, model),
      models: provider === "claude" ? server.claudeModels : server.codexModels,
    };
  }

  // ---- Projects ----

  /** Real directories inside the allowed ones, and none of the Bridge's or the bots' own. */
  private allowedDirectory(path: string): boolean {
    if (!isPathAllowed(this.server, path) || isBridgeDataPath(path)) return false;
    const real = this.server.bots.scope.allowedPath(path);
    try {
      return real !== undefined && statSync(real).isDirectory();
    } catch {
      return false;
    }
  }

  private registeredProjects(): Array<{ id: string; name: string; roots: string[] }> {
    return (this.server.workspaceStore?.listProjects() ?? []).flatMap((project) => {
      const { roots } = normalizeWorkspaceRoots(this.server, project.rootPaths);
      return roots?.every((root) => this.allowedDirectory(root))
        ? [{ id: project.id, name: project.name, roots }]
        : [];
    });
  }

  projects(): string | undefined {
    const projects = this.registeredProjects();
    if (projects.length === 0) return undefined;
    const lines = projects
      .slice(0, PROJECTS_MAX)
      .map(({ id, name, roots }) => `- "${sessionMessageName(name)}" (id ${id}): ${roots.join(", ")}`);
    const more = projects.length - PROJECTS_MAX;
    return `Registered projects (other projects require approval in Sozoro):\n${lines.join("\n")}${more > 0 ? `\n… and ${more} more` : ""}`;
  }

  private async resolvePlace(
    parent: SessionInfo,
    project: string | undefined,
    useWorktree: boolean,
  ): Promise<
    Pick<
      SessionWorkerLaunch,
      "projectPath" | "workspace" | "additionalRoots" | "existingWorktree"
    >
  > {
    const place = project
      ? this.namedPlace(project)
      : {
          projectPath: parent.projectPath,
          workspace: workspaceForRuntimeSession(this.server, parent),
          additionalRoots: parent.additionalRoots,
          // The same files as the parent, also when those are in a worktree.
          ...(parent.worktreePath && !useWorktree
            ? {
                existingWorktree: {
                  path: parent.worktreePath,
                  branch: parent.worktreeBranch,
                },
              }
            : {}),
        };
    for (const root of [
      place.projectPath,
      ...(place.workspace?.rootPaths ?? place.additionalRoots ?? []),
      ...(place.existingWorktree ? [place.existingWorktree.path] : []),
    ]) {
      check(
        this.allowedDirectory(root),
        `${root} does not exist or is outside the directories the Bridge may use.`,
      );
      // No user chose this place: the calling agent named it, and its worker
      // edits the files there without asking. That must not include the
      // record of which hooks the user approved.
      check(
        !project || !holdsHookApprovals(root),
        `${root} contains the Bridge's own data directory, so no worker can be started there. Name a project directory instead.`,
      );
    }
    // A different registration can share the primary root but add other
    // directories. Only inherit the parent's original workspace in that case.
    if (project && place.projectPath === parent.projectPath) {
      return this.resolvePlace(parent, undefined, useWorktree);
    }
    if (!useWorktree) return place;

    const main = await mainCheckoutOf(place.projectPath);
    if (main) {
      // This directory is itself a worktree, opened as a project.
      check(!project || !holdsHookApprovals(main), "Unsafe main checkout.");
      place.projectPath = main;
      place.workspace = undefined;
      check(
        this.allowedDirectory(main),
        `The main checkout ${main} is outside the directories the Bridge may use, so no worktree can be created from it.`,
      );
    }
    // The directory may not exist yet; its parent does.
    const real = this.server.bots.scope.allowedPath(place.projectPath)!;
    const worktrees = worktreesRoot(real);
    check(
      isPathAllowed(this.server, worktrees) &&
        (!existsSync(worktrees) ||
          this.server.bots.scope.allowedPath(worktrees) === worktrees),
      `Worktrees go to ${worktrees}, which is outside the directories the Bridge may use.`,
    );
    return place;
  }

  private namedPlace(
    project: string,
  ): Pick<
    SessionWorkerLaunch,
    "projectPath" | "workspace" | "additionalRoots" | "existingWorktree"
  > {
    if (isAbsolute(project)) {
      return { projectPath: resolvePlatformPath(project, this.server.platform) };
    }
    const projects = this.registeredProjects();
    const byId = projects.filter(({ id }) => id === project);
    const lower = project.toLowerCase();
    const found = byId.length
      ? byId
      : projects.filter(({ name }) => name.toLowerCase() === lower);
    check(
      found.length > 0,
      `There is no project "${project}". Use an id or a name from list_sessions, or the absolute path of a directory.`,
    );
    check(
      found.length === 1,
      `Several projects are named "${project}". Use the id: ${found.map(({ id, roots }) => `${id} (${roots.join(", ")})`).join("; ")}`,
    );
    const [{ id, name, roots }] = found;
    return {
      projectPath: roots[0],
      workspace: { kind: "project", projectId: id, projectName: name, rootPaths: roots },
    };
  }

  // ---- Names ----

  private workerName(parent: SessionInfo, requested: string | undefined): string {
    const used = new Set([
      ...this.store.names(),
      ...[...this.starting.values()].map(({ name }) => name),
      ...this.server.sessionManager.list().flatMap(({ name }) => (name ? [name] : [])),
    ]);
    if (!requested) {
      for (let n = 1; ; n++) {
        const suffix = ` worker${n}`;
        const name = cut(displayName(parent), NAME_MAX_LENGTH - suffix.length) + suffix;
        if (!used.has(name)) return name;
      }
    }
    if (!used.has(requested)) return requested;
    for (let n = 2; ; n++) {
      const suffix = ` (${n})`;
      const name = cut(requested, NAME_MAX_LENGTH - suffix.length) + suffix;
      if (!used.has(name)) return name;
    }
  }

  // ---- stop_worker ----

  stop(sessionId: string, target: string): SessionToolResult {
    const manager = this.server.sessionManager;
    const workers = manager
      .list()
      .flatMap(({ id }) => (this.owns(sessionId, id) ? [manager.get(id)!] : []));
    const wanted = target.trim().replace(/^@/, "");
    const id = wanted.match(/\(([A-Za-z0-9-]+)\)\s*$/)?.[1] ?? wanted;
    const byId = workers.filter((worker) => worker.id === id);
    const lower = wanted.toLowerCase();
    const found = byId.length
      ? byId
      : workers.filter((worker) =>
          [displayName(worker), sessionMessageName(displayName(worker))].some(
            (name) => name.toLowerCase() === lower,
          ),
        );
    const label = (worker: SessionInfo) =>
      `"${sessionMessageName(displayName(worker))}" (id ${worker.id})`;
    if (found.length !== 1) {
      const choices = (found.length ? found : workers).map(label).join(", ");
      return {
        text: found.length
          ? `Several of your workers are named "${wanted}". Use the id: ${choices}`
          : `"${wanted}" is no running worker that this session started. ${choices ? `Your workers: ${choices}.` : "You have none."}`,
        isError: true,
      };
    }
    const [worker] = found;
    const name = label(worker);
    stopSessionAndNotify(this.server, worker.id);
    return { text: `Stopped the worker ${name}. Its conversation stays in the history.` };
  }

  // ---- mark_worker_complete ----

  completed(workerId: string, seq: number, assignmentId: string): void {
    const manager = this.server.sessionManager;
    const session = manager.get(workerId);
    if (!session || !this.closesCompleted) return;
    const eligible = () =>
      this.closesCompleted &&
      manager.get(workerId) === session &&
      !this.server.bots.inCall(workerId) &&
      manager.canCloseCompletedWorker(workerId, seq);
    const close = async () => {
      const conversationId = session.claudeSessionId;
      if (!eligible() || !conversationId) return;
      // The history is read by conversation id. A removed checkout must not
      // keep the worker open.
      const cwd =
        session.worktreePath && existsSync(session.worktreePath)
          ? session.worktreePath
          : session.projectPath;
      const saved = await hasSavedWorkerTurn(
        this.server,
        session.provider,
        conversationId,
        cwd,
        `worker-assignment=${assignmentId}`,
      );
      if (saved && eligible()) stopSessionAndNotify(this.server, workerId);
    };
    // Anything unexpected leaves the session open.
    setTimeout(() => void close().catch(() => {}), AUTO_CLOSE_DELAY_MS).unref();
  }

  private projectKeysForPlace(
    projectId: string | undefined,
    projectPath: string | undefined,
  ): string[] {
    const keys: string[] = [];
    const byId = projectScopeKey(projectId, undefined);
    if (byId) keys.push(byId);
    const byPath = projectScopeKey(undefined, projectPath);
    if (byPath && !keys.includes(byPath)) keys.push(byPath);
    return keys;
  }

  private resolveSessionProjectKeys(
    session: SessionInfo,
    projectArg?: string,
  ): { projectKeys: string[]; primaryKey?: string } {
    if (projectArg) {
      const store = this.server.workspaceStore;
      const byId = store?.getProject(projectArg);
      if (byId) {
        return {
          projectKeys: this.projectKeysForPlace(byId.id, byId.rootPaths[0]),
          primaryKey: byId.id,
        };
      }
      const lower = projectArg.toLowerCase();
      const byName = store
        ?.listProjects()
        .filter((p) => p.name.toLowerCase() === lower);
      if (byName && byName.length === 1) {
        return {
          projectKeys: this.projectKeysForPlace(
            byName[0].id,
            byName[0].rootPaths[0],
          ),
          primaryKey: byName[0].id,
        };
      }
      if (isAbsolute(projectArg)) {
        const resolvedPath = resolvePlatformPath(
          projectArg,
          this.server.platform,
        );
        if (isPathAllowed(this.server, resolvedPath)) {
          const key = projectScopeKey(undefined, resolvedPath);
          return { projectKeys: key ? [key] : [], primaryKey: key };
        }
      }
      return { projectKeys: [], primaryKey: undefined };
    }
    const workspace = workspaceForRuntimeSession(this.server, session);
    const projectKeys = this.projectKeysForPlace(
      workspace?.projectId,
      session.projectPath,
    );
    return {
      projectKeys,
      primaryKey: projectKeys[0],
    };
  }

  async getWorkerContext(
    sessionId: string,
    args: Record<string, unknown>,
  ): Promise<SessionToolResult> {
    const session = this.server.sessionManager.get(sessionId);
    if (!session) {
      return { text: "This session is not running any more.", isError: true };
    }
    const projectArg = text(args.project);
    const { projectKeys, primaryKey } = this.resolveSessionProjectKeys(
      session,
      projectArg,
    );
    if (projectArg && !primaryKey) {
      return {
        text: `Unknown or inaccessible project: ${projectArg}`,
        isError: true,
      };
    }
    const includeUsage = args.include_usage !== false;
    const body = await buildWorkerContext(this.server, {
      projectKeys,
      projectScopeKey: primaryKey,
      includeUsage,
    });
    return { text: body };
  }

  async updateWorkerPolicy(
    sessionId: string,
    args: Record<string, unknown>,
  ): Promise<SessionToolResult> {
    const session = this.server.sessionManager.get(sessionId);
    if (!session) {
      return { text: "This session is not running any more.", isError: true };
    }
    const result = await applyWorkerPolicyToolCall(this.server, args, {
      requester: displayName(session) + " · " + sessionId + " · " + session.projectPath,
      current: () => this.server.sessionManager.get(sessionId) === session && !this.isWorker(sessionId),
      allowBotScope: false,
      resolveProjectScopeKey: (projectArg) =>
        this.resolveSessionProjectKeys(session, projectArg).primaryKey,
    });
    return { text: result.text, isError: result.isError };
  }
}

function isConversation(
  session: { id: string; provider: Provider; claudeSessionId?: string },
  parent: Parent,
): boolean {
  return (
    parent.conversationId !== undefined &&
    session.provider === parent.provider &&
    session.claudeSessionId === parent.conversationId
  );
}

function displayName(session: SessionInfo): string {
  return (
    session.name?.trim() ||
    basename(session.projectPath) ||
    `${session.provider}-${session.id}`
  );
}

function text(value: unknown): string | undefined {
  return typeof value === "string" ? value.trim() || undefined : undefined;
}

function providerOf(value: unknown): WorkerProvider {
  const provider = text(value)?.toLowerCase();
  check(
    isWorkerProvider(provider),
    'Give "claude", "codex", "antigravity" or "copilot" as "provider".',
  );
  return provider;
}

function nameOf(value: unknown): string | undefined {
  const name = text(value);
  check(
    !name || (name.length <= NAME_MAX_LENGTH && !/[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]/u.test(name)),
    `The name must have 1 to ${NAME_MAX_LENGTH} characters and no control characters.`,
  );
  return name;
}

/** The rules of `git check-ref-format` that matter here. */
function isBranchName(name: string): boolean {
  return (
    !/[\s\p{Cc}~^:?*[\\]|\.\.|@\{|\/\/|\/\.|\.lock(\/|$)/u.test(name) &&
    !/^[-./]|[./]$/.test(name) &&
    name !== "@"
  );
}

function cut(value: string, length: number): string {
  return value.slice(0, length).replace(/[\uD800-\uDBFF]$/, "").trimEnd();
}

async function withTimeout<T>(promise: Promise<T>, message: string): Promise<T> {
  let timer: NodeJS.Timeout | undefined;
  try {
    return await Promise.race([
      promise,
      new Promise<never>((_, reject) => {
        timer = setTimeout(() => reject(new WorkerStartError(message)), READY_TIMEOUT_MS);
      }),
    ]);
  } finally {
    clearTimeout(timer);
  }
}
