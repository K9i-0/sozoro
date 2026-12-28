import { homedir } from "node:os";
import { join } from "node:path";

const DEFAULT_CODEX_APP_SERVER_PORT = "8767";
const FALLBACK_CODEX_APP_SERVER_PORT = "8768";
/** Environment variable the join command hands the token to Codex CLI in. */
const CODEX_REMOTE_TOKEN_ENV = "CODEX_REMOTE_TOKEN";

export type CodexAppServerMode = "private" | "managed" | "external";

export function defaultCodexAppServerPort(bridgePort?: string): string {
  return bridgePort?.trim() === DEFAULT_CODEX_APP_SERVER_PORT
    ? FALLBACK_CODEX_APP_SERVER_PORT
    : DEFAULT_CODEX_APP_SERVER_PORT;
}

export function defaultCodexSharedAppServerUrl(bridgePort?: string): string {
  return `ws://127.0.0.1:${defaultCodexAppServerPort(bridgePort)}`;
}

export function readCodexSharedAppServerUrl(
  env: NodeJS.ProcessEnv = process.env,
): string | undefined {
  return (
    env.BRIDGE_CODEX_SHARED_APP_SERVER_URL?.trim() ||
    env.BRIDGE_CODEX_APP_SERVER_URL?.trim() ||
    undefined
  );
}

export function readCodexAppServerMode(
  env: NodeJS.ProcessEnv = process.env,
): CodexAppServerMode {
  const raw = env.BRIDGE_CODEX_APP_SERVER_MODE;
  if (raw === "managed" || raw === "external") return raw;
  return "private";
}

export function resolveCodexSharedAppServerUrl(
  mode: CodexAppServerMode,
  env: NodeJS.ProcessEnv = process.env,
): string | undefined {
  const explicit = readCodexSharedAppServerUrl(env);
  if (explicit) return explicit;
  if (mode !== "managed") return undefined;

  const legacyPort = env.BRIDGE_CODEX_APP_SERVER_PORT?.trim();
  if (legacyPort) return `ws://127.0.0.1:${legacyPort}`;

  return defaultCodexSharedAppServerUrl(env.BRIDGE_PORT);
}

/**
 * Where a `managed` Bridge stores the bearer token of the app-server it
 * started, readable only by the Bridge's user. The app-server listens on
 * loopback TCP, which every local user can reach; the token is what keeps
 * them out. One file per app-server port, like the pairing secret.
 */
export function codexAppServerTokenPath(url: string, home = homedir()): string {
  let port = "";
  try {
    port = new URL(url).port;
  } catch {
    // Not a URL: fall through to the default name.
  }
  return join(home, ".ccpocket", `codex-app-server-token-${port || "default"}`);
}

/**
 * `codex <args> --remote <url>` for a terminal on the Bridge host. The
 * app-server of `managed` mode requires its token, which the command reads
 * from the token file so that the secret itself is never shown or copied.
 */
export function codexCliRemoteCommand(
  args: string,
  mode: CodexAppServerMode,
  url: string,
  platform: NodeJS.Platform = process.platform,
  home = homedir(),
): string {
  const command = `codex ${args} --remote ${url}`;
  if (mode !== "managed") return command;

  const tokenPath = codexAppServerTokenPath(url, home);
  const withToken = `${command} --remote-auth-token-env ${CODEX_REMOTE_TOKEN_ENV}`;
  if (platform === "win32") {
    // PowerShell
    return `$env:${CODEX_REMOTE_TOKEN_ENV} = (Get-Content -Raw '${tokenPath.replaceAll("'", "''")}').Trim(); ${withToken}`;
  }
  return `${CODEX_REMOTE_TOKEN_ENV}="$(cat '${tokenPath.replaceAll("'", "'\\''")}')" ${withToken}`;
}

export function codexCliJoinTarget(
  threadId: string,
  env: NodeJS.ProcessEnv = process.env,
  platform: NodeJS.Platform = process.platform,
  home = homedir(),
): { url: string; command: string } | undefined {
  const mode = readCodexAppServerMode(env);
  if (mode === "private") return undefined;

  const url = resolveCodexSharedAppServerUrl(mode, env);
  if (!url) return undefined;

  return {
    url,
    command: codexCliRemoteCommand(
      `resume ${threadId}`,
      mode,
      url,
      platform,
      home,
    ),
  };
}
