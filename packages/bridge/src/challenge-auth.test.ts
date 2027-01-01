import { readFileSync } from "node:fs";
import type { IncomingMessage } from "node:http";
import { describe, expect, it } from "vitest";
import { isAuthorizedHttpRequest } from "./bridge-auth.js";
import {
  ChallengeAuthenticator,
  challengeProof,
  httpPurpose,
  WS_PURPOSE,
} from "./challenge-auth.js";

const KEY = "fixture-api-key";

describe("ChallengeAuthenticator", () => {
  it("accepts a proof once", () => {
    const auth = new ChallengeAuthenticator(KEY);
    const nonce = auth.issue();
    const proof = challengeProof(KEY, WS_PURPOSE, nonce);
    expect(auth.verify(WS_PURPOSE, nonce, proof)).toBe("ok");
    expect(auth.verify(WS_PURPOSE, nonce, proof)).toBe("stale");
    // Another spelling of the same nonce must not work again.
    expect(auth.verify(WS_PURPOSE, `${nonce}=`, proof)).not.toBe("ok");
  });

  it("rejects a proof made with another key or for another purpose", () => {
    const auth = new ChallengeAuthenticator(KEY);
    const nonce = auth.issue();
    expect(auth.verify(WS_PURPOSE, nonce, challengeProof("no", WS_PURPOSE, nonce))).toBe("invalid");
    expect(
      auth.verify(WS_PURPOSE, nonce, challengeProof(KEY, httpPurpose("GET", "/usage"), nonce)),
    ).toBe("invalid");
    // A failed try does not use the nonce up.
    expect(auth.verify(WS_PURPOSE, nonce, challengeProof(KEY, WS_PURPOSE, nonce))).toBe("ok");
  });

  it("calls expired nonces and those of an earlier Bridge stale", () => {
    let now = 5_000_000;
    const auth = new ChallengeAuthenticator(KEY, () => now);
    const nonce = auth.issue();
    const proof = challengeProof(KEY, WS_PURPOSE, nonce);
    expect(new ChallengeAuthenticator(KEY, () => now).verify(WS_PURPOSE, nonce, proof)).toBe("stale");
    now += 60_000;
    expect(auth.verify(WS_PURPOSE, nonce, proof)).toBe("stale");
  });

  it("matches the values the app is tested with", () => {
    const v = JSON.parse(
      readFileSync(new URL("./pairing-vectors.json", import.meta.url), "utf8"),
    );
    expect(challengeProof(v.apiKey, WS_PURPOSE, v.challengeNonce)).toBe(v.wsProof);
    expect(
      challengeProof(v.apiKey, httpPurpose("post", "/api/gallery/upload"), v.challengeNonce),
    ).toBe(v.httpProof);
  });
});

describe("isAuthorizedHttpRequest with a proof", () => {
  const auth = new ChallengeAuthenticator(KEY);
  const request = (url: string, authorization: string) =>
    ({ method: "GET", url, headers: { authorization } }) as unknown as IncomingMessage;
  const header = (path: string) => {
    const nonce = auth.issue();
    return `Sozoro-Proof ${nonce}.${challengeProof(KEY, httpPurpose("GET", path), nonce)}`;
  };

  it("accepts it for the route it was made for", () => {
    expect(isAuthorizedHttpRequest(request("/tools?refresh=1", header("/tools")), KEY, auth)).toBe(true);
    expect(isAuthorizedHttpRequest(request("/usage", header("/tools")), KEY, auth)).toBe(false);
  });

  it("still accepts the key", () => {
    expect(isAuthorizedHttpRequest(request("/usage", `Bearer ${KEY}`), KEY, auth)).toBe(true);
  });
});
