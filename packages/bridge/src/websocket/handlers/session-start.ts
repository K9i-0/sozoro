import { randomUUID } from "node:crypto";
import { existsSync, realpathSync, statSync } from "node:fs";
import { WebSocket } from "ws";
import { acpProvider, isAcpProvider, type AcpLaunchOptions } from "../../acp-provider-registry.js";
import { type BotWorkerSettings, isWorkerProvider, type WorkerProvider } from "../../bots/protocol.js";
import type { SessionInfo, WorktreeOptions } from "../../session.js";
import type { CodexStartOptions } from "../../codex-process.js";
import type { ClientMessage, Provider } from "../../parser.js";
import type { ResolvedWorkspace } from "../../workspace-store.js";
import { foldersBeside, resolvePlatformPath } from "../../path-utils.js";
import { worktreeExists } from "../../worktree.js";
import { isBridgeDataPath } from "../../worktree-hook-trust.js";
import { normalizeCodexPermissionsMode } from "../../codex-permissions.js";
import {
  normalizeCodexApprovalPolicy,
  codexSettingsFromPermissionsMode,
  deriveExecutionMode,
  derivePlanMode,
  modesToLegacyPermissionMode,
  sandboxModeToInternal,
  sandboxModeToExternal,
} from "../shared.js";
import type { BridgeWebSocketServer } from "../../websocket.js";
import { recordDebugEvent } from "../debug-trace.js";
import {
  buildPathNotAllowedError,
  isPathAllowed,
  normalizeAdditionalWritableRoots,
} from "../file-access.js";
import {
  createClaudeSessionWithFallback,
  loadAndSetSessionName,
  sendTip,
  prepareInitialPrompt,
} from "../session-state.js";
import {
  normalizeWorkspaceRoots,
  persistPendingSessionWorkspace,
} from "../workspaces.js";
import { codexServiceTierError, withCodexAutoReviewPolicy } from "../models.js";
import { getCodexThreadHistory } from "../session-history.js";
import { getSessionHistory } from "../../sessions-index.js";

/** Options of a start the Bridge issues itself; clients cannot send them. */
export interface InternalStartOptions {
  /** Continue this stopped session of another provider (session handoff). */
  handoffSourceSessionId?: string;
  /**
   * Send `initialPrompt` as written. A handoff prompt quotes earlier user
   * turns, and their skill triggers must not be rewritten or attached.
   */
  rawInitialPrompt?: boolean;
  /** Name for the session, kept in memory until it can be persisted. */
  name?: string;
}

type StartMessage = Extract<ClientMessage, { type: "start" }>;

/** Project resolution, permissions and creation are independent of the socket. */
function resolveStart(
  server: BridgeWebSocketServer,
  msg: StartMessage,
  report: (error: Record<string, unknown>) => void,
) {
  let projectPath = resolvePlatformPath(msg.projectPath, server.platform);
  let resolvedWorkspace: ResolvedWorkspace | undefined;
  if (msg.projectId) {
    const project = server.workspaceStore?.getProject(msg.projectId);
    if (!project) {
      report({
        type: "error",
        requestId: msg.requestId,
        errorCode: "project_not_found",
        message: `Project not found: ${msg.projectId}`,
      });
      return undefined;
    }
    const normalized = normalizeWorkspaceRoots(server, project.rootPaths);
    if (normalized.deniedRoot || !normalized.roots) {
      report(
        buildPathNotAllowedError(
          normalized.deniedRoot ?? project.rootPaths[0],
          msg.requestId,
        ),
      );
      return undefined;
    }
    projectPath = normalized.roots[0];
    resolvedWorkspace = {
      kind: "project",
      projectId: project.id,
      projectName: project.name,
      rootPaths: normalized.roots,
    };
  }
  if (!isPathAllowed(server, projectPath)) {
    report({
      ...buildPathNotAllowedError(msg.projectPath),
      requestId: msg.requestId,
      path: msg.projectPath,
    });
    return;
  }
  return { projectPath, resolvedWorkspace };
}

