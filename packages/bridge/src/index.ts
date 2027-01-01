// Keep this import first: see windows-exe-search-startup.ts.
import "./windows-exe-search-startup.js";
import { OpenSessions } from "./open-sessions.js";
import { handleResumeSession } from "./websocket/handlers/session-resume.js";
import { createServer } from "node:http";
import { getAntigravityConfig } from "./antigravity-process.js";
import { acpProvider } from "./acp-provider-registry.js";
import { homedir } from "node:os";
import { fileURLToPath } from "node:url";
import { setupProxy } from "./proxy.js";
import { BridgeWebSocketServer } from "./websocket.js";
import { ImageStore } from "./image-store.js";
import { MediaStore } from "./media-store.js";
import { UploadStore } from "./upload-store.js";
import { GalleryStore } from "./gallery-store.js";
import {
  bridgeCommand,
  buildPairingInfo,
  ONE_TIME_QR_NOTICE,
  printStartupInfo,
} from "./startup-info.js";
import {
  apiKeyPath,
  isAuthorizedHttpRequest,
  isLocalPairingRequest,
  pairingSecretPath,
  resolveApiKey,
  writePairingSecret,
} from "./bridge-auth.js";
import { CHALLENGE_PATH, ChallengeAuthenticator } from "./challenge-auth.js";
import { PairingManager } from "./pairing.js";
import { handlePairingRequest } from "./pairing-http.js";
import { ProjectHistory } from "./project-history.js";
import { WorkspaceStore } from "./workspace-store.js";
import { getPackageName, getVersionInfo } from "./version.js";
import { legacyPackageDeprecationNotice } from "./distribution.js";
import { fetchAllUsage } from "./usage.js";
import { readBrandEnv } from "./env.js";
import { TokenUsageStore, tokenUsageFileForPort } from "./token-usage-store.js";
import { scanPastTokenUsage } from "./token-usage-import.js";
import { runDoctor } from "./doctor.js";
import { getCachedToolsReport } from "./tools.js";
import { handleAdminRequest, isSafeMode } from "./admin-api.js";
import { IdleRestart, NO_WORK } from "./idle-restart.js";
import { guardRequestListener } from "./http-guard.js";
import {
  applyBridgeConfig,
  applyLiveBridgeSettings,
  readBridgeConfigFile,
  safeModeBridgeSettings,
  type BridgeSettings,
} from "./bridge-config.js";
import { applyLiveSetting } from "./live-settings.js";
import { LogBuffer } from "./log-buffer.js";
import { DebugTraceStore } from "./debug-trace-store.js";
import { RecordingStore } from "./recording-store.js";
import { FirebaseAuthClient } from "./firebase-auth.js";
import { PromptHistoryBackupStore } from "./prompt-history-backup.js";
import {
  promptHistoryStoreFileForPort,
  PromptHistoryStore,
} from "./prompt-history-store.js";
import {
  directoryListWarnings,
  parseAllowedDirectories,
} from "./path-utils.js";
import { parseBridgePort } from "./bridge-port.js";
import { listenForStartup } from "./server-listen.js";

function startupErrorMessage(err: unknown): string {
  return err instanceof Error ? err.message : String(err);
}

function positiveEnvInt(name: string, fallback: number): number {
  const value = Number(process.env[name]);
  return Number.isSafeInteger(value) && value > 0 ? value : fallback;
}

