import { realpathSync } from "node:fs";
import { WebSocket } from "ws";
import type { SessionInfo, SessionSummary } from "../session.js";
import type { ServerMessage } from "../parser.js";
import type { ResolvedWorkspace } from "../workspace-store.js";
import { resolvePlatformPath } from "../path-utils.js";
import { isPathAllowed } from "./file-access.js";
import type { BridgeWebSocketServer } from "../websocket.js";

export function runtimeSessionsWithWorkspaces(server: BridgeWebSocketServer): Array<
  SessionSummary & { workspace?: ResolvedWorkspace }
> {
  const terminalCounts = server.terminalManager.liveCountsByCwd();
  return server.sessionManager
    .list()
    .map((summary) =>
      runtimeSessionWithWorkspace(server, summary, terminalCounts),
    );
}

/**
 * Running shells in the directory the session works in. A terminal belongs
 * to a directory, not to a session, so sessions that share it all count it.
 */
function terminalCountForSession(
  server: BridgeWebSocketServer,
  summary: SessionSummary,
  terminalCounts: ReadonlyMap<string, number>,
): number {
  if (terminalCounts.size === 0) return 0;
  const resolved = resolvePlatformPath(
    summary.worktreePath ?? summary.projectPath,
    server.platform,
  );
  let canonical = resolved;
  try {
    // Terminals record the canonical path of their directory, resolved with
    // fs/promises realpath; `.native` is the same implementation.
    canonical = realpathSync.native(resolved);
  } catch {
    // The directory is gone; fall back to the path as given.
  }
  return terminalCounts.get(canonical) ?? 0;
}

export function runtimeSessionWithWorkspace(
  server: BridgeWebSocketServer,
  summary: SessionSummary,
  terminalCounts: ReadonlyMap<string, number> = server.terminalManager
    .liveCountsByCwd(),
): SessionSummary & { workspace?: ResolvedWorkspace } {
  const session = server.sessionManager.get(summary.id);
  const workspace = session
    ? workspaceForRuntimeSession(server, session)
    : undefined;
  const origin = session && server.bots?.scope.origin(session);
  const botOrigin = server.bots?.scope.originLabel(origin);
  const issue = botOrigin && session?.claudeSessionId
    ? server.bots.store.workerIssue(session.provider, session.claudeSessionId)
    : undefined;
  const workerOrigin = session && server.sessionWorkers?.originOf(session);
  const terminalCount = terminalCountForSession(
    server,
    summary,
    terminalCounts,
  );
  return {
    ...summary,
    ...(botOrigin
      ? {
          botOrigin: { ...botOrigin, ...(issue ? { issue } : {}) },
          workerOrigin: {
            kind: "bot" as const,
            ...botOrigin,
            ...(issue ? { issue } : {}),
          },
        }
      : workerOrigin
        ? { workerOrigin }
        : {}),
    ...(workspace ? { workspace } : {}),
    ...(terminalCount > 0 ? { terminalCount } : {}),
  };
}

export function normalizeWorkspaceRoots(
  server: BridgeWebSocketServer,
  rootPaths: string[],
): {
  roots?: string[];
  deniedRoot?: string;
} {
  const roots: string[] = [];
  const seen = new Set<string>();
  for (const rawPath of rootPaths) {
    const path = resolvePlatformPath(rawPath, server.platform);
    if (!isPathAllowed(server, path)) return { deniedRoot: rawPath };
    if (!seen.has(path)) {
      seen.add(path);
      roots.push(path);
    }
  }
  return roots.length > 0 ? { roots } : {};
}

export async function persistPendingSessionWorkspace(
  server: BridgeWebSocketServer,
  sessionId: string,
): Promise<void> {
  const workspace = server.pendingSessionWorkspaces.get(sessionId);
  const session = server.sessionManager.get(sessionId);
  if (!workspace || !session?.claudeSessionId || !server.workspaceStore) return;
  try {
    await server.workspaceStore.assignSession(
      session.provider,
      session.claudeSessionId,
      workspace,
    );
    server.pendingSessionWorkspaces.delete(sessionId);
  } catch (error) {
    console.error("[workspace] Failed to persist session assignment:", error);
  }
}

export function workspaceForRuntimeSession(
  server: BridgeWebSocketServer,
  session: SessionInfo,
): ResolvedWorkspace | undefined {
  const pending = server.pendingSessionWorkspaces.get(session.id);
  if (pending) {
    return { ...pending, rootPaths: [...pending.rootPaths] };
  }
  if (!session.claudeSessionId || !server.workspaceStore) return undefined;
  const assignment = server.workspaceStore.getAssignment(
    session.provider,
    session.claudeSessionId,
  );
  if (!assignment) return undefined;
  const project = assignment.projectId
    ? server.workspaceStore.getProject(assignment.projectId)
    : undefined;
  const projectName = project?.name ?? assignment.projectName;
  return {
    kind: assignment.kind,
    ...(assignment.projectId ? { projectId: assignment.projectId } : {}),
    ...(projectName ? { projectName } : {}),
    rootPaths: [...assignment.rootPaths],
  };
}

export function attachWorkspaceToRuntimeSession(
  server: BridgeWebSocketServer,
  sessionId: string,
  workspace: ResolvedWorkspace | undefined,
): void {
  if (!workspace) return;
  server.pendingSessionWorkspaces.set(sessionId, workspace);
  void persistPendingSessionWorkspace(server, sessionId);
}

export function projectsMessage(
  server: BridgeWebSocketServer,
  requestId?: string,
): ServerMessage {
  return {
    type: "projects",
    projects: server.workspaceStore?.listProjects() ?? [],
    ...(requestId ? { requestId } : {}),
  };
}

export function sendWorkspaceMutationError(
  server: BridgeWebSocketServer,
  ws: WebSocket,
  requestId: string | undefined,
  action: string,
  error: unknown,
): void {
  server.send(ws, {
    type: "error",
    requestId,
    errorCode: "workspace_write_failed",
    message: `Failed to ${action}: ${error instanceof Error ? error.message : String(error)}`,
  });
}

export function projectHistoryMessage(
  server: BridgeWebSocketServer,
): Extract<ServerMessage, { type: "project_history" }> {
  const projects = server.projectHistory?.getProjects() ?? [];
  const removedProjects = server.projectHistory?.getRemovedProjects() ?? [];
  return removedProjects.length > 0
    ? { type: "project_history", projects, removedProjects }
    : { type: "project_history", projects };
}