/**
 * Why the agent cannot start here, when it works in one folder only and the
 * start asks for more. It would ignore the others without a word. The app may
 * know an older version of the project, so it cannot rule this out alone.
 */
function extraFoldersError(
  server: BridgeWebSocketServer,
  msg: StartMessage,
  { projectPath, resolvedWorkspace }: NonNullable<ReturnType<typeof resolveStart>>,
): string | undefined {
  const { provider } = msg;
  if (!isAcpProvider(provider) || acpProvider(provider).takesExtraFolders) return;
  // A stored conversation goes on in the folder it has.
  if (msg.sessionId) return;
  const { roots } = normalizeAdditionalWritableRoots(
    server,
    resolvedWorkspace?.rootPaths.slice(1) ?? msg.additionalWritableRoots,
    projectPath,
  );
  // In a worktree the project's own checkout is one more folder.
  const cwd = msg.existingWorktreePath ?? (msg.useWorktree ? undefined : projectPath);
  if (foldersBeside(cwd, roots ?? [], server.platform).length === 0) return;
  return `${acpProvider(provider).label} works in one folder, and this start uses several`;
}

/**
 * Whether a start message asks for a new worktree. A start that
 * createFromStart() will reject anyway gets none, so it leaves nothing behind.
 */
function needsNewWorktree(
  server: BridgeWebSocketServer,
  msg: StartMessage,
  { projectPath, resolvedWorkspace }: NonNullable<ReturnType<typeof resolveStart>>,
): boolean {
  if (!msg.useWorktree || msg.existingWorktreePath) return false;
  // Keep in step with the checks in createFromStart().
  if ((msg.provider ?? "claude") === "codex" &&
      codexServiceTierError(server, msg.model, msg.serviceTier)) {
    return false;
  }
  const additionalRoots = resolvedWorkspace?.rootPaths.slice(1) ?? msg.additionalWritableRoots;
  const normalizedRoots = normalizeAdditionalWritableRoots(
    server,
    additionalRoots,
    projectPath,
  );
  return (
    !normalizedRoots.deniedRoot &&
    !isBridgeDataPath(projectPath) &&
    !(normalizedRoots.roots ?? []).some((root) => isBridgeDataPath(root))
  );
}

/**
 * Creates the new worktree a start message asks for, without blocking the
 * Bridge. Call it only when needsNewWorktree(), so an ordinary start does not
 * wait at all.
 */
function prepareStartWorktree(
  server: BridgeWebSocketServer,
  msg: StartMessage,
  projectPath: string,
  botWorker?: boolean,
): Promise<WorktreeOptions | undefined> {
  return server.sessionManager.prepareWorktree(
    projectPath,
    { useWorktree: true, worktreeBranch: msg.worktreeBranch },
    { botWorker },
  );
}

