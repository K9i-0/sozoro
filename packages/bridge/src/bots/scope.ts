import { existsSync, realpathSync, statSync } from "node:fs";
import { createHash } from "node:crypto";
import { basename, dirname, isAbsolute, join, resolve } from "node:path";
import { isPathWithinAllowedDirectory, resolvePlatformPath } from "../path-utils.js";
import type { SessionInfo } from "../session.js";
import type { BridgeWebSocketServer } from "../websocket.js";
import { isPathAllowed } from "../websocket/file-access.js";
import { normalizeWorkspaceRoots, workspaceForRuntimeSession } from "../websocket/workspaces.js";
import { worktreesRoot } from "../worktree.js";
import {
  type BotOperation, type BotRecord, type BotSchedule, type BotTarget, type SchedulePauseDetail, requireBot,
} from "./protocol.js";
import type { BotStore } from "./store.js";

export interface BotProject { id: string; name: string; roots: string[]; folderPath?: string }

export function workerProjectName(name: string, rootPath?: string): string {
  return rootPath === undefined ? name : name + " · " + rootPath;
}

export function canonical(path: string): string | undefined {
  try {
    return realpathSync.native(path);
  } catch {
    return undefined;
  }
}

export function sameRoots(a?: string[], b?: string[]): boolean {
  return !!a && !!b && a.length === b.length && a.every((root, index) => root === b[index]);
}

export class BotScope {
  /** Runtime ids alone are never proof of ownership after a restart. */
  private started = new WeakMap<SessionInfo, BotOperation>();

  constructor(private server: BridgeWebSocketServer, private store: BotStore) {}

  private allowedReal(real: string): boolean {
    if (isPathWithinAllowedDirectory(real, canonical(this.store.root) ?? this.store.root)) return false;
    return !this.server.allowedDirs.length || this.server.allowedDirs.some(dir => {
      const root = canonical(dir);
      return root && isPathWithinAllowedDirectory(real, root);
    });
  }

  private allowed(path: string): string | undefined {
    const real = canonical(path);
    return real && this.allowedReal(real) ? real : undefined;
  }

  allowedPath(path: string): string | undefined {
    return this.allowed(path);
  }

  isAllowedWorktree(projectRoot: string, worktreePath: string): boolean {
    const primary = this.allowed(projectRoot);
    const worktree = this.allowed(worktreePath);
    if (!primary || !worktree) return false;
    return dirname(worktree) === resolve(worktreesRoot(primary));
  }

  matchProject(
    bot: BotRecord,
    projectPath: string,
    extraPaths: string[] = [],
    assignmentProjectId?: string,
    worktreePath?: string,
  ): BotProject | undefined {
    const projects = this.projects(bot);
    const roots = new Set(projects.flatMap(project => project.roots));
    if (!roots.size) return undefined;
    const primary = this.allowed(projectPath);
    if (!primary || !roots.has(primary)) return undefined;
    const extra = extraPaths.map(path => this.allowed(path));
    const matches = projects.filter(p =>
      (!assignmentProjectId || p.id === assignmentProjectId) &&
      p.roots.includes(primary) &&
      extra.every(path => path && p.roots.includes(path)),
    );
    const project = matches.find(p => p.folderPath) ?? matches[0];
    if (!project) return undefined;
    if (worktreePath && !this.isAllowedWorktree(primary, worktreePath)) {
      return undefined;
    }
    return project;
  }

  previouslyAuthorized(bot: BotRecord, provider: "antigravity" | "codex", conversationId: string, projectId: string): boolean {
    const project = this.projects(bot).find(p => p.id === projectId);
    if (!project) return false;
    for (let i = this.store.operations.length - 1; i >= 0; i--) {
      const op = this.store.operations[i];
      if (op.botId !== bot.id) continue;
      if (op.status === "proposed" || op.status === "cancelled" || op.status === "expired") continue;
      const matchesTarget = op.target?.provider === provider && op.target.conversationId === conversationId &&
        op.target.projectId === projectId;
      const matchesResume = op.action.kind === "resume" && op.action.provider === provider &&
        op.action.conversationId === conversationId && op.action.projectId === projectId;
      if (!matchesTarget && !matchesResume) continue;
      if (sameRoots(op.roots, project.roots)) return true;
    }
    return false;
  }

