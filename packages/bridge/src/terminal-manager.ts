import { access, chmod, constants } from "node:fs/promises";
import { basename, dirname, join } from "node:path";
import { createRequire } from "node:module";
import { randomUUID } from "node:crypto";
import type { TerminalErrorCode, TerminalSummary } from "./parser.js";

export type { TerminalErrorCode, TerminalSummary };

export class TerminalError extends Error {
  readonly code: TerminalErrorCode;

  constructor(code: TerminalErrorCode, message: string) {
    super(message);
    this.name = "TerminalError";
    this.code = code;
  }
}

export interface PtyProcessLike {
  readonly pid: number;
  write(data: string): void;
  resize(cols: number, rows: number): void;
  kill(signal?: string): void;
  /** Stop reading from the PTY; the child blocks once the kernel buffer fills. */
  pause?(): void;
  resume?(): void;
  onData(listener: (data: string) => void): { dispose(): void } | void;
  onExit(
    listener: (event: { exitCode: number; signal?: number }) => void,
  ): { dispose(): void } | void;
}

export interface PtySpawnOptions {
  name: string;
  cols: number;
  rows: number;
  cwd: string;
  env: Record<string, string>;
}

export interface PtyBackend {
  spawn(file: string, args: string[], options: PtySpawnOptions): PtyProcessLike;
}

export type PtyBackendLoader = () => Promise<PtyBackend>;

export interface TerminalManagerOptions<TSubscriber = unknown> {
  disabled?: boolean;
  maxSessions?: number;
  idleTtlMs?: number;
  ringBufferMaxBytes?: number;
  outputBatchMs?: number;
  outputBatchMaxBytes?: number;
  /**
   * Upper bound on how fast one terminal may produce output. A runaway
   * command (`yes`, `cat` of a huge file) would otherwise keep the Bridge's
   * event loop busy and starve the agent sessions that share it.
   */
  outputRateLimitBytesPerSecond?: number;
  /**
   * Bytes still queued towards the slowest of [subscribers]. Above the high
   * watermark the PTY is paused until the queue drains.
   */
  getBackpressureBytes?: (subscribers: ReadonlySet<TSubscriber>) => number;
  /**
   * A subscriber has kept the PTY paused for [backpressureStallMs] (a phone
   * in the background that stopped reading, say). The owner should drop the
   * backed-up subscribers so the others get their output again; a dropped
   * client reconnects and catches up from the replay.
   */
  onBackpressureStall?: (subscribers: ReadonlySet<TSubscriber>) => void;
  backpressureStallMs?: number;
  platform?: NodeJS.Platform;
  env?: NodeJS.ProcessEnv;
  backendLoader?: PtyBackendLoader;
  onOutput?: (
    terminalId: string,
    data: string,
    subscribers: ReadonlySet<TSubscriber>,
  ) => void;
  onExit?: (
    terminalId: string,
    exitCode: number | undefined,
    signal: number | undefined,
    subscribers: ReadonlySet<TSubscriber>,
  ) => void;
  /**
   * The terminal no longer exists on the Bridge: a client closed it or it was
   * evicted while idle. Lets the other attached clients drop their tab.
   */
  onClosed?: (
    terminalId: string,
    subscribers: ReadonlySet<TSubscriber>,
  ) => void;
  /**
   * The set of running shells changed: one started, exited or was closed.
   * Not reported on shutdown.
   */
  onLiveChange?: () => void;
}

export interface OpenTerminalRequest<TSubscriber = unknown> {
  cwd: string;
  sessionId?: string;
  cols: number;
  rows: number;
  subscriber?: TSubscriber;
}

export interface AttachTerminalRequest<TSubscriber = unknown> {
  terminalId: string;
  cols?: number;
  rows?: number;
  subscriber: TSubscriber;
}

export interface AttachTerminalResult {
  terminal: TerminalSummary;
  replayData: string;
}

export interface TerminalAvailabilityResult {
  available: boolean;
  reason?: string;
  remediation?: string;
}

const DEFAULT_MAX_SESSIONS = 8;
const DEFAULT_IDLE_TTL_MS = 60 * 60_000;
const DEFAULT_RING_BUFFER_MAX_BYTES = 256 * 1024;
const DEFAULT_OUTPUT_BATCH_MS = 16;
const DEFAULT_OUTPUT_BATCH_MAX_BYTES = 16 * 1024;
const DEFAULT_OUTPUT_RATE_LIMIT_BYTES_PER_SECOND = 4 * 1024 * 1024;
const FLOW_WINDOW_MS = 50;
const BACKPRESSURE_HIGH_BYTES = 1024 * 1024;
const BACKPRESSURE_LOW_BYTES = 256 * 1024;
const DEFAULT_BACKPRESSURE_STALL_MS = 10_000;
const MIN_COLS = 2;
const MAX_COLS = 500;
const MIN_ROWS = 1;
const MAX_ROWS = 200;

