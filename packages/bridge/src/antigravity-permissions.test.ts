import { existsSync } from "node:fs";
import { mkdir, mkdtemp, readFile, realpath, rm, symlink, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, sep } from "node:path";
import { afterEach, describe, expect, it } from "vitest";
import {
  AntigravityApprovalHistoryStore,
  AntigravityConfigPermissionsStore,
  buildAntigravityPermissionCandidates,
  doesRuleCoverTarget,
  isSessionEditGrantPath,
  extractAntigravityCommandGrantKey,
  parseAntigravityPermissionRule,
  validateAntigravityPermissionRule,
} from "./antigravity-permissions.js";

const tempDirs: string[] = [];

async function makeTempDir(): Promise<string> {
  const dir = await mkdtemp(join(tmpdir(), "sozoro-ag-perms-"));
  tempDirs.push(dir);
  return dir;
}

afterEach(async () => {
  while (tempDirs.length > 0) {
    const dir = tempDirs.pop();
    if (dir) await rm(dir, { recursive: true, force: true });
  }
});

describe("validateAntigravityPermissionRule / parseAntigravityPermissionRule", () => {
  it("accepts all supported action(target) formats", () => {
    for (const rule of [
      "command(git push)",
      "command(regex:npm run (build|test))",
      "command(*)",
      "mcp(dart-mcp/analyze_files)",
      "mcp(dart-mcp/*)",
      "mcp(*)",
      "read_file(/var/log/app)",
      "write_file(/tmp/out)",
      "read_url(antigravity.google)",
      "execute_url(localhost:3000)",
      "download_url(example.com)",
      "unsandboxed(git push)",
    ]) {
      expect(validateAntigravityPermissionRule(rule)).toEqual({
        ok: true,
        rule,
      });
      expect(parseAntigravityPermissionRule(rule)).not.toBeNull();
    }
  });

  it("rejects empty, multiline, unknown action, invalid mcp, and broken regex", () => {
    expect(validateAntigravityPermissionRule("").ok).toBe(false);
    expect(validateAntigravityPermissionRule("command(a\nb)").ok).toBe(false);
    expect(validateAntigravityPermissionRule("unknown(foo)").ok).toBe(false);
    expect(validateAntigravityPermissionRule("command()").ok).toBe(false);
    expect(validateAntigravityPermissionRule("mcp(only-server)").ok).toBe(false);
    expect(validateAntigravityPermissionRule("command(regex:[unclosed)").ok).toBe(
      false,
    );
  });
});

