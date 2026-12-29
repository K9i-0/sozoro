import { spawn, type ChildProcessWithoutNullStreams } from "node:child_process";
import { EventEmitter } from "node:events";
import { existsSync } from "node:fs";
import { createInterface } from "node:readline";
import type { Readable } from "node:stream";
import { isRecord, stringOr } from "./acp-protocol.js";

export const ACP_PROTOCOL_VERSION = 1;
export const ACP_CLIENT_INFO = { name: "ccpocket-bridge", version: "1" };
const REQUEST_TIMEOUT_MS = 60_000;

type JsonObject = Record<string, unknown>;

/** Advertise only the client capabilities supported on this connection. */
export function buildAcpInitializeParams(capabilities: JsonObject = {}): JsonObject {
  return {
    protocolVersion: ACP_PROTOCOL_VERSION,
    clientInfo: ACP_CLIENT_INFO,
    clientCapabilities: {
      fs: { readTextFile: false, writeTextFile: false },
      terminal: false,
      ...capabilities,
    },
  };
}

export interface AcpTransportEvents {
  message: [JsonObject];
  error: [Error];
  exit: [number | null];
}

/** Line-delimited JSON-RPC channel to an ACP agent. */
export abstract class AcpTransport extends EventEmitter<AcpTransportEvents> {
  abstract start(cwd: string, env?: NodeJS.ProcessEnv): void;
  abstract write(message: JsonObject): void;
  abstract stop(): void;
}

export interface AcpSpawnSpec {
  command: string;
  args: readonly string[];
  cwd?: string;
  env?: NodeJS.ProcessEnv;
  cliNotFoundMessage?: string;
}

/** Providers can resolve the executable and filter the session environment at launch. */
export type AcpSpawnSpecFactory = (cwd: string, env?: NodeJS.ProcessEnv) => AcpSpawnSpec;

export class StdioAcpTransport extends AcpTransport {
  private child: ChildProcessWithoutNullStreams | null = null;

  constructor(
    private readonly launch: AcpSpawnSpec | AcpSpawnSpecFactory,
    private readonly stopGraceMs = 1_000,
  ) {
    super();
  }

  start(cwd?: string, env?: NodeJS.ProcessEnv): void {
    if (this.child) throw new Error("ACP transport already started");
    const spec =
      typeof this.launch === "function"
        ? this.launch(cwd ?? process.cwd(), env)
        : { ...this.launch, cwd: cwd ?? this.launch.cwd, env: env ?? this.launch.env };
    const child = spawn(spec.command, spec.args, {
      cwd: spec.cwd,
      env: spec.env,
      stdio: "pipe",
    });
    this.child = child;
    child.on("error", (err: NodeJS.ErrnoException) => {
      // A failed spawn has no pid and may never emit exit.
      if (child.pid === undefined && this.child === child) this.child = null;
      // A missing working directory also produces ENOENT.
      if (err.code === "ENOENT" && spec.cliNotFoundMessage && (!spec.cwd || existsSync(spec.cwd))) {
        err.message = spec.cliNotFoundMessage;
      }
      this.emit("error", err);
    });
    child.on("exit", (code) => {
      if (this.child !== child) return;
      this.child = null;
      this.emit("exit", code);
    });
    child.stdin.on("error", () => {
      // EPIPE while the child is going away. Its exit is reported separately.
    });
    child.stderr.resume();
    this.read(child.stdout);
  }

  /** ACP puts each message on a line of its own; a subclass can frame them otherwise. */
  protected read(output: Readable): void {
    createInterface({ input: output }).on("line", (line) => this.receive(line));
  }

  protected frame(message: string): string {
    return `${message}\n`;
  }

  protected receive(text: string): void {
    let parsed: unknown;
    try {
      parsed = JSON.parse(text);
    } catch {
      // Non-JSON output is not part of the protocol.
      return;
    }
    if (isRecord(parsed)) this.emit("message", parsed);
  }

  write(message: JsonObject): void {
    if (!this.child || this.child.stdin.destroyed) return;
    this.child.stdin.write(this.frame(JSON.stringify(message)));
  }

  stop(): void {
    const child = this.child;
    if (!child) return;
    child.stdin.end();
    child.kill();
    // A successful kill() only means the signal was sent.
    const timer = setTimeout(() => {
      if (this.child === child) child.kill("SIGKILL");
    }, this.stopGraceMs);
    timer.unref();
    child.once("exit", () => clearTimeout(timer));
  }
}

export class AcpError extends Error {
  constructor(
    message: string,
    readonly code?: number,
  ) {
    super(message);
  }
}

