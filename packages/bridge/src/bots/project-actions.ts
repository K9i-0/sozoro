import { statSync } from "node:fs";
import { isDeepStrictEqual } from "node:util";
import type { BridgeWebSocketServer } from "../websocket.js";
import { normalizeWorkspaceRoots, projectsMessage } from "../websocket/workspaces.js";
import { type BotRecord, type ProjectAction, projectAction, requireBot } from "./protocol.js";
import { type BotScope, canonical, sameRoots } from "./scope.js";
import type { BotStore } from "./store.js";

type Selection = ProjectAction["selected"];

export class ProjectActions {
  constructor(private server: BridgeWebSocketServer, private store: BotStore, private scope: BotScope) {}

  catalog(bot: BotRecord, selected: Selection) {
    const assigned = this.scope.projects(bot);
    if (!selected.length) return assigned;
    requireBot(bot.sozoroAssistant, "scope_changed");
    const available = this.scope.projects();
    const extra = selected.map(snapshot => {
      const item = available.find(p => p.id === snapshot.id);
      requireBot(item && item.name === snapshot.name && sameRoots(item.roots, snapshot.roots), "scope_changed");
      return item;
    });
    return [...assigned, ...extra.filter(item => !bot.projectIds.includes(item.id))];
  }

  preview(bot: BotRecord, selected: Selection, projectId: string | undefined, name: string, roots: string[]): ProjectAction {
    const catalog = this.catalog(bot, selected);
    const target = catalog.find(p => !p.folderPath && p.id === projectId);
    requireBot(projectId === undefined || target, "scope_changed");
    // BotScope exposes canonical roots. WorkspaceStore must retain the
    // approved path spelling, e.g. macOS /var vs /private/var.
    const paths = new Map<string, string>();
    for (const p of [...catalog, ...(target ? [target] : [])]) {
      const originals = p.folderPath ? [p.folderPath] : this.server.workspaceStore?.getProject(p.id)?.rootPaths;
      if (originals) p.roots.forEach((root, i) => paths.set(root, originals[i]));
    }
    const storedPaths = roots.map(root => paths.get(root) ?? "");
    requireBot(roots.length && roots.length <= 128 && new Set(roots).size === roots.length &&
      roots.every((root, i) => paths.has(root) && canonical(storedPaths[i]) === root &&
        statSync(root, { throwIfNoEntry: false })?.isDirectory()) &&
      sameRoots(storedPaths, normalizeWorkspaceRoots(this.server, storedPaths).roots), "scope_changed");
    const affected = target && !sameRoots(target.roots, roots)
      ? this.store.bots.filter(b => b.projectIds.includes(target.id)).map(b => ({
          id: b.id, name: b.name,
          schedules: [...b.watches, ...b.schedules]
            .filter(s => s.state === "active" && s.spec.projectId === target.id)
            .map(s => s.spec.name),
        }))
      : [];
    return projectAction.parse({ kind: "project", name, roots, storedPaths, selected, affected,
      ...(target ? { projectId: target.id, previous: target } : {}) });
  }

  // Only a whole, explicit rename request can bypass a card. Quoted history,
  // questions, ambiguous names and edits outside the assignment always wait.
  immediate(bot: BotRecord, action: ProjectAction, text: string) {
    const old = action.previous;
    if (!old || !sameRoots(old.roots, action.roots) || old.name === action.name ||
        !bot.projectIds.includes(old.id) ||
        this.catalog(bot, action.selected).filter(p => p.name === old.name).length !== 1) return false;
    const request = text.trim().replace(/[。.!！]$/, "").replace(/してください$/, "して");
    const variants = (value: string) => [value, "「" + value + "」", '"' + value + '"'];
    return variants(old.name).some(from => variants(action.name).some(to => {
      const en = "rename " + from + " to " + to;
      if (request === en || request === "R" + en.slice(1) || request === "please " + en) return true;
      return ["", "マルチプロジェクト", "プロジェクト"].some(prefix =>
        ["を" + to + "に変更して", "を" + to + "に改名して", "の名前を" + to + "にして",
          "の名前を" + to + "に変更して"].some(suffix => request === prefix + from + suffix));
    }));
  }

  async apply(bot: BotRecord, action: ProjectAction, current: () => boolean) {
    const workspace = this.server.workspaceStore;
    requireBot(workspace);
    const { projectId, name, roots, selected } = action;
    // Check inside the workspace write queue so a concurrent editor cannot
    // change an assignment or the impact between approval and mutation.
    const stored = projectId ? workspace.getProject(projectId) : undefined;
    const validate = () => {
      if (projectId) requireBot(isDeepStrictEqual(stored, workspace.getProject(projectId)), "scope_changed");
      requireBot(current() && isDeepStrictEqual(action, this.preview(bot, selected, projectId, name, roots)), "scope_changed");
    };
    if (projectId) {
      requireBot(await workspace.updateProject(projectId, name, action.storedPaths, validate), "scope_changed");
    } else {
      await workspace.createProject(name, action.storedPaths, validate);
    }
    this.server.bots.reconcileScope();
    this.server.broadcast(projectsMessage(this.server));
  }
}
