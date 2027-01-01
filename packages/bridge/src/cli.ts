#!/usr/bin/env node
// Keep this import first: see windows-exe-search-startup.ts.
import "./windows-exe-search-startup.js";
import { setupProxy } from "./proxy.js";
import { platform } from "node:os";
import { startServer } from "./index.js";
import { getPackageVersion } from "./version.js";
import { hasFlag, parseCliArgs, parseFlag } from "./cli-args.js";

function startupErrorMessage(err: unknown): string {
  return err instanceof Error ? err.message : String(err);
}

const RESTART_FLAGS = new Set(["port", "when-idle", "max-wait", "status", "cancel"]);

const args = process.argv.slice(2);
const parsed = parseCliArgs(args);

function printHelp(): void {
  console.log(`sozoro-bridge

Usage:
  sozoro-bridge [options]
  sozoro-bridge <command> [options]

Commands:
  help                  Show this help
  version               Show the installed Bridge version
  doctor [--json]       Check the local Bridge environment
  qr [--port <port>] [--link] [--show-api-key]
                        Show a one-time pairing QR code of the Bridge running on
                        this machine, for the scanner inside Sozoro. --link shows
                        the address only, for the camera app and older Sozoro
                        versions. --show-api-key also prints the API key
  approve [<code>] [--port <port>]
                        Let a device that shows a 6-digit code connect
  restart [--when-idle [--max-wait <minutes>]] [--port <port>]
                        Restart the Bridge running on this machine; a service
                        set up with npx then starts the newest version.
                        --when-idle waits until no agent is working. With
                        --max-wait, it restarts after that time in any case
  restart --status | --cancel
                        Show or cancel a restart that is waiting
  setup [options]       Register Bridge as a macOS launchd or Linux systemd service
  trust-hooks [<project>] [--yes | --revoke]
                        Show the .gtrconfig hooks and copy rules and the
                        .worktreeinclude patterns of a project (default: current
                        directory) and approve them for its worktrees. --yes
                        approves without asking; --revoke removes the approval
  trust-claude-project <directory> [--revoke]
                        Let Claude sessions in <directory> load its own Claude
                        settings (.claude/settings.json hooks, .mcp.json
                        servers, CLAUDE.md). They can run commands on this
                        machine, so review them first. --revoke undoes it
  trust-claude-project --list
                        Show the directories trusted this way

Options:
  -h, --help            Show this help
  -v, --version         Show the installed Bridge version
      --port <port>     WebSocket port (default: 8765)
      --host <host>     Bind address (default: 0.0.0.0)
      --api-key <key>   Use this API key (default: generated and stored in
                         ~/.ccpocket/bridge-api-key)
      --insecure-no-auth
                         Disable API key authentication (not recommended)
      --public-ws-url <url>
                         Public ws:// or wss:// URL used in QR codes
      --codex-app-server-mode <mode>
                         Codex app-server mode: private, managed, or external
      --codex-shared-app-server-url <url>
                         Shared Codex app-server ws:// URL

Setup options:
      --uninstall       Remove the registered service
      setup persists --port, --host, --api-key, --public-ws-url,
      --insecure-no-auth, Codex app-server options, BRIDGE_ALLOWED_DIRS,
      BRIDGE_FILE_DOWNLOAD_ALLOW_ALL_PATHS, and
      BRIDGE_ALLOW_CLAUDE_OAUTH, BRIDGE_CODEX_ASSIST_MODEL, and
      BRIDGE_CODEX_ASSIST_REASONING_EFFORT

Configuration can also be provided with BRIDGE_PORT, BRIDGE_HOST,
BRIDGE_API_KEY, BRIDGE_ALLOWED_DIRS, BRIDGE_FILE_DOWNLOAD_ALLOW_ALL_PATHS, and
BRIDGE_PUBLIC_WS_URL. Claude subscription authentication can be explicitly
enabled with BRIDGE_ALLOW_CLAUDE_OAUTH=1. Codex app-server configuration can be provided with
BRIDGE_CODEX_APP_SERVER_MODE and BRIDGE_CODEX_SHARED_APP_SERVER_URL.
Codex assist calls can be configured with BRIDGE_CODEX_ASSIST_MODEL and
BRIDGE_CODEX_ASSIST_REASONING_EFFORT.`);
}