function createFromStart(
  server: BridgeWebSocketServer,
  msg: StartMessage,
  report: (error: Record<string, unknown>) => void,
  internal: InternalStartOptions & {
    botWorker?: boolean;
    sessionWorker?: boolean;
    pastMessages?: unknown[];
    acpThoughtLevel?: string;
    acpResume?: AcpLaunchOptions;
  },
  { projectPath, resolvedWorkspace }: NonNullable<ReturnType<typeof resolveStart>>,
  preparedWorktree?: WorktreeOptions,
) {
  try {
    const provider = msg.provider ?? "claude";
    const tierError = provider === "codex"
      ? codexServiceTierError(server, msg.model, msg.serviceTier) : undefined;
    if (tierError) {
      report({ type: "error", requestId: msg.requestId,
        errorCode: "codex_service_tier_unavailable", message: tierError });
      return undefined;
    }
    const normalizedCodexPermissionsMode =
      provider === "codex"
        ? normalizeCodexPermissionsMode(msg.codexPermissionsMode)
        : undefined;
    const requestedCodexPermissionsMode =
      server.codexAutoReviewDisabled &&
      normalizedCodexPermissionsMode === "autoReview"
        ? "default"
        : normalizedCodexPermissionsMode;
    const codexPermissionSettings = requestedCodexPermissionsMode
      ? codexSettingsFromPermissionsMode(requestedCodexPermissionsMode)
      : undefined;
    const codexApprovalPolicy =
      provider === "codex"
        ? requestedCodexPermissionsMode
          ? codexPermissionSettings?.approvalPolicy
          : normalizeCodexApprovalPolicy(
              msg.approvalPolicy ??
                (msg.executionMode == null
                  ? undefined
                  : msg.executionMode === "fullAccess"
                    ? "never"
                    : "on-request"),
            )
        : undefined;
    const executionMode = deriveExecutionMode({
      provider,
      permissionMode: msg.permissionMode,
      executionMode: msg.executionMode,
      approvalPolicy: codexApprovalPolicy,
    });
    const planMode = derivePlanMode({
      permissionMode: msg.permissionMode,
      planMode: msg.planMode,
    });
    const legacyPermissionMode = modesToLegacyPermissionMode(
      provider,
      executionMode,
      planMode,
    );
    const claudePermissionMode =
      provider !== "codex"
        ? ((msg.permissionMode as
            | "default"
            | "auto"
            | "acceptEdits"
            | "bypassPermissions"
            | "plan"
            | undefined) ?? legacyPermissionMode)
        : legacyPermissionMode;
    const acpPermissionMode =
      isAcpProvider(provider) &&
      msg.permissionMode === undefined &&
      msg.executionMode === undefined &&
      msg.planMode === undefined
        ? undefined
        : claudePermissionMode;
    if (provider === "codex") {
      console.log(
        `[ws] start(codex): execution=${executionMode} plan=${planMode}`,
      );
    }
    const requestedAdditionalRoots =
      resolvedWorkspace?.rootPaths.slice(1) ??
      msg.additionalWritableRoots;
    const additionalWritableRoots = normalizeAdditionalWritableRoots(
      server,
      requestedAdditionalRoots,
      projectPath,
    );
    if (additionalWritableRoots.deniedRoot) {
      report(
        {
          ...buildPathNotAllowedError(
            additionalWritableRoots.deniedRoot,
          ),
          requestId: msg.requestId,
          path: projectPath,
        },
      );
      return undefined;
    }
    const workerOptions = internal.botWorker
      ? { botWorker: true, deferProcessMessages: true }
      : internal.sessionWorker
        ? { sessionWorker: true, deferProcessMessages: true }
        : undefined;
    const worktreeOptions: WorktreeOptions = preparedWorktree ?? {
      useWorktree: msg.useWorktree,
      worktreeBranch: msg.worktreeBranch,
      existingWorktreePath: msg.existingWorktreePath,
    };
    const {
      sessionId,
      permissionMode: effectivePermissionMode,
      executionMode: effectiveExecutionMode,
      planMode: effectivePlanMode,
      usedFallback: autoFallbackUsed,
    } =
      provider === "claude"
        ? createClaudeSessionWithFallback(server, {
            projectPath,
            options: {
              sessionId: msg.sessionId,
              // Known from the start, so the worker is on record before
              // its first prompt.
              ...(workerOptions && !msg.sessionId
                ? { newSessionId: randomUUID() }
                : {}),
              continueMode: msg.continue,
              permissionMode: claudePermissionMode,
              model: msg.model,
              effort: msg.effort,
              fastMode: msg.claudeFastMode,
              ultracode: msg.claudeUltracode,
              maxTurns: msg.maxTurns,
              maxBudgetUsd: msg.maxBudgetUsd,
              fallbackModel: msg.fallbackModel,
              forkSession: msg.forkSession,
              persistSession: msg.persistSession,
              autoRename: msg.autoRename,
              ...(msg.sandboxMode
                ? { sandboxEnabled: msg.sandboxMode === "on" }
                : {}),
              additionalDirectories: additionalWritableRoots.roots,
            },
            pastMessages: internal.pastMessages,
            worktreeOptions,
            ...(workerOptions
              ? {
                  creationOptions: workerOptions,
                  fallbackMode: "acceptEdits" as const,
                }
              : {}),
          })
        : isAcpProvider(provider)
          ? {
              sessionId: server.sessionManager.create(
                projectPath,
                {},
                internal.pastMessages,
                worktreeOptions,
                provider,
                undefined,
                workerOptions,
                {
                  ...internal.acpResume,
                  sessionId: msg.sessionId,
                  model: msg.model,
                  thoughtLevel: internal.acpThoughtLevel ?? msg.thoughtLevel ?? msg.effort,
                  permissionMode: acpPermissionMode,
                  additionalDirectories: additionalWritableRoots.roots,
                },
              ),
              permissionMode: acpPermissionMode,
              executionMode:
                acpPermissionMode === "bypassPermissions"
                  ? "fullAccess"
                  : executionMode === "fullAccess"
                    ? "default"
                    : executionMode,
              planMode,
              usedFallback: false,
            }
        : {
            sessionId: server.sessionManager.create(
              projectPath,
              { autoRename: msg.autoRename },
              internal.pastMessages,
              worktreeOptions,
              provider,
              withCodexAutoReviewPolicy(server, {
                profile: msg.profile,
                approvalPolicy: codexPermissionSettings
                  ? codexPermissionSettings.approvalPolicy
                  : (codexApprovalPolicy ??
                    normalizeCodexApprovalPolicy(
                      executionMode === "fullAccess"
                        ? "never"
                        : "on-request",
                    )),
                approvalsReviewer:
                  codexPermissionSettings?.approvalsReviewer ??
                  msg.approvalsReviewer,
                codexPermissionsMode:
                  codexPermissionSettings?.codexPermissionsMode,
                sandboxMode: codexPermissionSettings
                  ? codexPermissionSettings.sandboxMode
                  : sandboxModeToInternal(msg.sandboxMode),
                model: msg.model,
                modelReasoningEffort:
                  (msg.modelReasoningEffort as CodexStartOptions["modelReasoningEffort"]) ??
                  undefined,
                serviceTier: msg.serviceTier,
                networkAccessEnabled: msg.networkAccessEnabled,
                webSearchMode:
                  (msg.webSearchMode as "disabled" | "cached" | "live") ??
                  undefined,
                additionalWritableRoots: additionalWritableRoots.roots,
                threadId: msg.sessionId,
                collaborationMode: planMode
                  ? ("plan" as const)
                  : ("default" as const),
              }),
              workerOptions,
            ),
            permissionMode: claudePermissionMode,
            executionMode,
            planMode,
            usedFallback: false,
          };
    const createdSession = server.sessionManager.get(sessionId);
    if (internal.name) {
      server.sessionManager.renameSession(sessionId, internal.name);
    }
    if (resolvedWorkspace) {
      server.pendingSessionWorkspaces.set(sessionId, resolvedWorkspace);
      void persistPendingSessionWorkspace(server, sessionId);
    }
    server.debugEvents.set(sessionId, []);
    recordDebugEvent(server, sessionId, {
      direction: "internal",
      channel: "bridge",
      type: "session_created",
      detail: `provider=${provider} projectPath=${projectPath}`,
    });
    server.recordingStore?.saveMeta(sessionId, {
      bridgeSessionId: sessionId,
      projectPath,
      ...(resolvedWorkspace?.projectId
        ? { projectId: resolvedWorkspace.projectId }
        : {}),
      ...(resolvedWorkspace?.projectName
        ? { projectName: resolvedWorkspace.projectName }
        : {}),
      createdAt: new Date().toISOString(),
    });
    if (!resolvedWorkspace) {
      server.projectHistory?.addProject(projectPath);
    }
    return {
      sessionId, createdSession, projectPath, provider, effectivePermissionMode,
      effectiveExecutionMode, effectivePlanMode, autoFallbackUsed, claudePermissionMode,
      executionMode, planMode,
    };
  } catch (error) {
    if (internal.botWorker || internal.sessionWorker) throw error;
    console.error("[ws] Failed to start session:", error);
    report({
      type: "error", requestId: msg.requestId, path: msg.projectPath,
      message: `Failed to start session: ${(error as Error).message}`,
    });
    return undefined;
  }
}