  private recent = new Set<string>();

  rememberRecent(sessions: unknown[]) {
    for (const item of sessions) {
      const path = (item as { projectPath?: unknown } | null)?.projectPath;
      if (typeof path !== "string" || !isAbsolute(path)) continue;
      this.recent.delete(path);
      this.recent.add(path);
      if (this.recent.size > 500) this.recent.delete(this.recent.values().next().value!);
    }
  }

  projects(bot?: BotRecord): BotProject[] {
    const result: BotProject[] = [];
    const workspaces = this.server.workspaceStore?.listProjects() ?? [];
    for (const project of workspaces) {
      if (bot && !bot.projectIds.includes(project.id)) continue;
      const normalized = normalizeWorkspaceRoots(this.server, project.rootPaths).roots;
      if (!normalized) continue;
      const roots = normalized.map(root => this.allowed(root));
      if (roots.every((root): root is string => !!root)) {
        result.push({ id: project.id, name: project.name, roots });
      }
    }
    // Pin selected real paths independently of rolling session history. Only
    // enumerate the catalogue for the picker, never on each bot tick.
    const paths = bot ? bot.folders ?? [] : [
      ...workspaces.flatMap(p => p.rootPaths),
      ...(this.server.projectHistory?.getProjects() ?? []),
      ...this.server.sessionManager.list().map(s => s.projectPath),
      ...this.recent,
      ...this.store.bots.flatMap(b => b.folders ?? []),
    ];
    const seen = new Set<string>();
    for (const path of new Set(paths)) {
      if (!path || !isAbsolute(path)) continue;
      const real = this.allowed(path);
      if (!real || !basename(real) || seen.has(real)) continue;
      try {
        if (!statSync(real).isDirectory()) continue;
      } catch {
        continue; // A recent folder can disappear or lose access during enumeration.
      }
      const id = "folder-" + createHash("sha256").update(real).digest("hex");
      if (bot && !bot.projectIds.includes(id)) continue;
      const folderPath = normalizeWorkspaceRoots(this.server, [path]).roots?.[0];
      if (!folderPath || this.allowed(folderPath) !== real) continue;
      seen.add(real);
      result.push({ id, name: basename(real), roots: [real], folderPath });
    }
    return result;
  }

  key(bot: BotRecord): string {
    return JSON.stringify(this.projects(bot).map(({ id, roots }) => [id, roots]).sort());
  }

  /** A saved reply may be summarized after its worker has stopped, but
   * never after its approved roots have changed. */
  assigned(bot: BotRecord, op: BotOperation): boolean {
    return this.projects(bot).some(p => p.id === op.target?.projectId && sameRoots(p.roots, op.roots));
  }

  workerRoot(provider: string, conversationId: string): string | undefined {
    const action = this.store.worker(provider, conversationId)?.action;
    return action?.kind === "start" ? action.rootPath : undefined;
  }

  /** A provider history row may survive a missing start operation. Do not
   * expand an existing one-root assignment to a multi-root project. */
  resumeRoot(provider: "codex" | "antigravity", conversationId: string, project: BotProject) {
    const owner = this.store.worker(provider, conversationId);
    const selected = owner?.action.kind === "start" ? owner.action.rootPath : undefined;
    const saved = this.server.workspaceStore?.getAssignment(provider, conversationId);
    if (selected !== undefined) {
      requireBot(owner?.target?.projectId === project.id && project.roots.includes(selected), "scope_changed");
    }
    if (saved && (selected !== undefined || (saved.projectId && saved.rootPaths.length === 1))) {
      const root = this.allowed(saved.rootPaths[0]);
      requireBot(saved.projectId === project.id && saved.rootPaths.length === 1 && root &&
        project.roots.includes(root) && (selected === undefined || root === selected), "scope_changed");
      if (project.roots.length > 1) return root;
    }
    return selected;
  }