if (parsed.helpRequested) {
  printHelp();
} else if (parsed.versionRequested) {
  console.log(`sozoro-bridge ${getPackageVersion()}`);
} else if (parsed.command === "doctor") {
  // Configure global fetch proxy before any network calls
  setupProxy();
  // Doctor subcommand: check environment health
  const jsonOutput = hasFlag(parsed, "json");
  import("./doctor.js")
    .then(({ runDoctor, printReport }) =>
      runDoctor().then((report) => {
        if (jsonOutput) {
          console.log(JSON.stringify(report));
        } else {
          printReport(report);
        }
        process.exit(report.allRequiredPassed ? 0 : 1);
      }),
    )
    .catch((err) => {
      console.error("Doctor failed:", err);
      process.exit(1);
    });
} else if (parsed.command === "qr") {
  // Pairing QR for a running (often headless launchd/systemd) Bridge.
  // No proxy setup: this only talks to 127.0.0.1.
  Promise.all([import("./qr-command.js"), import("./bridge-port.js")])
    .then(([{ runQrCommand }, { parseBridgePort }]) => {
      const port = parseBridgePort(parseFlag(parsed, "port"));
      return runQrCommand(port, {
        link: hasFlag(parsed, "link"),
        showApiKey: hasFlag(parsed, "show-api-key"),
      });
    })
    .then((code) => process.exit(code))
    .catch((err) => {
      console.error(`ERROR: ${startupErrorMessage(err)}`);
      process.exit(1);
    });
} else if (parsed.command === "approve") {
  // Like qr: only talks to the Bridge on 127.0.0.1.
  Promise.all([import("./approve-command.js"), import("./bridge-port.js")])
    .then(([{ runApproveCommand }, { parseBridgePort }]) =>
      runApproveCommand(
        parseBridgePort(parseFlag(parsed, "port")),
        parsed.args.join(""),
      ),
    )
    .then((code) => process.exit(code))
    .catch((err) => {
      console.error(`ERROR: ${startupErrorMessage(err)}`);
      process.exit(1);
    });
} else if (parsed.command === "restart") {
  // Like qr: only talks to the Bridge on 127.0.0.1.
  // A mistyped --when-idle must not restart the Bridge at once.
  const unknown =
    parsed.args[0] ??
    [...parsed.flags.keys()]
      .filter((name) => !RESTART_FLAGS.has(name))
      .map((name) => `--${name}`)[0];
  if (unknown !== undefined) {
    console.error(`ERROR: Unknown option for restart: ${unknown}`);
    process.exit(1);
  }
  Promise.all([import("./restart-command.js"), import("./bridge-port.js")])
    .then(([{ runRestartCommand }, { parseBridgePort }]) =>
      runRestartCommand(parseBridgePort(parseFlag(parsed, "port")), {
        whenIdle: hasFlag(parsed, "when-idle"),
        maxWait: parseFlag(parsed, "max-wait"),
        status: hasFlag(parsed, "status"),
        cancel: hasFlag(parsed, "cancel"),
      }),
    )
    .then((code) => process.exit(code))
    .catch((err) => {
      console.error(`ERROR: ${startupErrorMessage(err)}`);
      process.exit(1);
    });
} else if (parsed.command === "trust-hooks") {
  // The only place a hook approval is recorded: here, by the person at this
  // machine. The running Bridge never approves hooks.
  import("./trust-hooks-command.js")
    .then(({ runTrustHooksCommand }) =>
      runTrustHooksCommand({
        projectPath: parsed.args[0],
        yes: hasFlag(parsed, "yes"),
        revoke: hasFlag(parsed, "revoke"),
      }),
    )
    .then((code) => process.exit(code))
    .catch((err) => {
      console.error(`ERROR: ${startupErrorMessage(err)}`);
      process.exit(1);
    });
} else if (parsed.command === "trust-claude-project") {
  // Host-only: the running Bridge reads this record and never writes it.
  import("./claude-trust-command.js")
    .then(({ runTrustClaudeProjectCommand }) =>
      process.exit(
        runTrustClaudeProjectCommand({
          directories: parsed.args,
          revoke: hasFlag(parsed, "revoke"),
          list: hasFlag(parsed, "list"),
        }),
      ),
    )
    .catch((err) => {
      console.error(`ERROR: ${startupErrorMessage(err)}`);
      process.exit(1);
    });
} else if (parsed.command === "setup") {
  // Service setup subcommand (platform-specific)
  const opts = {
    port: parseFlag(parsed, "port"),
    host: parseFlag(parsed, "host"),
    apiKey: parseFlag(parsed, "api-key"),
    publicWsUrl: parseFlag(parsed, "public-ws-url"),
    insecureNoAuth: hasFlag(parsed, "insecure-no-auth"),
    codexAppServerMode: parseFlag(parsed, "codex-app-server-mode"),
    codexSharedAppServerUrl: parseFlag(parsed, "codex-shared-app-server-url"),
    codexAppServerPort: parseFlag(parsed, "codex-app-server-port"),
    codexAppServerUrl: parseFlag(parsed, "codex-app-server-url"),
  };

  if (platform() === "darwin") {
    import("./setup-launchd.js")
      .then(({ setupLaunchd, uninstallLaunchd }) => {
        hasFlag(parsed, "uninstall")
          ? uninstallLaunchd()
          : setupLaunchd(opts);
      })
      .catch((err) => {
        console.error("Setup failed:", err);
        process.exit(1);
      });
  } else if (platform() === "linux") {
    import("./setup-systemd.js")
      .then(({ setupSystemd, uninstallSystemd }) => {
        hasFlag(parsed, "uninstall")
          ? uninstallSystemd()
          : setupSystemd(opts);
      })
      .catch((err) => {
        console.error("Setup failed:", err);
        process.exit(1);
      });
  } else {
    console.error(
      `ERROR: 'setup' is not supported on ${platform()}. Supported: macOS (launchd), Linux (systemd).`,
    );
    process.exit(1);
  }
} else {
  // Configure global fetch proxy before any network calls
  setupProxy();
  // Server mode: set env vars from CLI flags, then start
  const port = parseFlag(parsed, "port");
  const host = parseFlag(parsed, "host");
  const apiKey = parseFlag(parsed, "api-key");
  const publicWsUrl = parseFlag(parsed, "public-ws-url");
  const codexAppServerMode = parseFlag(parsed, "codex-app-server-mode");
  const codexSharedAppServerUrl = parseFlag(
    parsed,
    "codex-shared-app-server-url",
  );
  const codexAppServerPort = parseFlag(parsed, "codex-app-server-port");
  const codexAppServerUrl = parseFlag(parsed, "codex-app-server-url");

  if (port !== undefined) process.env.BRIDGE_PORT = port;
  if (host) process.env.BRIDGE_HOST = host;
  if (apiKey) process.env.BRIDGE_API_KEY = apiKey;
  if (publicWsUrl) process.env.BRIDGE_PUBLIC_WS_URL = publicWsUrl;
  if (codexAppServerMode) {
    process.env.BRIDGE_CODEX_APP_SERVER_MODE = codexAppServerMode;
  }
  if (codexAppServerPort) {
    process.env.BRIDGE_CODEX_APP_SERVER_PORT = codexAppServerPort;
  }
  if (codexSharedAppServerUrl) {
    process.env.BRIDGE_CODEX_SHARED_APP_SERVER_URL = codexSharedAppServerUrl;
  } else if (codexAppServerUrl) {
    process.env.BRIDGE_CODEX_APP_SERVER_URL = codexAppServerUrl;
  }
  if (hasFlag(parsed, "insecure-no-auth")) {
    process.env.BRIDGE_INSECURE_NO_AUTH = "1";
  }

  startServer().catch((err) => {
    console.error(`[bridge] Failed to start: ${startupErrorMessage(err)}`);
    process.exit(1);
  });
}