// Bot workers have their own policy. Never inherit a manual session's Full Access.
function workerPermissions(
  provider: WorkerProvider,
  workerSettings?: BotWorkerSettings,
): Pick<StartMessage, "permissionMode" | "codexPermissionsMode"> {
  if (provider === "codex") {
    return { codexPermissionsMode: workerSettings?.codex?.permissionMode || "autoReview" };
  }
  return { permissionMode: workerSettings?.[provider]?.permissionMode || "auto" };
}

function claudeWorkerModel(provider: Provider, workerSettings?: BotWorkerSettings): Pick<StartMessage, "model" | "effort"> {
  const settings = provider === "claude" ? workerSettings?.claude : undefined;
  return {
    ...(settings?.model ? { model: settings.model } : {}),
    ...(settings?.effort ? { effort: settings.effort as StartMessage["effort"] } : {}),
  };
}

/** Keep the project identity for history, but persist only the root used by
 * this worker. Never accept the selector as a standalone filesystem path. */
function resolveWorkerStart(server: BridgeWebSocketServer, msg: StartMessage, rootPath?: string) {
  const resolved = resolveStart(server, msg, () => {});
  if (!resolved) throw new Error("Invalid worker workspace.");
  if (rootPath === undefined) return resolved;
  const workspace = resolved.resolvedWorkspace;
  if (!workspace && realpathSync.native(resolved.projectPath) === rootPath) return resolved;
  if (!workspace?.rootPaths.some(path => realpathSync.native(path) === rootPath) ||
      !statSync(rootPath).isDirectory()) {
    throw new Error("Invalid worker root.");
  }
  return { projectPath: rootPath, resolvedWorkspace: { ...workspace, rootPaths: [rootPath] } };
}

