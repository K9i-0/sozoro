import { createHash } from "node:crypto";
import { realpath } from "node:fs/promises";
import {
  DEFAULT_FILESYSTEM_FILE_LIST_EXCLUDED_DIRS,
  collectFileSystemFiles,
  isGitFileListingUnavailable,
  listGitFilesForClient,
  requirePositiveLimit,
  serializedFileEntryBytes,
  toPosixRelativePath,
} from "./git-operations.js";

const DEFAULT_FILE_INDEX_FS_MAX_DEPTH = 12;
const DEFAULT_FILE_INDEX_TTL_MS = 1_500;
const DEFAULT_MAX_HISTORY_PER_PROJECT = 5;
const DEFAULT_MAX_CACHED_PROJECTS = 16;
const DEFAULT_DELTA_MAX_CHANGES = 2_000;

export interface FileIndexListingOptions {
  maxEntries: number;
  maxBytes: number;
}

export interface FileIndexListing {
  files: string[];
  truncated: boolean;
  totalFiles?: number;
}

export type FileIndexSyncResult =
  | {
      mode: "unchanged";
      revision: string;
      totalFiles?: number;
      truncated: boolean;
    }
  | {
      mode: "delta";
      revision: string;
      added: string[];
      removed: string[];
      totalFiles?: number;
      truncated: boolean;
    }
  | {
      mode: "full";
      revision: string;
      files: string[];
      totalFiles?: number;
      truncated: boolean;
    };

export interface ProjectFileIndexStoreOptions {
  maxEntries: number;
  maxBytes: number;
  ttlMs?: number;
  maxHistoryPerProject?: number;
  maxCachedProjects?: number;
  deltaMaxChanges?: number;
  /** Optional listing override for unit tests. */
  listFiles?: (
    projectPath: string,
    options: FileIndexListingOptions,
  ) => Promise<FileIndexListing>;
  /** Optional clock override for unit tests. */
  now?: () => number;
}

interface FileIndexSnapshot {
  revision: string;
  files: string[];
  truncated: boolean;
  totalFiles?: number;
  scannedAt: number;
}

interface ProjectIndexEntry {
  current?: FileIndexSnapshot;
  history: Map<string, string[]>;
  inFlight?: Promise<FileIndexSnapshot>;
}

function compareCodeUnits(a: string, b: string): number {
  return a < b ? -1 : a > b ? 1 : 0;
}

function normalizeRelativePath(path: string): string {
  return toPosixRelativePath(path).replace(/^\/+/, "");
}

function requireNonNegativeInt(value: number, name: string): number {
  if (!Number.isSafeInteger(value) || value < 0) {
    throw new Error(`${name} must be a non-negative integer`);
  }
  return value;
}

/**
 * List visible project files (tracked + untracked for Git repositories, or a
 * bounded filesystem walk for non-Git directories), normalized to POSIX
 * relative paths, deduplicated, and sorted by UTF-16 code-unit order.
 */
export async function listVisibleProjectFiles(
  projectPath: string,
  options: FileIndexListingOptions,
): Promise<FileIndexListing> {
  const maxEntries = requirePositiveLimit(options.maxEntries, "maxEntries");
  const maxBytes = requirePositiveLimit(options.maxBytes, "maxBytes");

  let rawFiles: string[];
  let rawTruncated = false;

  try {
    const visible = await listGitFilesForClient(projectPath, {
      maxEntries,
      maxBytes,
    });
    rawFiles = visible.files;
    rawTruncated = visible.truncated;
  } catch (err) {
    if (!isGitFileListingUnavailable(err)) throw err;
    const fileSystemResult = await collectFileSystemFiles(projectPath, {
      maxDepth: DEFAULT_FILE_INDEX_FS_MAX_DEPTH,
      maxFiles: maxEntries + 1,
      excludedDirs: DEFAULT_FILESYSTEM_FILE_LIST_EXCLUDED_DIRS,
    });
    rawFiles = fileSystemResult.files;
    rawTruncated = fileSystemResult.traversalTruncated;
  }

  const unique = new Set<string>();
  for (const file of rawFiles) {
    const normalized = normalizeRelativePath(file);
    if (normalized) unique.add(normalized);
  }
  const sorted = [...unique].sort(compareCodeUnits);

  const files: string[] = [];
  let bytes = 0;
  let limitTruncated = false;
  for (const file of sorted) {
    const nextBytes = serializedFileEntryBytes(file, files.length > 0);
    if (files.length >= maxEntries || bytes + nextBytes > maxBytes) {
      limitTruncated = true;
      break;
    }
    files.push(file);
    bytes += nextBytes;
  }

  const truncated = rawTruncated || limitTruncated;
  return {
    files,
    truncated,
    ...(truncated ? {} : { totalFiles: files.length }),
  };
}

