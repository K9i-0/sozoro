import { join, relative, resolve } from "node:path";
import { opendirSync, statSync } from "node:fs";
import { isDeepStrictEqual } from "node:util";
import { isPathWithinAllowedDirectory } from "../path-utils.js";
import type { BridgeWebSocketServer } from "../websocket.js";
import { normalizeWorkspaceRoots, projectsMessage } from "../websocket/workspaces.js";
import { type BotRecord, type ProjectAction, projectAction, requireBot } from "./protocol.js";
import { type BotProject, type BotScope, canonical, sameRoots } from "./scope.js";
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

  private resolver(bot: BotRecord, catalog: BotProject[], projectId?: string) {
    const target = catalog.find(p => !p.folderPath && p.id === projectId);
    requireBot(projectId === undefined || target, "scope_changed");
    // BotScope exposes canonical roots. WorkspaceStore must retain the
    // approved path spelling, e.g. macOS /var vs /private/var.
    const paths = new Map<string, string>();
    for (const p of [...catalog, ...(target ? [target] : [])]) {
      const originals = p.folderPath ? [p.folderPath] : this.server.workspaceStore?.getProject(p.id)?.rootPaths;
      if (originals) p.roots.forEach((root, i) => paths.set(root, originals[i]));
    }
    // A one-turn selection grants exact roots only. Never expand session scope.
    const assigned = new Set(catalog.filter(p => bot.projectIds.includes(p.id)).flatMap(p => p.roots));
    const folder = (input: string, assignedOnly = false) => {
      if (!input || input.length > 4096 || resolve(input) !== input) return;
      for (const [base, original] of paths) {
        if (assignedOnly && !assigned.has(base)) continue;
        for (const prefix of new Set([base, original])) {
          if (!isPathWithinAllowedDirectory(input, prefix)) continue;
          const suffix = relative(prefix, input);
          if (suffix && !assigned.has(base)) continue;
          const root = join(base, suffix);
          const stored = paths.get(root) ?? join(original, suffix);
          // Reject redirected components, including a link replaced after preview.
          // A more specific, separately assigned root may itself be an alias.
          if (this.scope.allowedPath(input) !== root) continue;
          if (canonical(stored) !== root ||
              !statSync(root, { throwIfNoEntry: false })?.isDirectory() ||
              normalizeWorkspaceRoots(this.server, [stored]).roots?.[0] !== stored) return;
          return { root, stored };
        }
      }
    };
    return { folder, target };
  }

  options(bot: BotRecord, selected: Selection, directory?: string) {
    const catalog = this.catalog(bot, selected);
    if (directory === undefined) return catalog.map(p => ({ ...p, includesDescendants: bot.projectIds.includes(p.id) }));
    const { folder } = this.resolver(bot, catalog);
    const parent = folder(directory, true);
    requireBot(parent, "scope_changed");
    const folders: string[] = [];
    const dir = opendirSync(parent.root);
    try {
      for (let count = 0; count < 1024 && folders.length < 128; count++) {
        const entry = dir.readSync();
        if (!entry) return { folders, truncated: false };
        if (!entry.isDirectory()) continue;
        const child = folder(join(parent.root, entry.name), true);
        if (child) folders.push(child.root);
      }
      return { folders, truncated: true };
    } finally {
      dir.closeSync();
    }
  }

  preview(bot: BotRecord, selected: Selection, projectId: string | undefined, name: string, inputs: string[]): ProjectAction {
    const { folder, target } = this.resolver(bot, this.catalog(bot, selected), projectId);
    requireBot(inputs.length && inputs.length <= 128, "scope_changed");
    const resolved = inputs.map(input => {
      const item = folder(input);
      requireBot(item, "scope_changed");
      return item;
    });
    const roots = resolved.map(item => item.root);
    const storedPaths = resolved.map(item => item.stored);
    requireBot(new Set(roots).size === roots.length, "scope_changed");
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