/** Only called after reserving an approved operation, with no user-input path. */
export async function createBotWorker(
  server: BridgeWebSocketServer,
  action: { provider: Provider; projectId: string; rootPath?: string; useWorktree: boolean },
  folder?: string,
  workerSettings?: BotWorkerSettings,
) {
  if (!action.projectId || !isWorkerProvider(action.provider)) {
    throw new Error("Missing worker project or provider.");
  }
  const permissions = workerPermissions(action.provider, workerSettings);
  const codexSettings = action.provider === "codex" ? workerSettings?.codex : undefined;
  const agySettings = action.provider === "antigravity" ? workerSettings?.antigravity : undefined;
  const msg: StartMessage = {
    type: "start", projectId: folder ? undefined : action.projectId, projectPath: folder ?? ".",
    provider: action.provider, ...permissions,
    ...(codexSettings?.model ? { model: codexSettings.model } : {}),
    ...(codexSettings?.effort ? { modelReasoningEffort: codexSettings.effort } : {}),
    ...(agySettings?.model ? { model: agySettings.model } : {}),
    ...claudeWorkerModel(action.provider, workerSettings),
    useWorktree: action.useWorktree,
    ...(permissions.codexPermissionsMode === "fullAccess" ? {} : { networkAccessEnabled: false }),
  };
  const resolved = resolveWorkerStart(server, msg, action.rootPath);
  const worktree = needsNewWorktree(server, msg, resolved)
    ? await prepareStartWorktree(server, msg, resolved.projectPath, true)
    : undefined;
  const created = createFromStart(server, msg, () => {}, {
    botWorker: true,
    acpThoughtLevel: agySettings?.effort,
  }, resolved, worktree);
  if (!created?.createdSession) throw new Error("Worker could not start.");
  return created.createdSession;
}

/** Where and how a session starts a worker; everything is resolved. */
export interface SessionWorkerLaunch {
  provider: WorkerProvider;
  projectPath: string;
  /** Saved with the conversation when the worker belongs to a project. */
  workspace?: ResolvedWorkspace;
  additionalRoots?: string[];
  /** The parent's worktree, to work in the same files. */
  existingWorktree?: { path: string; branch?: string };
  useWorktree: boolean;
  worktreeBranch?: string;
  model?: string;
  effort?: string;
  permissionMode: string;
}