export interface AcpRpcOptions {
  agentName?: string;
  onNotification?: (method: string, params: JsonObject) => void | Promise<void>;
  /** A handler may defer respond() until the user makes a decision. */
  requests?: Record<string, (id: number | string, params: JsonObject) => void | Promise<void>>;
}

interface PendingRequest {
  resolve: (value: JsonObject) => void;
  reject: (err: unknown) => void;
  onResult?: (result: JsonObject) => void;
  timer?: NodeJS.Timeout;
}

/** One bidirectional JSON-RPC connection. The two peers' request ids are independent. */
export class AcpRpcClient {
  private readonly agentName: string;
  private nextId = 0;
  private readonly pending = new Map<number, PendingRequest>();
  private closed = false;
  private stopped = false;

  constructor(
    private readonly transport: AcpTransport,
    private readonly options: AcpRpcOptions = {},
  ) {
    this.agentName = options.agentName ?? "ACP agent";
    transport.on("message", this.handleMessage);
    transport.on("error", this.close);
    transport.on("exit", this.handleExit);
  }

  /**
   * Pass zero for a prompt or a task with its own overall deadline. `onResult`
   * runs before any later message is handled; the promise settles after those
   * that arrived together with the response.
   */
  request(
    method: string,
    params: JsonObject,
    timeoutMs = REQUEST_TIMEOUT_MS,
    onResult?: (result: JsonObject) => void,
  ): Promise<JsonObject> {
    return new Promise((resolve, reject) => {
      if (this.closed) {
        reject(new Error(`${this.agentName} is not running`));
        return;
      }
      const id = ++this.nextId;
      const pending: PendingRequest = { resolve, reject, ...(onResult ? { onResult } : {}) };
      if (timeoutMs > 0) {
        pending.timer = setTimeout(() => {
          this.pending.delete(id);
          reject(new Error(`${this.agentName} did not answer ${method}`));
        }, timeoutMs);
        pending.timer.unref();
      }
      this.pending.set(id, pending);
      try {
        this.transport.write({ jsonrpc: "2.0", id, method, params });
      } catch (err) {
        this.pending.delete(id);
        clearTimeout(pending.timer);
        reject(err);
      }
    });
  }

  notify(method: string, params: JsonObject): void {
    this.send({ method, params });
  }

  respond(id: number | string, result: JsonObject): void {
    this.send({ id, result });
  }

  respondError(id: number | string, code: number, message: string): void {
    this.send({ id, error: { code, message } });
  }

  /** Notifications and replies have no pending promise to receive a write failure. */
  private send(message: JsonObject): void {
    if (this.closed) return;
    try {
      this.transport.write({ jsonrpc: "2.0", ...message });
    } catch (err) {
      this.transport.emit("error", err instanceof Error ? err : new Error(String(err)));
    }
  }

  private readonly handleMessage = async (message: JsonObject): Promise<void> => {
    const { id, method } = message;
    if (typeof method === "string") {
      const params = isRecord(message.params) ? message.params : {};
      if (id === undefined) {
        try {
          await this.options.onNotification?.(method, params);
        } catch {
          // Notifications have no response. Isolate a bad update to this message.
        }
      } else if (typeof id === "number" || typeof id === "string") {
        const { requests } = this.options;
        if (requests && Object.hasOwn(requests, method)) {
          try {
            await requests[method](id, params);
          } catch {
            // A handler error can contain private session data.
            this.respondError(id, -32603, "Internal error");
          }
        } else {
          this.respondError(id, -32601, "Method not found");
        }
      }
      return;
    }

    if (typeof id !== "number") return;
    const pending = this.pending.get(id);
    if (!pending) return;
    this.pending.delete(id);
    clearTimeout(pending.timer);
    if (isRecord(message.error)) {
      pending.reject(new AcpError(
        stringOr(message.error.message, `${this.agentName} request failed`),
        typeof message.error.code === "number" ? message.error.code : undefined,
      ));
    } else {
      const result = isRecord(message.result) ? message.result : {};
      try {
        pending.onResult?.(result);
        pending.resolve(result);
      } catch (err) {
        pending.reject(err);
      }
    }
  };

  private readonly handleExit = (): void => {
    this.close(new Error(`${this.agentName} exited`));
  };

  private readonly close = (error: Error): void => {
    if (this.closed) return;
    this.closed = true;
    this.transport.off("message", this.handleMessage);
    this.transport.off("error", this.close);
    this.transport.off("exit", this.handleExit);
    for (const pending of this.pending.values()) {
      clearTimeout(pending.timer);
      pending.reject(error);
    }
    this.pending.clear();
  };

  stop(): void {
    if (this.stopped) return;
    this.stopped = true;
    this.close(new Error(`${this.agentName} session stopped`));
    this.transport.stop();
  }
}
