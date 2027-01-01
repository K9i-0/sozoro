import {
  createCipheriv,
  createHash,
  createHmac,
  createPublicKey,
  diffieHellman,
  generateKeyPairSync,
  hkdfSync,
  randomBytes,
  timingSafeEqual,
} from "node:crypto";

/**
 * Hands the API key to a new device over a connection anyone may read or
 * change. Two ways, both ending in an ephemeral X25519 key agreement and an
 * AES-256-GCM box that holds the key:
 *
 * - Ticket: a one-time 128-bit secret the app read from a QR code with its own
 *   scanner authenticates the exchange. Nothing else to do.
 * - Code: without a secret (a link, a typed address), both sides derive a
 *   6-digit code from the exchange. The person at the Bridge types the code
 *   the device shows, which fails if anyone sits in between.
 *
 * Every primitive comes from node:crypto; nothing here implements one.
 * The Dart side is apps/mobile/lib/services/pairing/pairing_crypto.dart; both
 * are checked against the same vectors. See docs/design/secure-pairing.md.
 */
export const PAIRING_VERSION = 1;
const LABEL = "sozoro-pair/1";

export const TICKET_TTL_MS = 10 * 60_000;
export const REQUEST_TTL_MS = 5 * 60_000;
const MAX_TICKETS = 16;
const MAX_REQUESTS = 8;
/** Wrong codes typed while a request waits before it is dropped. */
const MAX_CODE_FAILURES = 5;
/**
 * New code requests accepted per minute, from everyone together. Somebody in
 * between could otherwise repeat requests until one happens to have the code
 * the real device shows.
 */
const MAX_REQUESTS_PER_MINUTE = 10;

const PUBLIC_KEY_BYTES = 32;
const NONCE_BYTES = 32;
const TICKET_BYTES = 16;

export interface PairingTicket {
  /** Public name of the ticket; does not reveal [secret]. */
  id: string;
  /** Goes into the QR code only. */
  secret: string;
  expiresAt: number;
}

export interface PendingPairing {
  id: string;
  deviceName: string;
  address: string;
  createdAt: number;
  expiresAt: number;
}

export type PairingErrorCode =
  | "bad_request"
  | "ticket_invalid"
  | "request_invalid"
  | "too_many_requests";

export class PairingError extends Error {
  constructor(readonly code: PairingErrorCode) {
    super(code);
  }
}

function sha256(...parts: (string | Buffer)[]): Buffer {
  const hash = createHash("sha256");
  for (const part of parts) hash.update(part);
  return hash.digest();
}

function derive(ikm: Buffer, salt: Buffer, info: string, length: number): Buffer {
  return Buffer.from(hkdfSync("sha256", ikm, salt, `${LABEL} ${info}`, length));
}

const NO_SALT = Buffer.alloc(0);

export function ticketId(secret: Buffer): string {
  return derive(secret, NO_SALT, "ticket-id", 16).toString("base64url");
}

export function ticketProof(secret: Buffer, clientKey: Buffer): Buffer {
  return createHmac("sha256", derive(secret, NO_SALT, "ticket-proof", 32))
    .update(clientKey)
    .digest();
}

export function ticketBoxKey(
  shared: Buffer,
  secret: Buffer,
  clientKey: Buffer,
  bridgeKey: Buffer,
): Buffer {
  return derive(
    Buffer.concat([shared, secret]),
    sha256(clientKey, bridgeKey),
    "ticket-box",
    32,
  );
}

/** Sent before the client reveals its nonce, so neither side can pick a code. */
export function codeCommitment(
  clientKey: Buffer,
  bridgeKey: Buffer,
  bridgeNonce: Buffer,
): Buffer {
  return sha256(`${LABEL} commit`, clientKey, bridgeKey, bridgeNonce);
}

export function pairingCode(
  clientKey: Buffer,
  bridgeKey: Buffer,
  clientNonce: Buffer,
  bridgeNonce: Buffer,
): string {
  const digest = sha256(
    `${LABEL} code`,
    clientKey,
    bridgeKey,
    clientNonce,
    bridgeNonce,
  );
  return String(digest.readUInt32BE(0) % 1_000_000).padStart(6, "0");
}

export function codeBoxKey(
  shared: Buffer,
  clientKey: Buffer,
  bridgeKey: Buffer,
  clientNonce: Buffer,
  bridgeNonce: Buffer,
): Buffer {
  return derive(
    shared,
    sha256(clientKey, bridgeKey, clientNonce, bridgeNonce),
    "code-box",
    32,
  );
}

