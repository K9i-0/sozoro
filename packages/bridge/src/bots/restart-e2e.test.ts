import { createServer, type Server } from "node:http";
import type { AddressInfo } from "node:net";
import { mkdirSync, mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, describe, expect, it, vi } from "vitest";
import { WebSocket } from "ws";
import { BridgeWebSocketServer } from "../websocket.js";
import { WorkspaceStore } from "../workspace-store.js";
import { canonical } from "./scope.js";

const cleanups: (() => Promise<void> | void)[] = [];
afterEach(async () => {
  for (const fn of cleanups.splice(0).reverse()) {
    await fn();
  }
  vi.unstubAllEnvs();
});

async function startBridge(options: {
  botsDir: string;
  allowedDir: string;
  workspaceStore: WorkspaceStore;
}) {
  vi.stubEnv("SOZORO_BOTS_DIR", options.botsDir);
  vi.stubEnv("BRIDGE_BOTS", "1");
  const httpServer: Server = createServer();
  await new Promise<void>(resolve => httpServer.listen(0, "127.0.0.1", resolve));
  const port = (httpServer.address() as AddressInfo).port;
  const bridge = new BridgeWebSocketServer({
    server: httpServer,
    allowedDirs: [options.allowedDir],
    workspaceStore: options.workspaceStore,
    skipToolsCheck: true,
    detectAntigravity: async () => false,
  });
  const stop = async () => {
    bridge.close();
    await new Promise<void>(resolve => httpServer.close(() => resolve()));
  };
  return { bridge, httpServer, port, stop };
}

function connectWs(port: number) {
  return new Promise<{
    ws: WebSocket;
    messages: Record<string, unknown>[];
    waitFor: (predicate: (msg: Record<string, unknown>) => boolean, timeoutMs?: number) => Promise<Record<string, unknown>>;
    botRequest: (command: Record<string, unknown>) => Promise<Record<string, unknown>>;
    close: () => Promise<void>;
  }>((resolve, reject) => {
    const ws = new WebSocket(`ws://127.0.0.1:${port}`);
    const messages: Record<string, unknown>[] = [];
    const waiters: Array<{ predicate: (m: Record<string, unknown>) => boolean; resolve: (m: Record<string, unknown>) => void }> = [];
    let reqSeq = 0;

    ws.on("message", data => {
      const parsed = JSON.parse(String(data)) as Record<string, unknown>;
      messages.push(parsed);
      for (let i = waiters.length - 1; i >= 0; i--) {
        if (waiters[i].predicate(parsed)) {
          const w = waiters.splice(i, 1)[0];
          w.resolve(parsed);
        }
      }
    });

    const waitFor = (predicate: (msg: Record<string, unknown>) => boolean, timeoutMs = 5_000) => {
      const existing = messages.find(predicate);
      if (existing) return Promise.resolve(existing);
      return new Promise<Record<string, unknown>>((res, rej) => {
        const timer = setTimeout(() => rej(new Error("Timed out waiting for WS message")), timeoutMs);
        waiters.push({
          predicate,
          resolve: msg => {
            clearTimeout(timer);
            res(msg);
          },
        });
      });
    };

    const botRequest = async (command: Record<string, unknown>) => {
      const requestId = `req-${++reqSeq}`;
      ws.send(JSON.stringify({ type: "bot_request", requestId, command }));
      return waitFor(m => m.type === "bot_response" && m.requestId === requestId);
    };

    const close = () =>
      new Promise<void>(res => {
        if (ws.readyState === WebSocket.CLOSED) return res();
        ws.once("close", () => res());
        ws.close();
      });

    ws.once("open", () => {
      ws.send(JSON.stringify({
        type: "client_capabilities",
        supportedServerMessages: ["bot_response", "bot_update"],
      }));
      resolve({ ws, messages, waitFor, botRequest, close });
    });
    ws.once("error", reject);
  });
}

