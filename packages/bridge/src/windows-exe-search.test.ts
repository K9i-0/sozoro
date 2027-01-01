import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import {
  absoluteWindowsPathEntries,
  disableWorkingDirectoryExeSearch,
  NO_CWD_EXE_SEARCH_ENV,
} from "./windows-exe-search.js";

describe("disableWorkingDirectoryExeSearch", () => {
  it("sets the variable Windows and libuv check on win32", () => {
    const env: NodeJS.ProcessEnv = { PATH: "C:\\Windows\\System32" };

    expect(disableWorkingDirectoryExeSearch(env, "win32")).toBe(true);
    expect(env).toEqual({
      PATH: "C:\\Windows\\System32",
      NoDefaultCurrentDirectoryInExePath: "1",
    });
    expect(NO_CWD_EXE_SEARCH_ENV).toBe("NoDefaultCurrentDirectoryInExePath");
  });

  it("keeps a value that is already set, whatever its case", () => {
    const env: NodeJS.ProcessEnv = { NODEFAULTCURRENTDIRECTORYINEXEPATH: "" };

    expect(disableWorkingDirectoryExeSearch(env, "win32")).toBe(false);
    expect(env).toEqual({ NODEFAULTCURRENTDIRECTORYINEXEPATH: "" });
  });

  it("is idempotent", () => {
    const env: NodeJS.ProcessEnv = {};

    expect(disableWorkingDirectoryExeSearch(env, "win32")).toBe(true);
    expect(disableWorkingDirectoryExeSearch(env, "win32")).toBe(false);
    expect(env).toEqual({ NoDefaultCurrentDirectoryInExePath: "1" });
  });

  it("leaves the environment alone on other platforms", () => {
    for (const platform of ["darwin", "linux"] as const) {
      const env: NodeJS.ProcessEnv = {};

      expect(disableWorkingDirectoryExeSearch(env, platform)).toBe(false);
      expect(env).toEqual({});
    }
  });
});

describe("absoluteWindowsPathEntries", () => {
  it("keeps drive-letter and UNC directories in PATH order", () => {
    expect(
      absoluteWindowsPathEntries(
        "C:\\Windows\\System32;D:/tools/;\\\\server\\share\\bin",
      ),
    ).toEqual(["C:\\Windows\\System32", "D:\\tools", "\\\\server\\share\\bin"]);
  });

  it("unquotes entries", () => {
    expect(absoluteWindowsPathEntries('"C:\\Program Files\\Git\\cmd"')).toEqual([
      "C:\\Program Files\\Git\\cmd",
    ]);
  });

  it("drops empty entries, which Windows reads as the working directory", () => {
    expect(absoluteWindowsPathEntries("")).toEqual([]);
    expect(absoluteWindowsPathEntries(";C:\\bin;;")).toEqual(["C:\\bin"]);
  });

  it("drops entries that resolve from the working directory or its drive", () => {
    expect(
      absoluteWindowsPathEntries(
        ".;..;bin;.\\bin;node_modules\\.bin;C:;C:bin;\\bin;/bin;C:\\ok",
      ),
    ).toEqual(["C:\\ok"]);
  });
});

describe("Bridge entry points", () => {
  // version.ts runs `git` while it loads, so the setting has to be applied by
  // the first module an entry point imports.
  it.each(["cli.ts", "index.ts"])(
    "%s applies the Windows lookup setting before any other module loads",
    (file) => {
      const source = readFileSync(new URL(`./${file}`, import.meta.url), "utf8");
      const firstImport = source
        .split(/\r?\n/)
        .find((line) => line.startsWith("import "));

      expect(firstImport).toBe('import "./windows-exe-search-startup.js";');
    },
  );
});
