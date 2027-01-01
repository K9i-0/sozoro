import {
  createDecipheriv,
  createPublicKey,
  diffieHellman,
  generateKeyPairSync,
  randomBytes,
} from "node:crypto";
import { readFileSync } from "node:fs";
import { createServer, type Server } from "node:http";
import type { AddressInfo } from "node:net";
import { afterEach, describe, expect, it } from "vitest";
import {
  cleanDeviceName,
  codeBoxKey,
  codeCommitment,
  pairingCode,
  PairingError,
  PairingManager,
  REQUEST_TTL_MS,
  sealBox,
  ticketBoxKey,
  ticketId,
  ticketProof,
  TICKET_TTL_MS,
} from "./pairing.js";
import { handlePairingRequest } from "./pairing-http.js";

const raw = (text: string) => Buffer.from(text, "base64url");
const KEY = "fixture-long-term-key";

function device() {
  const { publicKey, privateKey } = generateKeyPairSync("x25519");
  const clientKey = raw(publicKey.export({ format: "jwk" }).x!);
  return {
    clientKey,
    agree: (bridgeKey: string) =>
      diffieHellman({
        privateKey,
        publicKey: createPublicKey({
          key: { kty: "OKP", crv: "X25519", x: bridgeKey },
          format: "jwk",
        }),
      }),
  };
}

function openBox(key: Buffer, box: string): { apiKey: string } {
  const data = raw(box);
  const decipher = createDecipheriv("aes-256-gcm", key, data.subarray(0, 12));
  decipher.setAAD(Buffer.from("sozoro-pair/1 box"));
  decipher.setAuthTag(data.subarray(-16));
  return JSON.parse(
    Buffer.concat([
      decipher.update(data.subarray(12, -16)),
      decipher.final(),
    ]).toString(),
  );
}

function errorCode(run: () => unknown): string {
  try {
    run();
  } catch (err) {
    if (err instanceof PairingError) return err.code;
    throw err;
  }
  return "none";
}

function setup() {
  let now = 1_000_000;
  const logs: string[] = [];
  const manager = new PairingManager(KEY, () => now, (m) => logs.push(m));
  /** A device up to the point where it shows its code. */
  function waiting(name = "Phone", peer = device()) {
    const clientNonce = randomBytes(32);
    const start = manager.request(
      { clientKey: peer.clientKey.toString("base64url"), deviceName: name },
      "192.168.1.5",
    );
    const { bridgeNonce } = manager.confirm({
      id: start.id,
      clientNonce: clientNonce.toString("base64url"),
    });
    const bridgeKey = raw(start.bridgeKey);
    return {
      ...start,
      clientNonce,
      bridgeNonce,
      commitment: start.commitment,
      bridgeKeyRaw: bridgeKey,
      code: pairingCode(peer.clientKey, bridgeKey, clientNonce, raw(bridgeNonce)),
      open: (box: string) =>
        openBox(
          codeBoxKey(
            peer.agree(start.bridgeKey),
            peer.clientKey,
            bridgeKey,
            clientNonce,
            raw(bridgeNonce),
          ),
          box,
        ),
      peer,
    };
  }
  return { manager, logs, waiting, advance: (ms: number) => (now += ms) };
}

describe("pairing vectors", () => {
  it("match the values the app is tested with", () => {
    const v = JSON.parse(
      readFileSync(new URL("./pairing-vectors.json", import.meta.url), "utf8"),
    );
    const [client, bridge, secret, shared, cn, bn] = [
      v.clientKey, v.bridgeKey, v.ticketSecret, v.shared, v.clientNonce, v.bridgeNonce,
    ].map(raw);
    expect(ticketId(secret)).toBe(v.ticketId);
    expect(ticketProof(secret, client).toString("base64url")).toBe(v.ticketProof);
    expect(openBox(ticketBoxKey(shared, secret, client, bridge), v.ticketBox)).toEqual({ apiKey: v.apiKey });
    expect(codeCommitment(client, bridge, bn).toString("base64url")).toBe(v.commitment);
    expect(pairingCode(client, bridge, cn, bn)).toBe(v.code);
    expect(openBox(codeBoxKey(shared, client, bridge, cn, bn), v.codeBox)).toEqual({ apiKey: v.apiKey });
  });
});

