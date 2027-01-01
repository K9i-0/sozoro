import { mkdtemp, rm } from "node:fs/promises";
import { createServer } from "node:http";
import { connect, type AddressInfo, type Socket } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, describe, expect, it, vi } from "vitest";
import WebSocket from "ws";
import {
  ChallengeAuthenticator,
  challengeProof,
  WS_PURPOSE,
} from "./challenge-auth.js";
import { BridgeWebSocketServer } from "./websocket.js";

const API_KEY = "fixture-api-key";
const UNAUTHORIZED = 4001;

function upgradeRequest(
  target: string,
  host = "127.0.0.1",
  extraHeaders = "",
): string {
  return (
    `GET ${target} HTTP/1.1\r\n` +
    `Host: ${host}\r\n` +
    "Upgrade: websocket\r\n" +
    "Connection: Upgrade\r\n" +
    "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n" +
    "Sec-WebSocket-Version: 13\r\n" +
    extraHeaders +
    "\r\n"
  );
}

const frame = (hex: string) => Buffer.from(hex.replace(/\s+/g, ""), "hex");
/** Masked close frame with code 4001, as a well-behaved client answers. */
const CLOSE_REPLY = frame("88 82 00 00 00 00 0f a1");
/** A text frame without the mask bit: a protocol error when sent by a client. */
const UNMASKED_TEXT = frame("81 00");

/** A client that speaks raw bytes, so it can break the protocol. */
class RawPeer {
  readonly socket: Socket;
  private received = Buffer.alloc(0);
  /** Resolves once the Bridge has closed the connection. */
  readonly closed: Promise<void>;

  constructor(port: number, firstWrite: string | Buffer) {
    this.socket = connect({ host: "127.0.0.1", port });
    this.socket.on("data", (chunk: Buffer) => {
      this.received = Buffer.concat([this.received, chunk]);
    });
    this.socket.on("error", () => {});
    this.closed = new Promise((resolve) =>
      this.socket.once("close", () => resolve()),
    );
    this.socket.once("connect", () => this.socket.write(firstWrite));
  }

  get status(): string {
    return this.received.toString("latin1").split("\r\n")[0];
  }

  /** The HTTP response to the upgrade request, without the frames after it. */
  get response(): string {
    const end = this.received.indexOf("\r\n\r\n");
    return end === -1 ? "" : this.received.subarray(0, end).toString("latin1");
  }

  /** Bytes the Bridge sent after the HTTP response. */
  get frames(): Buffer {
    const end = this.received.indexOf("\r\n\r\n");
    return end === -1 ? Buffer.alloc(0) : this.received.subarray(end + 4);
  }

  /** Status code of the close frame, if that is what the Bridge sent first. */
  get closeCode(): number | null {
    const frames = this.frames;
    return frames.length >= 4 && frames[0] === 0x88
      ? frames.readUInt16BE(2)
      : null;
  }

  /** Whether the Bridge sent a text frame first: the client was let in. */
  get accepted(): boolean {
    return this.frames.length > 0 && this.frames[0] === 0x81;
  }
}

function within(promise: Promise<void>, ms: number, what: string) {
  return Promise.race([
    promise,
    new Promise<void>((_, reject) =>
      setTimeout(() => reject(new Error(`timed out waiting for ${what}`)), ms),
    ),
  ]);
}

interface PoliteResult {
  closeCode?: number;
  reason?: string;
  firstMessageType?: string;
}

/** Connect like the app does and report how the Bridge treated the client. */
function politeClient(port: number, target: string): Promise<PoliteResult> {
  return new Promise((resolve, reject) => {
    const ws = new WebSocket(`ws://127.0.0.1:${port}${target}`);
    const result: PoliteResult = {};
    ws.on("message", (data) => {
      result.firstMessageType ??= (
        JSON.parse(data.toString()) as { type: string }
      ).type;
      ws.close();
    });
    ws.on("close", (code, reason) => {
      resolve({ ...result, closeCode: code, reason: reason.toString() });
    });
    ws.on("error", reject);
  });
}

