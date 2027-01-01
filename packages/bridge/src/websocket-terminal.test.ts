import { createServer } from "node:http";
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, it, expect } from "vitest";
import WebSocket from "ws";
import { BridgeWebSocketServer } from "./websocket.js";
import {
  type PtyProcessLike,
  type PtySpawnOptions,
} from "./terminal-manager.js";
import { parseClientMessage } from "./parser.js";

class MockPty implements PtyProcessLike {
  readonly pid = 1001;
  readonly writes: string[] = [];
  readonly resizes: Array<{ cols: number; rows: number }> = [];
  killed = false;
  private onDataListeners: Array<(d: string) => void> = [];
  private onExitListeners: Array<
    (e: { exitCode: number; signal?: number }) => void
  > = [];

  constructor(readonly options: PtySpawnOptions) {}

  write(data: string): void {
    this.writes.push(data);
    for (const l of this.onDataListeners) l(`echo:${data}`);
  }

  resize(cols: number, rows: number): void {
    this.resizes.push({ cols, rows });
  }

  kill(): void {
    this.killed = true;
  }

  onData(listener: (data: string) => void) {
    this.onDataListeners.push(listener);
    return { dispose: () => {} };
  }

  onExit(listener: (event: { exitCode: number; signal?: number }) => void) {
    this.onExitListeners.push(listener);
    return { dispose: () => {} };
  }
}

async function waitForMessage(
  ws: WebSocket,
  predicate: (msg: Record<string, unknown>) => boolean,
  timeoutMs = 3000,
): Promise<Record<string, unknown>> {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(
      () => reject(new Error("Timed out waiting for WebSocket message")),
      timeoutMs,
    );
    const handler = (raw: WebSocket.RawData) => {
      const parsed = JSON.parse(raw.toString()) as Record<string, unknown>;
      if (predicate(parsed)) {
        clearTimeout(timer);
        ws.off("message", handler);
        resolve(parsed);
      }
    };
    ws.on("message", handler);
  });
}

describe("parseClientMessage (terminal)", () => {
  it("parses valid terminal messages and rejects invalid dimensions", () => {
    expect(
      parseClientMessage(
        JSON.stringify({
          type: "terminal_open",
          requestId: "r1",
          projectPath: "/tmp",
          cols: 80,
          rows: 24,
        }),
      ),
    ).toMatchObject({ type: "terminal_open", cols: 80, rows: 24 });

    expect(
      parseClientMessage(
        JSON.stringify({
          type: "terminal_open",
          requestId: "r1",
          cols: 1,
          rows: 24,
        }),
      ),
    ).toBeNull();

    expect(
      parseClientMessage(
        JSON.stringify({
          type: "terminal_input",
          terminalId: "term_1",
          data: "ls\r",
        }),
      ),
    ).toMatchObject({ type: "terminal_input", terminalId: "term_1" });
  });
});

async function connectTerminalClient(ws: WebSocket): Promise<void> {
  if (ws.readyState !== WebSocket.OPEN) {
    await new Promise<void>((resolve, reject) => {
      ws.once("open", () => resolve());
      ws.once("error", reject);
    });
  }
  ws.send(
    JSON.stringify({
      type: "client_capabilities",
      protocolVersion: 1,
      minimumProtocolVersion: 1,
      supportedServerMessages: ["terminal_output", "terminal_exit"],
    }),
  );
}

