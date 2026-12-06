import { mkdtemp, realpath, rm, symlink } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import type { SessionSummary } from "../session.js";
import type { BridgeWebSocketServer } from "../websocket.js";
import { runtimeSessionsWithWorkspaces } from "./workspaces.js";

function fakeServer(
  sessions: Array<Partial<SessionSummary>>,
  terminalCounts: Map<string, number>,
): BridgeWebSocketServer {
  return {
    platform: process.platform,
    terminalManager: { liveCountsByCwd: () => terminalCounts },
    sessionManager: { list: () => sessions, get: () => undefined },
  } as unknown as BridgeWebSocketServer;
}

describe("runtimeSessionsWithWorkspaces terminalCount", () => {
  it("counts the running terminals of each session's directory", async () => {
    const root = await realpath(await mkdtemp(join(tmpdir(), "sozoro-ws-")));
    try {
      const project = join(root, "project");
      const worktree = join(root, "worktree");
      const link = join(root, "link");
      await symlink(root, link);
      const sessions = runtimeSessionsWithWorkspaces(
        fakeServer(
          [
            { id: "plain", projectPath: root },
            // Sessions in one directory share its terminals.
            { id: "same", projectPath: root },
            // Terminals record the canonical path.
            { id: "linked", projectPath: link },
            // A worktree session works in the worktree, not the project.
            { id: "wt", projectPath: root, worktreePath: worktree },
            { id: "none", projectPath: project },
          ],
          new Map([
            [root, 2],
            [worktree, 1],
          ]),
        ),
      );
      expect(
        sessions.map((s) => [s.id, (s as { terminalCount?: number }).terminalCount]),
      ).toEqual([
        ["plain", 2],
        ["same", 2],
        ["linked", 2],
        ["wt", 1],
        ["none", undefined],
      ]);
    } finally {
      await rm(root, { recursive: true, force: true });
    }
  });
});