/**
 * Start a worker for a session. Like a bot's worker it has a policy of its
 * own: nothing of the parent's permissions comes here. The session stays
 * hidden until its first message is delivered. Throws instead of running in
 * the project itself when the worktree cannot be created.
 */
export async function createSessionWorker(
  server: BridgeWebSocketServer,
  launch: SessionWorkerLaunch,
): Promise<SessionInfo> {
  const { provider, model, effort, permissionMode } = launch;
  const msg = {
    type: "start",
    projectPath: launch.projectPath,
    provider,
    ...(model ? { model } : {}),
    ...(provider === "codex"
      ? {
          codexPermissionsMode: permissionMode,
          ...(effort ? { modelReasoningEffort: effort } : {}),
          ...(permissionMode === "fullAccess" ? {} : { networkAccessEnabled: false }),
        }
      : { permissionMode, ...(effort ? { effort } : {}) }),
    ...(launch.workspace || !launch.additionalRoots?.length
      ? {}
      : { additionalWritableRoots: launch.additionalRoots }),
    useWorktree: launch.useWorktree,
    ...(launch.worktreeBranch ? { worktreeBranch: launch.worktreeBranch } : {}),
    ...(launch.existingWorktree
      ? {
          existingWorktreePath: launch.existingWorktree.path,
          worktreeBranch: launch.existingWorktree.branch,
        }
      : {}),
  } as StartMessage;
  const resolved = {
    projectPath: launch.projectPath,
    resolvedWorkspace: launch.workspace,
  };
  let problem = "The worker could not start.";
  const worktree = needsNewWorktree(server, msg, resolved)
    ? await prepareStartWorktree(server, msg, launch.projectPath, true)
    : undefined;
  const created = createFromStart(server, msg, (error) => {
    if (typeof error.message === "string") problem = error.message;
  }, { sessionWorker: true }, resolved, worktree);
  if (!created?.createdSession) throw new Error(problem);
  return created.createdSession;
}

