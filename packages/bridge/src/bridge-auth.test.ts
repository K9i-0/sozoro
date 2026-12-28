import { randomUUID } from "node:crypto";
import { mkdtemp, realpath, rm, stat, writeFile } from "node:fs/promises";
import type { IncomingMessage } from "node:http";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import { GalleryStore } from "./gallery-store.js";
import { ImageStore } from "./image-store.js";
import { MediaStore } from "./media-store.js";
import { UploadStore } from "./upload-store.js";
import {
  bearerToken,
  httpRouteRequiresAuth,
  isAuthorizedHttpRequest,
  isLocalPairingRequest,
  resolveApiKey,
  pairingSecretPath,
  readPairingSecret,
  tokensMatch,
  writePairingSecret,
} from "./bridge-auth.js";

const PAIRING_FIXTURE = "fixture-pairing-value";

function fakeRequest(opts: {
  remoteAddress?: string;
  host?: string;
  origin?: string;
  secret?: string | null;
}): IncomingMessage {
  const headers: Record<string, string> = {};
  if (opts.secret !== null) {
    headers["x-ccpocket-pairing-secret"] = opts.secret ?? PAIRING_FIXTURE;
  }
  if (opts.host !== undefined) headers.host = opts.host;
  if (opts.origin !== undefined) headers.origin = opts.origin;
  return {
    socket: { remoteAddress: opts.remoteAddress },
    headers,
  } as unknown as IncomingMessage;
}

describe("tokensMatch", () => {
  it("accepts the exact key", () => {
    expect(tokensMatch("secret", "secret")).toBe(true);
  });

  it("rejects a missing, different or prefix token", () => {
    expect(tokensMatch(null, "secret")).toBe(false);
    expect(tokensMatch(undefined, "secret")).toBe(false);
    expect(tokensMatch("", "secret")).toBe(false);
    expect(tokensMatch("secre", "secret")).toBe(false);
    expect(tokensMatch("secret2", "secret")).toBe(false);
  });
});

describe("isLocalPairingRequest", () => {
  it("allows loopback requests addressed to a loopback host", () => {
    expect(
      isLocalPairingRequest(
        fakeRequest({ remoteAddress: "127.0.0.1", host: "127.0.0.1:8765" }), PAIRING_FIXTURE,
      ),
    ).toBe(true);
    expect(
      isLocalPairingRequest(
        fakeRequest({ remoteAddress: "::1", host: "[::1]:8765" }), PAIRING_FIXTURE,
      ),
    ).toBe(true);
    expect(
      isLocalPairingRequest(
        fakeRequest({ remoteAddress: "::ffff:127.0.0.1", host: "localhost:8765" }), PAIRING_FIXTURE,
      ),
    ).toBe(true);
  });

  it("rejects requests from other machines", () => {
    expect(
      isLocalPairingRequest(
        fakeRequest({ remoteAddress: "192.168.1.30", host: "127.0.0.1:8765" }), PAIRING_FIXTURE,
      ),
    ).toBe(false);
  });

  it("rejects DNS-rebinding style host headers", () => {
    expect(
      isLocalPairingRequest(
        fakeRequest({ remoteAddress: "127.0.0.1", host: "evil.example:8765" }), PAIRING_FIXTURE,
      ),
    ).toBe(false);
    expect(
      isLocalPairingRequest(fakeRequest({ remoteAddress: "127.0.0.1" }), PAIRING_FIXTURE),
    ).toBe(false);
  });

  it("rejects browser requests carrying an Origin header", () => {
    expect(
      isLocalPairingRequest(
        fakeRequest({
          remoteAddress: "127.0.0.1",
          host: "localhost:8765",
          origin: "https://evil.example",
        }), PAIRING_FIXTURE,
      ),
    ).toBe(false);
  });
});

describe("pairing secret", () => {
  it("requires the matching secret", () => {
    const base = { remoteAddress: "127.0.0.1", host: "127.0.0.1:8765" };
    expect(
      isLocalPairingRequest(fakeRequest({ ...base, secret: null }), PAIRING_FIXTURE),
    ).toBe(false);
    expect(
      isLocalPairingRequest(fakeRequest({ ...base, secret: "wrong" }), PAIRING_FIXTURE),
    ).toBe(false);
    expect(isLocalPairingRequest(fakeRequest(base), null)).toBe(false);
  });

  it("writes a per-port secret readable only by the owner", async () => {
    const home = await mkdtemp(join(tmpdir(), "ccpocket-pairing-"));
    try {
      const path = pairingSecretPath(8766, home);
      expect(path).toBe(join(home, ".ccpocket", "pairing-secret-8766"));

      const secret = await writePairingSecret(path);

      expect(secret).toMatch(/^[0-9a-f]{64}$/);
      expect(await readPairingSecret(path)).toBe(secret);
      expect((await stat(path)).mode & 0o777).toBe(0o600);
      expect(await readPairingSecret(join(home, "missing"))).toBeNull();
    } finally {
      await rm(home, { recursive: true, force: true });
    }
  });
});