export function clampTerminalSize(
  cols: number,
  rows: number,
): { cols: number; rows: number } {
  const safeCols = Number.isFinite(cols) ? Math.trunc(cols) : 80;
  const safeRows = Number.isFinite(rows) ? Math.trunc(rows) : 24;
  return {
    cols: Math.min(MAX_COLS, Math.max(MIN_COLS, safeCols)),
    rows: Math.min(MAX_ROWS, Math.max(MIN_ROWS, safeRows)),
  };
}

export function detectDefaultShell(
  platform: NodeJS.Platform = process.platform,
  env: NodeJS.ProcessEnv = process.env,
): { shell: string; args: string[] } {
  if (platform === "win32") {
    const comspec = env.COMSPEC?.trim();
    return {
      shell: comspec && comspec.length > 0 ? comspec : "powershell.exe",
      args: [],
    };
  }
  const configured = env.SHELL?.trim();
  const shell =
    configured && configured.length > 0
      ? configured
      : platform === "darwin"
        ? "/bin/zsh"
        : "/bin/bash";
  return { shell, args: ["-l"] };
}

export function buildTerminalEnv(
  baseEnv: NodeJS.ProcessEnv = process.env,
): Record<string, string> {
  const result: Record<string, string> = {};
  for (const [key, value] of Object.entries(baseEnv)) {
    if (value === undefined) continue;
    // Avoid propagating nested Claude Code markers into interactive user shells.
    if (key === "CLAUDECODE") continue;
    result[key] = value;
  }
  result.TERM = "xterm-256color";
  result.COLORTERM = "truecolor";
  return result;
}

export function appendToRingBuffer(
  current: string,
  chunk: string,
  maxBytes: number,
): string {
  if (maxBytes <= 0) return "";
  const combined = current + chunk;
  const byteLength = Buffer.byteLength(combined, "utf8");
  if (byteLength <= maxBytes) return combined;
  const buf = Buffer.from(combined, "utf8");
  const sliced = buf.subarray(buf.length - maxBytes);
  // Skip UTF-8 continuation bytes (10xxxxxx) at the start so decoding stays clean.
  let offset = 0;
  while (offset < sliced.length && (sliced[offset] & 0b1100_0000) === 0b1000_0000) {
    offset += 1;
  }
  return sliced.subarray(offset).toString("utf8");
}

/** How far past the cut a trimmed replay looks for a line start. */
const REPLAY_LINE_SCAN_CHARS = 4096;

/**
 * Trim replay data to [maxBytes], preferring to start on a line boundary so a
 * client does not begin rendering in the middle of an escape sequence.
 */
export function trimReplayBuffer(current: string, maxBytes: number): string {
  const trimmed = appendToRingBuffer(current, "", maxBytes);
  if (trimmed.length === current.length) return trimmed;
  const newline = trimmed.indexOf("\n");
  if (newline >= 0 && newline < REPLAY_LINE_SCAN_CHARS) {
    return trimmed.slice(newline + 1);
  }
  return trimmed;
}

/** Reports are short; the longest lists the tab stops of a wide terminal. */
const TERMINAL_QUERY_REPLY_MAX_LENGTH = 4096;

/**
 * The reports an emulator sends back when a program asks about the terminal,
 * one per message. Each has a fixed shape made of digits, hex digits and a
 * few punctuation marks, and no control character other than the ESC of its
 * introducer and terminator. Keep in sync with `isTerminalQueryReply` in the
 * app's `terminal_cubit.dart`.
 */