/**
 * Compute a deterministic 24-hex-char SHA-256 revision prefix over the
 * truncation flag and NUL-separated file paths.
 */
export function computeFileIndexRevision(
  files: readonly string[],
  truncated: boolean,
): string {
  const hash = createHash("sha256");
  hash.update(truncated ? "1\n" : "0\n", "utf8");
  for (let i = 0; i < files.length; i++) {
    if (i > 0) hash.update("\0", "utf8");
    hash.update(files[i], "utf8");
  }
  return hash.digest("hex").slice(0, 24);
}

/**
 * Compute the added and removed entries between two code-unit-sorted file lists
 * in O(N + M) time.
 */
export function diffSortedFileLists(
  previous: readonly string[],
  current: readonly string[],
): { added: string[]; removed: string[] } {
  const added: string[] = [];
  const removed: string[] = [];
  let i = 0;
  let j = 0;

  while (i < previous.length && j < current.length) {
    const prev = previous[i];
    const curr = current[j];
    if (prev === curr) {
      i += 1;
      j += 1;
    } else if (prev < curr) {
      removed.push(prev);
      i += 1;
    } else {
      added.push(curr);
      j += 1;
    }
  }

  while (i < previous.length) {
    removed.push(previous[i]);
    i += 1;
  }
  while (j < current.length) {
    added.push(current[j]);
    j += 1;
  }

  return { added, removed };
}

/**
 * Per-project cache of revisioned file index snapshots supporting TTL reuse,
 * in-flight rescan coalescing, LRU eviction, and delta sync across recent
 * revisions.
 */
export class ProjectFileIndexStore {
  private readonly maxEntries: number;
  private readonly maxBytes: number;
  private readonly ttlMs: number;
  private readonly maxHistoryPerProject: number;
  private readonly maxCachedProjects: number;
  private readonly deltaMaxChanges: number;
  private readonly listFiles: (
    projectPath: string,
    options: FileIndexListingOptions,
  ) => Promise<FileIndexListing>;
  private readonly now: () => number;
  private readonly projects = new Map<string, ProjectIndexEntry>();

  constructor(options: ProjectFileIndexStoreOptions) {
    this.maxEntries = requirePositiveLimit(options.maxEntries, "maxEntries");
    this.maxBytes = requirePositiveLimit(options.maxBytes, "maxBytes");
    this.ttlMs = requireNonNegativeInt(
      options.ttlMs ?? DEFAULT_FILE_INDEX_TTL_MS,
      "ttlMs",
    );
    this.maxHistoryPerProject = requirePositiveLimit(
      options.maxHistoryPerProject ?? DEFAULT_MAX_HISTORY_PER_PROJECT,
      "maxHistoryPerProject",
    );
    this.maxCachedProjects = requirePositiveLimit(
      options.maxCachedProjects ?? DEFAULT_MAX_CACHED_PROJECTS,
      "maxCachedProjects",
    );
    this.deltaMaxChanges = requireNonNegativeInt(
      options.deltaMaxChanges ?? DEFAULT_DELTA_MAX_CHANGES,
      "deltaMaxChanges",
    );
    this.listFiles = options.listFiles ?? listVisibleProjectFiles;
    this.now = options.now ?? (() => Date.now());
  }

