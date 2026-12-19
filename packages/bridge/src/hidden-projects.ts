import { realpathSync } from "node:fs";
import { homedir, tmpdir } from "node:os";

/**
 * Projects hidden from the recent-session history (docs/hidden-projects.md).
 *
 * Stored in shared state under [HIDDEN_PROJECTS_KEY] so every device of a
 * Bridge hides the same projects. Unlike other shared keys, the Bridge reads
 * this value: it excludes matching sessions before paging.
 */
export const HIDDEN_PROJECTS_KEY = "hidden_projects";

export interface HiddenProjectsSetting {
  /** Paths and glob patterns (`*`, `**`, `?`, leading `~/`). */
  patterns: string[];
  /** Also hide projects under the system temp directories (default on). */
  tempDirs: boolean;
}

export const HIDDEN_PROJECTS_MAX_PATTERNS = 200;
const MAX_PATTERN_LENGTH = 1024;

/** The stored value, or the default (temp dirs only) for anything else. */
export function parseHiddenProjects(value: unknown): HiddenProjectsSetting {
  const record =
    value && typeof value === "object" && !Array.isArray(value)
      ? (value as Record<string, unknown>)
      : {};
  const patterns = Array.isArray(record.patterns)
    ? record.patterns
        .filter(
          (pattern): pattern is string =>
            typeof pattern === "string" &&
            pattern.trim().length > 0 &&
            pattern.length <= MAX_PATTERN_LENGTH,
        )
        .map((pattern) => pattern.trim())
        .slice(0, HIDDEN_PROJECTS_MAX_PATTERNS)
    : [];
  return { patterns, tempDirs: record.tempDirs !== false };
}

/** The system temp directories, as they appear in recorded session paths. */
export function tempDirPatterns(
  platform: NodeJS.Platform = process.platform,
  systemTmp: string = tmpdir(),
): string[] {
  const dirs = new Set<string>([systemTmp]);
  try {
    dirs.add(realpathSync(systemTmp));
  } catch {
    // Missing temp dir: the configured path is still worth matching.
  }
  if (platform !== "win32") dirs.add("/tmp");
  if (platform === "darwin") {
    // macOS links /tmp and /var to /private/*; sessions record either form.
    dirs.add("/private/tmp");
    for (const dir of [...dirs]) {
      if (dir.startsWith("/var/")) dirs.add(`/private${dir}`);
      if (dir.startsWith("/private/var/")) dirs.add(dir.slice("/private".length));
    }
  }
  return [...dirs].map((dir) => `${trimTrailingSeparators(dir)}/**`);
}

function trimTrailingSeparators(path: string): string {
  const trimmed = path.replace(/[\\/]+$/, "");
  return trimmed.length > 0 ? trimmed : path;
}

function normalizePath(path: string): string {
  return trimTrailingSeparators(path.replace(/\\/g, "/"));
}

function globToRegExp(pattern: string, caseInsensitive: boolean): RegExp {
  let source = "";
  for (let i = 0; i < pattern.length; i++) {
    const char = pattern[i];
    if (char === "*") {
      if (pattern[i + 1] === "*") {
        i++;
        // `dir/**` also matches `dir` itself.
        if (pattern[i + 1] === undefined && source.endsWith("/")) {
          source = `${source.slice(0, -1)}(?:/.*)?`;
        } else {
          source += ".*";
        }
      } else {
        source += "[^/]*";
      }
    } else if (char === "?") {
      source += "[^/]";
    } else {
      source += char.replace(/[.+^${}()|[\]\\]/g, "\\$&");
    }
  }
  return new RegExp(`^${source}$`, caseInsensitive ? "i" : "");
}

/**
 * Whether a project path is hidden. A pattern with a `/` matches the whole
 * path; one without (`*-e2e`) matches the last path segment.
 */
export function compileHiddenProjectMatcher(
  patterns: readonly string[],
  options: { platform?: NodeJS.Platform; home?: string } = {},
): (projectPath: string) => boolean {
  const platform = options.platform ?? process.platform;
  const home = normalizePath(options.home ?? homedir());
  const caseInsensitive = platform === "win32";
  const matchers = patterns.map((raw) => {
    let pattern = normalizePath(raw.trim());
    if (pattern === "~") pattern = home;
    else if (pattern.startsWith("~/")) pattern = `${home}${pattern.slice(1)}`;
    const regex = globToRegExp(pattern, caseInsensitive);
    const wholePath = pattern.includes("/");
    return (path: string) =>
      regex.test(wholePath ? path : (path.split("/").pop() ?? path));
  });
  if (matchers.length === 0) return () => false;
  return (projectPath) => {
    if (!projectPath) return false;
    const path = normalizePath(projectPath);
    return matchers.some((matches) => matches(path));
  };
}

/** Every pattern in effect for a stored setting. */
export function effectiveHiddenProjectPatterns(
  setting: HiddenProjectsSetting,
  platform: NodeJS.Platform = process.platform,
): string[] {
  return [
    ...(setting.tempDirs ? tempDirPatterns(platform) : []),
    ...setting.patterns,
  ];
}
