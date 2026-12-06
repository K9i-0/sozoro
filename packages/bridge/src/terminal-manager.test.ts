import { describe, it, expect, vi } from "vitest";
import {
  TerminalManager,
  TerminalError,
  appendToRingBuffer,
  buildTerminalEnv,
  clampTerminalSize,
  detectDefaultShell,
  type PtyBackend,
  type PtyProcessLike,
  type PtySpawnOptions,
} from "./terminal-manager.js";

class FakePty implements PtyProcessLike {
  readonly pid = 4242;
  readonly writes: string[] = [];
  readonly resizes: Array<{ cols: number; rows: number }> = [];
  killed = false;
  private dataListeners: Array<(data: string) => void> = [];
  private exitListeners: Array<
    (event: { exitCode: number; signal?: number }) => void
  > = [];

  constructor(
    readonly file: string,
    readonly args: string[],
    readonly options: PtySpawnOptions,
  ) {}

  write(data: string): void {
    this.writes.push(data);
  }

  resize(cols: number, rows: number): void {
    this.resizes.push({ cols, rows });
  }

  kill(): void {
    this.killed = true;
  }

  onData(listener: (data: string) => void) {
    this.dataListeners.push(listener);
    return {
      dispose: () => {
        this.dataListeners = this.dataListeners.filter((l) => l !== listener);
      },
    };
  }

  onExit(listener: (event: { exitCode: number; signal?: number }) => void) {
    this.exitListeners.push(listener);
    return {
      dispose: () => {
        this.exitListeners = this.exitListeners.filter((l) => l !== listener);
      },
    };
  }

  emitData(data: string): void {
    for (const listener of [...this.dataListeners]) {
      listener(data);
    }
  }

  emitExit(exitCode: number, signal?: number): void {
    for (const listener of [...this.exitListeners]) {
      listener({ exitCode, signal });
    }
  }
}

describe("terminal-manager helpers", () => {
  it("clamps cols and rows into safe bounds", () => {
    expect(clampTerminalSize(0, -5)).toEqual({ cols: 2, rows: 1 });
    expect(clampTerminalSize(999, 999)).toEqual({ cols: 500, rows: 200 });
    expect(clampTerminalSize(100.9, 32.4)).toEqual({ cols: 100, rows: 32 });
  });

  it("detects shell per platform", () => {
    expect(detectDefaultShell("darwin", { SHELL: "/bin/zsh" })).toEqual({
      shell: "/bin/zsh",
      args: ["-l"],
    });
    expect(detectDefaultShell("linux", {})).toEqual({
      shell: "/bin/bash",
      args: ["-l"],
    });
    expect(detectDefaultShell("win32", { COMSPEC: "cmd.exe" })).toEqual({
      shell: "cmd.exe",
      args: [],
    });
  });

  it("sets xterm-256color and strips CLAUDECODE from terminal env", () => {
    const env = buildTerminalEnv({
      PATH: "/usr/bin",
      CLAUDECODE: "1",
      TERM: "dumb",
    });
    expect(env.PATH).toBe("/usr/bin");
    expect(env.CLAUDECODE).toBeUndefined();
    expect(env.TERM).toBe("xterm-256color");
    expect(env.COLORTERM).toBe("truecolor");
  });

  it("trims ring buffer on valid UTF-8 boundary", () => {
    const text = appendToRingBuffer("あいう", "えお", 6);
    expect(Buffer.byteLength(text, "utf8")).toBeLessThanOrEqual(6);
    expect(text).toBe("えお");
  });
});

describe("TerminalManager", () => {
  it("opens, streams batched output, replays on attach, resizes, and closes", async () => {
    vi.useFakeTimers();
    try {
      const spawned: FakePty[] = [];
      const outputs: Array<{ id: string; data: string; subs: number }> = [];
      const exits: Array<{ id: string; code?: number }> = [];
      const backend: PtyBackend = {
        spawn: (file, args, options) => {
          const pty = new FakePty(file, args, options);
          spawned.push(pty);
          return pty;
        },
      };

      const mgr = new TerminalManager<string>({
        backendLoader: async () => backend,
        outputBatchMs: 16,
        onOutput: (id, data, subs) =>
          outputs.push({ id, data, subs: subs.size }),
        onExit: (id, code) => exits.push({ id, code }),
      });

      const summary = await mgr.open({
        cwd: "/tmp/proj",
        cols: 80,
        rows: 24,
        subscriber: "client-a",
      });

      expect(summary.cwd).toBe("/tmp/proj");
      expect(summary.cols).toBe(80);
      expect(summary.rows).toBe(24);
      expect(mgr.list()).toHaveLength(1);

      spawned[0].emitData("hello ");
      spawned[0].emitData("world\r\n");
      expect(outputs).toHaveLength(0);
      vi.advanceTimersByTime(16);
      expect(outputs).toEqual([
        { id: summary.terminalId, data: "hello world\r\n", subs: 1 },
      ]);

      const attached = mgr.attach({
        terminalId: summary.terminalId,
        cols: 120,
        rows: 40,
        subscriber: "client-b",
      });
      expect(attached.replayData).toBe("hello world\r\n");
      expect(attached.terminal.cols).toBe(120);
      expect(spawned[0].resizes).toEqual([{ cols: 120, rows: 40 }]);

      expect(mgr.write(summary.terminalId, "ls\r")).toBe(true);
      expect(spawned[0].writes).toEqual(["ls\r"]);

      spawned[0].emitExit(0);
      expect(exits).toEqual([{ id: summary.terminalId, code: 0 }]);
      expect(mgr.write(summary.terminalId, "ignored")).toBe(false);

      expect(mgr.close(summary.terminalId)).toBe(true);
      expect(mgr.list()).toHaveLength(0);
    } finally {
      vi.useRealTimers();
    }
  });

  it("rejects operations when disabled", async () => {
    const mgr = new TerminalManager({ disabled: true });
    expect(() => mgr.list()).toThrowError(TerminalError);
    await expect(
      mgr.open({ cwd: "/tmp", cols: 80, rows: 24 }),
    ).rejects.toMatchObject({ code: "terminal_disabled" });
  });

  it("enforces maxSessions and evicts idle detached terminals", async () => {
    vi.useFakeTimers();
    try {
      const spawned: FakePty[] = [];
      const mgr = new TerminalManager<string>({
        maxSessions: 1,
        idleTtlMs: 1000,
        backendLoader: async () => ({
          spawn: (file, args, options) => {
            const pty = new FakePty(file, args, options);
            spawned.push(pty);
            return pty;
          },
        }),
      });

      const first = await mgr.open({
        cwd: "/tmp",
        cols: 80,
        rows: 24,
        subscriber: "client-a",
      });
      await expect(
        mgr.open({ cwd: "/tmp", cols: 80, rows: 24 }),
      ).rejects.toMatchObject({ code: "terminal_limit_reached" });

      mgr.detachSubscriber("client-a");
      expect(mgr.count).toBe(1);
      vi.advanceTimersByTime(1000);
      expect(mgr.count).toBe(0);
      expect(spawned[0].killed).toBe(true);
      expect(mgr.close(first.terminalId)).toBe(false);
    } finally {
      vi.useRealTimers();
    }
  });

  it("propagates terminal_unavailable when backend fails to load", async () => {
    const mgr = new TerminalManager({
      backendLoader: async () => {
        throw new TerminalError("terminal_unavailable", "missing prebuild");
      },
    });
    await expect(
      mgr.open({ cwd: "/tmp", cols: 80, rows: 24 }),
    ).rejects.toMatchObject({ code: "terminal_unavailable" });
  });
});
