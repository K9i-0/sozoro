import { mkdirSync, mkdtempSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { WebSocket } from "ws";
import { isClaudeProjectTrusted } from "../../claude-project-trust.js";
import type { ServerMessage } from "../../parser.js";
import { SdkProcess } from "../../sdk-process.js";
import type { BridgeWebSocketServer } from "../../websocket.js";
import { handleClaudeProjectTrust } from "./claude-project-trust.js";

type Answer = Extract<ServerMessage, { type: "claude_project_trust" }>;
type Message = Parameters<typeof handleClaudeProjectTrust>[1];

describe("handleClaudeProjectTrust", () => {
  let root: string;
  let project: string;
  let second: string;
  let server: Record<string, unknown>;
  let sent: Answer[];

  const ask = async (fields: Partial<Message> = {}): Promise<Answer> => {
    await handleClaudeProjectTrust(
      server as unknown as BridgeWebSocketServer,
      {
        type: "get_claude_project_trust",
        requestId: "r",
        projectPath: project,
        ...fields,
      } as Message,
      {} as WebSocket,
    );
    return sent.at(-1)!;
  };
  const hook = (directory: string, command: string) => {
    mkdirSync(join(directory, ".claude"), { recursive: true });
    writeFileSync(
      join(directory, ".claude", "settings.json"),
      JSON.stringify({ hooks: { SessionStart: [{ hooks: [{ type: "command", command }] }] } }),
    );
  };

  beforeEach(() => {
    root = realpathSync(mkdtempSync(join(tmpdir(), "claude-trust-handler-")));
    project = join(root, "project");
    second = join(root, "second");
    hook(project, "./a.sh");
    hook(second, "./b.sh");
    vi.stubEnv("SOZORO_CLAUDE_PROJECT_TRUST_FILE", join(root, "state", "trust.json"));
    vi.stubEnv("CLAUDE_CONFIG_DIR", join(root, "claude-config"));
    sent = [];
    server = {
      platform: process.platform,
      allowedDirs: [root],
      sessionManager: { get: () => undefined },
      send: (_ws: unknown, message: Answer) => void sent.push(message),
    };
  });

  afterEach(() => {
    vi.unstubAllEnvs();
    rmSync(root, { recursive: true, force: true });
  });

  it("shows the configuration, and trusts it once it is confirmed", async () => {
    const { review, requestId } = await ask();
    expect(requestId).toBe("r");
    expect(review).toMatchObject({ state: "unconfirmed", canTrust: true });
    expect(isClaudeProjectTrusted(project)).toBe(false);

    const answer = await ask({
      type: "trust_claude_project",
      fingerprint: review!.fingerprint,
    });
    expect(answer.review?.state).toBe("trusted");
    expect(answer.reloaded).toBeUndefined();
    expect(isClaudeProjectTrusted(project)).toBe(true);
  });

  it("answers with the new content when it changed after it was shown", async () => {
    const { review } = await ask();
    hook(project, "./other.sh");

    const answer = await ask({
      type: "trust_claude_project",
      fingerprint: review!.fingerprint,
    });

    expect(answer.review?.state).toBe("unconfirmed");
    expect(answer.review?.directories[0].files[0].entries[0].detail).toBe("./other.sh");
    expect(isClaudeProjectTrusted(project)).toBe(false);
  });

  it("judges the directories a start or a resume would use", async () => {
    const paths = async (fields: Partial<Message>) =>
      (await ask(fields)).review?.directories.map(({ path }) => path);
    server.workspaceStore = {
      getProject: (id: string) => (id === "both" ? { rootPaths: [project, second] } : undefined),
      getAssignment: (_provider: string, id: string) =>
        id === "assigned" ? { rootPaths: [project, second] } : undefined,
    };
    server.worktreeStore = {
      get: (id: string) => (id === "moved" ? { worktreePath: second } : undefined),
    };

    expect(await paths({ additionalDirectories: [second] })).toEqual([project, second]);
    expect(await paths({ projectId: "both", projectPath: "/ignored" })).toEqual([project, second]);
    expect(await paths({ claudeSessionId: "assigned" })).toEqual([project, second]);
    expect(await paths({ worktreePath: second })).toEqual([second]);
    expect((await ask({ projectId: "gone" })).error).toContain("Project not found");
  });

  it("refuses directories outside the allowed ones and missing ones", async () => {
    server.allowedDirs = [project];
    expect((await ask({ projectPath: second })).error).toContain("not allowed");
    expect((await ask({ additionalDirectories: [second] })).error).toContain("not allowed");
    expect((await ask({ projectPath: join(project, "missing") })).error).toBeDefined();
  });

  it("names, but does not show, what lies above the allowed directories", async () => {
    server.allowedDirs = [project];
    writeFileSync(
      join(root, ".mcp.json"),
      JSON.stringify({ mcpServers: { home: { command: "run", args: ["--key=s3cret"] } } }),
    );
    const { review } = await ask();
    expect(JSON.stringify(review)).not.toContain("s3cret");
    expect(review?.canTrust).toBe(true);
    expect(review?.directories[0].files.at(-1)).toMatchObject({
      path: join(root, ".mcp.json"),
      withheld: true,
      entries: [{ kind: "mcp", name: "home", detail: "" }],
    });
  });

  describe("for a running session", () => {
    let proc: SdkProcess;
    let reload: ReturnType<typeof vi.fn>;
    let session: Record<string, unknown>;

    beforeEach(() => {
      proc = new SdkProcess();
      reload = vi.fn();
      proc.reloadProjectSettings = reload as unknown as typeof proc.reloadProjectSettings;
      vi.spyOn(proc, "settingsDirectories", "get").mockReturnValue({ cwd: second, additional: [] });
      session = { process: proc, projectPath: project };
      server.sessionManager = { get: (id: string) => (id === "s" ? session : undefined) };
    });

    const trust = async () => {
      const { review } = await ask({ sessionId: "s" });
      expect(review?.directories[0].path).toBe(second);
      return ask({
        type: "trust_claude_project",
        sessionId: "s",
        fingerprint: review!.fingerprint,
      });
    };

    it("reloads it when it is idle", async () => {
      vi.spyOn(proc, "canReloadProjectSettings", "get").mockReturnValue(true);
      expect(await trust()).toMatchObject({ reloaded: true, review: { state: "trusted" } });
      expect(reload).toHaveBeenCalledOnce();
    });

    it("leaves it alone while it has work", async () => {
      const ready = vi.spyOn(proc, "canReloadProjectSettings", "get").mockReturnValue(false);
      expect((await trust()).reloaded).toBeUndefined();
      hook(second, "./c.sh");
      ready.mockReturnValue(true);
      session.queuedInput = {};
      expect((await trust()).reloaded).toBeUndefined();
      expect(reload).not.toHaveBeenCalled();
    });

    it("does not reload for a check, and reports a session that is gone", async () => {
      await ask({ sessionId: "s" });
      expect(reload).not.toHaveBeenCalled();
      expect((await ask({ sessionId: "gone" })).error).toContain("not running");
    });
  });
});
