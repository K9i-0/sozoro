import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, describe, expect, it } from "vitest";
import {
  AntigravityApprovalHistoryStore,
  AntigravityConfigPermissionsStore,
  buildAntigravityPermissionCandidates,
  doesRuleCoverTarget,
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

describe("buildAntigravityPermissionCandidates", () => {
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
