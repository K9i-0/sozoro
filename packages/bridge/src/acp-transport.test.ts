import { EventEmitter } from "node:events";
import { PassThrough } from "node:stream";
import { afterEach, describe, expect, it, vi } from "vitest";
import {
  AcpError,
  AcpRpcClient,
  AcpTransport,
  buildAcpInitializeParams,
  StdioAcpTransport,
} from "./acp-transport.js";

const spawn = vi.hoisted(() => vi.fn());
vi.mock("node:child_process", () => ({ spawn }));

function mockChild() {
  const child = Object.assign(new EventEmitter(), {
    stdin: new PassThrough(),
    stdout: new PassThrough(),
    stderr: new PassThrough(),
    kill: vi.fn(),
  });
  spawn.mockReturnValueOnce(child);
  return child;
}

describe("StdioAcpTransport", () => {
  it("launches a configured command and exchanges newline-delimited JSON over pipes", () => {
    const child = mockChild();
    const env = { PATH: "/tools", LANG: "ja_JP.UTF-8" };
    const transport = new StdioAcpTransport({
      command: "copilot",
      args: ["--acp"],
      cwd: "/project",
      env,
    });
    const messages: unknown[] = [];
    transport.on("message", (message) => messages.push(message));
    transport.start();
    expect(spawn).toHaveBeenCalledWith("copilot", ["--acp"], {
      cwd: "/project", env, stdio: "pipe",
    });

    transport.write({ method: "session/prompt", params: { text: "a\nb" } });
    expect(child.stdin.read().toString()).toBe(
      '{"method":"session/prompt","params":{"text":"a\\nb"}}\n',
    );
    child.stderr.write("diagnostic\n");
    child.stdout.write('noise\nnull\n[]\n\n{"id":1,"result":');
    expect(messages).toHaveLength(0);
    child.stdout.write('{"title":"日本語"}}\r\n{"id":2}\n');
    expect(messages).toEqual([{ id: 1, result: { title: "日本語" } }, { id: 2 }]);

    const onExit = vi.fn();
    transport.on("exit", onExit);
    transport.stop();
    expect(child.stdin.writableEnded).toBe(true);
    expect(child.kill).toHaveBeenCalledOnce();
    child.emit("exit", 0);
    expect(onExit).toHaveBeenCalledWith(0);
  });

  it.skipIf(process.platform === "win32")("forces an agent ignoring SIGTERM to exit", async () => {
    const real = await vi.importActual<typeof import("node:child_process")>("node:child_process");
    spawn.mockImplementationOnce(real.spawn);
    const transport = new StdioAcpTransport({
      command: process.execPath,
      args: ["-e", `
        process.on("SIGTERM", () => {});
        setTimeout(() => process.exit(1), 3000);
        console.log("{}");
      `],
    }, 50);
    transport.once("message", () => transport.stop());
    transport.start();
    const child = spawn.mock.results.at(-1)!.value;
    const signal = await new Promise((resolve, reject) => {
      child.once("error", reject);
      child.once("exit", (_code: number | null, signal: string | null) => resolve(signal));
    });
    expect(signal).toBe("SIGKILL");
  });

  it("uses the factory's filtered session environment at launch", () => {
    mockChild();
    const transport = new StdioAcpTransport((cwd, env) => ({
      command: "/tools/opencode",
      args: ["acp"],
      cwd,
      env: { PATH: env?.PATH },
    }));
    transport.start("/session", { PATH: "/local/bin", PRIVATE: "omit" });
    expect(spawn).toHaveBeenCalledWith("/tools/opencode", ["acp"], {
      cwd: "/session", env: { PATH: "/local/bin" }, stdio: "pipe",
    });
    transport.stop();
  });

  it("preserves the CLI error code and permits retry after a failed spawn without exit", () => {
    const child = mockChild();
    const transport = new StdioAcpTransport({
      command: "example",
      args: ["acp"],
      cliNotFoundMessage: "Install example CLI",
    });
    const errors: Error[] = [];
    transport.on("error", (error) => errors.push(error));
    transport.start(process.cwd());
    child.emit("error", Object.assign(new Error("missing"), { code: "ENOENT" }));
    expect(errors[0]).toMatchObject({ code: "ENOENT", message: "Install example CLI" });
    const retry = mockChild();
    transport.start(process.cwd());
    retry.emit("error", Object.assign(new Error("denied"), { code: "EACCES" }));
    expect(errors[1]).toMatchObject({ code: "EACCES", message: "denied" });
    transport.stop();
  });
});