describe("BridgeWebSocketServer API key check", () => {
  const cleanups: Array<() => Promise<void> | void> = [];
  const peers: RawPeer[] = [];
  /** Server side of every socket the Bridge currently holds. */
  let serverSockets: () => WebSocket[] = () => [];
  /** What `/health` reports as connected clients. */
  let clientCount: () => number = () => 0;

  afterEach(async () => {
    for (const peer of peers.splice(0)) peer.socket.destroy();
    for (const cleanup of cleanups.splice(0).reverse()) await cleanup();
    vi.restoreAllMocks();
  });

  async function startBridge(
    options: {
      apiKey?: string;
      challenges?: ChallengeAuthenticator;
      rejectedClientLingerMs?: number;
    } = {
      apiKey: API_KEY,
    },
  ): Promise<number> {
    const allowedDir = await mkdtemp(join(tmpdir(), "sozoro-ws-auth-"));
    const httpServer = createServer();
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      allowedDirs: [allowedDir],
      ...options,
    });
    // Exercise the real connection handling without starting background
    // agent processes.
    vi.spyOn(bridge as any, "refreshConnectionMetadata").mockImplementation(
      () => {},
    );
    await new Promise<void>((resolve) =>
      httpServer.listen(0, "127.0.0.1", resolve),
    );
    serverSockets = () => [
      ...(bridge as any).wss.clients,
      ...(bridge as any).unauthorizedWss.clients,
    ];
    clientCount = () => bridge.clientCount;
    cleanups.push(async () => {
      for (const socket of serverSockets()) socket.terminate();
      bridge.close();
      httpServer.close();
      await rm(allowedDir, { recursive: true, force: true });
    });
    return (httpServer.address() as AddressInfo).port;
  }

  function peer(port: number, firstWrite: string | Buffer): RawPeer {
    const created = new RawPeer(port, firstWrite);
    peers.push(created);
    return created;
  }

  async function expectRejected(created: RawPeer): Promise<void> {
    await vi.waitFor(() => expect(created.closeCode).toBe(UNAUTHORIZED), {
      timeout: 3000,
    });
    expect(created.status).toBe("HTTP/1.1 101 Switching Protocols");
  }

  async function expectStillServing(port: number): Promise<void> {
    expect(await politeClient(port, "/?token=wrong")).toMatchObject({
      closeCode: UNAUTHORIZED,
      reason: "Unauthorized",
    });
    expect(await politeClient(port, `/?token=${API_KEY}`)).toMatchObject({
      firstMessageType: "session_list",
    });
  }

  it("closes a client without the right key with 4001 and lets the right key in", async () => {
    const port = await startBridge();

    for (const target of ["", "/", "/?token=", "/?token=wrong", "/?other=1"]) {
      const rejected = await politeClient(port, target);
      expect(rejected, target).toEqual({
        closeCode: UNAUTHORIZED,
        reason: "Unauthorized",
      });
    }
    expect(await politeClient(port, `/?token=${API_KEY}`)).toMatchObject({
      firstMessageType: "session_list",
    });
    expect(await politeClient(port, `?token=${API_KEY}`)).toMatchObject({
      firstMessageType: "session_list",
    });
  });

  it("lets a client in that proves it has the key, once per challenge", async () => {
    const challenges = new ChallengeAuthenticator(API_KEY);
    const port = await startBridge({ apiKey: API_KEY, challenges });
    const nonce = challenges.issue();
    const answer = (key: string) =>
      `/?auth_nonce=${nonce}&auth_proof=${challengeProof(key, WS_PURPOSE, nonce)}`;

    expect(await politeClient(port, answer("wrong"))).toMatchObject({
      closeCode: UNAUTHORIZED,
    });
    expect(await politeClient(port, answer(API_KEY))).toMatchObject({
      firstMessageType: "session_list",
    });
    // Not 4001: the key is right, so the app must just try again.
    expect(await politeClient(port, answer(API_KEY))).toEqual({
      closeCode: 4002,
      reason: "Challenge expired",
    });
    await expectStillServing(port);
  });

  it("rejects an upgrade whose request target cannot be parsed", async () => {
    const port = await startBridge();

    for (const target of [
      "//",
      `//?token=${API_KEY}`,
      `/\\?token=${API_KEY}`,
      `//x:99999/?token=${API_KEY}`,
    ]) {
      const rejected = peer(port, upgradeRequest(target));
      await expectRejected(rejected);
      rejected.socket.write(CLOSE_REPLY);
      await within(rejected.closed, 3000, `the Bridge to close ${target}`);
    }
    await expectStillServing(port);
  });

  it("does not read the token through the Host header", async () => {
    const port = await startBridge();

    for (const host of ["a b", "[", "[::1", "x:99999"]) {
      const rejected = peer(port, upgradeRequest("/?token=wrong", host));
      await expectRejected(rejected);

      const accepted = peer(port, upgradeRequest(`/?token=${API_KEY}`, host));
      await vi.waitFor(() => expect(accepted.accepted, host).toBe(true), {
        timeout: 3000,
      });
    }
    await expectStillServing(port);
  });

  it("survives a protocol error from a rejected client", async () => {
    const port = await startBridge();
    const violations: Array<[string, Buffer]> = [
      ["unmasked frame", UNMASKED_TEXT],
      ["reserved opcode", frame("83 80 00 00 00 00")],
      [
        "header declaring a 200 MiB frame",
        frame("82 ff 00 00 00 00 0c 80 00 00 00 00 00 00"),
      ],
    ];

    for (const [label, bytes] of violations) {
      const rejected = peer(port, upgradeRequest("/?token=wrong"));
      await expectRejected(rejected);
      // An 'error' event without a listener is an uncaught exception.
      expect(serverSockets().length).toBeGreaterThan(0);
      for (const socket of serverSockets()) {
        expect(socket.listenerCount("error")).toBeGreaterThan(0);
      }
      rejected.socket.write(bytes);
      await within(rejected.closed, 3000, `the Bridge to drop: ${label}`);
    }
    // No timing needed: the violation arrives together with the handshake.
    const sameWrite = peer(
      port,
      Buffer.concat([
        Buffer.from(upgradeRequest("/?token=wrong")),
        UNMASKED_TEXT,
      ]),
    );
    await within(sameWrite.closed, 3000, "the Bridge to drop: same write");
    expect(sameWrite.closeCode).toBe(UNAUTHORIZED);

    await expectStillServing(port);
  });

  it("drops a rejected client that does not answer the close frame", async () => {
    const port = await startBridge({
      apiKey: API_KEY,
      rejectedClientLingerMs: 100,
    });

    const silent = peer(port, upgradeRequest("/?token=wrong"));
    await expectRejected(silent);
    await within(silent.closed, 3000, "the Bridge to drop a silent client");
    await expectStillServing(port);
  });

  it("reads nothing larger than a control frame from a rejected client", async () => {
    const port = await startBridge({
      apiKey: API_KEY,
      // Long enough that only what the client sends can end the connection.
      rejectedClientLingerMs: 60_000,
    });
    const tooLarge: Array<[string, Buffer]> = [
      // Masked text frame with a 126-byte payload: one byte over the limit.
      [
        "126-byte message",
        Buffer.concat([frame("81 fe 00 7e 00 00 00 00"), Buffer.alloc(126, 0x61)]),
      ],
      // Only the header of a masked 8 MiB binary frame.
      ["8 MiB frame", frame("82 ff 00 00 00 00 00 80 00 00 00 00 00 00")],
    ];

    for (const [label, bytes] of tooLarge) {
      const rejected = peer(port, upgradeRequest("/?token=wrong"));
      await expectRejected(rejected);
      rejected.socket.write(bytes);
      await within(rejected.closed, 3000, `the Bridge to drop: ${label}`);
    }
    await expectStillServing(port);
  });

  it("offers compression to authenticated clients only", async () => {
    const port = await startBridge({
      apiKey: API_KEY,
      rejectedClientLingerMs: 60_000,
    });
    const offer = "Sec-WebSocket-Extensions: permessage-deflate\r\n";

    const rejected = peer(
      port,
      upgradeRequest("/?token=wrong", "127.0.0.1", offer),
    );
    await expectRejected(rejected);
    expect(rejected.response).not.toMatch(/sec-websocket-extensions/i);
    // A compressed frame is a protocol error where none was negotiated.
    rejected.socket.write(frame("c1 80 00 00 00 00"));
    await within(rejected.closed, 3000, "the Bridge to drop a compressed frame");

    const authenticated = peer(
      port,
      upgradeRequest(`/?token=${API_KEY}`, "127.0.0.1", offer),
    );
    await vi.waitFor(() => expect(authenticated.frames.length).toBeGreaterThan(0), {
      timeout: 3000,
    });
    expect(authenticated.response).toMatch(
      /sec-websocket-extensions: permessage-deflate/i,
    );
  });

  it("does not count a rejected client as connected", async () => {
    const port = await startBridge({
      apiKey: API_KEY,
      rejectedClientLingerMs: 60_000,
    });

    const rejected = peer(port, upgradeRequest("/?token=wrong"));
    await expectRejected(rejected);
    expect(serverSockets()).toHaveLength(1);
    expect(clientCount()).toBe(0);

    const authenticated = peer(port, upgradeRequest(`/?token=${API_KEY}`));
    await vi.waitFor(() => expect(authenticated.accepted).toBe(true), {
      timeout: 3000,
    });
    expect(clientCount()).toBe(1);
  });

  it("only logs a protocol error from an authenticated client", async () => {
    const logged = vi.spyOn(console, "error").mockImplementation(() => {});
    const port = await startBridge();

    const authenticated = peer(port, upgradeRequest(`/?token=${API_KEY}`));
    await vi.waitFor(() => expect(authenticated.accepted).toBe(true), {
      timeout: 3000,
    });
    authenticated.socket.write(UNMASKED_TEXT);
    await within(authenticated.closed, 3000, "the Bridge to close the client");

    expect(logged).toHaveBeenCalledWith(
      "[ws] Client error:",
      expect.stringContaining("MASK must be set"),
    );
    await expectStillServing(port);
  });

  it("accepts any request target when no API key is configured", async () => {
    const port = await startBridge({});

    const open = peer(port, upgradeRequest("//"));
    await vi.waitFor(() => expect(open.accepted).toBe(true), { timeout: 3000 });
    expect(await politeClient(port, "/")).toMatchObject({
      firstMessageType: "session_list",
    });
  });
});