describe("extractAntigravityCommandGrantKey", () => {
  it("keeps commands with unquoted parentheses exact (zsh runs code from them)", () => {
    for (const command of [
      // zsh process substitution
      "git diff =(touch /tmp/marker)",
      "git diff =(sh =(printf 'touch /tmp/a\\073 touch /tmp/b\\n'))",
      // zsh glob qualifiers that evaluate code
      "git diff *(e:'touch /tmp/marker':)",
      "git diff README.md(e{touch /tmp/marker})",
      "git diff *(+cmd)",
      // a parenthesis escaped or split off still counts
      "git diff \\=(touch /tmp/marker)",
      "find . \\( -name a -o -name b \\)",
      // quote characters the scan does not model
      "git diff $'\\'' *(e:'touch /tmp/marker':)",
      "git diff \\\" *(e:'touch /tmp/marker':) \\\"",
    ]) {
      expect(extractAntigravityCommandGrantKey(command)).toBe(`exact:${command}`);
    }
  });

  it("still generalizes commands whose parentheses are quoted", () => {
    expect(
      extractAntigravityCommandGrantKey('git commit -m "feat(bridge): add x"'),
    ).toBe("prefix:git commit");
    expect(
      extractAntigravityCommandGrantKey("git log --format='%h (%an)'"),
    ).toBe("prefix:git log");
    expect(extractAntigravityCommandGrantKey("git diff HEAD~1")).toBe(
      "prefix:git diff",
    );
  });

  it.each([
    // zsh reads a quote inside $[...] as a literal character, so the
    // parentheses after it are live although they look quoted
    "git diff $[##'] *(e:\"touch /tmp/marker\":) \\'",
    "git diff $[##'] =(touch /tmp/marker) \\'",
    "git diff $[##\"] *(e:'touch /tmp/marker':) '\"'\\'",
    // parameter forms without a parenthesis: $~name globs the value
    "git diff $~PWD",
    "git diff $=PWD",
    "git diff $^PWD",
    "git diff $+PWD",
    "git diff $[1+1]",
    "git diff $1",
    'git commit -m "costs $5"',
    "git log --grep='^fix$'",
    // history expansion in an interactive shell removes the quote after `!`
    "git diff !\" *(e:'touch /tmp/marker':) '\"'\\'",
    "git diff !!",
    'git commit -m "feat!: drop x"',
  ])("keeps a command with `$` or `!` exact, quoted or not: %s", (command) => {
    expect(extractAntigravityCommandGrantKey(command)).toBe(`exact:${command}`);
  });

  it.each([
    // the shell does not split words here, the Bridge would
    "git\u00a0diff x",
    "git diff\u000bx",
    "git diff\u3000x",
    // control characters, which a terminal reads as keys
    "git diff a\tb",
    "git diff x\u0015touch /tmp/marker",
    "git diff x\u001b[2Kb",
  ])("keeps a command with unusual whitespace or control characters exact: %j", (command) => {
    expect(extractAntigravityCommandGrantKey(command)).toBe(`exact:${command}`);
  });

  it.each([
    // one quoted word that reads like the words of a granted prefix: the shell
    // runs the file `git -C packages/bridge` from the working directory
    "'git -C packages/bridge' status",
    '"git -C packages/bridge" status',
    // the shell keeps this backslash, so it looks for a program named `g\it`
    '"g\\it" diff x',
    // an empty word is still a word
    "'' git diff",
    "git '' diff",
    'git "diff" x',
    // a pattern that spells a different word for the shell
    "/bin/r? a.txt",
    "/bin/[r]m a.txt",
    "/bin/rm~x a.txt",
    "git {diff} x",
  ])("keeps a command exact when the prefix words are not written plainly: %s", (command) => {
    expect(extractAntigravityCommandGrantKey(command)).toBe(`exact:${command}`);
  });

  // In a POSIX shell a backslash is an escape character: `\rm` runs `rm`,
  // `\-c` is the option `-c`, and `a\ b` is one word. On Windows it only
  // separates path segments.
  it.skipIf(sep === "\\").each([
    "\\rm a.txt",
    "r\\m a.txt",
    "git \\-c core.fsmonitor=./x.sh status",
    "git -C a\\ b status",
  ])("keeps a command exact when a prefix word has a backslash: %s", (command) => {
    expect(extractAntigravityCommandGrantKey(command)).toBe(`exact:${command}`);
  });

  it.runIf(sep === "\\")("keeps Windows paths in the prefix words", () => {
    expect(extractAntigravityCommandGrantKey(".\\gradlew.bat build")).toBe(
      "prefix:.\\gradlew.bat build",
    );
    expect(
      extractAntigravityCommandGrantKey("git -C C:\\work\\app status --short"),
    ).toBe("prefix:git -C C:\\work\\app status");
  });

  it.each([
    "RM a.txt b.txt",
    "SUDO git push origin main",
    "Nice python3 tools/x.py",
  ])("keeps a wrapper or destructive command exact however its name is cased: %s", (command) => {
    expect(extractAntigravityCommandGrantKey(command)).toBe(`exact:${command}`);
  });

  it.each([
    "command python3 --version",
    "builtin eval x",
    "noglob git status",
    "nocorrect git status",
    "time git status",
    "repeat 1 git status",
    "coproc git status",
    "- git status",
    "emulate sh -c x",
  ])("keeps a command behind a shell precommand word exact: %s", (command) => {
    expect(extractAntigravityCommandGrantKey(command)).toBe(`exact:${command}`);
  });

  it("keeps a command exact when it begins or ends with whitespace a shell does not skip", () => {
    // A no-break space is part of the program name for the shell.
    expect(extractAntigravityCommandGrantKey("\u00a0git diff x")).toBe(
      "exact:git diff x",
    );
    expect(extractAntigravityCommandGrantKey("git diff x\u000b")).toBe(
      "exact:git diff x",
    );
    expect(extractAntigravityCommandGrantKey("  git diff x \n")).toBe(
      "prefix:git diff",
    );
  });

  it.each([
    ['git commit -m "feat(x): y"', "prefix:git commit"],
    ["npm test -- --watch", "prefix:npm test"],
    ["git diff HEAD~1", "prefix:git diff"],
    ["git diff HEAD^ -- src/*.ts", "prefix:git diff"],
    ["git stash show stash@{0}", "prefix:git stash"],
    ["git log @{u}..HEAD", "prefix:git log"],
    ["git add src/app/[id]/page.tsx", "prefix:git add"],
    ["git add my\\ file.txt", "prefix:git add"],
    ['git commit -m "say \\"hi\\""', "prefix:git commit"],
    ["git commit -m 'it''s'", "prefix:git commit"],
    ['git commit -m "修正\u3000対応"', "prefix:git commit"],
    ["git diff # staged only", "prefix:git diff"],
    ["git diff ~PWD", "prefix:git diff"],
    ["git diff =ls", "prefix:git diff"],
    ["npm run build -- file{1..3}.txt", "prefix:npm run build"],
    ["git -C ~/repos/app status", "prefix:git -C ~/repos/app status"],
    ["./gradlew assembleDebug", "prefix:./gradlew assembleDebug"],
    ["npx @scope/tool@1.2.3 run", "prefix:npx @scope/tool@1.2.3"],
    ["g++ main.cpp -o main", "prefix:g++ main.cpp"],
    ["node スクリプト/build.mjs --all", "prefix:node スクリプト/build.mjs"],
  ])("still generalizes %s", (command, key) => {
    expect(extractAntigravityCommandGrantKey(command)).toBe(key);
  });
});

