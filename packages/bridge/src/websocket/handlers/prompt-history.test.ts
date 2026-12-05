import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { WebSocket } from "ws";
import { PromptHistoryStore } from "../../prompt-history-store.js";
import type { BridgeWebSocketServer } from "../../websocket.js";
import { handleSyncPromptHistory } from "./prompt-history.js";

describe("handleSyncPromptHistory", () => {
  let tempDir: string;
  let store: PromptHistoryStore;

  beforeEach(async () => {
    tempDir = mkdtempSync(join(tmpdir(), "sozoro-prompt-history-handler-"));
    store = new PromptHistoryStore(join(tempDir, "history.json"));
    await store.init();
    await store.record({
      text: "run all tests",
      projectPath: "/repo/app",
      clientId: "client-1",
    });
  });

  afterEach(() => {
    rmSync(tempDir, { recursive: true, force: true });
  });

  function createServer() {
    const sent: unknown[] = [];
    const broadcast: unknown[] = [];
    const server = {
      promptHistoryStore: store,
      send: vi.fn((_ws: WebSocket, msg: unknown) => {
        sent.push(msg);
      }),
      broadcast: vi.fn((msg: unknown) => {
        broadcast.push(msg);
      }),
    } as unknown as BridgeWebSocketServer;
    return { server, sent, broadcast, ws: {} as WebSocket };
  }

  it("returns an empty non-snapshot result when sinceRevision matches", async () => {
    const { server, sent, broadcast, ws } = createServer();

    await handleSyncPromptHistory(
      server,
      {
        type: "sync_prompt_history",
        clientId: "client-1",
        sinceRevision: store.revision,
        includeDeleted: true,
      },
      ws,
    );

    expect(sent).toHaveLength(1);
    expect(sent[0]).toMatchObject({
      type: "prompt_history_sync_result",
      success: true,
      bridgeInstanceId: store.bridgeInstanceId,
      revision: store.revision,
      fullSnapshot: false,
      entries: [],
    });
    expect(broadcast).toHaveLength(0);
  });

  it("returns a full snapshot when sinceRevision is omitted or stale", async () => {
    const { server, sent, broadcast, ws } = createServer();

    await handleSyncPromptHistory(
      server,
      {
        type: "sync_prompt_history",
        clientId: "client-1",
        sinceRevision: store.revision - 1,
        includeDeleted: true,
      },
      ws,
    );

    expect(sent).toHaveLength(1);
    expect(sent[0]).toMatchObject({
      type: "prompt_history_sync_result",
      success: true,
      revision: store.revision,
      fullSnapshot: true,
    });
    expect((sent[0] as { entries: unknown[] }).entries).toHaveLength(1);
    expect(broadcast).toHaveLength(0);
  });

  it("merges incoming entries and broadcasts status even if sinceRevision matched", async () => {
    const { server, sent, broadcast, ws } = createServer();
    const initialRevision = store.revision;

    await handleSyncPromptHistory(
      server,
      {
        type: "sync_prompt_history",
        clientId: "client-1",
        sinceRevision: initialRevision,
        entries: [
          {
            text: "check lint warnings",
            projectPath: "/repo/app",
            updatedAt: "2026-06-01T00:00:00.000Z",
          },
        ],
      },
      ws,
    );

    expect(sent).toHaveLength(1);
    expect(sent[0]).toMatchObject({
      type: "prompt_history_sync_result",
      success: true,
      revision: initialRevision + 1,
      fullSnapshot: true,
    });
    expect((sent[0] as { entries: unknown[] }).entries).toHaveLength(2);
    expect(broadcast).toHaveLength(1);
  });
});