/** Resume a stopped conversation as a bot worker. */
export async function resumeBotWorker(
  server: BridgeWebSocketServer,
  action: {
    provider: Provider;
    projectId: string;
    conversationId: string;
    rootPath?: string;
  },
  folder?: string,
  savedWorktreePath?: string,
  workerSettings?: BotWorkerSettings,
) {
  if (!action.projectId || !action.conversationId || !isWorkerProvider(action.provider)) {
    throw new Error("Missing worker project, provider, or conversationId.");
  }
  const wtMapping = server.worktreeStore?.get?.(action.conversationId);
  if (action.rootPath !== undefined) {
    const assignment = server.workspaceStore?.getAssignment?.(action.provider, action.conversationId);
    if ((assignment && (assignment.projectId !== action.projectId ||
        assignment.rootPaths.length !== 1 || realpathSync.native(assignment.rootPaths[0]) !== action.rootPath)) ||
        (wtMapping && (wtMapping.projectPath !== action.rootPath || wtMapping.worktreePath !== savedWorktreePath)) ||
        (savedWorktreePath && (!worktreeExists(savedWorktreePath) || !isPathAllowed(server, savedWorktreePath)))) {
      throw new Error("Worker workspace changed.");
    }
  }
  let existingWorktreePath: string | undefined;
  let worktreeBranch: string | undefined;
  let useWorktree = false;
  if (wtMapping && worktreeExists(wtMapping.worktreePath) && isPathAllowed(server, wtMapping.worktreePath)) {
    existingWorktreePath = wtMapping.worktreePath;
    worktreeBranch = wtMapping.worktreeBranch;
  } else if (savedWorktreePath && worktreeExists(savedWorktreePath) && isPathAllowed(server, savedWorktreePath)) {
    existingWorktreePath = savedWorktreePath;
  } else if (wtMapping?.worktreeBranch && action.provider !== "antigravity") {
    useWorktree = true;
    worktreeBranch = wtMapping.worktreeBranch;
  }

  const remembered = action.provider === "antigravity"
    ? server.antigravityStore?.get?.(action.conversationId)
    : undefined;
  const permissions = workerPermissions(action.provider, workerSettings);
  const codexSettings = action.provider === "codex" ? workerSettings?.codex : undefined;
  const agySettings = action.provider === "antigravity" ? workerSettings?.antigravity : undefined;
  const msg: StartMessage = {
    type: "start",
    projectId: folder ? undefined : action.projectId,
    projectPath: folder ?? ".",
    provider: action.provider,
    sessionId: action.conversationId,
    ...(action.provider === "antigravity"
      ? {
          model: agySettings?.model || remembered?.model,
          permissionMode: permissions.permissionMode,
        }
      : {
          ...permissions,
          ...(codexSettings?.model ? { model: codexSettings.model } : {}),
          ...(codexSettings?.effort ? { modelReasoningEffort: codexSettings.effort } : {}),
          ...claudeWorkerModel(action.provider, workerSettings),
        }),
    ...(existingWorktreePath ? { existingWorktreePath } : {}),
    ...(worktreeBranch ? { worktreeBranch } : {}),
    ...(useWorktree ? { useWorktree: true } : {}),
    ...(permissions.codexPermissionsMode === "fullAccess" ? {} : { networkAccessEnabled: false }),
  };
  const resolved = resolveWorkerStart(server, msg, action.rootPath);
  if (!existsSync(existingWorktreePath ?? resolved.projectPath)) {
    throw new Error("workspace_missing");
  }

  let pastMessages: unknown[] | undefined;
  if (action.provider === "codex") {
    try {
      pastMessages = await getCodexThreadHistory(
        server,
        action.conversationId,
        resolved.projectPath,
      );
    } catch {
      // Best-effort preload; thread/resume still restores the conversation.
    }
  } else if (action.provider === "claude") {
    pastMessages = await getSessionHistory(action.conversationId);
  }

  const worktree = needsNewWorktree(server, msg, resolved)
    ? await prepareStartWorktree(server, msg, resolved.projectPath, true)
    : undefined;
  const created = createFromStart(
    server,
    msg,
    () => {},
    {
      botWorker: true,
      name: remembered?.name,
      pastMessages,
      acpThoughtLevel: agySettings?.effort,
      acpResume: remembered
        ? {
            modeBeforePlan: remembered.modeBeforePlan,
            compactions: remembered.compactions,
            permissionGrants: remembered.permissionGrants,
          }
        : undefined,
    },
    resolved,
    worktree,
  );
  if (!created?.createdSession) throw new Error("Worker could not resume.");
  if (action.provider === "codex" && pastMessages) {
    created.createdSession.codexInitialHistoryPending = true;
  }
  if (action.provider !== "antigravity") {
    await loadAndSetSessionName(
      created.createdSession,
      action.provider,
      resolved.projectPath,
      action.conversationId,
    ).catch(() => {});
  }
  return created.createdSession;
}

