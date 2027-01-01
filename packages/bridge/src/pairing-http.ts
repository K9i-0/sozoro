import type { IncomingMessage, ServerResponse } from "node:http";
import { PairingError, type PairingManager } from "./pairing.js";

const MAX_BODY_BYTES = 4096;
const BODY_TIMEOUT_MS = 10_000;

function sendJson(res: ServerResponse, status: number, body: unknown): void {
  if (res.headersSent || res.destroyed) return;
  res.writeHead(status, {
    "Content-Type": "application/json",
    "Cache-Control": "no-store",
  });
  res.end(JSON.stringify(body));
}

async function readBody(
  req: IncomingMessage,
): Promise<Record<string, unknown>> {
  const deadline = setTimeout(() => req.destroy(), BODY_TIMEOUT_MS);
  deadline.unref();
  try {
    const chunks: Buffer[] = [];
    let size = 0;
    for await (const chunk of req) {
      size += (chunk as Buffer).length;
      if (size > MAX_BODY_BYTES) throw new PairingError("bad_request");
      chunks.push(chunk as Buffer);
    }
    const body: unknown = JSON.parse(Buffer.concat(chunks).toString("utf8"));
    if (body === null || typeof body !== "object" || Array.isArray(body)) {
      throw new PairingError("bad_request");
    }
    return body as Record<string, unknown>;
  } catch (err) {
    throw err instanceof PairingError ? err : new PairingError("bad_request");
  } finally {
    clearTimeout(deadline);
  }
}

const STATUS = {
  bad_request: 400,
  ticket_invalid: 410,
  request_invalid: 410,
  too_many_requests: 429,
} as const;

/**
 * Handle `POST /pair/*`, which a device without the API key uses to get it.
 * Returns false for other requests. Must run before the CORS headers are
 * attached; web pages are refused, they have no business asking for a key.
 */
export function handlePairingRequest(
  req: IncomingMessage,
  res: ServerResponse,
  pairing: PairingManager | null,
): boolean {
  const path = (req.url ?? "").split("?", 1)[0];
  if (!path.startsWith("/pair/") || req.method !== "POST") return false;
  if (req.headers.origin !== undefined) {
    sendJson(res, 403, { error: "forbidden" });
    return true;
  }
  if (!pairing) {
    sendJson(res, 409, { error: "pairing_unavailable" });
    return true;
  }
  const address = (req.socket.remoteAddress ?? "").replace(/^::ffff:/, "");
  const action = {
    "/pair/redeem": (body: Record<string, unknown>) => pairing.redeem(body),
    "/pair/request": (body: Record<string, unknown>) =>
      pairing.request(body, address),
    "/pair/confirm": (body: Record<string, unknown>) => pairing.confirm(body),
    "/pair/result": (body: Record<string, unknown>) => pairing.result(body),
  }[path];
  if (!action) {
    sendJson(res, 404, { error: "not_found" });
    return true;
  }
  readBody(req)
    .then((body) => sendJson(res, 200, action(body)))
    .catch((err: unknown) => {
      if (err instanceof PairingError) {
        sendJson(res, STATUS[err.code], { error: err.code });
      } else {
        console.error("[pairing] Request failed:", err);
        sendJson(res, 500, { error: "internal" });
      }
    });
  return true;
}
