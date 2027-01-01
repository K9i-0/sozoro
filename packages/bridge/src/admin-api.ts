import { randomBytes } from "node:crypto";
import { chmod, mkdir, writeFile } from "node:fs/promises";
import type { IncomingMessage, ServerResponse } from "node:http";
import { dirname } from "node:path";
import {
  apiKeyPath,
  isLocalPairingRequest,
  type ApiKeySource,
} from "./bridge-auth.js";
import {
  bridgeConfigPath,
  describeBridgeConfig,
  mergeBridgeSettings,
  readBridgeConfigFile,
  writeBridgeConfigFile,
  type AppliedBridgeConfig,
  type BridgeSettings,
} from "./bridge-config.js";
import type { IdleRestart } from "./idle-restart.js";
import type { LogBuffer } from "./log-buffer.js";
import { readBrandEnv } from "./env.js";
import type { PairingManager } from "./pairing.js";

/**
 * Local management API (`/admin/*`) used by the desktop app on the same
 * machine. It can change what the Bridge may access, so it is deliberately not
 * reachable with the API key that paired phones hold: every request must pass
 * the same checks as `/pairing` (loopback peer, loopback Host, no Origin, and
 * the per-start pairing secret that only the Bridge's OS user can read).
 * See docs/design/local-bridge-management.md.
 */
export const ADMIN_API_VERSION = 1;

const MAX_BODY_BYTES = 64 * 1024;

/** Set by launchers that restart the Bridge when it exits. */
export const SUPERVISED_ENV = "SOZORO_BRIDGE_SUPERVISED";
/** Legacy supervised env var still accepted for existing launchers. */
export const LEGACY_SUPERVISED_ENV = "CCPOCKET_BRIDGE_SUPERVISED";
/** Set by launchers to start without the saved settings (see index.ts). */
export const SAFE_MODE_ENV = "SOZORO_BRIDGE_SAFE_MODE";
/** Legacy safe mode env var still accepted for existing launchers. */
export const LEGACY_SAFE_MODE_ENV = "CCPOCKET_BRIDGE_SAFE_MODE";
/** Label of the service written by `sozoro-bridge setup` (KeepAlive). */
const SETUP_LAUNCHD_LABEL = "com.ccpocket.bridge";

/** Whether something will start the Bridge again after it exits. */
export function isSupervised(env: NodeJS.ProcessEnv = process.env): boolean {
  return (
    readBrandEnv("BRIDGE_SUPERVISED", env) === "1" ||
    env.XPC_SERVICE_NAME === SETUP_LAUNCHD_LABEL
  );
}

/** Whether the launcher started the Bridge in safe mode. */
export function isSafeMode(env: NodeJS.ProcessEnv = process.env): boolean {
  return readBrandEnv("BRIDGE_SAFE_MODE", env) === "1";
}

export interface AdminContext {
  pairingSecret: string | null;
  port: number;
  version: string;
  startedAt: number;
  appliedConfig: AppliedBridgeConfig;
  apiKeySource: ApiKeySource;
  /** The saved settings were ignored for this run. */
  safeMode?: boolean;
  logs: LogBuffer;
  /** Null when there is no key to hand out (auth off, demo mode). */
  pairing?: PairingManager | null;
  counts: () => { sessions: number; clients: number };
  /**
   * Apply what the running Bridge can take from the saved settings, and
   * record it in [appliedConfig]. Not called in safe mode.
   */
  applyLiveConfig?: (saved: BridgeSettings) => void;
  /** Exit so the supervisor starts a fresh Bridge. */
  restart: () => void;
  /** Restarts once nothing is running. Undefined until the Bridge listens. */
  idleRestart?: IdleRestart;
  env?: NodeJS.ProcessEnv;
  configPath?: string;
  apiKeyFile?: string;
}

function sendJson(res: ServerResponse, status: number, body: unknown): void {
  res.writeHead(status, {
    "Content-Type": "application/json",
    "Cache-Control": "no-store",
  });
  res.end(JSON.stringify(body));
}

async function readBody(req: IncomingMessage): Promise<string> {
  const chunks: Buffer[] = [];
  let size = 0;
  for await (const chunk of req) {
    size += (chunk as Buffer).length;
    if (size > MAX_BODY_BYTES) throw new Error("body too large");
    chunks.push(chunk as Buffer);
  }
  return Buffer.concat(chunks).toString("utf8");
}