class MemoryTransport extends AcpTransport {
  readonly written: Record<string, unknown>[] = [];
  start(): void {}
  stop = vi.fn();
  write(message: Record<string, unknown>): void {
    this.written.push(message);
  }
}

describe("AcpRpcClient", () => {
  afterEach(() => {
    vi.useRealTimers();
  });

  it("matches out-of-order replies and separates notifications from requests", async () => {
    const transport = new MemoryTransport();
    const onNotification = vi.fn();
    const rpc = new AcpRpcClient(transport, { onNotification });
    const init = rpc.request("initialize", buildAcpInitializeParams({ elicitation: { form: {} } }));
    const list = rpc.request("session/list", {});
    rpc.notify("session/cancel", { sessionId: "s" });
    expect(transport.written).toEqual([
      {
        jsonrpc: "2.0", id: 1, method: "initialize",
        params: {
          protocolVersion: 1,
          clientInfo: { name: "ccpocket-bridge", version: "1" },
          clientCapabilities: {
            fs: { readTextFile: false, writeTextFile: false },
            terminal: false,
            elicitation: { form: {} },
          },
        },
      },
      { jsonrpc: "2.0", id: 2, method: "session/list", params: {} },
      { jsonrpc: "2.0", method: "session/cancel", params: { sessionId: "s" } },
    ]);
    transport.emit("message", { method: "session/update", params: { sessionId: "s" } });
    transport.emit("message", { id: "1", result: { wrongType: true } });
    transport.emit("message", { id: 2, result: { sessions: [] } });
    transport.emit("message", { id: 1, result: { protocolVersion: 1 } });
    expect(onNotification).toHaveBeenCalledWith("session/update", { sessionId: "s" });
    await expect(init).resolves.toEqual({ protocolVersion: 1 });
    await expect(list).resolves.toEqual({ sessions: [] });
  });

  it("allows delayed permission and form replies independently of outgoing ids", async () => {
    const transport = new MemoryTransport();
    const permission = vi.fn();
    const form = vi.fn();
    const rpc = new AcpRpcClient(transport, {
      requests: { "session/request_permission": permission, "elicitation/create": form },
    });
    const prompt = rpc.request("session/prompt", { sessionId: "s" }, 0);
    transport.emit("message", { id: 1, method: "session/request_permission", params: { options: [] } });
    transport.emit("message", { id: "q", method: "elicitation/create", params: { mode: "form" } });
    expect(permission).toHaveBeenCalledWith(1, { options: [] });
    expect(form).toHaveBeenCalledWith("q", { mode: "form" });
    expect(transport.written).toHaveLength(1);
    rpc.respond("q", { action: "decline" });
    rpc.respond(1, { outcome: { outcome: "cancelled" } });
    expect(transport.written.slice(1)).toEqual([
      { jsonrpc: "2.0", id: "q", result: { action: "decline" } },
      { jsonrpc: "2.0", id: 1, result: { outcome: { outcome: "cancelled" } } },
    ]);
    transport.emit("message", { id: 1, result: { stopReason: "end_turn" } });
    await expect(prompt).resolves.toEqual({ stopReason: "end_turn" });
  });

  it("rejects unregistered methods and never replies to notifications", () => {
    const transport = new MemoryTransport();
    new AcpRpcClient(transport, { requests: {} });
    transport.emit("message", { method: "fs/read_text_file" });
    transport.emit("message", { id: 0, method: "constructor" });
    expect(transport.written).toEqual([
      { jsonrpc: "2.0", id: 0, error: { code: -32601, message: "Method not found" } },
    ]);
  });

  it("isolates failed handlers and returns no private details in RPC errors", async () => {
    const transport = new MemoryTransport();
    const fail = () => { throw new Error("private"); };
    const rpc = new AcpRpcClient(transport, {
      onNotification: fail,
      requests: { sync: fail, async: async () => fail() },
    });
    const pending = rpc.request("session/prompt", {}, 0);
    transport.emit("message", { method: "session/update" });
    transport.emit("message", { id: "a", method: "sync" });
    transport.emit("message", { id: "b", method: "async" });
    transport.emit("message", { id: 1, result: { stopReason: "end_turn" } });
    await expect(pending).resolves.toEqual({ stopReason: "end_turn" });
    expect(transport.written.slice(1)).toEqual(["a", "b"].map((id) => ({
      jsonrpc: "2.0", id, error: { code: -32603, message: "Internal error" },
    })));
  });

  it("preserves the agent's JSON-RPC error code and message", async () => {
    const transport = new MemoryTransport();
    const rpc = new AcpRpcClient(transport);
    const result = rpc.request("session/load", { sessionId: "s" });
    transport.emit("message", { id: 1, error: { code: -32000, message: "Sign in" } });
    await expect(result).rejects.toBeInstanceOf(AcpError);
    await expect(result).rejects.toMatchObject({ code: -32000, message: "Sign in" });
  });

  it("expires only timed requests and ignores late replies", async () => {
    vi.useFakeTimers();
    const transport = new MemoryTransport();
    const rpc = new AcpRpcClient(transport);
    const first = rpc.request("session/list", {}, 25);
    const second = rpc.request("session/prompt", {}, 0);
    vi.advanceTimersByTime(25);
    await expect(first).rejects.toThrow("ACP agent did not answer session/list");
    expect(vi.getTimerCount()).toBe(0);
    transport.emit("message", { id: 1, result: { late: true } });
    transport.emit("message", { id: 2, result: { stopReason: "cancelled" } });
    await expect(second).resolves.toEqual({ stopReason: "cancelled" });
  });

  it("clears a request's timer even if the write throws synchronously", async () => {
    vi.useFakeTimers();
    const transport = new MemoryTransport();
    const rpc = new AcpRpcClient(transport);
    vi.spyOn(transport, "write").mockImplementationOnce(() => { throw new Error("pipe closed"); });
    await expect(rpc.request("initialize", {})).rejects.toThrow("pipe closed");
    expect(vi.getTimerCount()).toBe(0);
  });

  it("propagates a failed automatic reply to outstanding requests", async () => {
    const transport = new MemoryTransport();
    const rpc = new AcpRpcClient(transport);
    const pending = rpc.request("session/prompt", {}, 0);
    vi.spyOn(transport, "write").mockImplementationOnce(() => {
      throw new Error("reply failed");
    });
    transport.emit("message", { id: "unknown", method: "_extension" });
    await expect(pending).rejects.toThrow("reply failed");
  });

  it.each(["stop", "exit", "error"])("settles all outstanding calls on %s", async (event) => {
    vi.useFakeTimers();
    const transport = new MemoryTransport();
    const rpc = new AcpRpcClient(transport, { agentName: "Example" });
    const first = rpc.request("session/load", {});
    const second = rpc.request("session/prompt", {}, 0);
    if (event === "exit") transport.emit("exit", 1);
    else if (event === "error") transport.emit("error", new Error("unavailable"));
    else rpc.stop();
    const error = event === "error" ? "unavailable"
      : event === "exit" ? "Example exited" : "Example session stopped";
    await expect(first).rejects.toThrow(error);
    await expect(second).rejects.toThrow(error);
    await expect(rpc.request("session/list", {})).rejects.toThrow("Example is not running");
    expect(vi.getTimerCount()).toBe(0);
    rpc.stop();
    rpc.stop();
    expect(transport.stop).toHaveBeenCalledOnce();
    expect(transport.eventNames()).toHaveLength(0);
    expect(transport.written).toHaveLength(2);
  });
});
