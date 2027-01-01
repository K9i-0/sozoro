import { describe, it, expect, vi } from "vitest";
import {
  TerminalManager,
  TerminalError,
  appendToRingBuffer,
  buildTerminalEnv,
  clampTerminalSize,
  detectDefaultShell,
  isTerminalQueryReply,
  trimReplayBuffer,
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

  paused = false;
  pauseCount = 0;

  pause(): void {
    this.paused = true;
    this.pauseCount += 1;
  }

  resume(): void {
    this.paused = false;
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

  it("starts a trimmed replay on a line boundary", () => {
    expect(trimReplayBuffer("short", 100)).toBe("short");
    // The cut lands inside the first line's escape sequence; skip to line 2.
    const text = "\x1b[31mred line\r\nsecond line\r\n";
    expect(trimReplayBuffer(text, text.length - 3)).toBe("second line\r\n");
    // Without a newline nearby the tail is kept as is.
    expect(trimReplayBuffer("abcdef", 4)).toBe("cdef");
  });
});

describe("isTerminalQueryReply", () => {
  it("accepts the reports an emulator sends about the terminal", () => {
    const reports = [
      "\x1b[?6c",
      "\x1b[>0;50400;1c",
      "\x1b[0n",
      "\x1b[24;80R",
      "\x1b[?24;80;1R",
      "\x1b[?997;1n",
      "\x1b[?2004;2$y",
      "\x1b[4;2$y",
      "\x1b[?0u",
      "\x1b[8;24;80t",
      "\x1b[48;24;80;384;640t",
      '\x1b[24;80;1;1;1"w',
      "\x1b[0*{",
      "\x1b[I",
      "\x1b[O",
      "\x1bP!|00000000\x1b\\",
      "\x1bP>|xterm2 5.4.0\x1b\\",
      "\x1bP>|XTerm(390)\x1b\\",
      "\x1bP1$r0;1;38;2;10;20;30m\x1b\\",
      "\x1bP1$r>4;0m\x1b\\",
      "\x1bP1$r1 q\x1b\\",
      '\x1bP1$r61;1"p\x1b\\',
      "\x1bP0$r\x1b\\",
      "\x1bP1+r544E=787465726D2D323536636F6C6F72\x1b\\",
      "\x1bP0+r\x1b\\",
      "\x1bP7!~FFE0\x1b\\",
      "\x1bP1$s\x1b\\",
      "\x1bP1$u1;1;1;@;@;@;0;1;@BBBB\x1b\\",
      "\x1bP2$u9/17/25\x1b\\",
      "\x1b]4;1;rgb:1212/3434/5656\x1b\\",
      "\x1b]11;rgb:0000/0000/0000\x1b\\",
      "\x1b]1337;ReportCellSize=16;8\x1b\\",
    ];
    for (const report of reports) {
      expect(isTerminalQueryReply(report), JSON.stringify(report)).toBe(true);
    }
  });

  it("rejects answers that carry text or control characters", () => {
    const answers = [
      // Window title (CSI 21 t) and icon label (CSI 20 t).
      "\x1b]l\x7ftouch /tmp/marker #\x1b\\",
      "\x1b]l\x1b\\",
      "\x1b]Lls\x1b\\",
      // iTerm2 variable: the title again, in base64.
      "\x1b]1337;ReportVariable=dG91Y2g=\x1b\\",
      // Preferred supplemental set (DECRQUPSS): two bytes the output chose.
      "\x1bP0!u\x07\r\x1b\\",
      "\x1bP0!u%5\x1b\\",
      // Clipboard contents.
      "\x1b]52;c;dG91Y2g=\x1b\\",
      // Typing and keys are not answers.
      "",
      "ls\r",
      "\r",
      "\x03",
      "\x1b[A",
      "\x1b[200~",
      "\x1b[97;5u",
      // A report with something attached, or with a control character in it.
      "\x1b[1;1R\r",
      "\x1b[1;1Rls",
      "ls\x1b[1;1R",
      "\x1b[1;1R\x1b[1;1R",
      "\x1b[1;\r1R",
      "\x1bP1$r0m\x1b\\\n",
      "\x1bP>|a;b\x1b\\",
      "\x1bP>|\x1b\\touch\x1b\\",
      "\x1b]4;1;rgb:1212/3434/5656;ls\x1b\\",
      "\x1b]11;rgb:0000/0000/0000\x07",
      `\x1bP2$u${"1/".repeat(3000)}\x1b\\`,
    ];
    for (const answer of answers) {
      expect(isTerminalQueryReply(answer), JSON.stringify(answer)).toBe(false);
    }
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
      // Joining does not resize the terminal under the client using it.
      expect(attached.terminal.cols).toBe(80);
      expect(spawned[0].resizes).toEqual([]);
      expect(mgr.resize(summary.terminalId, 100, 30, "client-a")).toBe(true);
      expect(spawned[0].resizes).toEqual([{ cols: 100, rows: 30 }]);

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

  function fakeBackend(spawned: FakePty[]): PtyBackend {
    return {
      spawn: (file, args, options) => {
        const pty = new FakePty(file, args, options);
        spawned.push(pty);
        return pty;
      },
    };
  }

  it("tells the other attached clients when a terminal is closed", async () => {
    const spawned: FakePty[] = [];
    const closed: Array<{ id: string; subs: string[] }> = [];
    const mgr = new TerminalManager<string>({
      backendLoader: async () => fakeBackend(spawned),
      onClosed: (id, subs) => closed.push({ id, subs: [...subs].sort() }),
    });
    const summary = await mgr.open({
      cwd: "/tmp",
      cols: 80,
      rows: 24,
      subscriber: "desktop",
    });
    mgr.attach({ terminalId: summary.terminalId, subscriber: "phone" });

    expect(mgr.close(summary.terminalId)).toBe(true);
    expect(closed).toEqual([
      { id: summary.terminalId, subs: ["desktop", "phone"] },
    ]);
    expect(spawned[0].killed).toBe(true);
  });

  it("counts running shells per directory and reports each change", async () => {
    const spawned: FakePty[] = [];
    let changes = 0;
    const mgr = new TerminalManager<string>({
      backendLoader: async () => fakeBackend(spawned),
      onLiveChange: () => changes++,
    });
    const first = await mgr.open({ cwd: "/a", cols: 80, rows: 24, subscriber: "x" });
    await mgr.open({ cwd: "/a", cols: 80, rows: 24, subscriber: "x" });
    const other = await mgr.open({ cwd: "/b", cols: 80, rows: 24, subscriber: "x" });
    expect(changes).toBe(3);
    expect([...mgr.liveCountsByCwd()]).toEqual([
      ["/a", 2],
      ["/b", 1],
    ]);

    // An exited shell keeps its tab but no longer counts.
    spawned[0].emitExit(0);
    expect(changes).toBe(4);
    expect(mgr.liveCountsByCwd().get("/a")).toBe(1);
    // Closing that tab changes nothing that is running.
    mgr.close(first.terminalId);
    expect(changes).toBe(4);

    mgr.close(other.terminalId);
    expect(changes).toBe(5);
    expect(mgr.liveCountsByCwd().has("/b")).toBe(false);

    mgr.destroyAll();
    expect(changes).toBe(5);
  });

  it("does not notify on Bridge shutdown", async () => {
    const closed: string[] = [];
    const mgr = new TerminalManager<string>({
      backendLoader: async () => fakeBackend([]),
      onClosed: (id) => closed.push(id),
    });
    await mgr.open({ cwd: "/tmp", cols: 80, rows: 24, subscriber: "a" });
    mgr.destroyAll();
    expect(mgr.count).toBe(0);
    expect(closed).toEqual([]);
  });

  it("holds the session limit across concurrent opens", async () => {
    const spawned: FakePty[] = [];
    const mgr = new TerminalManager<string>({
      maxSessions: 2,
      backendLoader: async () => fakeBackend(spawned),
    });
    const results = await Promise.allSettled(
      [1, 2, 3, 4].map(() =>
        mgr.open({ cwd: "/tmp", cols: 80, rows: 24, subscriber: "a" }),
      ),
    );
    expect(results.filter((r) => r.status === "fulfilled")).toHaveLength(2);
    expect(spawned).toHaveLength(2);
    expect(mgr.count).toBe(2);
    for (const r of results) {
      if (r.status === "rejected") {
        expect(r.reason).toMatchObject({ code: "terminal_limit_reached" });
      }
    }
  });

  it("reuses the slot of an exited terminal nobody is attached to", async () => {
    const spawned: FakePty[] = [];
    const mgr = new TerminalManager<string>({
      maxSessions: 1,
      backendLoader: async () => fakeBackend(spawned),
    });
    const first = await mgr.open({
      cwd: "/tmp",
      cols: 80,
      rows: 24,
      subscriber: "a",
    });
    spawned[0].emitExit(0);
    // Still attached: the user may be reading the output, so keep it.
    await expect(
      mgr.open({ cwd: "/tmp", cols: 80, rows: 24, subscriber: "a" }),
    ).rejects.toMatchObject({ code: "terminal_limit_reached" });

    mgr.detach(first.terminalId, "a");
    const second = await mgr.open({
      cwd: "/tmp",
      cols: 80,
      rows: 24,
      subscriber: "a",
    });
    expect(mgr.list().map((t) => t.terminalId)).toEqual([second.terminalId]);
  });

  it("keeps the replay within the limit under heavy output", async () => {
    const spawned: FakePty[] = [];
    const mgr = new TerminalManager<string>({
      ringBufferMaxBytes: 1024,
      backendLoader: async () => fakeBackend(spawned),
    });
    const summary = await mgr.open({
      cwd: "/tmp",
      cols: 80,
      rows: 24,
      subscriber: "a",
    });
    for (let i = 0; i < 500; i += 1) {
      spawned[0].emitData(`line ${i} あいうえお\r\n`);
    }
    const { replayData } = mgr.attach({
      terminalId: summary.terminalId,
      subscriber: "b",
    });
    expect(Buffer.byteLength(replayData, "utf8")).toBeLessThanOrEqual(1024);
    expect(replayData.endsWith("line 499 あいうえお\r\n")).toBe(true);
    expect(replayData.startsWith("line ")).toBe(true);
  });

  it("pauses a PTY that outruns the rate limit and resumes it next window", async () => {
    vi.useFakeTimers();
    try {
      const spawned: FakePty[] = [];
      const mgr = new TerminalManager<string>({
        // 50ms window -> 1000 byte budget.
        outputRateLimitBytesPerSecond: 20_000,
        backendLoader: async () => fakeBackend(spawned),
      });
      await mgr.open({ cwd: "/tmp", cols: 80, rows: 24, subscriber: "a" });
      spawned[0].emitData("x".repeat(600));
      expect(spawned[0].paused).toBe(false);
      spawned[0].emitData("x".repeat(600));
      expect(spawned[0].paused).toBe(true);
      vi.advanceTimersByTime(50);
      expect(spawned[0].paused).toBe(false);
      expect(spawned[0].pauseCount).toBe(1);
    } finally {
      vi.useRealTimers();
    }
  });

  it("keeps a PTY paused while a subscriber is backed up", async () => {
    vi.useFakeTimers();
    try {
      const spawned: FakePty[] = [];
      let queued = 0;
      const mgr = new TerminalManager<string>({
        backendLoader: async () => fakeBackend(spawned),
        getBackpressureBytes: () => queued,
      });
      const summary = await mgr.open({
        cwd: "/tmp",
        cols: 80,
        rows: 24,
        subscriber: "phone",
      });
      queued = 2 * 1024 * 1024;
      spawned[0].emitData("output");
      expect(spawned[0].paused).toBe(true);
      vi.advanceTimersByTime(200);
      expect(spawned[0].paused).toBe(true);

      queued = 0;
      vi.advanceTimersByTime(50);
      expect(spawned[0].paused).toBe(false);

      // A stalled client that goes away must not leave the shell frozen.
      queued = 2 * 1024 * 1024;
      spawned[0].emitData("more");
      expect(spawned[0].paused).toBe(true);
      mgr.detach(summary.terminalId, "phone");
      vi.advanceTimersByTime(50);
      expect(spawned[0].paused).toBe(false);
    } finally {
      vi.useRealTimers();
    }
  });

  it("sizes a shared PTY for the client that is typing", async () => {
    const spawned: FakePty[] = [];
    const mgr = new TerminalManager<string>({
      backendLoader: async () => fakeBackend(spawned),
    });
    const summary = await mgr.open({
      cwd: "/tmp",
      cols: 120,
      rows: 40,
      subscriber: "desktop",
    });
    const id = summary.terminalId;
    mgr.attach({ terminalId: id, cols: 40, rows: 20, subscriber: "phone" });
    mgr.resize(id, 42, 20, "phone");
    // The phone is only looking so far.
    expect(spawned[0].resizes).toEqual([]);

    mgr.write(id, "x", "phone");
    expect(spawned[0].resizes).toEqual([{ cols: 42, rows: 20 }]);
    mgr.write(id, "y", "phone");
    expect(spawned[0].resizes).toHaveLength(1);

    mgr.write(id, "l", "desktop");
    expect(spawned[0].resizes.at(-1)).toEqual({ cols: 120, rows: 40 });
    // Resizes of the client in control apply at once; the other's wait.
    mgr.resize(id, 100, 30, "desktop");
    mgr.resize(id, 50, 25, "phone");
    expect(spawned[0].resizes.at(-1)).toEqual({ cols: 100, rows: 30 });

    // When the client in control leaves, the one still there takes over.
    mgr.detach(id, "desktop");
    expect(spawned[0].resizes.at(-1)).toEqual({ cols: 50, rows: 25 });
    expect(spawned[0].writes).toEqual(["x", "y", "l"]);
  });

  it("takes terminal query answers only from the client in control", async () => {
    const spawned: FakePty[] = [];
    const mgr = new TerminalManager<string>({
      backendLoader: async () => fakeBackend(spawned),
    });
    const summary = await mgr.open({
      cwd: "/tmp",
      cols: 120,
      rows: 40,
      subscriber: "desktop",
    });
    const id = summary.terminalId;
    mgr.attach({ terminalId: id, cols: 40, rows: 20, subscriber: "phone" });

    // Both emulators answer a cursor position query; one answer arrives,
    // and the idle phone's does not take the terminal over.
    expect(mgr.write(id, "\x1b[1;1R", "phone", true)).toBe(false);
    expect(mgr.write(id, "\x1b[1;1R", "desktop", true)).toBe(true);
    expect(spawned[0].writes).toEqual(["\x1b[1;1R"]);
    expect(spawned[0].resizes).toEqual([]);
  });

  it("writes an emulator answer only when it is a known report", async () => {
    const spawned: FakePty[] = [];
    const mgr = new TerminalManager<string>({
      backendLoader: async () => fakeBackend(spawned),
    });
    const summary = await mgr.open({
      cwd: "/tmp",
      cols: 120,
      rows: 40,
      subscriber: "desktop",
    });
    const id = summary.terminalId;

    // What an emulator makes of `OSC 0 ; <text> BEL CSI 21 t` in the output,
    // and of a preferred supplemental set made of BEL and Enter.
    const title = "\x1b]l\x7ftouch /tmp/marker #\x1b\\";
    expect(mgr.write(id, title, "desktop", true)).toBe(false);
    expect(mgr.write(id, "\x1bP0!u\x07\r\x1b\\", "desktop", true)).toBe(false);
    // Without a subscriber the answer is checked all the same.
    expect(mgr.write(id, title, undefined, true)).toBe(false);
    expect(spawned[0].writes).toEqual([]);

    expect(mgr.write(id, "\x1b[?6c", "desktop", true)).toBe(true);
    // Typing is the user's own and is not looked at.
    expect(mgr.write(id, title, "desktop")).toBe(true);
    expect(spawned[0].writes).toEqual(["\x1b[?6c", title]);
  });

  it("reports subscribers that keep the PTY paused for too long", async () => {
    vi.useFakeTimers();
    try {
      const spawned: FakePty[] = [];
      const stalled: string[][] = [];
      const mgr = new TerminalManager<string>({
        backendLoader: async () => fakeBackend(spawned),
        getBackpressureBytes: () => 2 * 1024 * 1024,
        backpressureStallMs: 1000,
        onBackpressureStall: (subs) => stalled.push([...subs]),
      });
      await mgr.open({ cwd: "/tmp", cols: 80, rows: 24, subscriber: "phone" });
      spawned[0].emitData("output");
      expect(spawned[0].paused).toBe(true);
      vi.advanceTimersByTime(900);
      expect(stalled).toEqual([]);
      vi.advanceTimersByTime(200);
      expect(stalled).toEqual([["phone"]]);
    } finally {
      vi.useRealTimers();
    }
  });
});