  async sync(
    projectPath: string,
    knownRevision?: string,
  ): Promise<FileIndexSyncResult> {
    const canonicalPath = await realpath(projectPath);
    const entry = this.getOrCreateEntry(canonicalPath);

    let snapshot: FileIndexSnapshot;
    if (entry.inFlight) {
      snapshot = await entry.inFlight;
    } else if (
      entry.current &&
      this.now() - entry.current.scannedAt < this.ttlMs
    ) {
      snapshot = entry.current;
    } else {
      const scan = this.scanAndStore(canonicalPath, entry);
      entry.inFlight = scan;
      try {
        snapshot = await scan;
      } catch (err) {
        if (
          !entry.current &&
          this.projects.get(canonicalPath) === entry
        ) {
          this.projects.delete(canonicalPath);
        }
        throw err;
      } finally {
        if (entry.inFlight === scan) {
          entry.inFlight = undefined;
        }
      }
    }

    const totalField = snapshot.truncated
      ? {}
      : { totalFiles: snapshot.totalFiles };

    if (knownRevision !== undefined && knownRevision === snapshot.revision) {
      return {
        mode: "unchanged",
        revision: snapshot.revision,
        truncated: snapshot.truncated,
        ...totalField,
      };
    }

    if (knownRevision !== undefined) {
      const previousFiles = entry.history.get(knownRevision);
      if (previousFiles !== undefined) {
        const { added, removed } = diffSortedFileLists(
          previousFiles,
          snapshot.files,
        );
        const changeCount = added.length + removed.length;
        if (
          changeCount <= this.deltaMaxChanges &&
          changeCount * 2 < snapshot.files.length
        ) {
          return {
            mode: "delta",
            revision: snapshot.revision,
            added,
            removed,
            truncated: snapshot.truncated,
            ...totalField,
          };
        }
      }
    }

    return {
      mode: "full",
      revision: snapshot.revision,
      files: snapshot.files,
      truncated: snapshot.truncated,
      ...totalField,
    };
  }

  private getOrCreateEntry(canonicalPath: string): ProjectIndexEntry {
    const existing = this.projects.get(canonicalPath);
    if (existing) {
      this.projects.delete(canonicalPath);
      this.projects.set(canonicalPath, existing);
      return existing;
    }
    const created: ProjectIndexEntry = { history: new Map() };
    this.projects.set(canonicalPath, created);
    while (this.projects.size > this.maxCachedProjects) {
      const oldestKey = this.projects.keys().next().value;
      if (oldestKey === undefined) break;
      this.projects.delete(oldestKey);
    }
    return created;
  }

  private async scanAndStore(
    canonicalPath: string,
    entry: ProjectIndexEntry,
  ): Promise<FileIndexSnapshot> {
    const listed = await this.listFiles(canonicalPath, {
      maxEntries: this.maxEntries,
      maxBytes: this.maxBytes,
    });
    const revision = computeFileIndexRevision(listed.files, listed.truncated);
    const scannedAt = this.now();
    const files =
      entry.current && entry.current.revision === revision
        ? entry.current.files
        : listed.files;
    const snapshot: FileIndexSnapshot = {
      revision,
      files,
      truncated: listed.truncated,
      ...(listed.truncated ? {} : { totalFiles: files.length }),
      scannedAt,
    };
    entry.current = snapshot;
    entry.history.delete(revision);
    entry.history.set(revision, files);
    while (entry.history.size > this.maxHistoryPerProject) {
      const oldestRevision = entry.history.keys().next().value;
      if (oldestRevision === undefined) break;
      entry.history.delete(oldestRevision);
    }
    return snapshot;
  }
}