describe("tickets", () => {
  function redeem(manager: PairingManager, secret: string, peer = device()) {
    const body = {
      ticket: ticketId(raw(secret)),
      clientKey: peer.clientKey.toString("base64url"),
      proof: ticketProof(raw(secret), peer.clientKey).toString("base64url"),
    };
    return { body, answer: () => manager.redeem(body), peer };
  }

  it("hands the key to the holder of the secret, encrypted", () => {
    const { manager } = setup();
    const ticket = manager.createTicket();
    const { answer, peer } = redeem(manager, ticket.secret);
    const result = answer();
    expect(JSON.stringify(result)).not.toContain(KEY);
    const key = ticketBoxKey(
      peer.agree(result.bridgeKey),
      raw(ticket.secret),
      peer.clientKey,
      raw(result.bridgeKey),
    );
    expect(openBox(key, result.box)).toEqual({ apiKey: KEY });
    expect(manager.ticketStatus(ticket.id)).toBe("redeemed");
  });

  it("works for one device, which may repeat a lost answer", () => {
    const { manager } = setup();
    const ticket = manager.createTicket();
    const first = redeem(manager, ticket.secret);
    expect(first.answer()).toEqual(first.answer());
    expect(errorCode(redeem(manager, ticket.secret).answer)).toBe("ticket_invalid");
  });

  it("is not used up by a wrong proof", () => {
    const { manager } = setup();
    const ticket = manager.createTicket();
    const { body, answer } = redeem(manager, ticket.secret);
    expect(
      errorCode(() =>
        manager.redeem({ ...body, proof: randomBytes(32).toString("base64url") }),
      ),
    ).toBe("ticket_invalid");
    expect(manager.ticketStatus(ticket.id)).toBe("active");
    expect(answer().box).toBeTruthy();
  });

  it("expires", () => {
    const { manager, advance } = setup();
    const ticket = manager.createTicket();
    advance(TICKET_TTL_MS);
    expect(manager.ticketStatus(ticket.id)).toBe("unknown");
    expect(errorCode(redeem(manager, ticket.secret).answer)).toBe("ticket_invalid");
  });

  it("refuses a public key that would make the shared secret predictable", () => {
    const { manager } = setup();
    const secret = raw(manager.createTicket().secret);
    const clientKey = Buffer.alloc(32);
    expect(
      errorCode(() =>
        manager.redeem({
          ticket: ticketId(secret),
          clientKey: clientKey.toString("base64url"),
          proof: ticketProof(secret, clientKey).toString("base64url"),
        }),
      ),
    ).toBe("bad_request");
  });
});