  project(bot: BotRecord, id: string, worktree = false, rootPath?: string): BotProject {
    const project = this.projects(bot).find(item => item.id === id);
    requireBot(project, "scope_changed");
    if (rootPath !== undefined) {
      requireBot(project.roots.includes(rootPath) && statSync(rootPath).isDirectory(), "scope_changed");
    }
    if (worktree) {
      const dir = worktreesRoot(rootPath ?? project.roots[0]);
      requireBot(this.allowedReal(dir) && (!existsSync(dir) ||
        (this.allowed(dir) === dir && statSync(dir).isDirectory())), "worktree_denied");
    }
    return project;
  }

  private classifySchedulePath(
    rawPath: string,
    checkLexical: boolean,
  ): "ok" | "missing" | "disallowed" {
    const resolved = resolvePlatformPath(rawPath, this.server.platform);
    const parentReal = canonical(dirname(resolved));
    const resolvedCanonical = parentReal
      ? join(parentReal, basename(resolved))
      : resolved;
    const storeReal = canonical(this.store.root);
    const inStore = (candidate: string) =>
      isPathWithinAllowedDirectory(candidate, this.store.root, this.server.platform) ||
      (storeReal !== undefined &&
        isPathWithinAllowedDirectory(candidate, storeReal, this.server.platform));
    if (inStore(resolved) || inStore(resolvedCanonical)) {
      return "disallowed";
    }
    const real = canonical(resolved);
    if (real) {
      if (
        !this.allowedReal(real) ||
        (checkLexical && !isPathAllowed(this.server, resolved))
      ) {
        return "disallowed";
      }
      let isDir = false;
      try {
        isDir = statSync(real).isDirectory();
      } catch {
        isDir = false;
      }
      return isDir ? "ok" : "missing";
    }
    const allowed =
      !this.server.allowedDirs.length ||
      this.server.allowedDirs.some((dir) => {
        const dirReal = canonical(dir);
        return (
          isPathWithinAllowedDirectory(resolved, dir, this.server.platform) ||
          isPathWithinAllowedDirectory(resolvedCanonical, dir, this.server.platform) ||
          (dirReal !== undefined &&
            (isPathWithinAllowedDirectory(resolved, dirReal, this.server.platform) ||
              isPathWithinAllowedDirectory(
                resolvedCanonical,
                dirReal,
                this.server.platform,
              )))
        );
      });
    return allowed ? "missing" : "disallowed";
  }

  diagnoseScheduleScope(bot: BotRecord, schedule: BotSchedule): SchedulePauseDetail {
    const projectId = schedule.spec.projectId;
    if (!projectId) return { reason: "scope_changed" };
    const wsProject = this.server.workspaceStore?.listProjects().find(p => p.id === projectId);
    if (!bot.projectIds.includes(projectId)) {
      const projectName = projectId.startsWith("folder-")
        ? (schedule.roots?.[0] ? basename(schedule.roots[0]) || undefined : undefined)
        : wsProject?.name;
      return { reason: "project_unassigned", ...(projectName ? { projectName } : {}) };
    }
    if (projectId.startsWith("folder-")) {
      const targetPath = schedule.roots?.[0];
      const projectName = targetPath ? basename(targetPath) || undefined : undefined;
      if (targetPath) {
        const status = this.classifySchedulePath(targetPath, false);
        if (status === "missing") {
          return { reason: "path_missing", ...(projectName ? { projectName } : {}), paths: [targetPath] };
        }
        if (status === "disallowed") {
          return { reason: "path_not_allowed", ...(projectName ? { projectName } : {}), paths: [targetPath] };
        }
      }
      return { reason: "scope_changed", ...(projectName ? { projectName } : {}) };
    }
    if (!wsProject) return { reason: "project_removed" };
    const missingPaths: string[] = [];
    const disallowedPaths: string[] = [];
    for (const rawPath of wsProject.rootPaths) {
      const status = this.classifySchedulePath(rawPath, true);
      if (status === "missing") missingPaths.push(rawPath);
      else if (status === "disallowed") disallowedPaths.push(rawPath);
    }
    const uniqueMissing = [...new Set(missingPaths)];
    const uniqueDisallowed = [...new Set(disallowedPaths)];
    if (uniqueMissing.length > 0) {
      return { reason: "path_missing", projectName: wsProject.name, paths: uniqueMissing };
    }
    if (uniqueDisallowed.length > 0) {
      return { reason: "path_not_allowed", projectName: wsProject.name, paths: uniqueDisallowed };
    }
    return { reason: "roots_changed", projectName: wsProject.name };
  }