describe("buildAntigravityPermissionCandidates", () => {
  it("suggests only the exact rule for commands with unquoted parentheses", () => {
    const result = buildAntigravityPermissionCandidates({
      toolUseId: "t0",
      toolKind: "execute",
      toolName: "Bash",
      command: "git diff =(touch /tmp/marker)",
    });
    expect(result?.suggestedRule).toBe("command(git diff =(touch /tmp/marker))");
    expect(result?.candidateRules).toEqual([
      "command(git diff =(touch /tmp/marker))",
    ]);
  });

  it.each([
    "git diff $[##'] *(e:\"touch /tmp/marker\":) \\'",
    "git diff $~PWD",
    "'git -C packages/bridge' status",
    "python3 'tools/my script.py' --dry-run",
  ])("suggests only the exact rule for %s", (command) => {
    const result = buildAntigravityPermissionCandidates({
      toolUseId: "t0",
      toolKind: "execute",
      toolName: "Bash",
      command,
    });
    expect(result?.suggestedRule).toBe(`command(${command})`);
    expect(result?.candidateRules).toEqual([`command(${command})`]);
  });

  it("suggests prefix and exact rules for safe single commands", () => {
    const result = buildAntigravityPermissionCandidates({
      toolUseId: "t1",
      toolKind: "execute",
      toolName: "Bash",
      command: "gh run list --limit 10",
    });
    expect(result).toEqual({
      action: "command",
      suggestedRule: "command(gh run list)",
      candidateRules: [
        "command(gh run list)",
        "command(gh run list --limit 10)",
      ],
      targetSummary: "gh run list --limit 10",
      rawTarget: "gh run list --limit 10",
    });
  });

  it("keeps exact command as default for interpreter scripts while offering script-path alternative", () => {
    const result = buildAntigravityPermissionCandidates({
      toolUseId: "t2",
      toolKind: "execute",
      toolName: "Bash",
      command: "python3 studio/tools/upload.py --dry-run",
    });
    expect(result?.suggestedRule).toBe(
      "command(python3 studio/tools/upload.py --dry-run)",
    );
    expect(result?.candidateRules).toEqual([
      "command(python3 studio/tools/upload.py --dry-run)",
      "command(python3 studio/tools/upload.py)",
    ]);
  });

  it("suggests exact and server-wildcard rules for MCP tools", () => {
    const result = buildAntigravityPermissionCandidates({
      toolUseId: "t3",
      toolKind: "execute",
      toolName: "mcp__dart-mcp__analyze_files",
      mcpServer: "dart-mcp",
      mcpTool: "analyze_files",
    });
    expect(result).toEqual({
      action: "mcp",
      suggestedRule: "mcp(dart-mcp/analyze_files)",
      candidateRules: ["mcp(dart-mcp/analyze_files)", "mcp(dart-mcp/*)"],
      targetSummary: "dart-mcp/analyze_files",
      rawTarget: "dart-mcp/analyze_files",
    });
  });

  it("suggests parent directory for normal non-workspace file edits and exact file for sensitive paths", () => {
    const normal = buildAntigravityPermissionCandidates(
      {
        toolUseId: "t4",
        toolKind: "edit",
        toolName: "FileChange",
        filePath: "/Users/alice/Workspace/app/src/main.ts",
      },
      "/Users/alice",
    );
    expect(normal?.suggestedRule).toBe("write_file(/Users/alice/Workspace/app/src)");
    expect(normal?.candidateRules).toEqual([
      "write_file(/Users/alice/Workspace/app/src)",
      "write_file(/Users/alice/Workspace/app/src/main.ts)",
    ]);

    const sensitive = buildAntigravityPermissionCandidates(
      {
        toolUseId: "t5",
        toolKind: "read",
        toolName: "Read",
        filePath: "/Users/alice/Workspace/app/.env.local",
      },
      "/Users/alice",
    );
    expect(sensitive?.suggestedRule).toBe(
      "read_file(/Users/alice/Workspace/app/.env.local)",
    );
    expect(sensitive?.candidateRules).toEqual([
      "read_file(/Users/alice/Workspace/app/.env.local)",
    ]);
  });

  it("extracts host rules for read_url, execute_url, and download_url", () => {
    const fetchUrl = buildAntigravityPermissionCandidates({
      toolUseId: "t6",
      toolKind: "fetch",
      toolName: "WebFetch",
      rawToolName: "read_url_content",
      url: "https://docs.example.com/guide/intro?x=1",
    });
    expect(fetchUrl?.action).toBe("read_url");
    expect(fetchUrl?.suggestedRule).toBe("read_url(docs.example.com)");

    const execUrl = buildAntigravityPermissionCandidates({
      toolUseId: "t7",
      toolKind: "other",
      toolName: "execute_url",
      rawToolName: "execute_url",
      url: "http://localhost:3000/dashboard",
    });
    expect(execUrl?.action).toBe("execute_url");
    expect(execUrl?.suggestedRule).toBe("execute_url(localhost:3000)");

    const dlUrl = buildAntigravityPermissionCandidates({
      toolUseId: "t8",
      toolKind: "other",
      toolName: "download_url",
      rawToolName: "download_url",
      url: "https://releases.example.com/app.dmg",
    });
    expect(dlUrl?.action).toBe("download_url");
    expect(dlUrl?.suggestedRule).toBe("download_url(releases.example.com)");
  });
});

