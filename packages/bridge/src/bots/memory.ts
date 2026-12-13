import { randomUUID } from "node:crypto";
import { requireBot, type BotNote, type BotRecord, type BotSource } from "./protocol.js";
import { sameRoots, type BotProject } from "./scope.js";

// Missing drives can come back. Keep unavailable notes out of all prompts,
// profile exports and client responses until the exact roots return.
export function reconcileNotes(bot: BotRecord, projects: BotProject[]) {
  const notes = [...bot.notes ?? [], ...bot.offlineNotes ?? []];
  bot.notes = [];
  bot.offlineNotes = [];
  for (const note of notes) {
    if (!note.projectId) {
      bot.notes.push(note);
      continue;
    }
    if (!bot.projectIds.includes(note.projectId)) continue;
    const current = projects.find(p => p.id === note.projectId);
    if (!current) bot.offlineNotes.push(note);
    else if (sameRoots(current.roots, note.roots)) bot.notes.push(note);
  }
}

export function publicNotes(bot: BotRecord) {
  return bot.notes?.map(({ id, text, projectId }) => ({ id, text, projectId })) ?? [];
}

// Stage writes until the answer succeeds. The provider can neither edit files
// nor set scope, and a late result cannot overwrite a profile edited elsewhere.
export class TurnMemory {
  private readonly version: number;
  private role: string;
  private persona: string;
  private notes: BotNote[];
  private changed = new Set<string>();

  constructor(
    private bot: BotRecord,
    private projects: BotProject[],
    private user: string | undefined,
    private sources: Map<string, BotSource>,
    private replyProject?: string,
  ) {
    this.version = bot.version;
    this.role = bot.role;
    this.persona = bot.persona ?? "";
    this.notes = [...bot.notes ?? []];
  }

  stage({ kind, text, projectId, replaceId }: Record<string, unknown>) {
    requireBot(typeof text === "string" && text.trim() && text.length <= 500 &&
      !/[\r\n\0]|-----BEGIN .*PRIVATE KEY|(?:password|api[_ -]?key|token|secret)\s*[:=]|\b(?:sk-|ghp_|github_pat_|xox[baprs]-)[\w-]{10,}/i.test(text),
      "invalid_arguments");
    requireBot(this.changed.size < 5 && this.version === this.bot.version, "version_conflict");
    const value = text.trim();
    let scope: Pick<BotNote, "projectId" | "roots"> = {};
    if (kind === "project") {
      const project = this.projects.find(p => p.id === projectId);
      requireBot(project && (this.user === undefined ? project.id === this.replyProject :
        this.user.includes(value) || [...this.sources.values()].some(s => s.projectId === project.id)),
        "scope_changed");
      scope = { projectId: project.id, roots: project.roots };
    } else if (kind === "persona") {
      requireBot(!projectId && this.user?.includes(value), "invalid_arguments");
      requireBot(!replaceId || replaceId === "persona", "invalid_arguments");
      if (replaceId === "persona") {
        if (value !== this.persona) {
          requireBot(value.length <= 12_000, "memory_full");
          this.persona = value;
          this.changed.add("persona");
        }
        return;
      }
      const existingLines = this.persona ? this.persona.split(/\r?\n/).map(line => line.trim()).filter(Boolean) : [];
      if (existingLines.includes(value)) return;
      const nextPersona = this.persona.trim() ? this.persona.trimEnd() + "\n" + value : value;
      requireBot(nextPersona.length <= 12_000, "memory_full");
      this.persona = nextPersona;
      this.changed.add("persona");
      return;
    } else {
      requireBot((kind === "role" || kind === "preference") && !projectId &&
        this.user?.includes(value), "invalid_arguments");
      if (kind === "role") {
        if (value !== this.role) {
          this.role = value;
          this.changed.add("role");
        }
        return;
      }
    }
    const old = this.notes.find(n => n.id === replaceId);
    requireBot(!replaceId || (old && old.projectId === scope.projectId), "invalid_arguments");
    if (this.notes.some(n => n.text === value && n.projectId === scope.projectId)) return;
    const note = { id: old?.id ?? randomUUID(), text: value, ...scope };
    const next = [...this.notes.filter(n => n !== old), note];
    const total = [...next, ...this.bot.offlineNotes ?? []];
    requireBot(total.length <= 64 && total.reduce((sum, n) => sum + n.text.length, 0) <= 12000, "memory_full");
    this.notes = next;
    this.changed.add(note.id);
  }

  commit() {
    if (!this.changed.size || this.version !== this.bot.version) return;
    Object.assign(this.bot, { role: this.role, persona: this.persona, notes: this.notes, version: this.version + 1 });
    return [...this.changed];
  }
}