const TERMINAL_QUERY_REPLY_PATTERNS: readonly RegExp[] = [
  // Device attributes (DA1, DA2), device status, cursor position.
  /^\x1b\[[?>][0-9;]*c$/,
  /^\x1b\[\??[0-9;]*[nR]$/,
  // Mode state (DECRPM), keyboard protocol flags.
  /^\x1b\[\??[0-9;]*\$y$/,
  /^\x1b\[\?[0-9]*u$/,
  // Text area, cell and window size, macro space.
  /^\x1b\[[0-9;]*t$/,
  /^\x1b\[[0-9;]*"w$/,
  /^\x1b\[[0-9;]*\*\{$/,
  // Focus state, sent when a program turns focus reporting on.
  /^\x1b\[[IO]$/,
  // Unit ID (DA3), emulator name and version (XTVERSION).
  /^\x1bP!\|[0-9A-Fa-f]*\x1b\\$/,
  /^\x1bP>\|[0-9A-Za-z ._()+-]{0,64}\x1b\\$/,
  // Setting (DECRQSS), terminfo capability in hex (XTGETTCAP).
  /^\x1bP[01]\$r(?:[<=>?]?[0-9:;]*[ -/]{0,2}[@-~])?\x1b\\$/,
  /^\x1bP[01]\+r[0-9A-Fa-f]*(?:=[0-9A-Fa-f]*)?\x1b\\$/,
  // Rectangle checksum, terminal state, cursor information, tab stops.
  /^\x1bP[0-9]*!~[0-9A-Fa-f]*\x1b\\$/,
  /^\x1bP1\$s\x1b\\$/,
  /^\x1bP1\$u[0-9;@-O]*\x1b\\$/,
  /^\x1bP2\$u[0-9/]*\x1b\\$/,
  // Palette and dynamic colours (OSC 4, 5, 10-19), iTerm2 cell size.
  /^\x1b\][0-9]+(?:;[0-9]+)?;rgb:[0-9A-Fa-f]{1,4}\/[0-9A-Fa-f]{1,4}\/[0-9A-Fa-f]{1,4}\x1b\\$/,
  /^\x1b\]1337;ReportCellSize=[0-9.;]*\x1b\\$/,
];

/**
 * Whether [data] is a report that may be written to the PTY as an emulator's
 * answer (`terminal_input` with `reply`).
 *
 * An emulator answers whatever the output asks, and output is not trusted: a
 * file shown with `cat` or the output of a remote command can ask too. Some
 * emulators answer with text the output chose (the window title to
 * `CSI 21 t`, a variable, the bytes of a preferred character set), which the
 * shell would then read as typing. Only reports with a fixed shape pass.
 */
export function isTerminalQueryReply(data: string): boolean {
  if (data.length > TERMINAL_QUERY_REPLY_MAX_LENGTH) return false;
  return TERMINAL_QUERY_REPLY_PATTERNS.some((pattern) => pattern.test(data));
}

function resolveDarwinSpawnHelperPath(): string | null {
  if (process.platform !== "darwin") return null;
  try {
    const req = createRequire(import.meta.url);
    const pkgName = `@lydell/node-pty-darwin-${process.arch}`;
    const pkgJsonPath = req.resolve(`${pkgName}/package.json`);
    return join(
      dirname(pkgJsonPath),
      "prebuilds",
      `darwin-${process.arch}`,
      "spawn-helper",
    );
  } catch {
    return null;
  }
}

export async function ensureSpawnHelperExecutable(): Promise<{
  ok: boolean;
  helperPath?: string;
  error?: string;
}> {
  const helperPath = resolveDarwinSpawnHelperPath();
  if (!helperPath) return { ok: true };
  try {
    await access(helperPath, constants.X_OK);
    return { ok: true, helperPath };
  } catch {
    try {
      await chmod(helperPath, 0o755);
      await access(helperPath, constants.X_OK);
      return { ok: true, helperPath };
    } catch (err) {
      const detail = err instanceof Error ? err.message : String(err);
      return {
        ok: false,
        helperPath,
        error: `spawn-helper is not executable (${detail})`,
      };
    }
  }
}

async function defaultLoadPtyBackend(): Promise<PtyBackend> {
  const helper = await ensureSpawnHelperExecutable();
  if (!helper.ok) {
    throw new TerminalError(
      "terminal_unavailable",
      `PTY helper cannot be executed: ${helper.error}. Run: chmod +x "${helper.helperPath}"`,
    );
  }
  try {
    const mod = (await import("@lydell/node-pty")) as unknown as {
      spawn?: PtyBackend["spawn"];
      default?: { spawn?: PtyBackend["spawn"] };
    };
    const spawn = mod.spawn ?? mod.default?.spawn;
    if (typeof spawn !== "function") {
      throw new Error("node-pty module did not export spawn()");
    }
    return { spawn };
  } catch (err) {
    if (err instanceof TerminalError) throw err;
    const detail = err instanceof Error ? err.message : String(err);
    throw new TerminalError(
      "terminal_unavailable",
      `PTY backend (@lydell/node-pty) is not available on this Bridge host: ${detail}`,
    );
  }
}

export async function probeTerminalAvailability(
  disabled = process.env.BRIDGE_DISABLE_TERMINAL === "1",
  backendLoader: PtyBackendLoader = defaultLoadPtyBackend,
): Promise<TerminalAvailabilityResult> {
  if (disabled) {
    return {
      available: false,
      reason: "Disabled via BRIDGE_DISABLE_TERMINAL=1",
    };
  }
  const helper = await ensureSpawnHelperExecutable();
  if (!helper.ok) {
    return {
      available: false,
      reason: helper.error ?? "spawn-helper is not executable",
      remediation: helper.helperPath
        ? `Run: chmod +x "${helper.helperPath}"`
        : undefined,
    };
  }
  try {
    await backendLoader();
    return { available: true };
  } catch (err) {
    const reason = err instanceof Error ? err.message : String(err);
    return {
      available: false,
      reason,
      remediation:
        "Reinstall sozoro-bridge without --omit=optional so @lydell/node-pty prebuilds are installed.",
    };
  }
}

interface ManagedTerminal<TSubscriber> {
  id: string;
  cwd: string;
  sessionId?: string;
  shell: string;
  title: string;
  cols: number;
  rows: number;
  createdAt: string;
  exited: boolean;
  exitCode?: number;
  signal?: number;
  pty: PtyProcessLike;
  subscribers: Set<TSubscriber>;
  /**
   * The size each attached client last asked for. One PTY has one size, and
   * it is the [activeSubscriber]'s.
   */
  subscriberSizes: Map<TSubscriber, { cols: number; rows: number }>;
  /**
   * The client in control of a shared terminal: the one that typed last
   * (the opener until then). Its size is the PTY's size and only its
   * emulator answers the program's terminal queries.
   */
  activeSubscriber?: TSubscriber;
  /** When the current backpressure pause began (ms), or null. */
  backpressureSince: number | null;
  ringBuffer: string;
  ringBufferBytes: number;
  pendingOutput: string;
  pendingOutputBytes: number;
  outputTimer: ReturnType<typeof setTimeout> | null;
  /** Output bytes read in the current flow-control window. */
  windowBytes: number;
  flowTimer: ReturnType<typeof setTimeout> | null;
  paused: boolean;
  idleTimer: ReturnType<typeof setTimeout> | null;
  disposables: Array<{ dispose(): void }>;
}

export class TerminalManager<TSubscriber = unknown> {
  private readonly terminals = new Map<string, ManagedTerminal<TSubscriber>>();
  private readonly disabled: boolean;
  private readonly maxSessions: number;
  private readonly idleTtlMs: number;
  private readonly ringBufferMaxBytes: number;
  private readonly outputBatchMs: number;
  private readonly outputBatchMaxBytes: number;
  private readonly windowByteBudget: number;
  private readonly getBackpressureBytes?: TerminalManagerOptions<TSubscriber>["getBackpressureBytes"];
  private readonly onBackpressureStall?: TerminalManagerOptions<TSubscriber>["onBackpressureStall"];
  private readonly backpressureStallMs: number;
  private readonly platform: NodeJS.Platform;
  private readonly env: NodeJS.ProcessEnv;
  private readonly backendLoader: PtyBackendLoader;
  private readonly onOutput?: TerminalManagerOptions<TSubscriber>["onOutput"];
  private readonly onExit?: TerminalManagerOptions<TSubscriber>["onExit"];
  private readonly onClosed?: TerminalManagerOptions<TSubscriber>["onClosed"];
  private readonly onLiveChange?: () => void;
  /** Opens that passed the limit check but have not registered a PTY yet. */
  private pendingOpens = 0;
  private backendPromise: Promise<PtyBackend> | null = null;

  constructor(options: TerminalManagerOptions<TSubscriber> = {}) {
    this.disabled = options.disabled ?? false;
    this.maxSessions = options.maxSessions ?? DEFAULT_MAX_SESSIONS;
    this.idleTtlMs = options.idleTtlMs ?? DEFAULT_IDLE_TTL_MS;
    this.ringBufferMaxBytes =
      options.ringBufferMaxBytes ?? DEFAULT_RING_BUFFER_MAX_BYTES;
    this.outputBatchMs = options.outputBatchMs ?? DEFAULT_OUTPUT_BATCH_MS;
    this.outputBatchMaxBytes =
      options.outputBatchMaxBytes ?? DEFAULT_OUTPUT_BATCH_MAX_BYTES;
    this.windowByteBudget = Math.max(
      1,
      Math.floor(
        ((options.outputRateLimitBytesPerSecond ??
          DEFAULT_OUTPUT_RATE_LIMIT_BYTES_PER_SECOND) *
          FLOW_WINDOW_MS) /
          1000,
      ),
    );
    this.getBackpressureBytes = options.getBackpressureBytes;
    this.onBackpressureStall = options.onBackpressureStall;
    this.backpressureStallMs =
      options.backpressureStallMs ?? DEFAULT_BACKPRESSURE_STALL_MS;
    this.platform = options.platform ?? process.platform;
    this.env = options.env ?? process.env;
    this.backendLoader = options.backendLoader ?? defaultLoadPtyBackend;
    this.onOutput = options.onOutput;
    this.onExit = options.onExit;
    this.onClosed = options.onClosed;
    this.onLiveChange = options.onLiveChange;
  }

  get isDisabled(): boolean {
    return this.disabled;
  }

  get count(): number {
    return this.terminals.size;
  }

  private assertEnabled(): void {
    if (this.disabled) {
      throw new TerminalError(
        "terminal_disabled",
        "Remote terminal is disabled on this Bridge (BRIDGE_DISABLE_TERMINAL=1).",
      );
    }
  }

  private async getBackend(): Promise<PtyBackend> {
    this.assertEnabled();
    if (!this.backendPromise) {
      this.backendPromise = this.backendLoader().catch((err) => {
        this.backendPromise = null;
        throw err;
      });
    }
    return this.backendPromise;
  }

  private toSummary(entry: ManagedTerminal<TSubscriber>): TerminalSummary {
    return {
      terminalId: entry.id,
      cwd: entry.cwd,
      ...(entry.sessionId ? { sessionId: entry.sessionId } : {}),
      shell: entry.shell,
      title: entry.title,
      cols: entry.cols,
      rows: entry.rows,
      createdAt: entry.createdAt,
      exited: entry.exited,
      ...(entry.exitCode !== undefined ? { exitCode: entry.exitCode } : {}),
    };
  }

  list(): TerminalSummary[] {
    this.assertEnabled();
    const list: TerminalSummary[] = [];
    for (const entry of this.terminals.values()) {
      list.push(this.toSummary(entry));
    }
    list.sort((a, b) => a.createdAt.localeCompare(b.createdAt));
    return list;
  }

  /**
   * Number of running shells per working directory. Shells that exited are
   * left out: their tab only holds scrollback.
   */
  liveCountsByCwd(): Map<string, number> {
    const counts = new Map<string, number>();
    for (const entry of this.terminals.values()) {
      if (entry.exited) continue;
      counts.set(entry.cwd, (counts.get(entry.cwd) ?? 0) + 1);
    }
    return counts;
  }

  async open(request: OpenTerminalRequest<TSubscriber>): Promise<TerminalSummary> {
    this.assertEnabled();
    if (this.terminals.size + this.pendingOpens >= this.maxSessions) {
      // A shell that already exited and that nobody is looking at only holds
      // scrollback; give its slot to the new terminal.
      this.evictUnwatchedExitedTerminal();
    }
    if (this.terminals.size + this.pendingOpens >= this.maxSessions) {
      throw new TerminalError(
        "terminal_limit_reached",
        `Maximum number of terminals (${this.maxSessions}) reached. Close an existing terminal first.`,
      );
    }

    // Loading the backend is async, so hold the slot until the PTY is
    // registered; otherwise concurrent opens could all pass the check above.
    this.pendingOpens += 1;
    try {
      return await this.spawnTerminal(request);
    } finally {
      this.pendingOpens -= 1;
    }
  }

  private evictUnwatchedExitedTerminal(): void {
    for (const entry of this.terminals.values()) {
      if (entry.exited && entry.subscribers.size === 0) {
        this.destroyEntry(entry);
        return;
      }
    }
  }

  private async spawnTerminal(
    request: OpenTerminalRequest<TSubscriber>,
  ): Promise<TerminalSummary> {
    const backend = await this.getBackend();
    const { cols, rows } = clampTerminalSize(request.cols, request.rows);
    const { shell, args } = detectDefaultShell(this.platform, this.env);
    const env = buildTerminalEnv(this.env);

    let ptyProcess: PtyProcessLike;
    try {
      ptyProcess = backend.spawn(shell, args, {
        name: "xterm-256color",
        cols,
        rows,
        cwd: request.cwd,
        env,
      });
    } catch (err) {
      if (err instanceof TerminalError) throw err;
      const detail = err instanceof Error ? err.message : String(err);
      throw new TerminalError(
        "terminal_spawn_failed",
        `Failed to start shell (${shell}): ${detail}`,
      );
    }

    const id = `term_${randomUUID()}`;
    const folderName = basename(request.cwd) || request.cwd;
    const shellName = basename(shell) || shell;
    const entry: ManagedTerminal<TSubscriber> = {
      id,
      cwd: request.cwd,
      sessionId: request.sessionId,
      shell,
      title: `${shellName} · ${folderName}`,
      cols,
      rows,
      createdAt: new Date().toISOString(),
      exited: false,
      pty: ptyProcess,
      subscribers: new Set<TSubscriber>(),
      subscriberSizes: new Map(),
      backpressureSince: null,
      ringBuffer: "",
      ringBufferBytes: 0,
      pendingOutput: "",
      pendingOutputBytes: 0,
      outputTimer: null,
      windowBytes: 0,
      flowTimer: null,
      paused: false,
      idleTimer: null,
      disposables: [],
    };

    if (request.subscriber !== undefined) {
      entry.subscribers.add(request.subscriber);
      entry.subscriberSizes.set(request.subscriber, { cols, rows });
      entry.activeSubscriber = request.subscriber;
    } else {
      this.scheduleIdleEviction(entry);
    }

    const dataDisposable = ptyProcess.onData((chunk) => {
      if (!this.terminals.has(entry.id)) return;
      const chunkBytes = Buffer.byteLength(chunk, "utf8");
      this.appendToReplay(entry, chunk, chunkBytes);
      entry.pendingOutput += chunk;
      entry.pendingOutputBytes += chunkBytes;
      if (entry.pendingOutputBytes >= this.outputBatchMaxBytes) {
        this.flushOutput(entry);
      } else if (!entry.outputTimer) {
        entry.outputTimer = setTimeout(() => {
          entry.outputTimer = null;
          this.flushOutput(entry);
        }, this.outputBatchMs);
        entry.outputTimer.unref?.();
      }
      this.applyFlowControl(entry, chunkBytes);
    });
    if (dataDisposable) entry.disposables.push(dataDisposable);

    const exitDisposable = ptyProcess.onExit(({ exitCode, signal }) => {
      if (!this.terminals.has(entry.id)) return;
      this.flushOutput(entry);
      this.stopFlowControl(entry);
      entry.exited = true;
      entry.exitCode = exitCode;
      entry.signal = signal;
      this.onExit?.(entry.id, exitCode, signal, entry.subscribers);
      this.onLiveChange?.();
      if (entry.subscribers.size === 0) {
        this.scheduleIdleEviction(entry);
      }
    });
    if (exitDisposable) entry.disposables.push(exitDisposable);

    this.terminals.set(id, entry);
    this.onLiveChange?.();
    return this.toSummary(entry);
  }

  attach(request: AttachTerminalRequest<TSubscriber>): AttachTerminalResult {
    this.assertEnabled();
    const entry = this.terminals.get(request.terminalId);
    if (!entry) {
      throw new TerminalError(
        "terminal_not_found",
        `Terminal not found: ${request.terminalId}`,
      );
    }
    this.flushOutput(entry);
    this.cancelIdleEviction(entry);
    entry.subscribers.add(request.subscriber);
    if (request.cols !== undefined && request.rows !== undefined) {
      entry.subscriberSizes.set(
        request.subscriber,
        clampTerminalSize(request.cols, request.rows),
      );
    }
    // Joining a terminal someone else is using does not resize it under
    // them; this client takes over once it types.
    if (
      entry.activeSubscriber === undefined ||
      entry.activeSubscriber === request.subscriber
    ) {
      this.activate(entry, request.subscriber);
    }
    this.trimReplay(entry);
    return {
      terminal: this.toSummary(entry),
      replayData: entry.ringBuffer,
    };
  }

  detach(terminalId: string, subscriber: TSubscriber): void {
    const entry = this.terminals.get(terminalId);
    if (!entry) return;
    this.removeSubscriber(entry, subscriber);
  }

  detachSubscriber(subscriber: TSubscriber): void {
    for (const entry of this.terminals.values()) {
      this.removeSubscriber(entry, subscriber);
    }
  }

  private removeSubscriber(
    entry: ManagedTerminal<TSubscriber>,
    subscriber: TSubscriber,
  ): void {
    entry.subscriberSizes.delete(subscriber);
    if (!entry.subscribers.delete(subscriber)) return;
    if (entry.activeSubscriber === subscriber) {
      entry.activeSubscriber = undefined;
      // Hand the terminal to whoever is still looking at it.
      const next = entry.subscribers.values().next();
      if (!next.done) this.activate(entry, next.value);
    }
    if (entry.subscribers.size === 0) {
      this.scheduleIdleEviction(entry);
    }
  }

  /** Puts [subscriber] in control and gives the PTY its size. */
  private activate(
    entry: ManagedTerminal<TSubscriber>,
    subscriber: TSubscriber,
  ): void {
    entry.activeSubscriber = subscriber;
    const size = entry.subscriberSizes.get(subscriber);
    if (size && !entry.exited) this.applySize(entry, size.cols, size.rows);
  }

  /**
   * [subscriber] is the client the input comes from. Typing puts it in
   * control of a shared terminal: a phone that joined must not leave the
   * desktop wrapping at 40 columns once the desktop is used again.
   *
   * [reply] marks an answer the client's emulator produced by itself (to a
   * device attributes or cursor position query). It is not typing, so it
   * changes nothing, and only the client in control answers: with two
   * emulators attached the program would otherwise get every answer twice.
   * An answer that is not a known report is dropped, see
   * [isTerminalQueryReply].
   */
  write(
    terminalId: string,
    data: string,
    subscriber?: TSubscriber,
    reply = false,
  ): boolean {
    const entry = this.terminals.get(terminalId);
    if (!entry || entry.exited) return false;
    if (reply && !isTerminalQueryReply(data)) return false;
    if (subscriber !== undefined && entry.subscribers.has(subscriber)) {
      if (reply) {
        if (entry.activeSubscriber !== subscriber) return false;
      } else if (entry.activeSubscriber !== subscriber) {
        this.activate(entry, subscriber);
      }
    }
    entry.pty.write(data);
    return true;
  }

  resize(
    terminalId: string,
    cols: number,
    rows: number,
    subscriber?: TSubscriber,
  ): boolean {
    const entry = this.terminals.get(terminalId);
    if (!entry || entry.exited) return false;
    if (subscriber === undefined || !entry.subscribers.has(subscriber)) {
      this.applySize(entry, cols, rows);
      return true;
    }
    entry.subscriberSizes.set(subscriber, clampTerminalSize(cols, rows));
    if (
      entry.activeSubscriber === undefined ||
      entry.activeSubscriber === subscriber
    ) {
      this.activate(entry, subscriber);
    }
    return true;
  }

  close(terminalId: string): boolean {
    const entry = this.terminals.get(terminalId);
    if (!entry) return false;
    this.destroyEntry(entry);
    return true;
  }

  destroyAll(): void {
    // The Bridge is going down and its sockets with it; nobody to notify.
    for (const entry of Array.from(this.terminals.values())) {
      this.destroyEntry(entry, false);
    }
  }

  private applySize(
    entry: ManagedTerminal<TSubscriber>,
    cols: number,
    rows: number,
  ): void {
    const clamped = clampTerminalSize(cols, rows);
    if (clamped.cols === entry.cols && clamped.rows === entry.rows) return;
    entry.cols = clamped.cols;
    entry.rows = clamped.rows;
    try {
      entry.pty.resize(clamped.cols, clamped.rows);
    } catch {
      // Ignore resize errors when the PTY has already exited.
    }
  }

  private isBackpressured(
    entry: ManagedTerminal<TSubscriber>,
    watermark: number,
  ): boolean {
    if (!this.getBackpressureBytes || entry.subscribers.size === 0) return false;
    return this.getBackpressureBytes(entry.subscribers) > watermark;
  }

  /**
   * Pause the PTY when it outruns the per-window byte budget or when a
   * subscriber cannot keep up, and resume it from the window timer.
   */
  private applyFlowControl(
    entry: ManagedTerminal<TSubscriber>,
    chunkBytes: number,
  ): void {
    entry.windowBytes += chunkBytes;
    if (
      !entry.paused &&
      (entry.windowBytes >= this.windowByteBudget ||
        this.isBackpressured(entry, BACKPRESSURE_HIGH_BYTES))
    ) {
      entry.paused = true;
      try {
        entry.pty.pause?.();
      } catch {
        // Ignore: the PTY may have just exited.
      }
    }
    if (!entry.flowTimer) this.scheduleFlowTick(entry);
  }

  private scheduleFlowTick(entry: ManagedTerminal<TSubscriber>): void {
    entry.flowTimer = setTimeout(() => {
      entry.flowTimer = null;
      entry.windowBytes = 0;
      if (!entry.paused) return;
      if (this.isBackpressured(entry, BACKPRESSURE_LOW_BYTES)) {
        const now = Date.now();
        entry.backpressureSince ??= now;
        if (now - entry.backpressureSince >= this.backpressureStallMs) {
          entry.backpressureSince = null;
          this.onBackpressureStall?.(new Set(entry.subscribers));
        }
        this.scheduleFlowTick(entry);
        return;
      }
      entry.backpressureSince = null;
      entry.paused = false;
      try {
        entry.pty.resume?.();
      } catch {
        // Ignore: the PTY may have just exited.
      }
    }, FLOW_WINDOW_MS);
    entry.flowTimer.unref?.();
  }

  private stopFlowControl(entry: ManagedTerminal<TSubscriber>): void {
    if (entry.flowTimer) {
      clearTimeout(entry.flowTimer);
      entry.flowTimer = null;
    }
    entry.windowBytes = 0;
    entry.paused = false;
    entry.backpressureSince = null;
  }

  /**
   * Appending is O(chunk): the buffer may grow to twice the limit before it
   * is cut back, so a busy terminal does not re-encode the whole scrollback
   * on every chunk. [attach] trims to the exact limit before replaying.
   */
  private appendToReplay(
    entry: ManagedTerminal<TSubscriber>,
    chunk: string,
    chunkBytes: number,
  ): void {
    if (this.ringBufferMaxBytes <= 0) return;
    entry.ringBuffer += chunk;
    entry.ringBufferBytes += chunkBytes;
    if (entry.ringBufferBytes > this.ringBufferMaxBytes * 2) {
      this.trimReplay(entry);
    }
  }

  private trimReplay(entry: ManagedTerminal<TSubscriber>): void {
    if (entry.ringBufferBytes <= this.ringBufferMaxBytes) return;
    entry.ringBuffer = trimReplayBuffer(
      entry.ringBuffer,
      this.ringBufferMaxBytes,
    );
    entry.ringBufferBytes = Buffer.byteLength(entry.ringBuffer, "utf8");
  }

  private flushOutput(entry: ManagedTerminal<TSubscriber>): void {
    if (entry.outputTimer) {
      clearTimeout(entry.outputTimer);
      entry.outputTimer = null;
    }
    if (entry.pendingOutput.length === 0) return;
    const data = entry.pendingOutput;
    entry.pendingOutput = "";
    entry.pendingOutputBytes = 0;
    if (entry.subscribers.size > 0) {
      this.onOutput?.(entry.id, data, entry.subscribers);
    }
  }

  private scheduleIdleEviction(entry: ManagedTerminal<TSubscriber>): void {
    if (this.idleTtlMs <= 0) return;
    this.cancelIdleEviction(entry);
    entry.idleTimer = setTimeout(() => {
      entry.idleTimer = null;
      if (entry.subscribers.size === 0 && this.terminals.has(entry.id)) {
        this.destroyEntry(entry);
      }
    }, this.idleTtlMs);
    entry.idleTimer.unref?.();
  }

  private cancelIdleEviction(entry: ManagedTerminal<TSubscriber>): void {
    if (entry.idleTimer) {
      clearTimeout(entry.idleTimer);
      entry.idleTimer = null;
    }
  }

  private destroyEntry(
    entry: ManagedTerminal<TSubscriber>,
    notify = true,
  ): void {
    this.terminals.delete(entry.id);
    this.cancelIdleEviction(entry);
    if (entry.outputTimer) {
      clearTimeout(entry.outputTimer);
      entry.outputTimer = null;
    }
    entry.pendingOutput = "";
    entry.pendingOutputBytes = 0;
    this.stopFlowControl(entry);
    if (notify && entry.subscribers.size > 0) {
      this.onClosed?.(entry.id, new Set(entry.subscribers));
    }
    if (notify && !entry.exited) this.onLiveChange?.();
    entry.subscribers.clear();
    entry.subscriberSizes.clear();
    entry.activeSubscriber = undefined;
    for (const d of entry.disposables) {
      try {
        d.dispose();
      } catch {
        // Ignore listener disposal errors.
      }
    }
    entry.disposables = [];
    if (!entry.exited) {
      try {
        entry.pty.kill();
      } catch {
        // Ignore kill errors when process already exited.
      }
    }
  }
}