describe("doesRuleCoverTarget", () => {
  it("matches commands by token prefix and regex", () => {
    expect(doesRuleCoverTarget("command(git)", "command", "git push origin main")).toBe(
      true,
    );
    expect(doesRuleCoverTarget("command(git)", "command", "gitk")).toBe(false);
    expect(
      doesRuleCoverTarget("command(git diff)", "command", "git diff =(touch /tmp/m)"),
    ).toBe(false);
    expect(
      doesRuleCoverTarget(
        "command(git diff)",
        "command",
        "git diff *(e:'touch /tmp/m':)",
      ),
    ).toBe(false);
    for (const command of [
      "git diff $[##'] *(e:\"touch /tmp/m\":) \\'",
      "git diff $~PWD",
      '"g\\it" diff x',
      "git\u00a0diff x",
    ]) {
      expect(doesRuleCoverTarget("command(git diff)", "command", command)).toBe(
        false,
      );
    }
    expect(
      doesRuleCoverTarget(
        "command(dart format --line-length=100)",
        "command",
        "dart format --line-length=100 lib",
      ),
    ).toBe(true);
    expect(
      doesRuleCoverTarget(
        "command(regex:git push .* --force.*)",
        "command",
        "git push origin --force-with-lease",
      ),
    ).toBe(true);
  });

  it("matches MCP wildcards, file write-implies-read, and URL subdomains", () => {
    expect(doesRuleCoverTarget("mcp(dart-mcp/*)", "mcp", "dart-mcp/analyze")).toBe(
      true,
    );
    expect(
      doesRuleCoverTarget("write_file(/tmp/work)", "read_file", "/tmp/work/a.txt"),
    ).toBe(true);
    expect(
      doesRuleCoverTarget("read_url(google.com)", "read_url", "https://docs.google.com/a"),
    ).toBe(true);
    expect(
      doesRuleCoverTarget("execute_url(localhost:3000)", "execute_url", "http://localhost:8080"),
    ).toBe(false);
  });
});