describe("Bridge WebSocket restart E2E", () => {
  it("preserves bot ledger across a real Bridge server restart, recovers interrupted operations without auto-rerunning, advertises new capabilities, and enforces scope on resume over WebSocket", async () => {
    const root = mkdtempSync(join(tmpdir(), "sozoro-ws-restart-"));
    const botsDir = join(root, "bots");
    const workspacesFile = join(root, "workspaces.json");
    const projectDir = join(root, "app-repo");
    const otherDir = join(root, "other-repo");
    mkdirSync(projectDir, { recursive: true });
    mkdirSync(otherDir, { recursive: true });
    cleanups.push(() => rmSync(root, { force: true, recursive: true }));

    // Bridge #1
    const wsStore1 = new WorkspaceStore({ filePath: workspacesFile });
    const project = await wsStore1.createProject("AppRepo", [projectDir]);
    const otherProject = await wsStore1.createProject("OtherRepo", [otherDir]);
    const b1 = await startBridge({ botsDir, allowedDir: root, workspaceStore: wsStore1 });
    cleanups.push(b1.stop);

    const client1 = await connectWs(b1.port);
    cleanups.push(client1.close);

    const init1 = await client1.waitFor(m => m.type === "session_list");
    expect(init1.protocolCapabilities).toEqual(
      expect.arrayContaining(["bots_v1", "bot_auto_delegate_v1", "bot_resume_v1"]),
    );

    // Create bot assigned ONLY to project (not otherProject)
    const created = await client1.botRequest({
      op: "create",
      config: {
        name: "Dev Coordinator",
        provider: "codex",
        model: "",
        projectIds: [project.id],
        role: "Manage development",
        memory: "",
      },
    });
    expect(created.error).toBeUndefined();
    const botId = (created.result as { bot: { id: string } }).bot.id;

    // Seed an active in-flight worker operation before restart (simulating an active worker when Bridge stops)
    const canonicalProject = canonical(projectDir)!;
    const convId = "thread-before-restart-001";
    const savedOp = {
      id: "op-inflight-1",
      botId,
      action: {
        kind: "start" as const,
        projectId: project.id,
        provider: "codex" as const,
        prompt: "Finish release follow-up tasks",
        useWorktree: false,
      },
      status: "sent" as const,
      executionMode: "auto" as const,
      createdAt: Date.now() - 10_000,
      updatedAt: Date.now() - 5_000,
      roots: [canonicalProject],
      projectName: project.name,
      target: {
        sessionId: "runtime-before-restart",
        provider: "codex" as const,
        conversationId: convId,
        name: "Release Worker",
        projectId: project.id,
        projectName: project.name,
        checkedAt: Date.now() - 5_000,
      },
    };
    b1.bridge.bots.store.bots[0].busy = true;
    b1.bridge.bots.store.operations.push(savedOp);
    b1.bridge.bots.store.save();

    await client1.close();
    await b1.stop();

    // Bridge #2 — fresh process after restart!
    const wsStore2 = new WorkspaceStore({ filePath: workspacesFile });
    await wsStore2.init();
    expect(wsStore2.listProjects()).toEqual([project, otherProject]);
    const b2 = await startBridge({ botsDir, allowedDir: root, workspaceStore: wsStore2 });
    cleanups.push(b2.stop);

    const client2 = await connectWs(b2.port);
    cleanups.push(client2.close);

    // Live session list is EMPTY after restart, and no worker was auto-restarted!
    const init2 = await client2.waitFor(m => m.type === "session_list");
    expect(init2.sessions).toEqual([]);
    expect(b2.bridge.sessionManager.list()).toEqual([]);

    // Bot detail over WebSocket immediately restores bot, project, durable conversationId, original prompt, and bridge_restart state!
    const detail = await client2.botRequest({ op: "get", botId });
    expect(detail.error).toBeUndefined();
    expect(detail.result).toMatchObject({
      bot: { busy: false, error: "interrupted", interruptedReason: "bridge_restart" },
    });
    const ops = (detail.result as { operations: Array<Record<string, unknown>> }).operations;
    expect(ops).toHaveLength(1);
    expect(ops[0]).toMatchObject({
      id: "op-inflight-1",
      status: "unknown",
      interruptedReason: "bridge_restart",
      previousStatus: "sent",
      executionMode: "auto",
      live: false,
      target: {
        provider: "codex",
        conversationId: convId,
        projectId: project.id,
      },
    });

    const alert = detail.result as { bot: { issueToken: string; errorId: string } };
    expect(alert).toMatchObject({
      messages: [{ id: alert.bot.errorId, role: "failure", text: "interrupted", interruptedReason: "bridge_restart" }],
    });
    const workerDismissed = await client2.botRequest({
      op: "dismissIssue", botId, operationId: ops[0].id, token: ops[0].workerIssueToken,
    });
    expect(workerDismissed.error).toBeUndefined();
    const reconnected = await connectWs(b2.port);
    cleanups.push(reconnected.close);
    const fresh = (await reconnected.botRequest({ op: "get", botId })).result as typeof alert;
    expect(fresh.bot.errorId).toBe(alert.bot.errorId);
    expect(fresh.bot).not.toHaveProperty("workerIssueId");
    expect(fresh).toMatchObject({ operations: [{ status: "unknown", issueDismissed: true }] });
    const dismissed = await client2.botRequest({ op: "dismissIssue", botId, token: fresh.bot.issueToken });
    expect(dismissed.error).toBeUndefined();
    const history = (await client2.botRequest({ op: "get", botId })).result;
    expect(history).not.toHaveProperty("bot.error");
    expect(history).not.toHaveProperty("bot.workerIssueId");
    expect(history).toMatchObject({
      messages: [{ id: alert.bot.errorId }],
      operations: [{ id: "op-inflight-1", status: "unknown" }],
    });

    // Out-of-scope resume over WebSocket is strictly rejected!
    const denied = await client2.botRequest({
      op: "execute",
      botId,
      operationId: "denied-resume-1",
      action: {
        kind: "resume",
        projectId: otherProject.id,
        provider: "codex",
        conversationId: "secret-thread",
      },
    });
    expect(denied.error).toBe("scope_changed");
  });
});