describe("code requests", () => {
  it("release the key only after the code was typed", () => {
    const { manager, waiting, logs } = setup();
    const phone = waiting("My\u001b[31m phone\n");
    expect(
      codeCommitment(
        phone.peer.clientKey,
        phone.bridgeKeyRaw,
        raw(phone.bridgeNonce),
      ).toString("base64url"),
    ).toBe(phone.commitment);
    expect(manager.result({ id: phone.id })).toEqual({ status: "pending" });
    expect(JSON.stringify(manager.pending())).not.toContain(phone.code);
    expect(logs.join()).not.toContain(phone.code);
    expect(logs.join()).not.toContain("\u001b");

    expect(manager.approve(phone.code)?.id).toBe(phone.id);
    const result = manager.result({ id: phone.id });
    expect(result.status === "approved" && phone.open(result.box)).toEqual({
      apiKey: KEY,
    });
    expect(manager.pending()).toEqual([]);
    expect(manager.approve(phone.code)).toBeNull();
  });

  it("are dropped after five wrong codes", () => {
    const { manager, waiting } = setup();
    const phone = waiting();
    const wrong = phone.code === "000000" ? "000001" : "000000";
    for (let i = 0; i < 4; i += 1) expect(manager.approve(wrong)).toBeNull();
    expect(manager.pending()).toHaveLength(1);
    manager.approve(wrong);
    expect(manager.approve(phone.code)).toBeNull();
    expect(manager.result({ id: phone.id })).toEqual({ status: "rejected" });
  });

  it("accept one client nonce", () => {
    const { manager, waiting } = setup();
    const phone = waiting();
    const confirm = (nonce: Buffer) => () =>
      manager.confirm({ id: phone.id, clientNonce: nonce.toString("base64url") });
    expect(errorCode(confirm(phone.clientNonce))).toBe("none");
    expect(errorCode(confirm(randomBytes(32)))).toBe("request_invalid");
  });

  it("are not listed before both nonces are known", () => {
    const { manager } = setup();
    manager.request({ clientKey: device().clientKey.toString("base64url") }, "a");
    expect(manager.pending()).toEqual([]);
  });

  it("are limited in rate and expire", () => {
    const { manager, waiting, advance } = setup();
    for (let i = 0; i < 10; i += 1) waiting();
    expect(errorCode(waiting)).toBe("too_many_requests");
    expect(manager.pending().length).toBeLessThanOrEqual(8);
    advance(60_000);
    const phone = waiting();
    advance(REQUEST_TTL_MS);
    expect(manager.pending()).toEqual([]);
    expect(errorCode(() => manager.result({ id: phone.id }))).toBe("request_invalid");
  });

  it("can be refused", () => {
    const { manager, waiting } = setup();
    const phone = waiting();
    expect(manager.reject(phone.id)).toBe(true);
    expect(manager.result({ id: phone.id })).toEqual({ status: "rejected" });
  });
});

describe("cleanDeviceName", () => {
  it("keeps one short line without control or direction characters", () => {
    expect(cleanDeviceName("a\u202eb\u0007c\n")).toBe("a b c");
    expect(cleanDeviceName("x".repeat(100))).toHaveLength(40);
    expect(cleanDeviceName(5)).toBe("");
  });
});

describe("handlePairingRequest", () => {
  let server: Server | undefined;
  afterEach(() => void server?.close());

  async function start(manager: PairingManager | null) {
    server = createServer((req, res) => {
      if (handlePairingRequest(req, res, manager)) return;
      res.writeHead(404).end();
    });
    await new Promise<void>((done) => server!.listen(0, "127.0.0.1", done));
    const { port } = server.address() as AddressInfo;
    return (path: string, body: string, headers: Record<string, string> = {}) =>
      fetch(`http://127.0.0.1:${port}${path}`, { method: "POST", body, headers });
  }

  it("answers errors without details and never caches", async () => {
    const post = await start(setup().manager);
    const response = await post("/pair/redeem", "{");
    expect(response.status).toBe(400);
    expect(response.headers.get("cache-control")).toBe("no-store");
    expect((await post("/pair/result", '{"id":"x"}')).status).toBe(410);
    expect((await post("/pair/other", "{}")).status).toBe(404);
    expect((await post("/pair/request", `"${"x".repeat(5000)}"`)).status).toBe(400);
  });

  it("refuses web pages and Bridges without a key", async () => {
    let post = await start(setup().manager);
    const page = await post("/pair/request", "{}", { Origin: "https://evil.example" });
    expect(page.status).toBe(403);
    expect(page.headers.get("access-control-allow-origin")).toBeNull();
    server!.close();
    post = await start(null);
    expect((await post("/pair/request", "{}")).status).toBe(409);
  });
});

it("sealBox uses a fresh nonce each time", () => {
  const key = randomBytes(32);
  expect(sealBox(key, "x")).not.toBe(sealBox(key, "x"));
});
