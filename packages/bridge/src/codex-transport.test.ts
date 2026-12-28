import { createHash } from "node:crypto";
import { EventEmitter } from "node:events";
import {
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  statSync,
  writeFileSync,
} from "node:fs";
import type { IncomingMessage } from "node:http";
import type { AddressInfo } from "node:net";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { WebSocketServer } from "ws";

const { spawnMock, fakeChildren } = vi.hoisted(() => ({
  spawnMock: vi.fn(),
  fakeChildren: [] as FakeChildProcess[],
}));

class FakeReadable extends EventEmitter {
  setEncoding(_encoding: string): void {}
}

class FakeChildProcess extends EventEmitter {
  public stdout = new FakeReadable();
  public stderr = new FakeReadable();
  public killed = false;

  kill(_signal?: NodeJS.Signals): boolean {
    this.killed = true;
    this.emit("exit", 0);
    return true;
  }
}

vi.mock("node:child_process", () => ({
  spawn: spawnMock,
}));

import { codexAppServerTokenPath } from "./codex-app-server-config.js";
import {
  createCodexTransport,
  stopManagedCodexAppServers,
  type CodexTransport,
} from "./codex-transport.js";

const ENV_KEYS = [
  "HOME",
  "USERPROFILE",
  "BRIDGE_PORT",
  "BRIDGE_CODEX_APP_SERVER_MODE",
  "BRIDGE_CODEX_SHARED_APP_SERVER_URL",
  "BRIDGE_CODEX_APP_SERVER_PORT",
  "BRIDGE_CODEX_APP_SERVER_URL",
] as const;

/** A loopback WebSocket listener: whatever owns the app-server port. */
interface Listener {
  url: string;
  /** Upgrade requests received, in order. */
  requests: IncomingMessage[];
  messages: string[];
  close(): Promise<void>;
}

async function listen(): Promise<Listener> {
  const server = new WebSocketServer({ host: "127.0.0.1", port: 0 });
  await new Promise<void>((resolve) => server.once("listening", resolve));
  const listener: Listener = {
    url: `ws://127.0.0.1:${(server.address() as AddressInfo).port}`,
    requests: [],
    messages: [],
    close: () =>
      new Promise<void>((resolve) => {
        for (const client of server.clients) client.terminate();
        server.close(() => resolve());
      }),
  };
  server.on("connection", (socket, request) => {
    listener.requests.push(request);
    socket.on("message", (data) => listener.messages.push(data.toString()));
  });
  return listener;
}

const sleep = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));

/** What `codex app-server --listen ws://...` writes once its port is bound. */
function startupBanner(url: string): string {
  return `codex app-server (WebSockets)\n  listening on: ${url}\n  readyz: ${url.replace("ws:", "http:")}/readyz\n`;
}

function tokenDigestArg(call: unknown[]): string {
  const args = call[1] as string[];
  return args[args.indexOf("--ws-token-sha256") + 1];
}

const sha256 = (value: string) =>
  createHash("sha256").update(value).digest("hex");