describe("AntigravityConfigPermissionsStore", () => {
  it("preserves unknown fields while adding and removing permission rules atomically", async () => {
    const dir = await makeTempDir();
    const configPath = join(dir, "config", "config.json");
    const store = new AntigravityConfigPermissionsStore(configPath);

    expect(await store.read()).toEqual({ allow: [], ask: [], deny: [] });

    // Seed an existing config with unrelated keys.
    await store.update("add", "allow", "command(git status)");
    const rawInitial = JSON.parse(await readFile(configPath, "utf8")) as Record<
      string,
      unknown
    >;
    rawInitial.plugins = { enabled: ["demo"] };
    (rawInitial.userSettings as Record<string, unknown>).themeMode = "dark";
    await writeFile(configPath, JSON.stringify(rawInitial, null, 2), "utf8");

    const afterAdd = await store.update("add", "allow", "mcp(dart-mcp/*)");
    expect(afterAdd.allow).toEqual(["command(git status)", "mcp(dart-mcp/*)"]);

    // Duplicate add is a no-op.
    const afterDup = await store.update("add", "allow", "mcp(dart-mcp/*)");
    expect(afterDup.allow).toEqual(["command(git status)", "mcp(dart-mcp/*)"]);

    const afterRemove = await store.update("remove", "allow", "command(git status)");
    expect(afterRemove.allow).toEqual(["mcp(dart-mcp/*)"]);

    const finalDoc = JSON.parse(await readFile(configPath, "utf8")) as Record<
      string,
      unknown
    >;
    expect(finalDoc.plugins).toEqual({ enabled: ["demo"] });
    expect((finalDoc.userSettings as Record<string, unknown>).themeMode).toBe(
      "dark",
    );
  });

  it("rejects malformed rules and never overwrites invalid JSON", async () => {
    const dir = await makeTempDir();
    const configPath = join(dir, "config.json");
    const store = new AntigravityConfigPermissionsStore(configPath);

    await expect(store.update("add", "allow", "bad rule")).rejects.toThrow();

    await writeFile(configPath, "{ broken json", "utf8");
    await expect(store.read()).rejects.toThrow();
    await expect(
      store.update("add", "allow", "command(git)"),
    ).rejects.toThrow();
    expect(await readFile(configPath, "utf8")).toBe("{ broken json");
  });
});

describe("AntigravityApprovalHistoryStore", () => {
  it("deduplicates requests, tracks count and decisions, and flags allow/ask/deny status", async () => {
    const dir = await makeTempDir();
    const store = new AntigravityApprovalHistoryStore(dir);
    await store.init();

    store.recordRequest(
      {
        toolUseId: "tu-1",
        toolKind: "execute",
        toolName: "Bash",
        command: "gh run list --limit 5",
        permissionMode: "auto",
      },
      { sessionId: "s-1", projectPath: "/repo" },
      1000,
    );
    store.recordRequest(
      {
        toolUseId: "tu-2",
        toolKind: "execute",
        toolName: "Bash",
        command: "gh run list --limit 20",
        permissionMode: "auto",
      },
      { sessionId: "s-2", projectPath: "/repo" },
      2000,
    );
    await store.recordDecision("tu-2", "approved_for_session");

    store.recordRequest(
      {
        toolUseId: "tu-3",
        toolKind: "execute",
        toolName: "mcp__cloudflare__deploy",
        mcpServer: "cloudflare",
        mcpTool: "deploy",
        permissionMode: "auto",
      },
      { sessionId: "s-1", projectPath: "/repo" },
      3000,
    );

    const view = store.list(
      {
        allow: ["command(gh run list)"],
        ask: ["mcp(cloudflare/*)"],
        deny: [],
      },
      { sessionId: "s-1" },
    );

    expect(view).toHaveLength(2);
    // Unallowed item in session s-1 sorts ahead of already-allowed item.
    expect(view[0].suggestedRule).toBe("mcp(cloudflare/deploy)");
    expect(view[0].alreadyAllowed).toBe(false);
    expect(view[0].blockedBy).toEqual({
      list: "ask",
      rule: "mcp(cloudflare/*)",
    });

    expect(view[1].suggestedRule).toBe("command(gh run list)");
    expect(view[1].count).toBe(2);
    expect(view[1].alreadyAllowed).toBe(true);
    expect(view[1].lastDecision).toBe("approved_for_session");

    // Persistence across reloads.
    await store.flush();
    const reloaded = new AntigravityApprovalHistoryStore(dir);
    await reloaded.init();
    expect(reloaded.list({ allow: [], ask: [], deny: [] })).toHaveLength(2);

    await reloaded.dismiss(view[0].id);
    expect(reloaded.list({ allow: [], ask: [], deny: [] })).toHaveLength(1);
    await reloaded.clear();
    expect(reloaded.list({ allow: [], ask: [], deny: [] })).toHaveLength(0);
  });
});

