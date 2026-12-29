import { readFile, writeFile, mkdir } from "node:fs/promises";
import { join, dirname } from "node:path";
import { homedir } from "node:os";
import { normalizeWorktreePath } from "./sessions-index.js";

const DEFAULT_HISTORY_FILE = join(homedir(), ".ccpocket", "project-history.json");
const MAX_PROJECTS = 20;
const MAX_REMOVED_PROJECTS = 100;

/** Minimum path depth to be considered a valid project path (e.g. /Users/name/project = 3). */
const MIN_PATH_SEGMENTS = 3;
const WINDOWS_DRIVE_PATH_RE = /^[A-Za-z]:[\\/]/;
const WINDOWS_UNC_PATH_RE = /^\\\\[^\\/]+[\\/][^\\/]+/;

function isValidProjectPath(path: string): boolean {
  if (path.startsWith("/")) {
    const segments = path.split("/").filter(Boolean);
    return segments.length >= MIN_PATH_SEGMENTS;
  }
  if (WINDOWS_DRIVE_PATH_RE.test(path) || WINDOWS_UNC_PATH_RE.test(path)) {
    const segments = path.split(/[\\/]+/).filter(Boolean);
    return segments.length >= MIN_PATH_SEGMENTS;
  }
  return false;
}

function sanitizePaths(raw: unknown): { cleaned: string[]; rawCount: number } {
  if (!Array.isArray(raw)) {
    return { cleaned: [], rawCount: 0 };
  }
  const strings = raw.filter((p): p is string => typeof p === "string");
  const seen = new Set<string>();
  const cleaned = strings
    .map(normalizeWorktreePath)
    .filter(isValidProjectPath)
    .filter((p) => (seen.has(p) ? false : (seen.add(p), true)));
  return { cleaned, rawCount: strings.length };
}

export class ProjectHistory {
  private projects: string[] = [];
  private removedProjects: string[] = [];
  private readonly filePath: string;
  /** Serializes index writes so concurrent saves never interleave. */
  private saveChain: Promise<void> = Promise.resolve();

  constructor(filePath?: string) {
    this.filePath = filePath ?? DEFAULT_HISTORY_FILE;
  }

  async init(): Promise<void> {
    await mkdir(dirname(this.filePath), { recursive: true });
    try {
      const data = await readFile(this.filePath, "utf-8");
      const parsed = JSON.parse(data);
      if (Array.isArray(parsed)) {
        const { cleaned, rawCount } = sanitizePaths(parsed);
        this.projects = cleaned;
        this.removedProjects = [];
        // Persist cleaned data if invalid entries were removed
        if (this.projects.length < rawCount) {
          this.saveIndex().catch(() => {});
        }
      } else if (parsed && typeof parsed === "object") {
        const record = parsed as Record<string, unknown>;
        const projectsResult = sanitizePaths(record.projects);
        const removedResult = sanitizePaths(record.removedProjects);
        const activeSet = new Set(projectsResult.cleaned);
        this.projects = projectsResult.cleaned;
        this.removedProjects = removedResult.cleaned
          .filter((p) => !activeSet.has(p))
          .slice(0, MAX_REMOVED_PROJECTS);
        if (
          this.projects.length < projectsResult.rawCount ||
          this.removedProjects.length < removedResult.rawCount
        ) {
          this.saveIndex().catch(() => {});
        }
      }
    } catch {
      // File doesn't exist or is corrupt — start fresh
      this.projects = [];
      this.removedProjects = [];
    }
  }

  addProject(path: string): void {
    const normalized = normalizeWorktreePath(path);
    if (!isValidProjectPath(normalized)) return;
    // Remove existing entry (if any) and add to front
    this.projects = this.projects.filter((p) => p !== normalized);
    this.projects.unshift(normalized);
    // Re-adding a previously removed project restores it to the list
    this.removedProjects = this.removedProjects.filter(
      (p) => p !== path && p !== normalized,
    );
    // Enforce max limit
    if (this.projects.length > MAX_PROJECTS) {
      this.projects = this.projects.slice(0, MAX_PROJECTS);
    }
    this.saveIndex().catch((err) => {
      console.error("[project-history] Failed to save:", err);
    });
  }

  getProjects(): string[] {
    return [...this.projects];
  }

  getRemovedProjects(): string[] {
    return [...this.removedProjects];
  }

  removeProject(path: string): void {
    const normalized = normalizeWorktreePath(path);
    this.projects = this.projects.filter(
      (p) => p !== path && p !== normalized,
    );
    if (isValidProjectPath(normalized)) {
      this.removedProjects = this.removedProjects.filter(
        (p) => p !== path && p !== normalized,
      );
      this.removedProjects.unshift(normalized);
      if (this.removedProjects.length > MAX_REMOVED_PROJECTS) {
        this.removedProjects = this.removedProjects.slice(
          0,
          MAX_REMOVED_PROJECTS,
        );
      }
    }
    this.saveIndex().catch((err) => {
      console.error("[project-history] Failed to save:", err);
    });
  }

  private saveIndex(): Promise<void> {
    const next = this.saveChain
      .catch(() => {})
      .then(() => {
        // Snapshot at write time so the last queued save persists the latest
        // list, whatever order the callers ran in.
        const payload =
          this.removedProjects.length > 0
            ? {
                projects: this.projects,
                removedProjects: this.removedProjects,
              }
            : this.projects;
        return writeFile(this.filePath, JSON.stringify(payload, null, 2), "utf-8");
      });
    this.saveChain = next;
    return next;
  }
}