describe("codex app-server transport", () => {
  const savedEnv = new Map<string, string | undefined>();
  const listeners: Listener[] = [];
  const transports: CodexTransport[] = [];
  let home = "";

  /** Listener the test controls; its URL becomes the managed app-server URL. */
  async function managedOn(): Promise<Listener> {
    const listener = await listen();
    listeners.push(listener);
    process.env.BRIDGE_CODEX_APP_SERVER_MODE = "managed";
    process.env.BRIDGE_CODEX_SHARED_APP_SERVER_URL = listener.url;
    return listener;
  }

  function startTransport(): { transport: CodexTransport; errors: Error[] } {
    const transport = createCodexTransport("/tmp/project", "linux");
    transports.push(transport);
    const errors: Error[] = [];
    transport.on("error", (error) => errors.push(error));
    transport.start("/tmp/project");
    return { transport, errors };
  }

  beforeEach(() => {
    for (const key of ENV_KEYS) {
      savedEnv.set(key, process.env[key]);
      delete process.env[key];
    }
    // The managed app-server stores its token under the home directory.
    home = mkdtempSync(join(tmpdir(), "codex-transport-home-"));
    process.env.HOME = home;
    process.env.USERPROFILE = home;
    spawnMock.mockReset();
    fakeChildren.length = 0;
    spawnMock.mockImplementation(() => {
      const child = new FakeChildProcess();
      fakeChildren.push(child);
      return child;
    });
    vi.spyOn(console, "log").mockImplementation(() => {});
    vi.spyOn(console, "error").mockImplementation(() => {});
  });

  afterEach(async () => {
    vi.useRealTimers();
    for (const transport of transports.splice(0)) transport.stop();
    stopManagedCodexAppServers();
    await Promise.all(listeners.splice(0).map((listener) => listener.close()));
    for (const [key, value] of savedEnv) {
      if (value === undefined) delete process.env[key];
      else process.env[key] = value;
    }
    rmSync(home, { recursive: true, force: true });
    vi.restoreAllMocks();
  });

  it("starts the managed app-server with WebSocket authentication", async () => {
    const listener = await managedOn();

    startTransport();

    expect(spawnMock).toHaveBeenCalledTimes(1);
    expect(spawnMock.mock.calls[0][1]).toEqual([
      "app-server",
      "--listen",
      listener.url,
      "--ws-auth",
      "capability-token",
      "--ws-token-sha256",
      expect.stringMatching(/^[0-9a-f]{64}$/),
    ]);
    // The token itself is not passed on the command line, only its digest.
    const token = readFileSync(
      codexAppServerTokenPath(listener.url),
      "utf8",
    ).trim();
    expect(token.length).toBeGreaterThanOrEqual(43);
    expect(spawnMock.mock.calls[0][1]).not.toContain(token);
    expect(tokenDigestArg(spawnMock.mock.calls[0])).toBe(sha256(token));
  });

  it("starts the managed app-server on Windows with the same authentication", async () => {
    const listener = await managedOn();

    const transport = createCodexTransport("C:\\project", "win32");
    transports.push(transport);

    const token = readFileSync(
      codexAppServerTokenPath(listener.url),
      "utf8",
    ).trim();
    expect(spawnMock.mock.calls[0][0]).toBe("cmd.exe");
    expect(spawnMock.mock.calls[0][1]).toEqual([
      "/d",
      "/s",
      "/c",
      `codex app-server --listen ${listener.url} --ws-auth capability-token --ws-token-sha256 ${sha256(token)}`,
    ]);
  });

  it.skipIf(process.platform === "win32")(
    "keeps the token file private, also when a readable one was left behind",
    async () => {
      const listener = await managedOn();
      const path = codexAppServerTokenPath(listener.url);
      mkdirSync(dirname(path), { recursive: true });
      writeFileSync(path, "stale\n", { mode: 0o644 });

      startTransport();

      expect(statSync(path).mode & 0o777).toBe(0o600);
      expect(readFileSync(path, "utf8")).not.toContain("stale");
    },
  );

  it("connects only once its app-server listens, and presents the token", async () => {
    const listener = await managedOn();

    const { transport, errors } = startTransport();
    transport.write({ id: 1, method: "initialize" });

    // The process was started but has not reported that it listens: what
    // answers on the port now is not known to be the Bridge's app-server.
    expect(transport.isRunning).toBe(true);
    await sleep(300);
    expect(listener.requests).toHaveLength(0);

    fakeChildren[0].stderr.emit("data", startupBanner(listener.url));

    await vi.waitFor(() =>
      expect(listener.messages).toEqual(['{"id":1,"method":"initialize"}']),
    );
    const token = readFileSync(
      codexAppServerTokenPath(listener.url),
      "utf8",
    ).trim();
    expect(listener.requests).toHaveLength(1);
    expect(listener.requests[0].headers.authorization).toBe(`Bearer ${token}`);
    expect(errors).toEqual([]);
  });

  it("recognizes the start-up line when it arrives in pieces or with colors", async () => {
    const listener = await managedOn();

    startTransport();
    fakeChildren[0].stderr.emit("data", "  \u001b[2mlistening on:\u001b[0m ");
    await sleep(50);
    expect(listener.requests).toHaveLength(0);
    fakeChildren[0].stderr.emit("data", `\u001b[32m${listener.url}\u001b[0m\n`);

    await vi.waitFor(() => expect(listener.requests).toHaveLength(1));
  });

  it("does not take other output that mentions listening for the start-up line", async () => {
    const listener = await managedOn();

    startTransport();
    fakeChildren[0].stderr.emit(
      "data",
      `ERROR codex_app_server: /tmp/listening on: ${listener.url} is not trusted\n`,
    );

    await sleep(300);
    expect(listener.requests).toHaveLength(0);
  });

  it("does not connect to another listener when its app-server fails to start", async () => {
    // Something else already listens on the managed port.
    const squatter = await managedOn();

    const { transport, errors } = startTransport();
    transport.write({ id: 1, method: "initialize" });
    fakeChildren[0].stderr.emit(
      "data",
      "Error: Address already in use (os error 48)\n",
    );
    fakeChildren[0].emit("exit", 1);

    await sleep(300);
    expect(squatter.requests).toHaveLength(0);
    expect(squatter.messages).toEqual([]);
    expect(errors).toHaveLength(1);
    expect(errors[0].message).toContain("exited before listening");
    expect(transport.isRunning).toBe(false);
  });

  it("does not connect once its app-server is gone", async () => {
    const listener = await managedOn();
    const transport = createCodexTransport("/tmp/project", "linux");
    transports.push(transport);
    const errors: Error[] = [];
    transport.on("error", (error) => errors.push(error));
    fakeChildren[0].stderr.emit("data", startupBanner(listener.url));
    // The process exits; from here on the port may belong to anyone.
    fakeChildren[0].emit("exit", 1);

    transport.start("/tmp/project");

    await sleep(300);
    expect(listener.requests).toHaveLength(0);
    expect(errors).toHaveLength(1);
    expect(errors[0].message).toBe("managed codex app-server exited");
  });

  it("reports an app-server that does not start listening in time", async () => {
    const listener = await managedOn();
    vi.useFakeTimers({ toFake: ["setTimeout", "clearTimeout"] });

    const { transport, errors } = startTransport();
    await vi.advanceTimersByTimeAsync(4999);
    expect(errors).toEqual([]);
    await vi.advanceTimersByTimeAsync(1);

    expect(errors).toHaveLength(1);
    expect(errors[0].message).toContain("did not start listening");
    expect(transport.isRunning).toBe(false);
    // A start-up line after the deadline does not revive the session.
    fakeChildren[0].stderr.emit("data", startupBanner(listener.url));
    vi.useRealTimers();
    await sleep(300);
    expect(listener.requests).toHaveLength(0);
  });

  it("does not start a managed app-server on a non-loopback or non-bare ws URL", async () => {
    for (const badUrl of [
      "ws://0.0.0.0:18767",
      "https://127.0.0.1:18767",
      "ws://127.0.0.1:18767/extra?a=1&calc",
      "ws://127.0.0.1",
    ]) {
      stopManagedCodexAppServers();
      process.env.BRIDGE_CODEX_APP_SERVER_MODE = "managed";
      process.env.BRIDGE_CODEX_SHARED_APP_SERVER_URL = badUrl;

      const { errors } = startTransport();

      await vi.waitFor(() => expect(errors).toHaveLength(1));
      expect(errors[0].message).toContain("must listen on a loopback address");
    }
    expect(spawnMock).not.toHaveBeenCalled();
  });

  it("passes a spawn failure on to the waiting session", async () => {
    await managedOn();

    const { errors } = startTransport();
    const failure = Object.assign(new Error("spawn codex ENOENT"), {
      code: "ENOENT",
    });
    fakeChildren[0].emit("error", failure);

    await vi.waitFor(() => expect(errors).toEqual([failure]));
  });

  it("gives every started app-server process a token of its own", async () => {
    const listener = await managedOn();

    startTransport();
    const firstToken = readFileSync(
      codexAppServerTokenPath(listener.url),
      "utf8",
    ).trim();
    fakeChildren[0].emit("exit", 1);
    const { transport } = startTransport();

    expect(spawnMock).toHaveBeenCalledTimes(2);
    const secondToken = readFileSync(
      codexAppServerTokenPath(listener.url),
      "utf8",
    ).trim();
    expect(secondToken).not.toBe(firstToken);
    expect(tokenDigestArg(spawnMock.mock.calls[1])).toBe(sha256(secondToken));

    // The new session uses the new process's token, not the first one.
    transport.write({ id: 1, method: "initialize" });
    fakeChildren[1].stderr.emit("data", startupBanner(listener.url));
    await vi.waitFor(() => expect(listener.requests).toHaveLength(1));
    expect(listener.requests[0].headers.authorization).toBe(
      `Bearer ${secondToken}`,
    );
  });

  it("shares one running app-server between sessions", async () => {
    const listener = await managedOn();

    startTransport();
    fakeChildren[0].stderr.emit("data", startupBanner(listener.url));
    startTransport();

    await vi.waitFor(() => expect(listener.requests).toHaveLength(2));
    expect(spawnMock).toHaveBeenCalledTimes(1);
    expect(listener.requests[1].headers.authorization).toBe(
      listener.requests[0].headers.authorization,
    );
  });

  it("connects to an external app-server right away, without a token", async () => {
    const listener = await listen();
    listeners.push(listener);
    process.env.BRIDGE_CODEX_APP_SERVER_MODE = "external";
    process.env.BRIDGE_CODEX_SHARED_APP_SERVER_URL = listener.url;

    const { transport } = startTransport();
    transport.write({ id: 1, method: "initialize" });

    await vi.waitFor(() =>
      expect(listener.messages).toEqual(['{"id":1,"method":"initialize"}']),
    );
    expect(spawnMock).not.toHaveBeenCalled();
    expect(listener.requests[0].headers.authorization).toBeUndefined();
  });
});
