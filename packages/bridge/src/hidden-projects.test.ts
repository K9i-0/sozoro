import { describe, expect, it } from "vitest";
import {
  compileHiddenProjectMatcher,
  effectiveHiddenProjectPatterns,
  parseHiddenProjects,
  tempDirPatterns,
} from "./hidden-projects.js";

describe("compileHiddenProjectMatcher", () => {
  const cases: Array<[string, string, boolean]> = [
    // [pattern, path, hidden]
    ["/Users/me/proj", "/Users/me/proj", true],
    ["/Users/me/proj", "/Users/me/proj/", true],
    ["/Users/me/proj", "/Users/me/proj/sub", false],
    ["/Users/me/proj", "/Users/me/project", false],
    ["/tmp/**", "/tmp", true],
    ["/tmp/**", "/tmp/a/b", true],
    ["/tmp/**", "/tmpx", false],
    ["/Users/me/*-e2e", "/Users/me/sozoro-e2e", true],
    ["/Users/me/*-e2e", "/Users/me/x/sozoro-e2e", false],
    ["**/*-e2e", "/Users/me/x/sozoro-e2e", true],
    ["*-e2e", "/Users/me/x/sozoro-e2e", true],
    ["*-e2e", "/Users/me/sozoro-e2e/app", false],
    ["/Users/me/proj?", "/Users/me/proj2", true],
    ["/Users/me/a.b", "/Users/me/aXb", false],
    ["~/scratch/**", "/home/me/scratch/x", true],
  ];
  it.each(cases)("%s on %s -> %s", (pattern, path, hidden) => {
    const matches = compileHiddenProjectMatcher([pattern], {
      platform: "linux",
      home: "/home/me",
    });
    expect(matches(path)).toBe(hidden);
  });

  it("compares Windows paths without case and with either separator", () => {
    const matches = compileHiddenProjectMatcher(["C:\\Temp\\**"], {
      platform: "win32",
      home: "C:\\Users\\me",
    });
    expect(matches("c:\\temp\\proj")).toBe(true);
    expect(matches("C:/Temp")).toBe(true);
    expect(matches("C:\\Work")).toBe(false);
  });

  it("hides nothing without patterns or for an empty path", () => {
    expect(compileHiddenProjectMatcher([])("/tmp")).toBe(false);
    expect(compileHiddenProjectMatcher(["/tmp/**"])("")).toBe(false);
  });
});

describe("parseHiddenProjects", () => {
  it("defaults to the temp directories only", () => {
    expect(parseHiddenProjects(null)).toEqual({ patterns: [], tempDirs: true });
    expect(parseHiddenProjects(["/a"])).toEqual({ patterns: [], tempDirs: true });
  });

  it("keeps valid patterns and an explicit tempDirs switch", () => {
    expect(
      parseHiddenProjects({ patterns: [" /a ", 3, "", "/b"], tempDirs: false }),
    ).toEqual({ patterns: ["/a", "/b"], tempDirs: false });
  });
});

describe("tempDirPatterns", () => {
  it("covers both forms of the macOS temp paths", () => {
    const patterns = tempDirPatterns("darwin", "/var/folders/xy/T/");
    expect(patterns).toEqual(
      expect.arrayContaining([
        "/var/folders/xy/T/**",
        "/private/var/folders/xy/T/**",
        "/tmp/**",
        "/private/tmp/**",
      ]),
    );
  });

  it("adds no /tmp on Windows", () => {
    expect(tempDirPatterns("win32", "C:\\Users\\me\\AppData\\Local\\Temp")).toEqual([
      "C:\\Users\\me\\AppData\\Local\\Temp/**",
    ]);
  });

  it("is left out when tempDirs is off", () => {
    expect(
      effectiveHiddenProjectPatterns({ patterns: ["/a"], tempDirs: false }),
    ).toEqual(["/a"]);
  });
});