  remember(session: SessionInfo, operation: BotOperation) {
    this.started.set(session, operation);
  }

  origin(session: SessionInfo): BotOperation | undefined {
    const live = this.started.get(session);
    if (live && (!live.target?.conversationId ||
        live.target.conversationId === session.claudeSessionId)) return live;
    if (!session.claudeSessionId) return;
    return this.store.worker(session.provider, session.claudeSessionId);
  }

  originLabel(origin?: BotOperation) {
    if (!origin) return;
    const owner = this.store.bots.find(item => item.id === origin.botId);
    return { botId: origin.botId, operationId: origin.id, name: owner?.name, deleted: !owner };
  }

  targets(bot: BotRecord, claude: ReadonlySet<string> = new Set(), catalog = false): BotTarget[] {
    const projects = this.projects(bot);
    const roots = new Set(projects.flatMap(project => project.roots));
    if (!roots.size) return [];
    const manager = this.server.sessionManager;
    const targets: BotTarget[] = [];
    for (const summary of manager.list()) {
      const session = manager.get(summary.id);
      if (!session || !session.process.isRunning || session.status === "starting") continue;
      if (session.provider === "claude" &&
          (bot.provider !== "codex" || (!catalog && !claude.has(session.id)))) continue;
      if (session.claudeSessionId && this.store.privateThreads.has(session.claudeSessionId)) continue;
      const assignment = workspaceForRuntimeSession(this.server, session);
      const primary = this.allowed(session.projectPath);
      if (!primary || !roots.has(primary)) continue;
      // A source, a worker reply and the facts learned from it must all
      // belong to one assignment covering the entire conversation.
      const extra = [...(assignment?.rootPaths ?? []), ...(session.additionalRoots ?? []),
        ...(session.codexSettings?.additionalWritableRoots ?? [])].map(path => this.allowed(path));
      const matches = projects.filter(p => (!assignment?.projectId || p.id === assignment.projectId) &&
        p.roots.includes(primary) && extra.every(path => path && p.roots.includes(path)));
      const project = matches.find(p => p.folderPath) ?? matches[0];
      if (!project) continue;
      const origin = this.origin(session);
      const selected = origin?.action.kind === "start" ? origin.action.rootPath : undefined;
      if (selected !== undefined && (primary !== selected || extra.some(path => path !== selected) ||
          project.id !== origin?.target?.projectId || session.worktreePath !== origin?.worktreePath)) continue;
      if (assignment?.projectId && assignment.rootPaths.length === 1 &&
          (primary !== extra[0] || extra.some(path => path !== primary))) continue;
      const owned = origin?.botId === bot.id;
      const previouslyAuthorized = owned || (!!session.claudeSessionId &&
        (session.provider === "codex" || session.provider === "antigravity") &&
        this.previouslyAuthorized(bot, session.provider, session.claudeSessionId, project.id));
      const canSend = session.provider !== "claude" && (owned || (!!manager.sessionMessenger &&
        (session.provider !== "antigravity" || manager.relaysSessionToolsToAntigravity)));
      targets.push({
        sessionId: session.id, provider: session.provider, conversationId: session.claudeSessionId,
        projectId: project.id, projectName: workerProjectName(project.name, selected), name: session.name?.trim() || session.provider + "-" + session.id,
        status: session.status, checkedAt: Date.now(), owned, canSend, previouslyAuthorized,
        ...(!catalog || session.provider !== "claude" ? { lastMessage: summary.lastMessage?.slice(0, 800) } : {}),
      });
    }
    return targets;
  }
}
