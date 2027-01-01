import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { runApproveCommand } from "./approve-command.js";
import { fetchLocalPairing, runQrCommand } from "./qr-command.js";
import { buildConnectionUrl } from "./startup-info.js";

describe("fetchLocalPairing", () => {
  it("requests the loopback pairing endpoint and returns its body", async () => {
    const pairing = {
      auth: "required",
      connections: [{ label: "LAN", wsUrl: "ws://192.168.1.20:8765" }],
      wsUrl: "ws://192.168.1.20:8765",
      deepLink: "ccpocket://connect?url=ws%3A%2F%2F192.168.1.20%3A8765&token=k",
      token: "k",
    };
    const fetchImpl = vi.fn(async () => Response.json(pairing));

    const result = await fetchLocalPairing(9000, fetchImpl as typeof fetch, async () => "s");

    expect(fetchImpl).toHaveBeenCalledWith(
      "http://127.0.0.1:9000/pairing",
      expect.objectContaining({
        headers: { "x-ccpocket-pairing-secret": "s" },
      }),
    );
    expect(result).toEqual({ ok: true, pairing });
  });

  it("reports when no Bridge is running", async () => {
    const fetchImpl = vi.fn(async () => {
      throw new TypeError("fetch failed");
    });

    const result = await fetchLocalPairing(8765, fetchImpl as typeof fetch, async () => "s");

    expect(result.ok).toBe(false);
    expect(!result.ok && result.message).toContain("port 8765");
  });

  it("asks to update an old Bridge without the endpoint", async () => {
    const fetchImpl = vi.fn(async () => new Response("Not Found", { status: 404 }));

    const result = await fetchLocalPairing(8765, fetchImpl as typeof fetch, async () => "s");

    expect(!result.ok && result.message).toContain("too old");
  });

  it("reports refused requests", async () => {
    const fetchImpl = vi.fn(async () => new Response("Forbidden", { status: 403 }));

    const result = await fetchLocalPairing(8765, fetchImpl as typeof fetch, async () => "s");

    expect(!result.ok && result.message).toContain("pairing secret");
  });

  it("explains a missing secret without calling the Bridge", async () => {
    const fetchImpl = vi.fn();

    const result = await fetchLocalPairing(
      8765,
      fetchImpl as unknown as typeof fetch,
      async () => null,
    );

    expect(fetchImpl).not.toHaveBeenCalled();
    expect(!result.ok && result.message).toContain("No pairing secret");
  });

  it("reports other HTTP failures with their status, even with a JSON body", async () => {
    const fetchImpl = vi.fn(async () => Response.json({ error: "boom" }, { status: 500 }));

    const result = await fetchLocalPairing(8765, fetchImpl as typeof fetch, async () => "s");

    expect(result).toEqual({ ok: false, message: expect.stringContaining("HTTP 500") });
  });

  it("reports a successful response that is not JSON", async () => {
    const fetchImpl = vi.fn(async () => new Response("<html>", { status: 200 }));

    const result = await fetchLocalPairing(8765, fetchImpl as typeof fetch, async () => "s");

    expect(result).toEqual({ ok: false, message: expect.stringContaining("invalid pairing info") });
  });
});