describe("resolveApiKey", () => {
  async function withHome<T>(fn: (path: string) => Promise<T>): Promise<T> {
    const home = await mkdtemp(join(tmpdir(), "ccpocket-key-"));
    try {
      return await fn(join(home, ".ccpocket", "bridge-api-key"));
    } finally {
      await rm(home, { recursive: true, force: true });
    }
  }

  it("prefers an explicitly configured key without touching disk", () =>
    withHome(async (path) => {
      expect(
        await resolveApiKey({ configured: " mine ", insecureNoAuth: false, path }),
      ).toEqual({ apiKey: "mine", source: "configured" });
      expect(await readPairingSecret(path)).toBeNull();
    }));

  it("disables auth only when explicitly requested", () =>
    withHome(async (path) => {
      expect(await resolveApiKey({ insecureNoAuth: true, path })).toEqual({
        source: "disabled",
      });
      expect(await readPairingSecret(path)).toBeNull();
    }));

  it("generates, persists and then reuses a key", () =>
    withHome(async (path) => {
      const first = await resolveApiKey({ insecureNoAuth: false, path });
      expect(first.source).toBe("generated");
      expect(first.apiKey).toMatch(/^[A-Za-z0-9_-]{32}$/);
      expect((await stat(path)).mode & 0o777).toBe(0o600);

      const second = await resolveApiKey({ insecureNoAuth: false, path });
      expect(second).toEqual({ apiKey: first.apiKey, source: "stored" });
    }));
});

