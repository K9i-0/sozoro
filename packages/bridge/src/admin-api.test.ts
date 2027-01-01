import { mkdtemp, readFile } from "node:fs/promises";
import { createServer, request, type Server } from "node:http";
import type { AddressInfo } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, describe, expect, it, vi } from "vitest";
import { handleAdminRequest, isSupervised } from "./admin-api.js";
import type { ApiKeySource } from "./bridge-auth.js";
import {
  applyBridgeConfig,
  applyLiveBridgeSettings,
} from "./bridge-config.js";
import { IdleRestart, NO_WORK } from "./idle-restart.js";
import { LogBuffer } from "./log-buffer.js";
import { PairingManager } from "./pairing.js";

const PAIRING_FIXTURE = "fixture-pairing-value";

let server: Server | undefined;
afterEach(() => {
  server?.close();
  server = undefined;
});

async function startAdmin(opts: {
  env?: NodeJS.ProcessEnv;
  apiKeySource?: ApiKeySource;
  live?: boolean;
  safeMode?: boolean;
  pairing?: PairingManager;
  idleRestart?: IdleRestart;
} = {}) {
  const dir = await mkdtemp(join(tmpdir(), "bridge-admin-"));
  const configPath = join(dir, "config.json");
  const apiKeyFile = join(dir, "bridge-api-key");
  const restart = vi.fn();
  const logs = new LogBuffer();
  logs.add("info", "hello", 1);
  const env = opts.env ?? {};
  const appliedConfig = applyBridgeConfig({}, env, "/home/u");
  server = createServer((req, res) => {
    if (
      !handleAdminRequest(req, res, {
        pairingSecret: PAIRING_FIXTURE,
        port: 8765,
        version: "1.2.3",
        startedAt: 5,
        appliedConfig,
        ...(opts.live
          ? {
              applyLiveConfig: (saved) => {
                applyLiveBridgeSettings(appliedConfig, saved, () => true, env, "/home/u");
              },
            }
          : {}),
        ...(opts.safeMode ? { safeMode: true } : {}),
        apiKeySource: opts.apiKeySource ?? "stored",
        logs,
        pairing: opts.pairing,
        counts: () => ({ sessions: 2, clients: 1 }),
        restart,
        idleRestart: opts.idleRestart,
        env,
        configPath,
        apiKeyFile,
      })
    ) {
      res.writeHead(404);
      res.end("fallthrough");
    }
  });
  await new Promise<void>((resolve) => server!.listen(0, "127.0.0.1", resolve));
  const port = (server.address() as AddressInfo).port;

  function call(
    method: string,
    path: string,
    body?: unknown,
    headers: Record<string, string> = {
      "x-ccpocket-pairing-secret": PAIRING_FIXTURE,
    },
  ): Promise<{ status: number; body: string; json: () => any }> {
    return new Promise((resolve, reject) => {
      const req = request(
        { host: "127.0.0.1", port, method, path, headers },
        (res) => {
          let data = "";
          res.on("data", (chunk) => (data += chunk));
          res.on("end", () =>
            resolve({
              status: res.statusCode ?? 0,
              body: data,
              json: () => JSON.parse(data),
            }),
          );
        },
      );
      req.on("error", reject);
      req.end(body === undefined ? undefined : JSON.stringify(body));
    });
  }
  return { call, restart, configPath, apiKeyFile };
}

describe("isSupervised", () => {
  it("is true for supervising launchers and the setup launchd service", () => {
    expect(isSupervised({})).toBe(false);
    expect(isSupervised({ CCPOCKET_BRIDGE_SUPERVISED: "1" })).toBe(true);
    expect(isSupervised({ XPC_SERVICE_NAME: "com.ccpocket.bridge" })).toBe(true);
    expect(isSupervised({ XPC_SERVICE_NAME: "0" })).toBe(false);
  });
});