describe("runQrCommand", () => {
  const PORT = 9123;
  let home: string;
  let fetchMock: ReturnType<typeof vi.fn>;
  let log: ReturnType<typeof vi.spyOn>;
  let warn: ReturnType<typeof vi.spyOn>;
  let error: ReturnType<typeof vi.spyOn>;

  const printed = (spy: ReturnType<typeof vi.spyOn>): string =>
    spy.mock.calls.map((call) => call.join(" ")).join("\n");

  function writeSecret(secret: string): void {
    mkdirSync(join(home, ".ccpocket"), { recursive: true });
    writeFileSync(join(home, ".ccpocket", `pairing-secret-${PORT}`), `${secret}\n`);
  }

  // The pairing secret is read from the home directory, so point it at a
  // temporary one; the Bridge itself is replaced by a stubbed fetch.
  beforeEach(() => {
    home = mkdtempSync(join(tmpdir(), "ccpocket-qr-command-"));
    vi.stubEnv("HOME", home);
    vi.stubEnv("USERPROFILE", home);
    vi.stubEnv("NO_COLOR", "1");
    fetchMock = vi.fn();
    vi.stubGlobal("fetch", fetchMock);
    log = vi.spyOn(console, "log").mockImplementation(() => {});
    warn = vi.spyOn(console, "warn").mockImplementation(() => {});
    error = vi.spyOn(console, "error").mockImplementation(() => {});
  });

  afterEach(() => {
    vi.restoreAllMocks();
    vi.unstubAllGlobals();
    vi.unstubAllEnvs();
    rmSync(home, { recursive: true, force: true });
  });

  it("fails with the reason when the pairing info cannot be fetched", async () => {
    expect(await runQrCommand(PORT)).toBe(1);

    expect(fetchMock).not.toHaveBeenCalled();
    expect(printed(error)).toContain("ERROR: No pairing secret found");
    expect(log).not.toHaveBeenCalled();
  });

  it("fails when the Bridge has no reachable address", async () => {
    writeSecret("file-secret");
    fetchMock.mockResolvedValue(
      Response.json({ auth: "required", connections: [], wsUrl: null, deepLink: null, token: "k" }),
    );

    expect(await runQrCommand(PORT)).toBe(1);

    expect(printed(error)).toContain("ERROR: No reachable network address found");
    expect(log).not.toHaveBeenCalled();
  });

  it("prints the routes, the preferred one first, and the API key of an older Bridge only when asked", async () => {
    writeSecret("file-secret");
    const oldBridge = (pairing: object) => async (url: string) =>
      url.endsWith("/pairing")
        ? Response.json(pairing)
        : new Response("Not Found", { status: 404 });
    const lan = "ws://192.168.1.20:9123";
    const tailscale = "ws://100.64.0.2:9123";
    const tailscaleLink = "ccpocket://connect?url=from-bridge&token=k";
    fetchMock.mockImplementation(
      oldBridge({
        auth: "required",
        // Bridges before 1.104.0 return no per-connection deep link.
        connections: [
          { label: "LAN", wsUrl: lan },
          { label: "Tailscale", wsUrl: tailscale, deepLink: tailscaleLink },
        ],
        wsUrl: tailscale,
        deepLink: tailscaleLink,
        token: "k",
      }),
    );

    expect(await runQrCommand(PORT)).toBe(0);

    expect(fetchMock).toHaveBeenCalledWith(
      `http://127.0.0.1:${PORT}/pairing`,
      expect.objectContaining({ headers: { "x-ccpocket-pairing-secret": "file-secret" } }),
    );
    const output = printed(log);
    expect(output).toContain(buildConnectionUrl(lan, "k"));
    expect(output).not.toContain(tailscaleLink);
    expect(output).toContain(buildConnectionUrl(tailscale, "k"));
    expect(output.indexOf("● Tailscale")).toBeGreaterThanOrEqual(0);
    expect(output.indexOf("● Tailscale")).toBeLessThan(output.indexOf("● LAN"));
    expect(output).not.toContain("DEMO MODE");
    expect(output).not.toContain("API key: k");
    expect(output).toContain("This older Bridge needs the API key as well.");
    expect(output).not.toContain(" approve");
    log.mockClear();
    expect(await runQrCommand(PORT, { showApiKey: true })).toBe(0);
    expect(printed(log)).toContain("API key: k");
    expect(warn).not.toHaveBeenCalled();
    expect(error).not.toHaveBeenCalled();
  });

  it("warns instead of printing a key when the Bridge has no API key", async () => {
    writeSecret("file-secret");
    const lan = "ws://192.168.1.20:9123";
    fetchMock.mockResolvedValue(
      Response.json({
        auth: "none",
        connections: [{ label: "LAN", wsUrl: lan }],
        wsUrl: lan,
        deepLink: buildConnectionUrl(lan),
        token: null,
      }),
    );

    expect(await runQrCommand(PORT)).toBe(0);

    const output = printed(log);
    expect(output).toContain(buildConnectionUrl(lan));
    expect(output).not.toContain("token=");
    expect(output).not.toContain("API key: ");
    expect(printed(warn)).toContain("WARNING: this Bridge has no API key");
  });

  describe("with a Bridge that issues tickets", () => {
    const lan = "ws://192.168.1.20:9123";

    beforeEach(() => {
      writeSecret("file-secret");
      fetchMock.mockImplementation(async (url: string) =>
        Response.json(
          url.endsWith("/admin/pairing/requests")
            ? { requests: [] }
            : url.endsWith("/admin/pairing/tickets")
            ? { id: "ticket-id", secret: "one-time", expiresAt: Date.now() + 60_000 }
            : {
                auth: "required",
                connections: [{ label: "LAN", wsUrl: lan }],
                wsUrl: lan,
                deepLink: buildConnectionUrl(lan),
                token: "long-term",
              },
        ),
      );
    });

    it("shows a one-time QR code and keeps the API key off the screen", async () => {
      expect(await runQrCommand(PORT)).toBe(0);
      const output = printed(log);
      expect(output).toContain("One-time QR code.");
      expect(output).toContain("approve --port 9123");
      expect(output).toContain("qr --show-api-key --port 9123");
      expect(output).not.toContain("long-term");
      expect(output).not.toContain("one-time");
    });

    it.each([
      ["a timeout", async () => { throw new TypeError("fetch failed"); }],
      ["a server error", async () => Response.json({}, { status: 500 })],
      ["a refusal", async () => new Response("Forbidden", { status: 403 })],
      ["an invalid answer", async () => new Response("<html>")],
    ])("fails on %s without showing the API key", async (_name, answer) => {
      const pairing = fetchMock.getMockImplementation()!;
      fetchMock.mockImplementation((url: string) =>
        url.includes("/admin/") ? answer() : pairing(url),
      );
      for (const options of [{}, { link: true }, { showApiKey: true }]) {
        expect(await runQrCommand(PORT, options)).toBe(1);
      }
      expect(printed(error)).toContain("could not prepare pairing");
      expect(printed(log) + printed(error)).not.toContain("long-term");
    });

    it("prints the key or the address-only code when asked", async () => {
      expect(await runQrCommand(PORT, { link: true })).toBe(0);
      expect(printed(log)).not.toContain("long-term");
      expect(printed(log)).toContain("approve --port 9123");
      log.mockClear();
      expect(await runQrCommand(PORT, { link: true, showApiKey: true })).toBe(0);
      const output = printed(log);
      expect(output).not.toContain("One-time QR code.");
      expect(output).toContain("API key: long-term");
    });
  });

  describe("runApproveCommand", () => {
    const list = { requests: [{ deviceName: "iPhone", address: "192.168.1.5" }] };

    it("sends the typed code and names the device", async () => {
      writeSecret("file-secret");
      fetchMock
        .mockResolvedValueOnce(Response.json(list))
        .mockResolvedValueOnce(Response.json({ device: list.requests[0] }));
      expect(await runApproveCommand(PORT, "", async () => "123 456")).toBe(0);
      expect(fetchMock).toHaveBeenLastCalledWith(
        `http://127.0.0.1:${PORT}/admin/pairing/approve`,
        expect.objectContaining({ method: "POST", body: '{"code":"123456"}' }),
      );
      expect(printed(log)).toContain("Connected: iPhone (192.168.1.5)");
    });

    it("explains a wrong code, a bad code, no device and an older Bridge", async () => {
      writeSecret("file-secret");
      fetchMock
        .mockResolvedValueOnce(Response.json(list))
        .mockResolvedValueOnce(Response.json({ error: "code_mismatch" }, { status: 409 }));
      expect(await runApproveCommand(PORT, "000000")).toBe(1);
      expect(printed(error)).toContain("No waiting device shows this code");

      fetchMock.mockResolvedValueOnce(Response.json(list));
      expect(await runApproveCommand(PORT, "12")).toBe(1);
      expect(printed(error)).toContain("6 digits");

      fetchMock.mockResolvedValueOnce(Response.json({ requests: [] }));
      expect(await runApproveCommand(PORT, "000000")).toBe(1);
      expect(printed(error)).toContain("No device is waiting");

      fetchMock.mockResolvedValueOnce(new Response("Not Found", { status: 404 }));
      expect(await runApproveCommand(PORT, "000000")).toBe(1);
      expect(printed(error)).toContain("too old");
    });
  });
});