describe("BridgeWebSocketServer remote terminal", () => {
  it("advertises terminal_v1, enforces allowedDirs even with unrestricted previews, streams opt-in output, and cleans up", async () => {
    const allowedDir = await mkdtemp(join(tmpdir(), "sozoro-term-allowed-"));
    const readOnlyDir = await mkdtemp(join(tmpdir(), "sozoro-term-ro-"));
    const httpServer = createServer();
    const spawned: MockPty[] = [];
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      allowedDirs: [allowedDir],
      fileDownloadAllowAllPaths: true,
      terminalOutputBatchMs: 5,
      terminalBackendLoader: async () => ({
        spawn: (_file, _args, options) => {
          const pty = new MockPty(options);
          spawned.push(pty);
          return pty;
        },
      }),
    });

    await new Promise<void>((resolve) => httpServer.listen(0, "127.0.0.1", resolve));
    const addr = httpServer.address();
    const port = typeof addr === "object" && addr ? addr.port : 0;

    const ws = new WebSocket(`ws://127.0.0.1:${port}`);
    const phone = new WebSocket(`ws://127.0.0.1:${port}`);
    try {
      const sessionListPromise = waitForMessage(
        ws,
        (m) => m.type === "session_list",
      );
      await new Promise<void>((resolve, reject) => {
        ws.once("open", () => resolve());
        ws.once("error", reject);
      });
      const sessionList = await sessionListPromise;
      expect(sessionList.protocolCapabilities).toContain("terminal_v1");

      // Advertise opt-in terminal_output / terminal_exit support
      ws.send(
        JSON.stringify({
          type: "client_capabilities",
          protocolVersion: 1,
          minimumProtocolVersion: 1,
          supportedServerMessages: ["terminal_output", "terminal_exit"],
        }),
      );

      // Rejects paths outside project roots
      const roPromise = waitForMessage(
        ws,
        (m) => m.type === "terminal_open_result" && m.requestId === "req-ro",
      );
      ws.send(
        JSON.stringify({
          type: "terminal_open",
          requestId: "req-ro",
          projectPath: readOnlyDir,
          cols: 80,
          rows: 24,
        }),
      );
      const roRes = await roPromise;
      expect(roRes.errorCode).toBe("terminal_not_allowed");

      // Opens inside allowedDir
      const openPromise = waitForMessage(
        ws,
        (m) => m.type === "terminal_open_result" && m.requestId === "req-ok",
      );
      ws.send(
        JSON.stringify({
          type: "terminal_open",
          requestId: "req-ok",
          projectPath: allowedDir,
          cols: 90,
          rows: 30,
        }),
      );
      const openRes = await openPromise;
      expect(openRes.errorCode).toBeUndefined();
      const terminal = openRes.terminal as { terminalId: string; cols: number };
      expect(terminal.cols).toBe(90);

      // Streams opt-in output
      const outputPromise = waitForMessage(
        ws,
        (m) => m.type === "terminal_output" && m.terminalId === terminal.terminalId,
      );
      ws.send(
        JSON.stringify({
          type: "terminal_input",
          terminalId: terminal.terminalId,
          data: "hi\r",
        }),
      );
      const outMsg = await outputPromise;
      expect(outMsg.data).toBe("echo:hi\r");

      // A second client (say the phone) attaches to the same terminal and
      // gets the output so far.
      await connectTerminalClient(phone);
      const attachPromise = waitForMessage(
        phone,
        (m) => m.type === "terminal_attach_result" && m.requestId === "req-att",
      );
      phone.send(
        JSON.stringify({
          type: "terminal_attach",
          requestId: "req-att",
          terminalId: terminal.terminalId,
        }),
      );
      const attachRes = await attachPromise;
      expect(attachRes.replayData).toBe("echo:hi\r");

      // Closing it from the phone tells the first client the terminal is gone.
      const closedPromise = waitForMessage(
        ws,
        (m) => m.type === "terminal_exit" && m.terminalId === terminal.terminalId,
      );
      phone.send(
        JSON.stringify({
          type: "terminal_close",
          requestId: "req-close",
          terminalId: terminal.terminalId,
        }),
      );
      expect((await closedPromise).closed).toBe(true);
      expect(spawned[0].killed).toBe(true);

      // Bridge shutdown kills active PTYs
      const reopenPromise = waitForMessage(
        ws,
        (m) => m.type === "terminal_open_result" && m.requestId === "req-2",
      );
      ws.send(
        JSON.stringify({
          type: "terminal_open",
          requestId: "req-2",
          projectPath: allowedDir,
          cols: 80,
          rows: 24,
        }),
      );
      await reopenPromise;
      bridge.close();
      expect(spawned[1].killed).toBe(true);
    } finally {
      ws.close();
      phone.close();
      bridge.close();
      httpServer.close();
      await rm(allowedDir, { recursive: true, force: true });
      await rm(readOnlyDir, { recursive: true, force: true });
    }
  });

  it("writes an emulator answer to the PTY only when it is a known report", async () => {
    const allowedDir = await mkdtemp(join(tmpdir(), "sozoro-term-reply-"));
    const httpServer = createServer();
    const spawned: MockPty[] = [];
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      allowedDirs: [allowedDir],
      terminalOutputBatchMs: 5,
      terminalBackendLoader: async () => ({
        spawn: (_file, _args, options) => {
          const pty = new MockPty(options);
          spawned.push(pty);
          return pty;
        },
      }),
    });
    await new Promise<void>((resolve) => httpServer.listen(0, "127.0.0.1", resolve));
    const addr = httpServer.address();
    const port = typeof addr === "object" && addr ? addr.port : 0;

    const ws = new WebSocket(`ws://127.0.0.1:${port}`);
    try {
      await connectTerminalClient(ws);
      const openPromise = waitForMessage(
        ws,
        (m) => m.type === "terminal_open_result" && m.requestId === "req-reply",
      );
      ws.send(
        JSON.stringify({
          type: "terminal_open",
          requestId: "req-reply",
          projectPath: allowedDir,
          cols: 80,
          rows: 24,
        }),
      );
      const terminal = (await openPromise).terminal as { terminalId: string };
      const input = (data: string, reply?: boolean) =>
        ws.send(
          JSON.stringify({
            type: "terminal_input",
            terminalId: terminal.terminalId,
            data,
            ...(reply ? { reply } : {}),
          }),
        );

      // What an emulator answers to `OSC 0 ; <text> BEL CSI 21 t` printed by
      // a file: the text, which the shell would read as typing.
      input("\x1b]l\x7ftouch /tmp/marker #\x1b\\", true);
      // The same emulator's answer to a preferred supplemental set query.
      input("\x1bP0!u\x07\r\x1b\\", true);
      // A device attributes report, and then the user typing.
      input("\x1b[?6c", true);
      const typed = waitForMessage(
        ws,
        (m) =>
          m.type === "terminal_output" &&
          typeof m.data === "string" &&
          m.data.includes("echo:ok\r"),
      );
      input("ok\r");
      await typed;

      expect(spawned[0].writes).toEqual(["\x1b[?6c", "ok\r"]);
    } finally {
      ws.close();
      bridge.close();
      httpServer.close();
      await rm(allowedDir, { recursive: true, force: true });
    }
  });

  it("returns terminal_disabled when BRIDGE_DISABLE_TERMINAL is set", async () => {
    const allowedDir = await mkdtemp(join(tmpdir(), "sozoro-term-dis-"));
    const httpServer = createServer();
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      allowedDirs: [allowedDir],
      terminalDisabled: true,
    });
    await new Promise<void>((resolve) => httpServer.listen(0, "127.0.0.1", resolve));
    const addr = httpServer.address();
    const port = typeof addr === "object" && addr ? addr.port : 0;

    const ws = new WebSocket(`ws://127.0.0.1:${port}`);
    try {
      await new Promise<void>((resolve, reject) => {
        ws.once("open", () => resolve());
        ws.once("error", reject);
      });
      const openPromise = waitForMessage(
        ws,
        (m) => m.type === "terminal_open_result" && m.requestId === "req-dis",
      );
      ws.send(
        JSON.stringify({
          type: "terminal_open",
          requestId: "req-dis",
          projectPath: allowedDir,
          cols: 80,
          rows: 24,
        }),
      );
      const res = await openPromise;
      expect(res.errorCode).toBe("terminal_disabled");
    } finally {
      ws.close();
      bridge.close();
      httpServer.close();
      await rm(allowedDir, { recursive: true, force: true });
    }
  });
});
