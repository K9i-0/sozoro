import { spawn, type ChildProcessWithoutNullStreams } from "node:child_process";
import { createHash, randomBytes } from "node:crypto";
import { EventEmitter } from "node:events";
import { mkdirSync, rmSync, writeFileSync } from "node:fs";
import { dirname } from "node:path";
import { resolvePlatformPath } from "./path-utils.js";
import { resolveBridgeCommand } from "./session-shell-env.js";
import {
  codexAppServerTokenPath,
  readCodexAppServerMode,
  resolveCodexSharedAppServerUrl,
  type CodexAppServerMode,
} from "./codex-app-server-config.js";
import WebSocket from "ws";

/** How long a session waits for the managed app-server to start listening. */
const MANAGED_START_TIMEOUT_MS = 5000;
/**
 * Start-up line of `codex app-server --listen ws://...`, written to stderr
 * once the port is bound ("  listening on: ws://127.0.0.1:8767").
 */
const MANAGED_LISTENING_PATTERN = /^\s*listening on:\s+ws:\/\/\S+\s*$/m;
const ANSI_STYLE_PATTERN = /\u001b\[[0-9;]*m/g;

/** One started process of the managed app-server, as its clients see it. */
interface ManagedCodexEndpoint {
  /** Bearer token this process requires from every client. */
  readonly token: string;
  /** Resolves once the process listens; rejects when it will not. */
  readonly listening: Promise<void>;
  /** False once the process is gone: its port may belong to someone else. */
  isRunning(): boolean;
}

export interface CodexTransportEvents {
  data: [string];
  log: [string];
  error: [Error];
  exit: [number | null];
}

export abstract class CodexTransport extends EventEmitter<CodexTransportEvents> {
  /** [env]: the session environment; omitted, the child inherits the Bridge's. */
  abstract start(projectPath: string, env?: NodeJS.ProcessEnv): void;
  abstract write(envelope: Record<string, unknown>): void;
  abstract stop(): void;
  abstract get isRunning(): boolean;

  /**
   * Resolves once a stopped transport released its resources. A dedicated
   * app-server process keeps thread-store write locks until it exits.
   */
  whenStopped(): Promise<void> {
    return Promise.resolve();
  }
}

export function buildCodexSpawnSpec(
  projectPath: string,
  platform: NodeJS.Platform = process.platform,
  env: NodeJS.ProcessEnv = process.env,
): {
  command: string;
  args: string[];
  options: {
    cwd: string;
    stdio: "pipe";
    env: NodeJS.ProcessEnv;
    windowsVerbatimArguments?: boolean;
  };
} {
  const cwd = resolvePlatformPath(projectPath, platform);

  if (platform === "win32") {
    return {
      command: "cmd.exe",
      args: ["/d", "/s", "/c", "codex app-server --listen stdio://"],
      options: {
        cwd,
        stdio: "pipe",
        env: process.env,
        windowsVerbatimArguments: true,
      },
    };
  }

  return {
    // With a session environment the lookup of `codex` would follow that
    // environment's PATH; the CLI stays the one on the Bridge's PATH.
    command: env === process.env ? "codex" : resolveBridgeCommand("codex"),
    args: ["app-server", "--listen", "stdio://"],
    options: {
      cwd,
      stdio: "pipe",
      env,
    },
  };
}

export class StdioCodexTransport extends CodexTransport {
  private child: ChildProcessWithoutNullStreams | null = null;
  private exited: Promise<void> = Promise.resolve();

  constructor(private readonly platform: NodeJS.Platform) {
    super();
  }

  get isRunning(): boolean {
    return this.child !== null && !this.child.killed;
  }

  start(projectPath: string, env?: NodeJS.ProcessEnv): void {
    const spawnSpec = buildCodexSpawnSpec(projectPath, this.platform, env);
    const child = spawn(spawnSpec.command, spawnSpec.args, spawnSpec.options);
    this.child = child;
    this.exited = new Promise((resolve) => {
      child.once("exit", () => resolve());
      child.once("error", () => resolve());
    });

    child.stdout.setEncoding("utf8");
    child.stdout.on("data", (chunk: string) => {
      this.emit("data", chunk);
    });

    child.stderr.setEncoding("utf8");
    child.stderr.on("data", (chunk: string) => {
      const line = chunk.trim();
      if (line) this.emit("log", line);
    });

    child.on("error", (err) => {
      this.emit("error", err);
    });

    child.on("exit", (code) => {
      this.child = null;
      this.emit("exit", code ?? 0);
    });
  }

  write(envelope: Record<string, unknown>): void {
    if (!this.child || this.child.killed) {
      throw new Error("codex app-server is not running");
    }
    this.child.stdin.write(`${JSON.stringify(envelope)}\n`);
  }

  stop(): void {
    if (this.child) {
      this.child.kill("SIGTERM");
      this.child = null;
    }
  }

  override whenStopped(): Promise<void> {
    return this.exited;
  }
}

class WebSocketCodexTransport extends CodexTransport {
  private ws: WebSocket | null = null;
  private stopped = false;
  private connected = false;
  private queue: string[] = [];
  /** Waiting for the managed app-server to listen. */
  private startTimer: NodeJS.Timeout | null = null;

  constructor(
    private readonly url: string,
    /**
     * Set in managed mode. The transport connects only to the process the
     * Bridge started, after it listens, and presents that process's token.
     */
    private readonly managed?: ManagedCodexEndpoint,
  ) {
    super();
  }

  get isRunning(): boolean {
    return (
      !this.stopped &&
      (this.connected || this.ws !== null || this.startTimer !== null)
    );
  }

  start(_projectPath: string): void {
    this.stopped = false;
    if (!this.managed) {
      this.connect();
      return;
    }

    // Whatever answers on the port before the Bridge's own app-server listens
    // there, or after it is gone, is another process. Connecting to it would
    // hand it the token and the session.
    const managed = this.managed;
    const settle = (error?: Error): void => {
      if (this.startTimer !== timer) return;
      clearTimeout(timer);
      this.startTimer = null;
      if (error) {
        this.emit("error", error);
      } else if (!managed.isRunning()) {
        this.emit("error", new Error("managed codex app-server exited"));
      } else {
        this.connect();
      }
    };
    const timer = setTimeout(
      () =>
        settle(
          new Error(
            `managed codex app-server did not start listening on ${this.url} within ${MANAGED_START_TIMEOUT_MS} ms`,
          ),
        ),
      MANAGED_START_TIMEOUT_MS,
    );
    this.startTimer = timer;
    managed.listening.then(
      () => settle(),
      (err: unknown) =>
        settle(err instanceof Error ? err : new Error(String(err))),
    );
  }

  write(envelope: Record<string, unknown>): void {
    if (this.stopped) {
      throw new Error("codex app-server is not running");
    }
    const payload = JSON.stringify(envelope);
    if (this.connected && this.ws?.readyState === WebSocket.OPEN) {
      this.ws.send(payload);
      return;
    }
    this.queue.push(payload);
  }

  stop(): void {
    this.stopped = true;
    this.queue = [];
    if (this.startTimer) {
      clearTimeout(this.startTimer);
      this.startTimer = null;
    }
    if (this.ws) {
      this.ws.close();
      this.ws = null;
    }
  }

  private connect(): void {
    if (this.stopped) return;

    const ws = this.managed
      ? new WebSocket(this.url, {
          headers: { Authorization: `Bearer ${this.managed.token}` },
        })
      : new WebSocket(this.url);
    this.ws = ws;

    ws.on("open", () => {
      this.connected = true;
      const queued = this.queue.splice(0);
      for (const payload of queued) {
        ws.send(payload);
      }
    });

    ws.on("message", (data) => {
      const text = data.toString();
      this.emit("data", text.endsWith("\n") ? text : `${text}\n`);
    });

    ws.on("error", (err) => {
      if (this.stopped) return;
      this.emit("error", err instanceof Error ? err : new Error(String(err)));
    });

    ws.on("close", () => {
      this.connected = false;
      this.ws = null;
      if (this.stopped) return;
      this.emit("exit", 1);
    });
  }
}

/**
 * Store the token of the managed app-server for Codex CLI on this machine
 * (`codex resume ... --remote`), readable only by the Bridge's user.
 */
function writeManagedCodexToken(url: string, token: string): void {
  const path = codexAppServerTokenPath(url);
  try {
    mkdirSync(dirname(path), { recursive: true, mode: 0o700 });
    // Writing into an existing file would keep its mode; create it anew.
    rmSync(path, { force: true });
    writeFileSync(path, `${token}\n`, { mode: 0o600, flag: "wx" });
  } catch (err) {
    // The Bridge holds the token itself; only Codex CLI cannot join.
    const message = err instanceof Error ? err.message : String(err);
    console.error(`[codex-app-server] Could not write ${path}: ${message}`);
  }
}

/** Whether [url] is a clean `ws://<loopback>:<port>` endpoint on this machine. */
function isLoopbackUrl(url: string): boolean {
  try {
    const parsed = new URL(url);
    if (
      parsed.protocol !== "ws:" ||
      parsed.port === "" ||
      parsed.username !== "" ||
      parsed.password !== "" ||
      (parsed.pathname !== "/" && parsed.pathname !== "") ||
      parsed.search !== "" ||
      parsed.hash !== ""
    ) {
      return false;
    }
    const { hostname } = parsed;
    return (
      hostname === "localhost" ||
      hostname === "[::1]" ||
      /^127(\.\d+){3}$/.test(hostname)
    );
  } catch {
    return false;
  }
}

class ManagedCodexAppServer {
  private child: ChildProcessWithoutNullStreams | null = null;
  private endpoint: ManagedCodexEndpoint | null = null;

  constructor(
    private readonly url: string,
    private readonly platform: NodeJS.Platform,
  ) {}

  ensureStarted(projectPath: string): ManagedCodexEndpoint {
    if (this.child && !this.child.killed && this.endpoint) {
      return this.endpoint;
    }
    if (!isLoopbackUrl(this.url)) {
      // Without a token Codex refuses to listen anywhere else. With one it
      // would, and the token would cross the network unencrypted.
      const listening = Promise.reject(
        new Error(
          `managed codex app-server must listen on a loopback address, not ${this.url}`,
        ),
      );
      listening.catch(() => {});
      return { token: "", listening, isRunning: () => false };
    }

    // The app-server listens on loopback TCP, which every local user can
    // reach and which serves command execution, so it must require a secret
    // (Codex CLI 0.121.0 or later). Each started process gets a new one; it
    // is given to the process as a digest only, because arguments are
    // visible to other users.
    const token = randomBytes(32).toString("base64url");
    writeManagedCodexToken(this.url, token);
    const args = [
      "app-server",
      "--listen",
      this.url,
      "--ws-auth",
      "capability-token",
      "--ws-token-sha256",
      createHash("sha256").update(token).digest("hex"),
    ];

    const cwd = resolvePlatformPath(projectPath, this.platform);
    const child =
      this.platform === "win32"
        ? spawn("cmd.exe", ["/d", "/s", "/c", `codex ${args.join(" ")}`], {
            cwd,
            stdio: "pipe",
            env: process.env,
            windowsVerbatimArguments: true,
          })
        : spawn("codex", args, {
            cwd,
            stdio: "pipe",
            env: process.env,
          });

    this.child = child;
    child.stdout.setEncoding("utf8");
    child.stderr.setEncoding("utf8");
    const endpoint: ManagedCodexEndpoint = {
      token,
      listening: new Promise<void>((resolve, reject) => {
        let startupOutput = "";
        const watch = (chunk: string): void => {
          startupOutput = `${startupOutput}${chunk}`.slice(-4096);
          if (
            MANAGED_LISTENING_PATTERN.test(
              startupOutput.replace(ANSI_STYLE_PATTERN, ""),
            )
          ) {
            child.stdout.off("data", watch);
            child.stderr.off("data", watch);
            resolve();
          }
        };
        child.stdout.on("data", watch);
        child.stderr.on("data", watch);
        child.once("error", reject);
        child.once("exit", (code) =>
          reject(
            new Error(
              `managed codex app-server exited before listening on ${this.url} (code ${code ?? "none"}). Another process may be using the port, or Codex CLI is older than 0.121.0`,
            ),
          ),
        );
      }),
      isRunning: () => this.child === child,
    };
    // Sessions that wait report the failure; without one nobody listens.
    endpoint.listening.catch(() => {});
    this.endpoint = endpoint;
    child.stdout.on("data", (chunk: string) => {
      const line = chunk.trim();
      if (line) console.log(`[codex-app-server] ${line}`);
    });
    child.stderr.on("data", (chunk: string) => {
      const line = chunk.trim();
      if (line) console.log(`[codex-app-server] ${line}`);
    });
    child.on("error", (err) => {
      if (this.child === child) {
        this.child = null;
      }
      const message = err instanceof Error ? err.message : String(err);
      console.error(`[codex-app-server] Failed to start: ${message}`);
    });
    child.on("exit", () => {
      if (this.child === child) {
        this.child = null;
      }
    });
    return endpoint;
  }

  createTransport(projectPath: string): CodexTransport {
    return new WebSocketCodexTransport(
      this.url,
      this.ensureStarted(projectPath),
    );
  }

  stop(): void {
    this.endpoint = null;
    if (!this.child) return;
    this.child.kill("SIGTERM");
    this.child = null;
  }
}

const managedServers = new Map<string, ManagedCodexAppServer>();

export function createCodexTransport(
  projectPath: string,
  platform: NodeJS.Platform = process.platform,
): CodexTransport {
  const mode = readCodexAppServerMode();
  if (mode === "external") {
    return new WebSocketCodexTransport(readCodexAppServerUrl(mode));
  }
  if (mode === "managed") {
    const url = readCodexAppServerUrl(mode);
    let manager = managedServers.get(url);
    if (!manager) {
      manager = new ManagedCodexAppServer(url, platform);
      managedServers.set(url, manager);
    }
    return manager.createTransport(projectPath);
  }
  return new StdioCodexTransport(platform);
}

export function stopManagedCodexAppServers(): void {
  for (const manager of managedServers.values()) {
    manager.stop();
  }
  managedServers.clear();
}

function readCodexAppServerUrl(mode: CodexAppServerMode): string {
  const url = resolveCodexSharedAppServerUrl(mode);
  if (url) return url;

  if (mode === "external") {
    throw new Error(
      "BRIDGE_CODEX_SHARED_APP_SERVER_URL is required when BRIDGE_CODEX_APP_SERVER_MODE=external",
    );
  }
  throw new Error("codex app-server URL could not be resolved");
}