/** `iv || ciphertext || tag`. Every box key encrypts exactly one message. */
export function sealBox(
  key: Buffer,
  plaintext: string,
  iv: Buffer = randomBytes(12),
): string {
  const cipher = createCipheriv("aes-256-gcm", key, iv);
  cipher.setAAD(Buffer.from(`${LABEL} box`));
  return Buffer.concat([
    iv,
    cipher.update(plaintext, "utf8"),
    cipher.final(),
    cipher.getAuthTag(),
  ]).toString("base64url");
}

function decode(value: unknown, length: number): Buffer {
  if (typeof value !== "string" || value.length > 128) {
    throw new PairingError("bad_request");
  }
  const raw = Buffer.from(value, "base64url");
  if (raw.length !== length) throw new PairingError("bad_request");
  return raw;
}

/** One line of plain text: this is printed to terminals and shown in the app. */
export function cleanDeviceName(value: unknown): string {
  if (typeof value !== "string") return "";
  return [...value.replace(/[\p{C}\p{Zl}\p{Zp}]/gu, " ").trim()]
    .slice(0, 40)
    .join("");
}

function agree(clientKey: Buffer): { bridgeKey: Buffer; shared: Buffer } {
  const { publicKey, privateKey } = generateKeyPairSync("x25519");
  try {
    const peer = createPublicKey({
      key: { kty: "OKP", crv: "X25519", x: clientKey.toString("base64url") },
      format: "jwk",
    });
    return {
      bridgeKey: Buffer.from(publicKey.export({ format: "jwk" }).x!, "base64url"),
      // Throws for a key that would make the result predictable.
      shared: diffieHellman({ privateKey, publicKey: peer }),
    };
  } catch {
    throw new PairingError("bad_request");
  }
}

interface TicketEntry {
  secret: Buffer;
  expiresAt: number;
  /** Set once redeemed. The same device may ask again if the answer got lost. */
  redeemed?: { clientKey: Buffer; bridgeKey: string; box: string };
}

interface RequestEntry extends PendingPairing {
  clientKey: Buffer;
  bridgeKey: Buffer;
  bridgeNonce: Buffer;
  shared: Buffer;
  failures: number;
  status: "new" | "pending" | "approved" | "rejected";
  clientNonce?: Buffer;
  code?: string;
  box?: string;
}

export type PairingResult =
  | { status: "pending" | "rejected" }
  | { status: "approved"; box: string };

export class PairingManager {
  private readonly tickets = new Map<string, TicketEntry>();
  private readonly requests = new Map<string, RequestEntry>();
  private recentRequests: number[] = [];

  constructor(
    private readonly apiKey: string,
    private readonly now: () => number = Date.now,
    private readonly log: (message: string) => void = () => {},
  ) {}

  createTicket(): PairingTicket {
    this.expire();
    const secret = randomBytes(TICKET_BYTES);
    const id = ticketId(secret);
    const expiresAt = this.now() + TICKET_TTL_MS;
    this.tickets.set(id, { secret, expiresAt });
    while (this.tickets.size > MAX_TICKETS) {
      this.tickets.delete(this.tickets.keys().next().value!);
    }
    return { id, secret: secret.toString("base64url"), expiresAt };
  }

  /** `unknown` also covers tickets that expired or predate a restart. */
  ticketStatus(id: string): "active" | "redeemed" | "unknown" {
    this.expire();
    const ticket = this.tickets.get(id);
    if (!ticket) return "unknown";
    return ticket.redeemed ? "redeemed" : "active";
  }

  redeem(body: Record<string, unknown>): { bridgeKey: string; box: string } {
    this.expire();
    const clientKey = decode(body.clientKey, PUBLIC_KEY_BYTES);
    const proof = decode(body.proof, 32);
    const ticket =
      typeof body.ticket === "string"
        ? this.tickets.get(body.ticket)
        : undefined;
    // A wrong proof does not use the ticket up: the ID is not a secret.
    if (
      !ticket ||
      !timingSafeEqual(proof, ticketProof(ticket.secret, clientKey))
    ) {
      throw new PairingError("ticket_invalid");
    }
    if (ticket.redeemed) {
      if (!ticket.redeemed.clientKey.equals(clientKey)) {
        throw new PairingError("ticket_invalid");
      }
      return { bridgeKey: ticket.redeemed.bridgeKey, box: ticket.redeemed.box };
    }
    const { bridgeKey, shared } = agree(clientKey);
    const box = this.seal(
      ticketBoxKey(shared, ticket.secret, clientKey, bridgeKey),
    );
    ticket.redeemed = {
      clientKey,
      bridgeKey: bridgeKey.toString("base64url"),
      box,
    };
    this.log(
      `Device paired by QR code: ${cleanDeviceName(body.deviceName) || "unknown device"}`,
    );
    return { bridgeKey: ticket.redeemed.bridgeKey, box };
  }