async function readJsonBody(req: IncomingMessage): Promise<unknown> {
  return JSON.parse(await readBody(req));
}

/** At most a week. Longer timers are a mistake rather than a wish. */
const MAX_RESTART_WAIT_MINUTES = 7 * 24 * 60;

/** Null for an invalid body. Without one, the Bridge restarts at once. */
async function readRestartOptions(
  req: IncomingMessage,
): Promise<{ whenIdle: boolean; maxWaitMs?: number } | null> {
  let body: unknown;
  try {
    const text = await readBody(req);
    // The desktop app sends no body.
    if (!text) return { whenIdle: false };
    body = JSON.parse(text);
  } catch {
    return null;
  }
  if (body === null || typeof body !== "object" || Array.isArray(body)) return null;
  const { whenIdle = false, maxWaitMinutes, ...unknown } = body as Record<string, unknown>;
  // A mistyped option must not restart the Bridge at once.
  if (Object.keys(unknown).length > 0) return null;
  if (typeof whenIdle !== "boolean") return null;
  if (maxWaitMinutes === undefined) return { whenIdle };
  if (
    !whenIdle ||
    typeof maxWaitMinutes !== "number" ||
    !(maxWaitMinutes > 0 && maxWaitMinutes <= MAX_RESTART_WAIT_MINUTES)
  ) {
    return null;
  }
  return { whenIdle, maxWaitMs: maxWaitMinutes * 60_000 };
}

/**
 * Handle an `/admin/*` request. Returns false for other paths. Must run before
 * CORS headers are attached so a browser can never read a response.
 */
export function handleAdminRequest(
  req: IncomingMessage,
  res: ServerResponse,
  ctx: AdminContext,
): boolean {
  const rawUrl = req.url ?? "/";
  if (!rawUrl.startsWith("/admin/")) return false;
  let url: URL;
  try {
    url = new URL(rawUrl, "http://localhost");
  } catch {
    return false;
  }
  if (!url.pathname.startsWith("/admin/")) return false;

  if (!isLocalPairingRequest(req, ctx.pairingSecret)) {
    res.writeHead(403, { "Content-Type": "text/plain" });
    res.end("Forbidden");
    return true;
  }

  route(req, res, ctx, url).catch((err) => {
    if (!res.headersSent) sendJson(res, 500, { error: String(err) });
  });
  return true;
}