describe("isSessionEditGrantPath", () => {
  const caseInsensitive =
    tmpdir() !== tmpdir().toUpperCase() && existsSync(tmpdir().toUpperCase());

  /** A home directory with a git project in it, as on a developer's machine. */
  async function layout() {
    const home = await makeTempDir();
    const project = join(home, "work", "project");
    await mkdir(join(project, "src"), { recursive: true });
    await mkdir(join(project, ".git", "hooks"), { recursive: true });
    await writeFile(join(project, ".git", "config"), "[core]\n");
    await writeFile(join(project, "src", "a.ts"), "a");
    await mkdir(join(home, ".ssh"));
    await mkdir(join(home, ".ccpocket"));
    await mkdir(join(home, ".gemini", "config"), { recursive: true });
    const covers = (path: string, roots = [project]) =>
      isSessionEditGrantPath(path, roots, home);
    return { home, project, covers };
  }

  it("covers existing and new files of the working directories", async () => {
    const { home, project, covers } = await layout();
    expect(covers(join(project, "src", "a.ts"))).toBe(true);
    expect(covers(join(project, "README.md"))).toBe(true);
    expect(covers(join(project, "new", "deep", "file.ts"))).toBe(true);
    // Names that only begin like git's directory are ordinary project files.
    expect(covers(join(project, ".gitignore"))).toBe(true);
    expect(covers(join(project, ".github", "workflows", "ci.yml"))).toBe(true);
    expect(covers(join(project, "docs", "HEAD.md"))).toBe(true);
    // Spelled as the session names its directory or as the filesystem does.
    const real = await realpath(project);
    expect(covers(join(real, "src", "a.ts"))).toBe(true);
    expect(covers(join(real, "src", "a.ts"), [real])).toBe(true);
    // Any of the session's directories will do.
    const extra = join(home, "shared");
    expect(covers(join(extra, "notes.md"))).toBe(false);
    expect(covers(join(extra, "notes.md"), [project, extra])).toBe(true);
  });

  it("does not cover a path outside the working directories", async () => {
    const { home, project, covers } = await layout();
    expect(covers(join(home, ".ssh", "authorized_keys"))).toBe(false);
    expect(covers(join(home, ".zshrc"))).toBe(false);
    expect(covers(join(home, "Library", "LaunchAgents", "x.plist"))).toBe(false);
    expect(covers(`${project}-other/file.ts`)).toBe(false);
    expect(covers(`${project}/../outside.txt`)).toBe(false);
    expect(covers(`${project}/src/../../outside.txt`)).toBe(false);
    // A directory that does not exist is not looked up, wherever it would be.
    expect(covers("/net/no-such-host.invalid/share/file.ts")).toBe(false);
    // Nothing to go by: a relative path, no path, the directory itself, no directory.
    expect(covers("src/a.ts")).toBe(false);
    expect(covers("")).toBe(false);
    expect(covers(project)).toBe(false);
    expect(covers(join(project, "src", "a.ts"), [])).toBe(false);
    expect(covers(join(project, "src", "a.ts"), [""])).toBe(false);
  });

  it("does not cover git's own data", async () => {
    const { project, covers } = await layout();
    expect(covers(join(project, ".git", "config"))).toBe(false);
    expect(covers(join(project, ".git", "hooks", "pre-commit"))).toBe(false);
    expect(covers(join(project, ".git"))).toBe(false);
    expect(covers(join(project, ".GIT", "config"))).toBe(false);
    // A repository inside the project: git and the Bridge's `git status` enter it.
    expect(covers(join(project, "sub", ".git", "config"))).toBe(false);
    expect(covers(join(project, "sub", ".git"))).toBe(false);
    // What turns a directory without `.git` into a repository for git.
    expect(covers(join(project, "HEAD"))).toBe(false);
    expect(covers(join(project, "head"))).toBe(false);
    expect(covers(join(project, "vendor", "repo", "HEAD"))).toBe(false);
    // Other names Windows and HFS+ take for the same entries.
    for (const name of [".git.", ".git ", "GIT~1", ".git::$INDEX_ALLOCATION", ".g\u200cit"]) {
      expect(covers(join(project, name, "config")), name).toBe(false);
    }
    expect(covers(join(project, "HEAD."))).toBe(false);
    expect(covers(join(project, "head::$DATA"))).toBe(false);
  });

  it("does not follow a link out of the working directories", async () => {
    const { home, project, covers } = await layout();
    await symlink(join(home, ".ssh"), join(project, "keys"));
    await symlink("../../.ssh", join(project, "keys-relative"));
    await symlink(join(project, ".git", "config"), join(project, "settings"));
    await symlink(".git", join(project, "meta"));
    await symlink(join(home, ".zshenv"), join(project, "dangling"));
    await symlink("../../.zshenv", join(project, "dangling-relative"));
    await symlink("loop-b", join(project, "loop-a"));
    await symlink("loop-a", join(project, "loop-b"));
    expect(covers(join(project, "keys", "authorized_keys"))).toBe(false);
    expect(covers(join(project, "keys-relative", "authorized_keys"))).toBe(false);
    expect(covers(join(project, "settings"))).toBe(false);
    expect(covers(join(project, "meta", "hooks", "pre-commit"))).toBe(false);
    // The target does not exist yet: the write would create it.
    expect(covers(join(project, "dangling"))).toBe(false);
    expect(covers(join(project, "dangling-relative"))).toBe(false);
    expect(covers(join(project, "loop-a", "file.ts"))).toBe(false);
  });

  it("follows links that stay inside the working directories", async () => {
    const { project, covers } = await layout();
    await symlink("src", join(project, "alias"));
    await symlink(join(await realpath(project), "src"), join(project, "alias-absolute"));
    await symlink("alias/../src", join(project, "alias-chain"));
    await symlink("src/not-yet.ts", join(project, "new-file"));
    expect(covers(join(project, "alias", "b.ts"))).toBe(true);
    expect(covers(join(project, "alias-absolute", "b.ts"))).toBe(true);
    expect(covers(join(project, "alias-chain", "b.ts"))).toBe(true);
    expect(covers(join(project, "new-file"))).toBe(true);
  });

  it("does not cover the Bridge's or Antigravity's own data, even in a working directory", async () => {
    const { home, covers } = await layout();
    // The home directory itself opened as a project.
    const roots = [home];
    expect(covers(join(home, "notes.md"), roots)).toBe(true);
    expect(covers(join(home, ".ccpocket", "worktree-hook-trust.json"), roots)).toBe(false);
    expect(covers(join(home, ".ccpocket", "bots", "b1", "script.sh"), roots)).toBe(false);
    expect(covers(join(home, ".gemini", "config", "config.json"), roots)).toBe(false);
    expect(covers(join(home, ".gemini", "new", "file"), roots)).toBe(false);
    // Reached through a link in the project.
    await symlink("../../.gemini", join(home, "work", "project", "agy"));
    expect(covers(join(home, "work", "project", "agy", "config", "config.json"), roots)).toBe(false);
  });

  it.skipIf(!caseInsensitive)("does not cover them in another letter case", async () => {
    const { home, project, covers } = await layout();
    expect(covers(join(home, ".GEMINI", "config", "config.json"), [home])).toBe(false);
    expect(covers(join(home, ".CCPocket", "worktree-hook-trust.json"), [home])).toBe(false);
    expect(covers(join(project, ".Git", "config"))).toBe(false);
    expect(covers(join(project, "SRC", "a.ts"))).toBe(true);
  });
});