  request(
    body: Record<string, unknown>,
    address: string,
  ): { id: string; bridgeKey: string; commitment: string; expiresAt: number } {
    this.expire();
    const clientKey = decode(body.clientKey, PUBLIC_KEY_BYTES);
    const now = this.now();
    this.recentRequests = this.recentRequests.filter((t) => now - t < 60_000);
    if (this.recentRequests.length >= MAX_REQUESTS_PER_MINUTE) {
      throw new PairingError("too_many_requests");
    }
    const { bridgeKey, shared } = agree(clientKey);
    this.recentRequests.push(now);
    if (this.requests.size >= MAX_REQUESTS) {
      this.requests.delete(this.requests.keys().next().value!);
    }
    const entry: RequestEntry = {
      id: randomBytes(16).toString("base64url"),
      deviceName: cleanDeviceName(body.deviceName),
      address,
      createdAt: now,
      expiresAt: now + REQUEST_TTL_MS,
      clientKey,
      bridgeKey,
      bridgeNonce: randomBytes(NONCE_BYTES),
      shared,
      failures: 0,
      status: "new",
    };
    this.requests.set(entry.id, entry);
    return {
      id: entry.id,
      bridgeKey: bridgeKey.toString("base64url"),
      commitment: codeCommitment(
        clientKey,
        bridgeKey,
        entry.bridgeNonce,
      ).toString("base64url"),
      expiresAt: entry.expiresAt,
    };
  }

  confirm(body: Record<string, unknown>): { bridgeNonce: string } {
    const entry = this.entry(body.id);
    const clientNonce = decode(body.clientNonce, NONCE_BYTES);
    if (entry.clientNonce) {
      // A repeated message is fine; a second nonce would be a second try.
      if (!entry.clientNonce.equals(clientNonce)) {
        throw new PairingError("request_invalid");
      }
    } else {
      entry.clientNonce = clientNonce;
      entry.code = pairingCode(
        entry.clientKey,
        entry.bridgeKey,
        clientNonce,
        entry.bridgeNonce,
      );
      entry.status = "pending";
      this.log(
        `${entry.deviceName || "A device"} (${entry.address}) asks to connect. ` +
          "To allow it, type the code it shows into `sozoro-bridge approve` or the Sozoro app on this machine.",
      );
    }
    return { bridgeNonce: entry.bridgeNonce.toString("base64url") };
  }

  result(body: Record<string, unknown>): PairingResult {
    const entry = this.entry(body.id);
    if (entry.status === "approved") {
      return { status: "approved", box: entry.box! };
    }
    return { status: entry.status === "rejected" ? "rejected" : "pending" };
  }

  /** Devices waiting for approval. Never includes the code. */
  pending(): PendingPairing[] {
    this.expire();
    return [...this.requests.values()]
      .filter((entry) => entry.status === "pending")
      .map(({ id, deviceName, address, createdAt, expiresAt }) => ({
        id,
        deviceName,
        address,
        createdAt,
        expiresAt,
      }));
  }

  /** Approve the waiting device that shows [code]. Null when none does. */
  approve(code: string): PendingPairing | null {
    this.expire();
    const waiting = [...this.requests.values()].filter(
      (entry) => entry.status === "pending",
    );
    const matches = waiting.filter((entry) => entry.code === code);
    const entry = matches[0];
    if (!entry || matches.length > 1) {
      for (const other of waiting) {
        other.failures += 1;
        if (other.failures >= MAX_CODE_FAILURES || matches.includes(other)) {
          other.status = "rejected";
        }
      }
      return null;
    }
    entry.box = this.seal(
      codeBoxKey(
        entry.shared,
        entry.clientKey,
        entry.bridgeKey,
        entry.clientNonce!,
        entry.bridgeNonce,
      ),
    );
    entry.status = "approved";
    this.log(`Device approved: ${entry.deviceName || entry.address}`);
    const { id, deviceName, address, createdAt, expiresAt } = entry;
    return { id, deviceName, address, createdAt, expiresAt };
  }

  reject(id: string): boolean {
    this.expire();
    const entry = this.requests.get(id);
    if (entry?.status !== "pending") return false;
    entry.status = "rejected";
    return true;
  }

  private seal(key: Buffer): string {
    return sealBox(key, JSON.stringify({ apiKey: this.apiKey }));
  }

  private entry(id: unknown): RequestEntry {
    this.expire();
    const entry = typeof id === "string" ? this.requests.get(id) : undefined;
    if (!entry) throw new PairingError("request_invalid");
    return entry;
  }

  private expire(): void {
    const now = this.now();
    for (const [id, ticket] of this.tickets) {
      if (ticket.expiresAt <= now) this.tickets.delete(id);
    }
    for (const [id, request] of this.requests) {
      if (request.expiresAt <= now) this.requests.delete(id);
    }
  }
}
