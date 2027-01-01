import {
  PAIRING_SECRET_HEADER,
  pairingSecretPath,
  readPairingSecret,
} from "./bridge-auth.js";
import {
  bridgeCommand,
  buildConnectionUrl,
  printPairingInfo,
  type PairingConnection,
} from "./startup-info.js";

export interface PairingResponse {
  auth: "required" | "none";
  connections: (Omit<PairingConnection, "deepLink"> & {
    deepLink?: string;
  })[];
  wsUrl: string | null;
  deepLink: string | null;
  token: string | null;
}

export type FetchPairingResult =
  | { ok: true; pairing: PairingResponse }
  | { ok: false; message: string };

/** Fetch pairing info from a Bridge running on this machine. */
export async function fetchLocalPairing(
  port: number,
  fetchImpl: typeof fetch = fetch,
  readSecret: () => Promise<string | null> = () =>
    readPairingSecret(pairingSecretPath(port)),
): Promise<FetchPairingResult> {
  const secret = await readSecret();
  if (!secret) {
    return {
      ok: false,
      message:
        "No pairing secret found in ~/.ccpocket. Run this command as the user that runs the Bridge, after restarting it with the latest version.",
    };
  }

  let response: Response;
  try {
    response = await fetchImpl(`http://127.0.0.1:${port}/pairing`, {
      headers: { [PAIRING_SECRET_HEADER]: secret },
      signal: AbortSignal.timeout(5000),
    });
  } catch {
    return {
      ok: false,
      message:
        `No Bridge is responding on port ${port}. Start it first, or pass --port <port>.`,
    };
  }

  if (response.status === 404) {
    return {
      ok: false,
      message:
        "The running Bridge is too old to report pairing info. Restart it with the latest version and try again.",
    };
  }
  if (response.status === 403) {
    return {
      ok: false,
      message:
        "The running Bridge rejected the pairing secret. Run this command as the user that runs the Bridge, or restart the Bridge if another Bridge was started since.",
    };
  }
  if (!response.ok) {
    return {
      ok: false,
      message: `The running Bridge refused the pairing request (HTTP ${response.status}).`,
    };
  }

  try {
    return { ok: true, pairing: (await response.json()) as PairingResponse };
  } catch {
    return { ok: false, message: "The running Bridge returned invalid pairing info." };
  }
}

/** Call the management API of the Bridge on this machine. */
export async function callLocalAdmin(
  port: number,
  method: "GET" | "POST",
  path: string,
  body?: unknown,
): Promise<{ status: number; body: Record<string, unknown> }> {
  const secret = await readPairingSecret(pairingSecretPath(port));
  const response = await fetch(`http://127.0.0.1:${port}${path}`, {
    method,
    headers: {
      [PAIRING_SECRET_HEADER]: secret ?? "",
      ...(body === undefined ? {} : { "Content-Type": "application/json" }),
    },
    ...(body === undefined ? {} : { body: JSON.stringify(body) }),
    signal: AbortSignal.timeout(5000),
  });
  const json: unknown = await response.json().catch(() => null);
  return {
    status: response.status,
    body:
      json !== null && typeof json === "object"
        ? (json as Record<string, unknown>)
        : {},
  };
}

async function createTicket(
  port: number,
): Promise<{ secret: string; expiresAt: number } | undefined> {
  const { status, body } = await callLocalAdmin(
    port,
    "POST",
    "/admin/pairing/tickets",
  ).catch(() => ({ status: 0, body: {} as Record<string, unknown> }));
  return status === 200 &&
    typeof body.secret === "string" &&
    typeof body.expiresAt === "number"
    ? { secret: body.secret, expiresAt: body.expiresAt }
    : undefined;
}

export interface QrCommandOptions {
  /** Show the address only, for the camera app and older app versions. */
  link?: boolean;
  showApiKey?: boolean;
}

export async function runQrCommand(
  port: number,
  options: QrCommandOptions = {},
): Promise<number> {
  const result = await fetchLocalPairing(port);
  if (!result.ok) {
    console.error(`ERROR: ${result.message}`);
    return 1;
  }

  const { pairing } = result;
  if (!pairing.deepLink) {
    console.error(
      "ERROR: No reachable network address found. Connect to a LAN or Tailscale, or set BRIDGE_PUBLIC_WS_URL.",
    );
    return 1;
  }

  // Older Bridges have no tickets: their QR code carries the address only.
  const ticket = pairing.token ? await createTicket(port) : undefined;
  await printPairingInfo({
    auth: ticket ? pairing.auth : "none",
    port,
    ...(ticket && !options.link ? { ticket } : {}),
    // Bridges before 1.104.0 return no per-connection deep link.
    connections: pairing.connections.map((connection) => ({
      ...connection,
      deepLink: buildConnectionUrl(connection.wsUrl),
    })),
    wsUrl: pairing.wsUrl ?? undefined,
    deepLink: pairing.wsUrl ? buildConnectionUrl(pairing.wsUrl) : undefined,
    demoMode: false,
  });

  if (pairing.token && (options.showApiKey || !ticket)) {
    // Devices that cannot pair otherwise take the key directly.
    console.log(`  API key: ${pairing.token}\n`);
  } else if (pairing.token) {
    console.log(
      `  To type the API key instead: ${bridgeCommand("qr --show-api-key", port)}\n`,
    );
  }

  if (pairing.auth === "none") {
    console.warn(
      "[bridge] WARNING: this Bridge has no API key. Anyone who can reach it can control your agents.",
    );
  }
  return 0;
}