export async function startServer() {
  const logBuffer = new LogBuffer();
  logBuffer.install();

  if (process.platform === "win32") {
    // Set by windows-exe-search-startup.ts, or already by the user.
    console.log(
      "[bridge] Windows: NoDefaultCurrentDirectoryInExePath is set, so git and the agent CLIs are not looked up in the project directory.",
    );
  }

  // Settings saved in ~/.ccpocket/bridge-config.json fill in the environment
  // variables that are not set, before anything below reads them.
  const loadedConfig = await readBridgeConfigFile();
  for (const warning of loadedConfig.warnings) {
    console.warn(`[bridge] WARNING: ${warning}`);
  }
  // A launcher sets this after the Bridge kept exiting right after start:
  // run on defaults so the saved settings can be fixed through /admin.
  const safeMode = isSafeMode();
  if (safeMode) {
    console.warn(
      "[bridge] WARNING: safe mode: startup settings are reset to loopback defaults while keeping saved restrictions.",
    );
  }
  const appliedConfig = applyBridgeConfig(
    safeMode
      ? safeModeBridgeSettings(loadedConfig.settings)
      : loadedConfig.settings,
    process.env,
    homedir(),
    { safeMode },
  );

  const PORT = parseBridgePort();
  const HOST = process.env.BRIDGE_HOST ?? (safeMode ? "127.0.0.1" : "0.0.0.0");
  const insecureNoAuth = process.env.BRIDGE_INSECURE_NO_AUTH === "1";

  // Unrestricted access requires the exact value "*".
  const ALLOWED_DIRS = parseAllowedDirectories(
    process.env.BRIDGE_ALLOWED_DIRS,
    process.platform,
    [homedir()],
  );
  console.log("[bridge] Starting Sozoro Bridge server...");

  const { apiKey: API_KEY, source: apiKeySource } = await resolveApiKey({
    configured: process.env.BRIDGE_API_KEY,
    insecureNoAuth,
  });
  // Keep the API key out of the
  // log buffer the management UI shows and copies.
  if (API_KEY) logBuffer.addSecret(API_KEY);
  // A printed one-time QR code can be scanned from a copied log as well.
  logBuffer.omit(ONE_TIME_QR_NOTICE);
  const challenges = new ChallengeAuthenticator(API_KEY);
  // Demo mode never hands out the key.
  const pairing =
    API_KEY && !process.env.BRIDGE_DEMO_MODE
      ? new PairingManager(API_KEY, Date.now, (message) =>
          console.log(`[pairing] ${message}`),
        )
      : null;
  switch (apiKeySource) {
    case "configured":
      console.log("[bridge] API key authentication enabled");
      break;
    case "stored":
      console.log(`[bridge] API key authentication enabled (key from ${apiKeyPath()})`);
      break;
    case "generated":
      console.log(
        `[bridge] API key authentication enabled. Generated a new key in ${apiKeyPath()}.\n` +
          "[bridge] Enter the new API key on previously paired devices.",
      );
      break;
    case "disabled":
      console.warn(
        "[bridge] WARNING: API key authentication is disabled (--insecure-no-auth).\n" +
          "[bridge]          Anyone who can reach this port can control your agents.",
      );
      break;
  }

  console.log(
    `[bridge] Allowed dirs: ${
      ALLOWED_DIRS.length > 0 ? ALLOWED_DIRS.join(", ") : "(unrestricted)"
    }`,
  );
  for (const warning of directoryListWarnings(
    "BRIDGE_ALLOWED_DIRS",
    process.env.BRIDGE_ALLOWED_DIRS,
  )) {
    console.warn(`[bridge] WARNING: ${warning}`);
  }

  // Initialize Firebase Anonymous Auth for push notifications
  let firebaseAuth: FirebaseAuthClient | undefined;
  try {
    firebaseAuth = new FirebaseAuthClient();
    await firebaseAuth.initialize();
    console.log("[bridge] Push relay enabled (Firebase Anonymous Auth)");
  } catch (err) {
    console.warn("[bridge] Push relay disabled: Firebase auth failed:", err);
    firebaseAuth = undefined;
  }

  const imageStore = new ImageStore();
  const mediaStore = new MediaStore();
  const uploadStore = new UploadStore({
    maxReservedBytes:
      positiveEnvInt("BRIDGE_FILE_UPLOAD_MAX_RESERVED_MB", 2048) *
      1024 *
      1024,
    maxConcurrentReceives: positiveEnvInt(
      "BRIDGE_FILE_UPLOAD_MAX_CONCURRENT",
      4,
    ),
  });
  const galleryStore = new GalleryStore();
  const projectHistory = new ProjectHistory();
  const workspaceStore = new WorkspaceStore({
    ...(process.env.BRIDGE_WORKSPACE_FILE
      ? { filePath: process.env.BRIDGE_WORKSPACE_FILE }
      : {}),
  });
  const debugTraceStore = new DebugTraceStore();
  const RECORDING_ENABLED = !!process.env.BRIDGE_RECORDING;
  const recordingStore = RECORDING_ENABLED ? new RecordingStore() : undefined;
  const promptHistoryBackup = new PromptHistoryBackupStore();
  const promptHistoryStore = new PromptHistoryStore(
    promptHistoryStoreFileForPort(
      PORT,
      process.env.BRIDGE_PROMPT_HISTORY_FILE,
    ),
  );

  // Initialize stores (async)
  galleryStore.init().then(() => {
    console.log("[bridge] Gallery store initialized");
  }).catch((err) => {
    console.error("[bridge] Failed to initialize gallery store:", err);
  });

  projectHistory.init().then(() => {
    console.log("[bridge] Project history initialized");
  }).catch((err) => {
    console.error("[bridge] Failed to initialize project history:", err);
  });

  await workspaceStore.init().then(() => {
    console.log("[bridge] Workspace store initialized");
  }).catch((err) => {
    console.error("[bridge] Failed to initialize workspace store:", err);
  });

  debugTraceStore.init().then(() => {
    console.log("[bridge] Debug trace store initialized");
  }).catch((err) => {
    console.error("[bridge] Failed to initialize debug trace store:", err);
  });

  if (recordingStore) {
    recordingStore.init().then(() => {
      console.log("[bridge] Recording enabled");
    }).catch((err) => {
      console.error("[bridge] Failed to initialize recording store:", err);
    });
  }

  promptHistoryBackup.init().then(() => {
    console.log("[bridge] Prompt history backup store initialized");
  }).catch((err) => {
    console.error("[bridge] Failed to initialize prompt history backup store:", err);
  });

  await promptHistoryStore.init().then(() => {
    console.log("[bridge] Prompt history store initialized");
  }).catch((err) => {
    console.error("[bridge] Failed to initialize prompt history store:", err);
  });

  let pairingSecret: string | null = null;
  try {
    pairingSecret = await writePairingSecret(pairingSecretPath(PORT));
  } catch (err) {
    console.warn(
      `[bridge] Could not write the pairing secret; \`sozoro-bridge qr\` is unavailable: ${String(err)}`,
    );
  }

  const startedAt = Date.now();
  let wsServer: BridgeWebSocketServer | null = null;
  let idleRestart: IdleRestart | undefined;

  function applyLiveConfig(saved: BridgeSettings): void {
    const keys = applyLiveBridgeSettings(appliedConfig, saved, (change) =>
      applyLiveSetting(wsServer, change),
    );
    if (keys.length > 0) {
      console.log(`[bridge] Applied without a restart: ${keys.join(", ")}`);
    }
  }

  // Nothing a peer sends may end the process: see guardRequestListener.
  const httpServer = createServer(guardRequestListener((req, res) => {
    const defaultBodyDeadline = setTimeout(
      () => req.destroy(),
      5 * 60 * 1000,
    );
    defaultBodyDeadline.unref();
    const clearDefaultBodyDeadline = () => {
      clearTimeout(defaultBodyDeadline);
    };
    req.once("end", clearDefaultBodyDeadline);
    req.once("close", clearDefaultBodyDeadline);

    // Pairing info (token included) for this machine only. Served before the
    // CORS headers are attached so browsers can never read it cross-origin.
    if (req.url === "/pairing" && req.method === "GET") {
      if (!isLocalPairingRequest(req, pairingSecret)) {
        res.writeHead(403, { "Content-Type": "text/plain" });
        res.end("Forbidden");
        return;
      }
      const info = buildPairingInfo(PORT, API_KEY);
      res.writeHead(200, {
        "Content-Type": "application/json",
        "Cache-Control": "no-store",
      });
      res.end(JSON.stringify({
        auth: info.auth,
        connections: info.connections,
        wsUrl: info.wsUrl ?? null,
        deepLink: info.deepLink ?? null,
        token: info.demoMode ? null : API_KEY ?? null,
      }));
      return;
    }

    // Local management API: same local-only checks as /pairing, also before
    // the CORS headers.
    if (
      handleAdminRequest(req, res, {
        pairingSecret,
        port: PORT,
        version: getVersionInfo(startedAt).version,
        startedAt,
        appliedConfig,
        apiKeySource,
        safeMode,
        logs: logBuffer,
        pairing,
        counts: () => ({
          sessions: wsServer?.sessionCount ?? 0,
          clients: wsServer?.clientCount ?? 0,
        }),
        applyLiveConfig,
        restart: () => void shutdown(),
        idleRestart,
      })
    ) {
      return;
    }

    // Devices without the API key ask for it here.
    if (handlePairingRequest(req, res, pairing)) return;

    // CORS headers for Flutter Web clients
    res.setHeader("Access-Control-Allow-Origin", "*");
    res.setHeader(
      "Access-Control-Allow-Methods",
      "GET, HEAD, POST, PUT, DELETE, OPTIONS",
    );
    res.setHeader(
      "Access-Control-Allow-Headers",
      "Content-Type, Content-Length, Range, Authorization",
    );
    res.setHeader(
      "Access-Control-Expose-Headers",
      "Accept-Ranges, Content-Length, Content-Range, X-File-SHA256, X-Received-Bytes",
    );

    if (req.method === "OPTIONS") {
      res.writeHead(204);
      res.end();
      return;
    }

    // Lets a client prove that it has the API key without sending it.
    if (req.url === CHALLENGE_PATH && req.method === "GET") {
      res.writeHead(200, {
        "Content-Type": "application/json",
        "Cache-Control": "no-store",
      });
      res.end(JSON.stringify({ nonce: challenges.issue() }));
      return;
    }

    if (!isAuthorizedHttpRequest(req, API_KEY, challenges)) {
      res.writeHead(401, {
        "Content-Type": "application/json",
        "WWW-Authenticate": "Bearer",
      });
      res.end(JSON.stringify({ error: "unauthorized" }));
      return;
    }

    // Health check endpoint
    if (req.url === "/health" && req.method === "GET") {
      const body = JSON.stringify({
        status: "ok",
        auth: API_KEY ? "required" : "none",
        uptime: Math.floor((Date.now() - startedAt) / 1000),
        sessions: wsServer?.sessionCount ?? 0,
        clients: wsServer?.clientCount ?? 0,
      });
      res.writeHead(200, { "Content-Type": "application/json" });
      res.end(body);
      return;
    }

    // Version info endpoint
    if (req.url === "/version" && req.method === "GET") {
      const body = JSON.stringify(getVersionInfo(startedAt));
      res.writeHead(200, { "Content-Type": "application/json" });
      res.end(body);
      return;
    }

    // Usage endpoint
    if (req.url === "/usage" && req.method === "GET") {
      const server = wsServer;
      fetchAllUsage(
        server ? { readClaudeLive: () => server.readClaudePlanUsage() } : {},
      )
        .then((providers) => {
          res.writeHead(200, { "Content-Type": "application/json" });
          res.end(JSON.stringify({ providers }));
        })
        .catch((err) => {
          res.writeHead(500, { "Content-Type": "application/json" });
          res.end(JSON.stringify({ error: String(err) }));
        });
      return;
    }

    // Doctor endpoint
    if (req.url === "/doctor" && req.method === "GET") {
      runDoctor()
        .then((report) => {
          res.writeHead(200, { "Content-Type": "application/json" });
          res.end(JSON.stringify(report));
        })
        .catch((err) => {
          res.writeHead(500, { "Content-Type": "application/json" });
          res.end(JSON.stringify({ error: String(err) }));
        });
      return;
    }

    // Tools the host needs, with install state (setup guide in the app)
    if (
      (req.url === "/tools" || req.url === "/tools?refresh=1") &&
      req.method === "GET"
    ) {
      getCachedToolsReport(req.url.endsWith("refresh=1"))
        .then((report) => {
          res.writeHead(200, { "Content-Type": "application/json" });
          res.end(JSON.stringify(report));
        })
        .catch((err) => {
          res.writeHead(500, { "Content-Type": "application/json" });
          res.end(JSON.stringify({ error: String(err) }));
        });
      return;
    }

    // Serve images via ImageStore (in-memory, session-scoped)
    if (imageStore.handleRequest(req, res)) return;

    // Stream local media registered by an authenticated read_file request.
    if (mediaStore.handleRequest(req, res)) return;

    // Receive files through short-lived capabilities prepared over WebSocket.
    if (uploadStore.handleRequest(req, res, clearDefaultBodyDeadline)) return;

    // Serve gallery images via GalleryStore (disk-persistent)
    if (galleryStore.handleRequest(req, res)) return;

    // Upload images via POST /api/gallery/upload
    if (galleryStore.handleUploadRequest(req, res, (meta) => {
      if (wsServer) {
        const info = galleryStore.metaToInfo(meta);
        wsServer.broadcastGalleryNewImage(info);
      }
    })) return;

    // Default 404 for unknown HTTP requests
    res.writeHead(404, { "Content-Type": "text/plain" });
    res.end("Not Found");
  }));
  // UploadStore applies its own one-hour total and one-minute idle deadlines.
  // Other HTTP requests retain a five-minute total deadline above.
  httpServer.requestTimeout = 60 * 60 * 1000;

  // Capture the Antigravity key before any provider child can inherit it.
  getAntigravityConfig();
  const tokenUsageStore = new TokenUsageStore(tokenUsageFileForPort(PORT));
  wsServer = new BridgeWebSocketServer({
    detectAcpProvider: (id) => acpProvider(id).detect(),
    hiddenProjects: true,
    server: httpServer,
    apiKey: API_KEY,
    challenges,
    allowedDirs: ALLOWED_DIRS,
    fileDownloadAllowAllPaths: process.env.BRIDGE_FILE_DOWNLOAD_ALLOW_ALL_PATHS === "1",
    imageStore,
    mediaStore,
    uploadStore,
    galleryStore,
    projectHistory,
    workspaceStore,
    debugTraceStore,
    recordingStore,
    firebaseAuth,
    promptHistoryBackup,
    promptHistoryStore,
    tokenUsageStore,
    terminalDisabled: process.env.BRIDGE_DISABLE_TERMINAL === "1",
    terminalMaxSessions: positiveEnvInt("BRIDGE_TERMINAL_MAX_SESSIONS", 8),
    terminalIdleTtlMinutes: positiveEnvInt(
      "BRIDGE_TERMINAL_IDLE_TTL_MINUTES",
      60,
    ),
  });

  idleRestart = new IdleRestart(
    () => wsServer?.countWork() ?? NO_WORK,
    () => void shutdown(),
  );
  const openSessions = OpenSessions.forPort(PORT);
  let shuttingDown = false;
  async function shutdown() {
    if (shuttingDown) return;
    shuttingDown = true;
    idleRestart?.cancel();
    console.log("\n[bridge] Shutting down gracefully...");
    if (wsServer) {
      if (wsServer.onSessionListChanged) openSessions.save(wsServer.sessionManager);
      wsServer.onSessionListChanged = undefined;
    }
    wsServer?.close();
    await uploadStore.dispose();
    httpServer.close();
    process.exit(0);
  }

  try {
    await listenForStartup(httpServer, PORT, HOST);
  } catch (err) {
    wsServer.close();
    httpServer.close();
    throw err;
  }

  console.log(
    `[bridge] Ready. Listening on http://${HOST}:${PORT} (HTTP + WebSocket)`,
  );
  // Test Bridges turn it off: each port would read all logs again.
  if (readBrandEnv("TOKEN_USAGE_IMPORT") !== "0") {
    tokenUsageStore.importPast(scanPastTokenUsage).catch((err) => {
      console.warn("[token-usage] Past usage was not read:", err);
    });
  }
  const deprecationNotice = legacyPackageDeprecationNotice(getPackageName());
  if (deprecationNotice) {
    console.warn(deprecationNotice);
  }
  if (process.stdout.isTTY || !API_KEY) {
    printStartupInfo(PORT, HOST, API_KEY, pairing?.createTicket());
  } else {
    // Background services write stdout to log files other users may read, so
    // the pairing QR code is only shown on demand.
    console.log(
      `[bridge] Run \`${bridgeCommand("qr", PORT)}\` on this machine to show the pairing QR code.`,
    );
  }

  process.on("SIGINT", () => void shutdown());
  process.on("SIGTERM", () => void shutdown());
  const server = wsServer;
  // Keep the previous snapshot intact until all startup resumes have settled.
  void openSessions.restore((request) => handleResumeSession(server, request)).then(() => {
    if (shuttingDown) return;
    server.onSessionListChanged = (sessions) => openSessions.save(server.sessionManager, sessions);
    openSessions.save(server.sessionManager);
  });
}

// Auto-start when executed directly (node dist/index.js, tsx src/index.ts)
const isDirectExecution =
  process.argv[1] &&
  fileURLToPath(import.meta.url) === process.argv[1];

if (isDirectExecution) {
  setupProxy();
  startServer().catch((err) => {
    console.error(`[bridge] Failed to start: ${startupErrorMessage(err)}`);
    process.exit(1);
  });
}