describe("HTTP auth", () => {
  function request(
    method: string,
    url: string,
    authorization?: string,
  ): IncomingMessage {
    return {
      method,
      url,
      headers: authorization ? { authorization } : {},
    } as unknown as IncomingMessage;
  }

  it("protects account data and gallery writes", () => {
    expect(httpRouteRequiresAuth("GET", "/usage")).toBe(true);
    expect(httpRouteRequiresAuth("GET", "/doctor")).toBe(true);
    expect(httpRouteRequiresAuth("GET", "/tools")).toBe(true);
    expect(httpRouteRequiresAuth("GET", "/tools?refresh=1")).toBe(true);
    expect(httpRouteRequiresAuth("POST", "/api/gallery/upload")).toBe(true);
    expect(httpRouteRequiresAuth("POST", "/api/gallery/upload?x=1")).toBe(true);
    expect(httpRouteRequiresAuth("DELETE", "/api/gallery/abc")).toBe(true);

    expect(httpRouteRequiresAuth("GET", "/health")).toBe(false);
    expect(httpRouteRequiresAuth("GET", "/version")).toBe(false);
    expect(httpRouteRequiresAuth("GET", "/api/gallery/abc")).toBe(false);
    expect(httpRouteRequiresAuth("OPTIONS", "/api/gallery/upload")).toBe(false);
  });

  it("protects the gallery list, with and without a query", () => {
    expect(httpRouteRequiresAuth("GET", "/api/gallery")).toBe(true);
    expect(
      httpRouteRequiresAuth("GET", "/api/gallery?project=%2Ftmp%2Fx"),
    ).toBe(true);
    expect(httpRouteRequiresAuth("GET", "/api/gallery?")).toBe(true);
    expect(httpRouteRequiresAuth("GET", "/api/gallery/")).toBe(true);
    // Absolute-form request target: the path is what counts.
    expect(httpRouteRequiresAuth("GET", "http://x/api/gallery")).toBe(true);

    expect(isAuthorizedHttpRequest(request("GET", "/api/gallery"), "k")).toBe(
      false,
    );
    expect(
      isAuthorizedHttpRequest(request("GET", "/api/gallery?project=/p"), "k"),
    ).toBe(false);
    expect(
      isAuthorizedHttpRequest(
        request("GET", "/api/gallery", "Bearer wrong"),
        "k",
      ),
    ).toBe(false);
    expect(
      isAuthorizedHttpRequest(request("GET", "/api/gallery", "Bearer k"), "k"),
    ).toBe(true);
    // --insecure-no-auth: no key, nothing is gated.
    expect(
      isAuthorizedHttpRequest(request("GET", "/api/gallery"), undefined),
    ).toBe(true);
  });

  it("requires the key for every route that is not explicitly public", () => {
    expect(httpRouteRequiresAuth("GET", "/")).toBe(true);
    expect(httpRouteRequiresAuth("GET", "/api/sessions")).toBe(true);
    expect(httpRouteRequiresAuth("GET", "/images")).toBe(true);
    expect(httpRouteRequiresAuth("GET", "/images/")).toBe(true);
    expect(httpRouteRequiresAuth("GET", "/api/media")).toBe(true);
    expect(httpRouteRequiresAuth("GET", "/api/media/list")).toBe(true);
    expect(httpRouteRequiresAuth("GET", "/api/uploads")).toBe(true);
    expect(httpRouteRequiresAuth("GET", "/health/extra")).toBe(true);
    expect(httpRouteRequiresAuth("GET", "/healthz")).toBe(true);
    // A public path is public only for the methods its handler serves.
    expect(httpRouteRequiresAuth("POST", "/health")).toBe(true);
    expect(httpRouteRequiresAuth("DELETE", `/images/${"a".repeat(64)}`)).toBe(
      true,
    );
    expect(httpRouteRequiresAuth("GET", `/api/uploads/${"a".repeat(48)}`)).toBe(
      true,
    );
    expect(httpRouteRequiresAuth("HEAD", "/api/gallery/abc")).toBe(true);
    expect(httpRouteRequiresAuth(undefined, "/health")).toBe(true);
    expect(httpRouteRequiresAuth("GET", undefined)).toBe(true);
    // Scheme-relative or malformed targets must fail closed without throwing.
    expect(httpRouteRequiresAuth("GET", "//localhost/health")).toBe(true);
    expect(httpRouteRequiresAuth("GET", "//a:b")).toBe(true);
    expect(httpRouteRequiresAuth("GET", "//[::1")).toBe(true);
  });

  it("keeps capability URLs loadable without headers", () => {
    const sha256 = "0123456789abcdef".repeat(4);
    const token = "0123456789abcdef".repeat(3);
    const uuid = "a270aec2-0777-425f-a52b-e563a720e4cb";

    expect(httpRouteRequiresAuth("GET", `/images/${sha256}`)).toBe(false);
    expect(
      httpRouteRequiresAuth("GET", `/images/${sha256}?variant=thumbnail`),
    ).toBe(false);
    expect(httpRouteRequiresAuth("HEAD", `/images/${sha256}`)).toBe(false);
    expect(httpRouteRequiresAuth("GET", `/api/media/${token}`)).toBe(false);
    expect(httpRouteRequiresAuth("HEAD", `/api/media/${token}`)).toBe(false);
    expect(httpRouteRequiresAuth("PUT", `/api/uploads/${token}`)).toBe(false);
    expect(httpRouteRequiresAuth("GET", `/api/gallery/${uuid}`)).toBe(false);
    expect(httpRouteRequiresAuth("OPTIONS", `/api/uploads/${token}`)).toBe(
      false,
    );
    expect(isAuthorizedHttpRequest(request("GET", `/api/gallery/${uuid}`), "k"))
      .toBe(true);
  });

  it("keeps the URLs the stores hand out public", async () => {
    const dir = await realpath(
      await mkdtemp(join(tmpdir(), "ccpocket-public-routes-")),
    );
    const uploads = new UploadStore();
    try {
      const image = new ImageStore().registerFromBase64(
        Buffer.from("fixture image bytes").toString("base64"),
        "image/png",
      );
      expect(image).not.toBeNull();
      expect(httpRouteRequiresAuth("GET", image!.url)).toBe(false);
      expect(httpRouteRequiresAuth("GET", image!.thumbnailUrl)).toBe(false);

      const file = join(dir, "clip.mp4");
      await writeFile(file, "media");
      const media = await new MediaStore().register(file, "video/mp4", 5);
      expect(httpRouteRequiresAuth("GET", media.url)).toBe(false);
      expect(httpRouteRequiresAuth("HEAD", media.url)).toBe(false);

      const upload = await uploads.register({
        directoryPath: dir,
        relativeDirectoryPath: ".",
        fileName: "report.pdf",
        sizeBytes: 1,
        conflictPolicy: "rename",
      });
      expect(httpRouteRequiresAuth("PUT", upload.url)).toBe(false);

      const gallery = new GalleryStore().metaToInfo({
        id: randomUUID(),
        filename: "fixture.png",
        mimeType: "image/png",
        projectPath: "/tmp/project",
        sourcePath: "base64_upload",
        addedAt: new Date(0).toISOString(),
        sizeBytes: 1,
      });
      expect(httpRouteRequiresAuth("GET", gallery.url)).toBe(false);
      expect(httpRouteRequiresAuth("DELETE", gallery.url)).toBe(true);
    } finally {
      await uploads.dispose();
      await rm(dir, { recursive: true, force: true });
    }
  });

  it("reads bearer tokens", () => {
    expect(bearerToken(request("GET", "/usage", "Bearer abc"))).toBe("abc");
    expect(bearerToken(request("GET", "/usage", "bearer  abc "))).toBe("abc");
    expect(bearerToken(request("GET", "/usage", "Basic abc"))).toBeNull();
    expect(bearerToken(request("GET", "/usage"))).toBeNull();
  });

  it("requires the key on protected routes", () => {
    expect(isAuthorizedHttpRequest(request("GET", "/usage"), "k")).toBe(false);
    expect(
      isAuthorizedHttpRequest(request("GET", "/usage", "Bearer wrong"), "k"),
    ).toBe(false);
    expect(
      isAuthorizedHttpRequest(request("GET", "/usage", "Bearer k"), "k"),
    ).toBe(true);
    expect(isAuthorizedHttpRequest(request("GET", "/health"), "k")).toBe(true);
    expect(isAuthorizedHttpRequest(request("GET", "/usage"), undefined)).toBe(
      true,
    );
  });
});