async function route(
  req: IncomingMessage,
  res: ServerResponse,
  ctx: AdminContext,
  url: URL,
): Promise<void> {
  const env = ctx.env ?? process.env;
  const configPath = ctx.configPath ?? bridgeConfigPath(env);
  const key = `${req.method} ${url.pathname}`;

  const configView = async () =>
    describeBridgeConfig(
      ctx.appliedConfig,
      (await readBridgeConfigFile(configPath)).settings,
      configPath,
      !ctx.safeMode && ctx.applyLiveConfig !== undefined,
    );

  switch (key) {
    case "GET /admin/status": {
      sendJson(res, 200, {
        adminApiVersion: ADMIN_API_VERSION,
        version: ctx.version,
        port: ctx.port,
        pid: process.pid,
        startedAt: ctx.startedAt,
        supervised: isSupervised(env),
        apiKeySource: ctx.apiKeySource,
        safeMode: ctx.safeMode ?? false,
        restartRequired: (await configView()).restartRequired,
        ...ctx.counts(),
      });
      return;
    }

    case "GET /admin/config":
      sendJson(res, 200, await configView());
      return;

    case "PUT /admin/config": {
      let body: unknown;
      try {
        body = await readJsonBody(req);
      } catch {
        sendJson(res, 400, { error: "invalid_body" });
        return;
      }
      const patch =
        body !== null && typeof body === "object"
          ? (body as { settings?: unknown }).settings
          : undefined;
      const current = (await readBridgeConfigFile(configPath)).settings;
      const merged = mergeBridgeSettings(current, patch);
      if (!merged.ok) {
        sendJson(res, 400, { error: "invalid_settings", errors: merged.errors });
        return;
      }
      await writeBridgeConfigFile(merged.settings, configPath);
      console.log("[bridge] Settings saved from the local management API");
      // Safe mode runs on defaults on purpose: the saved settings are the
      // ones that kept the Bridge from starting.
      if (!ctx.safeMode) ctx.applyLiveConfig?.(merged.settings);
      sendJson(res, 200, await configView());
      return;
    }

    case "POST /admin/api-key/rotate": {
      // A key given by env/flag is not ours to replace; no key means auth is off.
      if (ctx.apiKeySource === "configured" || ctx.apiKeySource === "disabled") {
        sendJson(res, 409, { error: `api_key_${ctx.apiKeySource}` });
        return;
      }
      const path = ctx.apiKeyFile ?? apiKeyPath();
      const apiKey = randomBytes(24).toString("base64url");
      await mkdir(dirname(path), { recursive: true, mode: 0o700 });
      await writeFile(path, `${apiKey}\n`, { mode: 0o600 });
      await chmod(path, 0o600);
      console.log(
        "[bridge] API key replaced from the local management API; it applies after a restart",
      );
      sendJson(res, 200, { restartRequired: true });
      return;
    }

    case "GET /admin/restart":
      sendJson(res, 200, { pending: ctx.idleRestart?.status() ?? null });
      return;

    case "POST /admin/restart/cancel":
      sendJson(res, 200, { canceled: ctx.idleRestart?.cancel() ?? false });
      return;

    case "POST /admin/restart": {
      if (!isSupervised(env)) {
        sendJson(res, 409, { error: "not_supervised" });
        return;
      }
      const options = await readRestartOptions(req);
      if (!options) {
        sendJson(res, 400, { error: "invalid_body" });
        return;
      }
      if (options.whenIdle) {
        if (!ctx.idleRestart) {
          sendJson(res, 503, { error: "starting" });
          return;
        }
        const pending = ctx.idleRestart.start(options.maxWaitMs);
        console.log("[bridge] Restart requested for when nothing is running");
        sendJson(res, 202, { restarting: false, pending });
        return;
      }
      sendJson(res, 202, { restarting: true });
      console.log("[bridge] Restart requested from the local management API");
      // Let the response flush before the process exits.
      res.once("finish", () => setTimeout(ctx.restart, 100));
      return;
    }

    case "POST /admin/pairing/tickets":
    case "GET /admin/pairing/requests":
    case "POST /admin/pairing/approve":
    case "POST /admin/pairing/reject":
      await routePairing(key, req, res, ctx.pairing ?? null, url);
      return;

    case "GET /admin/logs": {
      const limit = Number(url.searchParams.get("limit") ?? "500");
      sendJson(res, 200, {
        entries: ctx.logs.tail(
          Number.isSafeInteger(limit) && limit > 0 ? limit : 500,
        ),
      });
      return;
    }

    default:
      sendJson(res, 404, { error: "not_found" });
  }
}

/**
 * Pairing new devices (docs/design/secure-pairing.md). Approving one hands out
 * the API key, so like the rest of `/admin` this is for this machine only.
 */
async function routePairing(
  key: string,
  req: IncomingMessage,
  res: ServerResponse,
  pairing: PairingManager | null,
  url: URL,
): Promise<void> {
  if (!pairing) {
    sendJson(res, 409, { error: "pairing_unavailable" });
    return;
  }
  if (key === "POST /admin/pairing/tickets") {
    sendJson(res, 200, pairing.createTicket());
    return;
  }
  if (key === "GET /admin/pairing/requests") {
    const ticket = url.searchParams.get("ticket");
    sendJson(res, 200, {
      requests: pairing.pending(),
      ...(ticket === null ? {} : { ticket: pairing.ticketStatus(ticket) }),
    });
    return;
  }
  let body: { code?: unknown; id?: unknown } | null = null;
  try {
    const parsed = await readJsonBody(req);
    if (parsed !== null && typeof parsed === "object") body = parsed;
  } catch {
    // Answered below.
  }
  if (key === "POST /admin/pairing/approve" && typeof body?.code === "string") {
    const device = pairing.approve(body.code);
    if (device) sendJson(res, 200, { device });
    else sendJson(res, 409, { error: "code_mismatch" });
    return;
  }
  if (key === "POST /admin/pairing/reject" && typeof body?.id === "string") {
    sendJson(res, 200, { rejected: pairing.reject(body.id) });
    return;
  }
  sendJson(res, 400, { error: "invalid_body" });
}
