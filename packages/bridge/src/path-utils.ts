import { homedir, tmpdir } from "node:os";
import { posix, win32 } from "node:path";

function getPathApi(platform: NodeJS.Platform) {
  return platform === "win32" ? win32 : posix;
}

export function stripWindowsExtendedPathPrefix(input: string): string {
  if (!input.startsWith("\\\\?\\")) return input;

  if (input.startsWith("\\\\?\\UNC\\")) {
    return `\\\\${input.slice("\\\\?\\UNC\\".length)}`;
  }

  const trimmed = input.slice("\\\\?\\".length);
  return /^[A-Za-z]:[\\/]/.test(trimmed) ? trimmed : input;
}

export function normalizePlatformPath(
  input: string,
  platform: NodeJS.Platform = process.platform,
): string {
  const pathApi = getPathApi(platform);
  const value =
    platform === "win32" ? stripWindowsExtendedPathPrefix(input) : input;
  return pathApi.normalize(value);
}

export function resolvePlatformPath(
  input: string,
  platform: NodeJS.Platform = process.platform,
): string {
  const pathApi = getPathApi(platform);
  return pathApi.resolve(normalizePlatformPath(input, platform));
}

export function resolvePlatformPathFrom(
  basePath: string,
  input: string,
  platform: NodeJS.Platform = process.platform,
): string {
  const pathApi = getPathApi(platform);
  const normalizedInput = normalizePlatformPath(input, platform);
  if (pathApi.isAbsolute(normalizedInput)) {
    return pathApi.resolve(normalizedInput);
  }
  return pathApi.resolve(
    resolvePlatformPath(basePath, platform),
    normalizedInput,
  );
}

export function parseAllowedDirectories(
  input: string | undefined,
  platform: NodeJS.Platform = process.platform,
  defaultDirs: string[] = [],
): string[] {
  const raw = input?.trim();
  if (!raw) {
    return defaultDirs.map((dir) => resolvePlatformPath(dir, platform));
  }
  if (raw === "*") return [];

  const entries = raw.split(",").map((dir) => dir.trim()).filter(Boolean);
  if (entries.length === 0) {
    throw new Error("BRIDGE_ALLOWED_DIRS must contain at least one path");
  }
  if (entries.includes("*")) {
    throw new Error(
      "BRIDGE_ALLOWED_DIRS must be either '*' or a comma-separated path list",
    );
  }
  return entries.map((dir) => resolvePlatformPath(dir, platform));
}

/**
 * Returns startup warnings for a directory-list env value that parses but is
 * probably not what the user meant. The list separator is a comma; a
 * semicolon (the Windows PATH separator) stays inside one entry and silently
 * yields a path that matches nothing.
 */
export function directoryListWarnings(
  envName: string,
  input: string | undefined,
): string[] {
  const raw = input?.trim();
  if (!raw || raw === "*") return [];
  return raw
    .split(",")
    .map((dir) => dir.trim())
    .filter((dir) => dir.includes(";"))
    .map(
      (dir) =>
        `${envName} entry "${dir}" contains ';'. Entries are separated by commas, so this is treated as one path. Use ',' between paths.`,
    );
}

/**
 * Default read-only directories for file preview, download, and reveal:
 * temporary folders and Antigravity's artifact (`brain`) directories for both
 * the default Google-login profile and the Bridge's API-key profile.
 */
export function defaultReadOnlyDirectories(
  platform: NodeJS.Platform = process.platform,
  home = homedir(),
  tempDir?: string,
): string[] {
  const pathApi = getPathApi(platform);
  const dirs: string[] = [];
  if (platform === "darwin") {
    // On macOS /tmp is a symlink to /private/tmp and agents report either
    // spelling; the Bridge checks the path as written first.
    dirs.push("/tmp", "/private/tmp");
  } else if (platform === "win32") {
    const resolvedTmp =
      tempDir ??
      (platform === process.platform
        ? tmpdir()
        : pathApi.join(home, "AppData", "Local", "Temp"));
    if (resolvedTmp) dirs.push(resolvedTmp);
  } else {
    dirs.push("/tmp");
  }
  dirs.push(
    pathApi.join(home, ".gemini", "antigravity-cli", "brain"),
    pathApi.join(home, ".gemini", "antigravity-cli-ccpocket-apikey", "brain"),
  );
  return Array.from(new Set(dirs.map((dir) => resolvePlatformPath(dir, platform))));
}

/**
 * Parses BRIDGE_READONLY_DIRS: extra roots whose files may be previewed,
 * downloaded, and revealed, but never used as a project or write target.
 * Unset falls back to [defaultDirs] (empty when omitted). The exact token
 * "none" explicitly disables all read-only roots. "*" is rejected so a typo
 * cannot expose the whole filesystem.
 */
export function parseReadOnlyDirectories(
  input: string | undefined,
  platform: NodeJS.Platform = process.platform,
  defaultDirs: readonly string[] = [],
): string[] {
  const raw = input?.trim();
  if (!raw) {
    return defaultDirs.map((dir) => resolvePlatformPath(dir, platform));
  }
  if (raw.toLowerCase() === "none") {
    return [];
  }

  const entries = raw.split(",").map((dir) => dir.trim()).filter(Boolean);
  if (entries.length === 0) {
    throw new Error("BRIDGE_READONLY_DIRS must contain at least one path");
  }
  if (entries.includes("*")) {
    throw new Error(
      "BRIDGE_READONLY_DIRS must be a comma-separated path list ('*' is not supported)",
    );
  }
  if (entries.some((dir) => dir.toLowerCase() === "none")) {
    throw new Error(
      "BRIDGE_READONLY_DIRS must be either 'none' or a comma-separated path list",
    );
  }
  return entries.map((dir) => resolvePlatformPath(dir, platform));
}

export function isPathWithinAllowedDirectory(
  targetPath: string,
  allowedDir: string,
  platform: NodeJS.Platform = process.platform,
): boolean {
  const pathApi = getPathApi(platform);
  const resolvedTarget = resolvePlatformPath(targetPath, platform);
  const resolvedAllowedDir = resolvePlatformPath(allowedDir, platform);

  // Windows paths are case-insensitive, and `resolve` keeps the caller's
  // casing, so the same directory can arrive spelled two ways. `path.relative`
  // folds case on win32 and answers "" for that pair, which the descendant
  // check below reads as "not inside" and rejects.
  const isSameDirectory =
    platform === "win32"
      ? resolvedTarget.toLowerCase() === resolvedAllowedDir.toLowerCase()
      : resolvedTarget === resolvedAllowedDir;
  if (isSameDirectory) return true;

  const relativePath = pathApi.relative(resolvedAllowedDir, resolvedTarget);
  return (
    relativePath !== "" &&
    relativePath !== ".." &&
    !relativePath.startsWith(`..${pathApi.sep}`) &&
    !pathApi.isAbsolute(relativePath)
  );
}
