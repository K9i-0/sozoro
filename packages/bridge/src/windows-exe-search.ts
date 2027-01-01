import { win32 } from "node:path";

/**
 * Windows looks a bare program name up in the working directory before PATH.
 * libuv does it for every `spawn` and `execFile` (the child's `cwd`), and
 * cmd.exe does it for the commands it runs. The Bridge runs `git`, `gh` and
 * the agent CLIs with a project as the working directory, so a `git.exe` or
 * `codex.cmd` committed to a repository would run in place of the installed
 * one.
 *
 * Both skip the working directory when this variable exists in the
 * environment (`NeedCurrentDirectoryForExePathW`; libuv honours it from 1.48,
 * which every Node the Bridge supports bundles). Only its existence counts,
 * not its value.
 */
export const NO_CWD_EXE_SEARCH_ENV = "NoDefaultCurrentDirectoryInExePath";

/**
 * Sets the variable in the Bridge's own environment: libuv reads it there on
 * every spawn, and child processes inherit it. A value that is already set
 * stands. Returns whether the variable was added.
 */
export function disableWorkingDirectoryExeSearch(
  env: NodeJS.ProcessEnv = process.env,
  platform: NodeJS.Platform = process.platform,
): boolean {
  if (platform !== "win32") return false;
  // Windows environment names are case-insensitive.
  const name = NO_CWD_EXE_SEARCH_ENV.toLowerCase();
  if (Object.keys(env).some((key) => key.toLowerCase() === name)) return false;
  env[NO_CWD_EXE_SEARCH_ENV] = "1";
  return true;
}

/** `C:\dir`, `C:/dir`, or a UNC path: nothing the working directory decides. */
const FULLY_QUALIFIED_WINDOWS_PATH = /^(?:[A-Za-z]:[\\/]|[\\/]{2}[^\\/])/;

/**
 * The PATH directories the Bridge's own Windows command lookups may use.
 *
 * Windows resolves an empty or relative entry (`.`, `tools`, `C:tools`,
 * `\tools`) from the working directory or its drive, so those are dropped:
 * for the Bridge the working directory is a project.
 */
export function absoluteWindowsPathEntries(searchPath: string): string[] {
  const dirs: string[] = [];
  for (const raw of searchPath.split(";")) {
    const entry = raw.trim().replace(/^"(.*)"$/, "$1");
    if (FULLY_QUALIFIED_WINDOWS_PATH.test(entry)) dirs.push(win32.resolve(entry));
  }
  return dirs;
}