/** Returns the id of the created session, or undefined when it failed. */
export async function handleStart(
  server: BridgeWebSocketServer,
  msg: Extract<ClientMessage, { type: "start" }>,
  ws: WebSocket,
  internal: InternalStartOptions = {},
): Promise<string | undefined> {
  const report = (error: Record<string, unknown>) => server.send(ws, error);
  const resolved = resolveStart(server, msg, report);
  if (!resolved) return;
  const tooWide = extraFoldersError(server, msg, resolved);
  if (tooWide) {
    report({ type: "error", requestId: msg.requestId, message: tooWide });
    return;
  }
  if (msg.provider === "codex" && msg.profile &&
      !(await server.validateCodexProfile(msg.profile, resolved.projectPath))) {
    report({
      type: "error", requestId: msg.requestId, path: resolved.projectPath,
      message: `Codex profile not found: ${msg.profile}`,
    });
    return;
  }
  const worktree = needsNewWorktree(server, msg, resolved)
    ? await prepareStartWorktree(server, msg, resolved.projectPath)
    : undefined;
  const result = createFromStart(server, msg, report, internal, resolved, worktree);
  if (!result) return undefined;
  const {
    sessionId, createdSession, projectPath, provider, effectivePermissionMode,
    effectiveExecutionMode, effectivePlanMode, autoFallbackUsed, claudePermissionMode,
    executionMode, planMode,
  } = result;
  try {
    const cached = server.sessionManager.getCachedCommands(
      provider,
      createdSession?.worktreePath ?? projectPath,
    );

    // Load saved session name from CLI storage (for resumed sessions)
    void loadAndSetSessionName(
      createdSession,
      provider,
      projectPath,
      msg.sessionId,
    ).then(() => {
      server.send(
        ws,
        server.buildSessionCreatedMessage({
          sessionId,
          provider,
          projectPath,
          session: createdSession,
          permissionMode:
            provider !== "codex"
              ? effectivePermissionMode
              : claudePermissionMode,
          executionMode:
            provider !== "codex"
              ? effectiveExecutionMode
              : executionMode,
          planMode: provider !== "codex" ? effectivePlanMode : planMode,
          sandboxMode: createdSession?.codexSettings?.sandboxMode
            ? sandboxModeToExternal(createdSession.codexSettings.sandboxMode)
            : msg.sandboxMode,
          codexPermissionsMode:
            createdSession?.codexSettings?.codexPermissionsMode,
          approvalsReviewer:
            createdSession?.codexSettings?.approvalsReviewer,
          requestId: msg.requestId,
          ...(internal.handoffSourceSessionId
            ? {
                sourceSessionId: internal.handoffSourceSessionId,
                handoff: true,
              }
            : {}),
          ...(cached
            ? {
                slashCommands: cached.slashCommands,
                ...(cached.slashCommandDescriptions
                  ? {
                      slashCommandDescriptions:
                        cached.slashCommandDescriptions,
                    }
                  : {}),
                skills: cached.skills,
                ...(cached.skillMetadata
                  ? { skillMetadata: cached.skillMetadata }
                  : {}),
                apps: cached.apps,
                ...(cached.appMetadata
                  ? { appMetadata: cached.appMetadata }
                  : {}),
                plugins: cached.plugins,
                ...(cached.pluginMetadata
                  ? { pluginMetadata: cached.pluginMetadata }
                  : {}),
              }
            : {}),
        }),
      );
      server.broadcastSessionList();
      if (provider === "codex") {
        void server.refreshCodexMetadata(projectPath);
      } else if (provider === "claude") {
        void server.refreshClaudeModels(projectPath);
      }
      if (autoFallbackUsed) {
        sendTip(
          server,
          ws,
          sessionId,
          "auto_mode_fallback_default",
          createdSession,
        );
      }
      if (msg.initialPrompt?.trim()) {
        const initialPrompt = msg.initialPrompt;
        void (internal.rawInitialPrompt
          ? Promise.resolve({ text: initialPrompt, skills: [] })
          : prepareInitialPrompt(
              server,
              provider,
              createdSession?.worktreePath ?? projectPath,
              sessionId,
              initialPrompt,
            )
        )
          .then((prepared) =>
            server.handleClientMessage(
              {
                type: "input",
                sessionId,
                text: prepared.text,
                clientMessageId: randomUUID(),
                ...(prepared.skills.length > 0
                  ? { skills: prepared.skills }
                  : {}),
              },
              ws,
              true,
            ),
          )
          .catch((error) => {
            server.send(ws, { type: "error", sessionId, message: `Failed to send initial project request: ${(error as Error).message}` });
          });
      }
      // Send a gentle tip when the project is not a git repository
      if (createdSession && !createdSession.gitBranch) {
        sendTip(server, ws, sessionId, "git_not_available", createdSession);
      }
    });
    return sessionId;
  } catch (err) {
    console.error(`[ws] Failed to start session:`, err);
    server.send(ws, {
      type: "error",
      requestId: msg.requestId,
      path: msg.projectPath,
      message: `Failed to start session: ${(err as Error).message}`,
    });
    return undefined;
  }
}
