import { createHmac, randomBytes, timingSafeEqual } from "node:crypto";

/**
 * Proves knowledge of the API key without sending it.
 *
 * On a plain `ws://` connection everything the app sends can be read on the
 * network, so the app asks for a nonce (`GET /auth/challenge`) and answers
 * with an HMAC of it instead of passing `?token=<key>`. Each nonce works once
 * and for a short time, so a recorded answer cannot be replayed. Clients that
 * do not know this keep sending the key. See docs/design/secure-pairing.md.
 */
const LABEL = "sozoro-auth/1";
const NONCE_TTL_MS = 60_000;
const BODY_BYTES = 24;
const TAG_BYTES = 16;

export const CHALLENGE_PATH = "/auth/challenge";
/** Query parameters of a WebSocket upgrade that answers a challenge. */
export const CHALLENGE_NONCE_PARAM = "auth_nonce";
export const CHALLENGE_PROOF_PARAM = "auth_proof";
/** `Authorization: Sozoro-Proof <nonce>.<proof>` */
export const CHALLENGE_SCHEME = "Sozoro-Proof";

/**
 * - `ok`: the peer knows the key.
 * - `stale`: the nonce expired, was used, or came from before a restart. The
 *   key may well be right, so the client should ask for a new nonce.
 * - `invalid`: the proof does not match the key.
 */
export type ChallengeResult = "ok" | "stale" | "invalid";

export const WS_PURPOSE = "ws";
export function httpPurpose(method: string, pathname: string): string {
  return `http ${method.toUpperCase()} ${pathname}`;
}

export function challengeProof(
  apiKey: string,
  purpose: string,
  nonce: string,
): string {
  return createHmac("sha256", apiKey)
    .update(`${LABEL}\n${purpose}\n${nonce}`)
    .digest("base64url");
}

function equal(a: Buffer, b: Buffer): boolean {
  return a.length === b.length && timingSafeEqual(a, b);
}

export class ChallengeAuthenticator {
  /** Nonces carry their own tag, so unanswered ones need no memory. */
  private readonly secret = randomBytes(32);
  /** Nonce -> expiry. Only answers made with the right key get in here. */
  private readonly used = new Map<string, number>();

  constructor(
    private readonly apiKey: string | undefined,
    private readonly now: () => number = Date.now,
  ) {}

  issue(): string {
    const body = Buffer.alloc(BODY_BYTES);
    body.writeBigUInt64BE(BigInt(this.now()), 0);
    randomBytes(BODY_BYTES - 8).copy(body, 8);
    return Buffer.concat([body, this.tag(body)]).toString("base64url");
  }

  verify(purpose: string, nonce: string, proof: string): ChallengeResult {
    if (!this.apiKey) return "ok";
    const raw = Buffer.from(nonce, "base64url");
    // Reject other spellings of the same bytes: [used] is keyed by the text.
    if (
      raw.length !== BODY_BYTES + TAG_BYTES ||
      raw.toString("base64url") !== nonce
    ) {
      return "invalid";
    }
    const body = raw.subarray(0, BODY_BYTES);
    if (!equal(raw.subarray(BODY_BYTES), this.tag(body))) return "stale";
    const now = this.now();
    const expiresAt = Number(body.readBigUInt64BE(0)) + NONCE_TTL_MS;
    if (now >= expiresAt) return "stale";
    const expected = challengeProof(this.apiKey, purpose, nonce);
    if (!equal(Buffer.from(proof), Buffer.from(expected))) return "invalid";
    for (const [key, expiry] of this.used) {
      if (expiry <= now) this.used.delete(key);
    }
    if (this.used.has(nonce)) return "stale";
    this.used.set(nonce, expiresAt);
    return "ok";
  }

  private tag(body: Buffer): Buffer {
    return createHmac("sha256", this.secret)
      .update(body)
      .digest()
      .subarray(0, TAG_BYTES);
  }
}