describe("handleAdminRequest", () => {
  it("ignores other paths", async () => {
    const { call } = await startAdmin();
    expect((await call("GET", "/health")).body).toBe("fallthrough");
    expect((await call("GET", "/administrator")).body).toBe("fallthrough");
  });

  it("rejects requests without the pairing secret, from a browser, or by API key", async () => {
    const { call, configPath } = await startAdmin();
    expect((await call("GET", "/admin/status", undefined, {})).status).toBe(403);
    expect(
      (
        await call("GET", "/admin/status", undefined, {
          authorization: "Bearer some-api-key",
        })
      ).status,
    ).toBe(403);
    expect(
      (
        await call("PUT", "/admin/config", { settings: { allowedDirs: ["*"] } }, {
          "x-ccpocket-pairing-secret": PAIRING_FIXTURE,
          origin: "http://evil.test",
        })
      ).status,
    ).toBe(403);
    await expect(readFile(configPath, "utf8")).rejects.toThrow();
  });

  it("issues tickets and answers for waiting devices", async () => {
    const pairing = new PairingManager("fixture-key");
    const { call } = await startAdmin({ pairing });
    expect((await call("POST", "/admin/pairing/tickets", undefined, {})).status).toBe(403);
    const ticket = (await call("POST", "/admin/pairing/tickets")).json();
    expect(ticket.secret).toMatch(/^[\w-]{22}$/);
    expect(
      (await call("GET", `/admin/pairing/requests?ticket=${ticket.id}`)).json(),
    ).toEqual({ requests: [], ticket: "active" });
    const wrong = await call("POST", "/admin/pairing/approve", { code: "123456" });
    expect([wrong.status, wrong.json().error]).toEqual([409, "code_mismatch"]);
    expect((await call("POST", "/admin/pairing/approve", {})).status).toBe(400);
    expect((await call("POST", "/admin/pairing/reject", { id: "x" })).json()).toEqual({ rejected: false });
  });

  it("has nothing to hand out without an API key", async () => {
    const { call } = await startAdmin();
    const res = await call("POST", "/admin/pairing/tickets");
    expect([res.status, res.json().error]).toEqual([409, "pairing_unavailable"]);
  });

  it("reports status", async () => {
    const { call } = await startAdmin();
    const res = await call("GET", "/admin/status");
    expect(res.status).toBe(200);
    expect(res.json()).toMatchObject({
      adminApiVersion: 1,
      version: "1.2.3",
      port: 8765,
      supervised: false,
      apiKeySource: "stored",
      safeMode: false,
      restartRequired: false,
      sessions: 2,
      clients: 1,
    });
  });

  it("saves settings and reports that a restart is needed", async () => {
    const { call, configPath } = await startAdmin();
    const saved = await call("PUT", "/admin/config", {
      settings: { allowedDirs: ["/a"], antigravityApiKey: "fixture-key" },
    });
    expect(saved.status).toBe(200);
    expect(saved.body).not.toContain("fixture-key");
    expect(saved.json().restartRequired).toBe(true);
    expect(JSON.parse(await readFile(configPath, "utf8")).settings).toEqual({
      allowedDirs: ["/a"],
      antigravityApiKey: "fixture-key",
    });

    const view = (await call("GET", "/admin/config")).json();
    const dirs = view.settings.find((s: any) => s.key === "allowedDirs");
    expect(dirs).toMatchObject({
      value: ["/home/u"],
      fileValue: ["/a"],
      source: "default",
    });
    expect((await call("GET", "/admin/status")).json().restartRequired).toBe(true);

    const cleared = await call("PUT", "/admin/config", {
      settings: { allowedDirs: null, antigravityApiKey: null },
    });
    expect(cleared.json().restartRequired).toBe(false);
  });

  it("applies live settings on save and asks for a restart only for the rest", async () => {
    const env: NodeJS.ProcessEnv = {};
    const { call } = await startAdmin({ env, live: true });
    const live = await call("PUT", "/admin/config", {
      settings: { allowedDirs: ["/tmp/x"], allowClaudeOAuth: true },
    });
    expect(live.json().restartRequired).toBe(false);
    expect(env.BRIDGE_ALLOWED_DIRS).toBe("/tmp/x");
    expect(env.BRIDGE_ALLOW_CLAUDE_OAUTH).toBe("1");
    const dirs = live.json().settings.find((s: any) => s.key === "allowedDirs");
    expect(dirs).toMatchObject({ value: ["/tmp/x"], source: "file", live: true });
    expect((await call("GET", "/admin/status")).json().restartRequired).toBe(false);

    const mixed = await call("PUT", "/admin/config", {
      settings: { port: 9001, allowClaudeOAuth: null },
    });
    expect(mixed.json().restartRequired).toBe(true);
    expect(env.BRIDGE_ALLOW_CLAUDE_OAUTH).toBeUndefined();
    expect(env.BRIDGE_PORT).toBeUndefined();
  });

  it("applies nothing live in safe mode", async () => {
    const env: NodeJS.ProcessEnv = {};
    const { call } = await startAdmin({ env, live: true, safeMode: true });
    const saved = await call("PUT", "/admin/config", {
      settings: { allowedDirs: ["/tmp/x"] },
    });
    expect(saved.json().restartRequired).toBe(true);
    expect(env.BRIDGE_ALLOWED_DIRS).toBeUndefined();
    expect(
      saved.json().settings.find((s: any) => s.key === "allowedDirs").live,
    ).toBe(false);
  });

  it("rejects invalid settings without writing", async () => {
    const { call, configPath } = await startAdmin();
    const res = await call("PUT", "/admin/config", {
      settings: { port: 0, host: "ok" },
    });
    expect(res.status).toBe(400);
    expect(res.json().errors).toHaveProperty("port");
    await expect(readFile(configPath, "utf8")).rejects.toThrow();
    expect((await call("PUT", "/admin/config", undefined)).status).toBe(400);
  });

  it("restarts only when something will start the Bridge again", async () => {
    const manual = await startAdmin();
    const refused = await manual.call("POST", "/admin/restart");
    expect(refused.status).toBe(409);
    expect(refused.json()).toEqual({ error: "not_supervised" });
    expect(manual.restart).not.toHaveBeenCalled();
    server?.close();

    const supervised = await startAdmin({
      env: { CCPOCKET_BRIDGE_SUPERVISED: "1" },
    });
    expect((await supervised.call("POST", "/admin/restart")).status).toBe(202);
    await vi.waitFor(() => expect(supervised.restart).toHaveBeenCalledOnce());
  });

  it("waits with the restart until nothing is running", async () => {
    const work = { ...NO_WORK, working: 1 };
    const restartWhenIdle = vi.fn();
    const idleRestart = new IdleRestart(() => work, restartWhenIdle);
    const body = { whenIdle: true, maxWaitMinutes: 30 };
    const manual = await startAdmin({ idleRestart });
    expect((await manual.call("POST", "/admin/restart", body)).status).toBe(409);
    expect(idleRestart.status()).toBeUndefined();
    server?.close();

    const { call, restart } = await startAdmin({
      env: { CCPOCKET_BRIDGE_SUPERVISED: "1" },
      idleRestart,
    });
    for (const invalid of [
      { whenIdle: "yes" },
      { maxWaitMinutes: 30 },
      { whenIdle: true, maxWaitMinutes: 0 },
      { whenIdle: true, maxWaitMinutes: "30" },
      { whenIdle: true, maxWaitMinutes: 1e9 },
      { whenIdel: true },
      [],
      null,
    ]) {
      expect((await call("POST", "/admin/restart", invalid)).status).toBe(400);
    }
    expect((await call("GET", "/admin/restart")).json()).toEqual({ pending: null });

    const before = Date.now();
    const answer = await call("POST", "/admin/restart", body);
    expect(answer.status).toBe(202);
    expect(answer.json()).toMatchObject({ restarting: false, pending: { work } });
    const { pending } = (await call("GET", "/admin/restart")).json();
    expect(pending.deadline).toBeGreaterThanOrEqual(before + 30 * 60_000);

    const cancel = () => call("POST", "/admin/restart/cancel");
    expect((await cancel()).json()).toEqual({ canceled: true });
    expect((await cancel()).json()).toEqual({ canceled: false });
    expect((await call("GET", "/admin/restart", undefined, {})).status).toBe(403);
    expect(restart).not.toHaveBeenCalled();
    expect(restartWhenIdle).not.toHaveBeenCalled();
  });

  it("replaces a stored API key but not a configured one", async () => {
    const stored = await startAdmin();
    const res = await stored.call("POST", "/admin/api-key/rotate");
    expect(res.json()).toEqual({ restartRequired: true });
    expect((await readFile(stored.apiKeyFile, "utf8")).trim().length)
      .toBeGreaterThan(20);
    server?.close();

    const configured = await startAdmin({ apiKeySource: "configured" });
    expect((await configured.call("POST", "/admin/api-key/rotate")).status)
      .toBe(409);
    await expect(readFile(configured.apiKeyFile, "utf8")).rejects.toThrow();
  });

  it("returns recent logs", async () => {
    const { call } = await startAdmin();
    expect((await call("GET", "/admin/logs?limit=10")).json()).toEqual({
      entries: [{ time: 1, level: "info", message: "hello" }],
    });
    expect((await call("GET", "/admin/nope")).status).toBe(404);
  });
});
