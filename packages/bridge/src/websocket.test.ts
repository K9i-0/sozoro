import { handleResumeSession } from "./websocket/handlers/session-resume.js";
import { EventEmitter } from "node:events";
import { createServer } from "node:http";
import { once } from "node:events";
import { WebSocket } from "ws";
import { createHash } from "node:crypto";
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  realpathSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from "node:fs";
import { execFileSync } from "node:child_process";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { PinStore } from "./pin-store.js";
import { SharedStateStore } from "./shared-state-store.js";
import { AntigravityStore } from "./antigravity-store.js";
import {
  AntigravityApprovalHistoryStore,
  AntigravityConfigPermissionsStore,
} from "./antigravity-permissions.js";
import { resolvePlatformPath } from "./path-utils.js";
import { MediaStore } from "./media-store.js";
import { ImageStore } from "./image-store.js";
import { UploadStore } from "./upload-store.js";
import { getWorktreeConfig } from "./worktree.js";
import { approveHooks, trustHooksCommand } from "./worktree-hook-trust.js";

const {
  getSessionHistoryMock,
  getClaudeSubagentHistoryMock,
  takeScreenshotMock,
  getCodexSessionHistoryMock,
  codexThreadToSessionHistoryMock,
  extractMessageImagesMock,
  getAllRecentSessionsMock,
  getCodexSessionIndexMetadataMock,
  loadCodexSessionNamesMock,
  saveCodexSessionProfileMock,
  getPinnedCodexSessionsMock,
  listIndexedCodexThreadIdsMock,
  generateCommitMessageMock,
  gitCommitMock,
  listGitHubItemsMock,
  getGitHubItemMock,
  listGitHubWorkflowRunsMock,
  getGitHubWorkflowRunMock,
  consumeFinderProofMock,
  verifyFinderSocketProofMock,
  revealInFinderMock,
  openFileExternallyMock,
} = vi.hoisted(() => ({
  getSessionHistoryMock: vi.fn(),
  getClaudeSubagentHistoryMock: vi.fn(),
  getCodexSessionHistoryMock: vi.fn(),
  takeScreenshotMock: vi.fn(),
  codexThreadToSessionHistoryMock: vi.fn(),
  extractMessageImagesMock: vi.fn(),
  getAllRecentSessionsMock: vi.fn(),
  getCodexSessionIndexMetadataMock: vi.fn(),
  loadCodexSessionNamesMock: vi.fn(),
  saveCodexSessionProfileMock: vi.fn(),
  getPinnedCodexSessionsMock: vi.fn(),
  listIndexedCodexThreadIdsMock: vi.fn(),
  generateCommitMessageMock: vi.fn(),
  gitCommitMock: vi.fn(),
  listGitHubItemsMock: vi.fn(),
  getGitHubItemMock: vi.fn(),
  listGitHubWorkflowRunsMock: vi.fn(),
  getGitHubWorkflowRunMock: vi.fn(),
  consumeFinderProofMock: vi.fn(),
  verifyFinderSocketProofMock: vi.fn(),
  revealInFinderMock: vi.fn(),
  openFileExternallyMock: vi.fn(),
}));

vi.mock("./screenshot.js", async (importOriginal) => ({
  ...(await importOriginal<object>()),
  takeScreenshot: takeScreenshotMock,
}));

vi.mock("./finder-reveal.js", async (importOriginal) => {
  const actual = await importOriginal<typeof import("./finder-reveal.js")>();
  return {
    ...actual,
    consumeFinderProof: consumeFinderProofMock,
    verifyFinderSocketProof: verifyFinderSocketProofMock,
    revealInFinder: revealInFinderMock,
    openFileExternally: openFileExternallyMock,
  };
});

vi.mock("./sessions-index.js", () => ({
  normalizeWorktreePath: (p: string) =>
    p.match(/^(.+)-worktrees[\\/][^\\/]+$/)?.[1] ??
    p.match(/^(.+)[\\/]\.claude[\\/]worktrees[\\/][^\\/]+$/)?.[1] ??
    p,
  getSessionHistory: getSessionHistoryMock,
  getClaudeSubagentHistory: getClaudeSubagentHistoryMock,
  getCodexSessionHistory: getCodexSessionHistoryMock,
  codexThreadToSessionHistory: codexThreadToSessionHistoryMock,
  extractMessageImages: extractMessageImagesMock,
  imagePlaceholder: () => "[Image attached]",
  codexUserTurnUuid: (ordinal: number) => `codex:user-turn:${ordinal}`,
  getAllRecentSessions: getAllRecentSessionsMock,
  getPinnedCodexSessions: getPinnedCodexSessionsMock,
  listIndexedCodexThreadIds: listIndexedCodexThreadIdsMock,
  codexEntryAsThreadListShape: (entry: { resumeCwd?: string; projectPath: string }) => {
    const { resumeCwd, ...rest } = entry;
    return { ...rest, projectPath: resumeCwd ?? entry.projectPath };
  },
  recentSessionIdentityKey: (provider: string, sessionId: string) =>
    `${provider}:${sessionId}`,
  getCodexSessionIndexMetadata: getCodexSessionIndexMetadataMock,
  loadCodexSessionNames: loadCodexSessionNamesMock,
  saveCodexSessionProfile: saveCodexSessionProfileMock,
  renameClaudeSession: vi.fn().mockResolvedValue(true),
  renameCodexSession: vi.fn().mockResolvedValue(true),
}));

vi.mock("./debug-trace-store.js", () => ({
  DebugTraceStore: class MockDebugTraceStore {
    init() {
      return Promise.resolve();
    }

    getTraceFilePath(sessionId: string) {
      return `/tmp/${sessionId}.jsonl`;
    }

    getBundleFilePath(sessionId: string, generatedAt: string) {
      return `/tmp/${sessionId}-${generatedAt}.json`;
    }

    saveBundle(sessionId: string, generatedAt: string) {
      return this.getBundleFilePath(sessionId, generatedAt);
    }

    saveBundleAtPath() {}

    record() {}
  },
}));

vi.mock("./git-assist.js", () => ({
  generateCommitMessage: generateCommitMessageMock,
}));

vi.mock("./github-cli.js", async () => {
  const actual = await vi.importActual<typeof import("./github-cli.js")>(
    "./github-cli.js",
  );
  return {
    ...actual,
    listGitHubItems: listGitHubItemsMock,
    getGitHubItem: getGitHubItemMock,
    listGitHubWorkflowRuns: listGitHubWorkflowRunsMock,
    getGitHubWorkflowRun: getGitHubWorkflowRunMock,
  };
});

vi.mock("./git-operations.js", async () => {
  const actual = await vi.importActual<typeof import("./git-operations.js")>(
    "./git-operations.js",
  );
  return {
    ...actual,
    gitCommit: gitCommitMock,
  };
});

vi.mock("./session.js", async (importOriginal) => ({
  publicQueuedInput: (await importOriginal<typeof import("./session.js")>()).publicQueuedInput,
  MAX_HISTORY_PER_SESSION: 100,
  SessionManager: class MockSessionManager {
    private sessions = new Map<string, any>();
    private seq = 0;
    private onMessage: (sessionId: string, msg: any) => void;

    setKnownWorkers(): void {}
    setStoredCopilotRename(): void {}
    isWorker(): boolean {
      return false;
    }

    constructor(onMessage?: (sessionId: string, msg: any) => void) {
      this.onMessage = onMessage ?? (() => {});
    }

    setAssistantImageResolver(): void {}
    setSessionDeliveryBlocked(): void {}
    workers = { revoke() {} };
    setAntigravityCompactionHandler(): void {}
    setAntigravityPermissionGrantsHandler(): void {}
    setAntigravityPermissionHistoryHandlers(): void {}
    hasPendingMessages(): boolean {
      return false;
    }
    countWork() {
      return {};
    }

    async prepareWorktree(_projectPath: string, worktreeOptions?: unknown) {
      return worktreeOptions;
    }

    create(
      projectPath: string,
      options?: {
        sessionId?: string;
        continueMode?: boolean;
        permissionMode?: string;
        initialInput?: string;
        sandboxEnabled?: boolean;
      },
      pastMessages?: unknown[],
      _worktreeOptions?: unknown,
      provider: "claude" | "codex" | "antigravity" = "claude",
      codexOptions?: unknown,
      creationOptions?: { deferProcessMessages?: boolean },
      antigravityOptions?: unknown,
    ): string {
      const id = `s-${++this.seq}`;
      const agyOpts =
        antigravityOptions && typeof antigravityOptions === "object"
          ? (antigravityOptions as Record<string, unknown>)
          : undefined;
      const process = {
        status: "idle",
        isRunning: true,
        isReady: true,
        isTurnActive: false,
        supportsFork: true,
        waitUntilReady: vi.fn(async () => {}),
        sessionId:
          provider === "antigravity" && typeof agyOpts?.sessionId === "string"
            ? agyOpts.sessionId
            : codexOptions && typeof codexOptions === "object" && "threadId" in codexOptions
              ? (codexOptions as { threadId?: string }).threadId
              : options?.sessionId,
        isWaitingForInput: true,
        setPermissionMode: vi.fn(async () => {}),
        approvalPolicy: "never",
        approvalsReviewer: "user",
        collaborationMode: "default",
        setApprovalPolicy: vi.fn(function (this: any, value: string) {
          this.approvalPolicy = value;
        }),
        setApprovalsReviewer: vi.fn(function (this: any, value: string) {
          this.approvalsReviewer = value;
        }),
        setCollaborationMode: vi.fn(function (this: any, value: string) {
          this.collaborationMode = value;
        }),
        setModel: vi.fn(function (
          this: any,
          model: string,
          modelReasoningEffort?: string,
        ) {
          this.model = model;
          this.modelReasoningEffort = modelReasoningEffort;
        }),
        setServiceTier: vi.fn(function (this: any, value: string) {
          this.serviceTier = value;
        }),
        listThreads: vi.fn(async () => ({ data: [], nextCursor: null })),
        listAvailableModels: vi.fn(async () => []),
        listAvailableModelMetadata: vi.fn(async () => []),
        readProfileConfig: vi.fn(async () => ({ profiles: [] })),
        readThread: vi.fn(async () => ({ id: "thread-read", turns: [] })),
        forkThreadAtUserTurn: vi.fn(async () => ({
          threadId: "thread-forked",
          thread: { id: "thread-forked", turns: [] },
        })),
        archiveThread: vi.fn(async () => {}),
        getGoal: vi.fn(async () => null),
        setGoal: vi.fn(async (update: Record<string, unknown>) => ({
          threadId: "thread-goal",
          objective: update.objective ?? "Existing goal",
          status: update.status ?? "active",
          tokenBudget: null,
          tokensUsed: 0,
          timeUsedSeconds: 0,
          createdAt: 1,
          updatedAt: 2,
        })),
        clearGoal: vi.fn(async () => true),
        sendInput: vi.fn(() => false),
        sendInputWithImage: vi.fn(),
        sendInputWithImages: vi.fn(() => false),
        steerInputStructured: vi.fn(async () => {}),
        steerInput: vi.fn(() => true),
        settings: { model: "sonnet", effort: "high" },
        updateSettings: vi.fn(async function (this: any, next: any) {
          this.settings = { ...this.settings, ...next };
          return this.settings;
        }),
        approve: vi.fn(),
        approveAlways: vi.fn(),
        reject: vi.fn(),
        answer: vi.fn(),
        installToolSuggestion: vi.fn(async () => {}),
        interrupt: vi.fn(),
        interruptTurn: vi.fn(),
        stopBackgroundTasks: vi.fn(),
        getPendingPermission: vi.fn(() => undefined),
      };
      this.sessions.set(id, {
        id,
        projectPath,
        startOptions: options,
        claudeSessionId:
          provider === "antigravity" && typeof agyOpts?.sessionId === "string"
            ? agyOpts.sessionId
            : codexOptions &&
                typeof codexOptions === "object" &&
                "threadId" in codexOptions
              ? (codexOptions as { threadId?: string }).threadId
              : options?.sessionId,
        pastMessages,
        codexInitialHistoryPending: false,
        codexOptions,
        antigravityOptions: agyOpts,
        deferProcessMessages: creationOptions?.deferProcessMessages === true,
        codexSettings: codexOptions,
        history: [],
        historyEntries: [],
        historyRevision: 0,
        historyLowWatermark: 1,
        status: "idle",
        provider,
        createdAt: new Date(),
        lastActivityAt: new Date(),
        process,
        sandboxEnabled: options?.sandboxEnabled,
      });
      return id;
    }

    get(id: string) {
      return this.sessions.get(id);
    }

    seedForkedAntigravityHistory(sourceId: string, targetId: string) {
      const source = this.sessions.get(sourceId);
      const target = this.sessions.get(targetId);
      if (!source || !target) return false;
      if (target.history.length > 0 || source.history.length === 0) return false;
      target.history = [...source.history];
      target.historyEntries = source.history.map((message: unknown, idx: number) => ({
        seq: idx + 1,
        message,
      }));
      target.historyRevision = target.historyEntries.length;
      if (source.acpTranscript) {
        target.acpTranscript = [...source.acpTranscript];
      }
      return true;
    }

    isUsageLimited(id: string) {
      return (this.sessions.get(id)?.usageLimitUntil ?? 0) > Date.now();
    }

    queueInput(id: string, input: any) {
      const session = this.sessions.get(id);
      if (!session || session.queuedInput) {
        return false;
      }
      session.queuedInput = input;
      if (input.clientMessageId) {
        (session.inputReceipts ??= new Map()).set(input.clientMessageId, "queued");
      }
      return true;
    }

    async steerInput(id: string, input: any) {
      const session = this.sessions.get(id);
      if (!session) return "rejected";
      session.queuedInput ??= undefined;
      const previous = session.queuedInput;
      session.queuedInput = input;
      const result = await this.steerQueuedInput(id, input.itemId);
      if (result.ok) {
        session.queuedInput = previous;
        return "steered";
      }
      session.queuedInput = previous;
      return this.queueInput(id, input) ? "queued" : "rejected";
    }

    updateQueuedInput(
      id: string,
      itemId: string,
      text: string,
      options?: { skills?: unknown[]; mentions?: unknown[] },
    ) {
      const session = this.sessions.get(id);
      if (!session?.queuedInput || session.queuedInput.itemId !== itemId) {
        return false;
      }
      session.queuedInput = {
        ...session.queuedInput,
        text,
        skills: options?.skills,
        mentions: options?.mentions,
      };
      return true;
    }

    cancelQueuedInput(id: string, itemId: string) {
      const session = this.sessions.get(id);
      if (!session?.queuedInput || session.queuedInput.itemId !== itemId) {
        return false;
      }
      session.queuedInput = undefined;
      return true;
    }

    async steerQueuedInput(id: string, itemId: string) {
      const session = this.sessions.get(id);
      if (!session) {
        return { ok: false, error: "No active session." };
      }
      const queued = session.queuedInput;
      if (!queued || queued.itemId !== itemId) {
        return { ok: false, error: "Queued message not found." };
      }
      try {
        if (session.provider === "codex") {
          await session.process.steerInputStructured(queued.text, {
            images: queued.images,
            skills: queued.skills,
            mentions: queued.mentions,
          });
        } else {
          session.process.steerInput(queued.text, queued.images);
        }
      } catch (err) {
        return {
          ok: false,
          error: err instanceof Error ? err.message : String(err),
        };
      }
      session.queuedInput = undefined;
      const userMsg = {
        type: "user_input",
        text: queued.text,
        timestamp: new Date().toISOString(),
        ...(queued.userMessageUuid
          ? { userMessageUuid: queued.userMessageUuid }
          : {}),
        ...(queued.imageCount ? { imageCount: queued.imageCount } : {}),
        ...(queued.imageRefs ? { images: queued.imageRefs } : {}),
      };
      this.appendHistory(id, userMsg);
      this.onMessage(id, userMsg);
      return { ok: true };
    }

    appendHistory(id: string, msg: any) {
      const session = this.sessions.get(id);
      if (!session) return undefined;
      const entry = {
        seq: session.historyRevision + 1,
        message: msg,
      };
      msg.historySeq = entry.seq;
      session.historyRevision = entry.seq;
      session.history.push(msg);
      session.historyEntries.push(entry);
      if (msg.type === "user_input" && msg.clientMessageId) {
        (session.inputReceipts ??= new Map()).set(msg.clientMessageId, entry.seq);
      }
      if (session.provider === "codex" && msg.type === "user_input") {
        session.codexLatestUserInput = msg;
      }
      if (session.history.length > 100) {
        session.history.shift();
        session.historyEntries.shift();
      }
      session.historyLowWatermark =
        session.historyEntries[0]?.seq ?? session.historyRevision + 1;
      return entry;
    }

    getHistorySince(id: string, sinceSeq: number) {
      const session = this.sessions.get(id);
      if (!session) return undefined;
      const entries = session.historyEntries;
      if (entries.length === 0) {
        return {
          kind: "delta",
          fromSeq: session.historyRevision + 1,
          toSeq: session.historyRevision,
          entries: [],
        };
      }
      const firstSeq = entries[0].seq;
      if (sinceSeq < firstSeq - 1) {
        return {
          kind: "snapshot",
          fromSeq: firstSeq,
          toSeq: session.historyRevision,
          entries,
          reason: "compacted",
        };
      }
      const deltaEntries = entries.filter((entry: any) => entry.seq > sinceSeq);
      return {
        kind: "delta",
        fromSeq: deltaEntries[0]?.seq ?? session.historyRevision + 1,
        toSeq: session.historyRevision,
        entries: deltaEntries,
      };
    }

    list() {
      return Array.from(this.sessions.values())
        .filter((s) => !s.deferProcessMessages)
        .map((s) => ({
          id: s.id,
          provider: s.provider,
          projectPath: s.projectPath,
          claudeSessionId: s.claudeSessionId,
          status: s.status,
          createdAt: "",
          lastActivityAt: "",
          gitBranch: "",
          lastMessage: "",
          permissionMode: s.startOptions?.permissionMode,
          executionMode:
            s.startOptions?.permissionMode === "bypassPermissions"
              ? "fullAccess"
              : s.startOptions?.permissionMode === "acceptEdits"
                ? "acceptEdits"
                : "default",
          sandboxEnabled: s.sandboxEnabled,
          codexSettings: s.codexSettings,
          queuedInput: s.queuedInput,
        }));
    }

    summary(sessionId: string) {
      return this.list().find((session) => session.id === sessionId);
    }

    getCachedCommands() {
      return undefined;
    }

    releaseDeferredProcessMessages(id: string) {
      const session = this.sessions.get(id);
      if (!session?.deferProcessMessages) return false;
      session.deferProcessMessages = false;
      return true;
    }

    destroy(id: string) {
      this.sessions.delete(id);
    }

    destroyAll() {}

    async rewindFiles(_id: string, _targetUuid: string, _dryRun?: boolean) {
      return { canRewind: true, filesChanged: ["test.ts"], insertions: 1, deletions: 0 };
    }

    retractableUserInput = vi.fn((_id: string): unknown => null);

    rewindInPlace = vi.fn(async (_id: string, _target: string | null) => ({
      text: "typo",
    }));

    rewindConversation(
      id: string,
      _targetUuid: string,
      onReady: (newSessionId: string) => void,
    ) {
      const session = this.sessions.get(id);
      if (!session) throw new Error(`Session ${id} not found`);
      this.sessions.delete(id);
      const newId = `s-${++this.seq}`;
      const process = {
        isRunning: true,
        isWaitingForInput: true,
        setPermissionMode: vi.fn(async () => {}),
        approvalPolicy: "never",
        approvalsReviewer: "user",
        collaborationMode: "default",
        setApprovalPolicy: vi.fn(function (this: any, value: string) {
          this.approvalPolicy = value;
        }),
        setApprovalsReviewer: vi.fn(function (this: any, value: string) {
          this.approvalsReviewer = value;
        }),
        setCollaborationMode: vi.fn(function (this: any, value: string) {
          this.collaborationMode = value;
        }),
        listThreads: vi.fn(async () => ({ data: [], nextCursor: null })),
        sendInput: vi.fn(() => false),
        sendInputWithImage: vi.fn(),
        sendInputWithImages: vi.fn(() => false),
        approve: vi.fn(),
        approveAlways: vi.fn(),
        reject: vi.fn(),
        answer: vi.fn(),
        installToolSuggestion: vi.fn(async () => {}),
        interrupt: vi.fn(),
        getPendingPermission: vi.fn(() => undefined),
      };
      this.sessions.set(newId, {
        id: newId,
        projectPath: session.projectPath,
        startOptions: session.startOptions,
        claudeSessionId: session.claudeSessionId,
        history: [],
        historyEntries: [],
        historyRevision: 0,
        historyLowWatermark: 1,
        status: "idle",
        provider: session.provider,
        createdAt: new Date(),
        lastActivityAt: new Date(),
        process,
      });
      onReady(newId);
    }
  },
}));

import {
  BridgeWebSocketServer,
  downloadMimeType,
  recentSessionsCoalescingKey,
  recentSessionsFiltersRequested,
} from "./websocket.js";
import { CodexProcess, CodexRpcError } from "./codex-process.js";
import { AntigravityProcess } from "./antigravity-process.js";
import { acpProvider } from "./acp-provider-registry.js";
import { CopilotProcess } from "./copilot-process.js";
import {
  registerPastUserMessageImages,
  sessionTranscriptMessages,
} from "./websocket/session-history.js";

describe("downloadMimeType", () => {
  it("recognizes common deliverables and falls back safely", () => {
    expect(downloadMimeType("report.pdf")).toBe("application/pdf");
    expect(downloadMimeType("archive.zip")).toBe("application/zip");
    expect(downloadMimeType("audio.wav")).toBe("audio/wav");
    expect(downloadMimeType("audio.MP3")).toBe("audio/mpeg");
    expect(downloadMimeType("video.mkv")).toBe("video/x-matroska");
    expect(downloadMimeType("unknown.ccpocket")).toBe(
      "application/octet-stream",
    );
  });
});

describe("BridgeWebSocketServer resume/get_history flow", () => {
  const OPEN_STATE = 1;
  let httpServer: ReturnType<typeof createServer>;
  let originalFetch: typeof globalThis.fetch;

  beforeEach(() => {
    originalFetch = globalThis.fetch;
    httpServer = createServer();
    getSessionHistoryMock.mockReset();
    getCodexSessionHistoryMock.mockReset();
    codexThreadToSessionHistoryMock.mockReset();
    extractMessageImagesMock.mockReset();
    getAllRecentSessionsMock.mockReset();
    getCodexSessionIndexMetadataMock.mockReset();
    loadCodexSessionNamesMock.mockReset().mockResolvedValue(new Map());
    saveCodexSessionProfileMock.mockReset();
    generateCommitMessageMock.mockReset();
    gitCommitMock.mockReset();
    consumeFinderProofMock.mockReset().mockResolvedValue(true);
    verifyFinderSocketProofMock.mockReset().mockResolvedValue(true);
    revealInFinderMock.mockReset().mockResolvedValue(undefined);
    openFileExternallyMock.mockReset().mockResolvedValue(undefined);
    getAllRecentSessionsMock.mockResolvedValue({ sessions: [], hasMore: false });
    listIndexedCodexThreadIdsMock.mockReset().mockResolvedValue(new Set());
    // Never spawn a real Codex app-server for the thread snapshot.
    vi.spyOn(
      BridgeWebSocketServer.prototype as any,
      "loadAllCodexThreads",
    ).mockResolvedValue(undefined);
    getCodexSessionIndexMetadataMock.mockResolvedValue(new Map());
    getCodexSessionHistoryMock.mockResolvedValue([]);
    codexThreadToSessionHistoryMock.mockReturnValue([]);
    extractMessageImagesMock.mockResolvedValue([]);
    saveCodexSessionProfileMock.mockResolvedValue(undefined);
  });

  afterEach(() => {
    globalThis.fetch = originalFetch;
    vi.unstubAllEnvs();
    vi.useRealTimers();
    httpServer.close();
  });

  it.each(["0", "false"])("keeps bots disabled with BRIDGE_BOTS=%s", value => {
    const dir = mkdtempSync(join(tmpdir(), "sozoro-bots-ws-"));
    vi.stubEnv("SOZORO_BOTS_DIR", dir);
    vi.stubEnv("BRIDGE_BOTS", value);
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    try {
      expect(bridge.bots.capabilities).toEqual(["bot_worker_defaults_v1", "bot_claude_workers_v1"]);
    } finally {
      bridge.close();
      rmSync(dir, { force: true, recursive: true });
    }
  });

  it("accepts a worker review only from an opted-in socket", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    vi.spyOn(bridge as any, "refreshConnectionMetadata").mockImplementation(() => {});
    httpServer.listen(0, "127.0.0.1");
    await once(httpServer, "listening");
    const port = (httpServer.address() as { port: number }).port;
    const sockets: WebSocket[] = [];
    async function connect(supportedServerMessages: string[]) {
      const socket = new WebSocket("ws://127.0.0.1:" + port);
      sockets.push(socket);
      const messages: any[] = [];
      socket.on("message", data => messages.push(JSON.parse(data.toString())));
      await once(socket, "open");
      const send = (data: unknown) => socket.send(JSON.stringify(data));
      send({ type: "client_capabilities", protocolVersion: 1, minimumProtocolVersion: 1, supportedServerMessages });
      send({ type: "get_worker_policy", requestId: "ready" });
      await vi.waitFor(() => expect(messages.some(m => m.requestId === "ready")).toBe(true));
      return { send, messages };
    }
    try {
      const legacy = await connect(["projects"]);
      expect(await bridge.workerApprovals.ask({kind: "policy"})).toBe("deny");
      const app = await connect(["worker_review"]);
      const pending = bridge.workerApprovals.ask({kind: "policy"});
      await vi.waitFor(() => expect(app.messages.some(m => m.type === "worker_review")).toBe(true));
      const { id } = app.messages.find(m => m.type === "worker_review");
      legacy.send({type: "worker_decision", id, choice: "deny"});
      legacy.send({type: "get_worker_policy", requestId: "sync"});
      await vi.waitFor(() => expect(legacy.messages.some(m => m.requestId === "sync")).toBe(true));
      expect(legacy.messages.some(m => m.type === "worker_review")).toBe(false);
      app.send({type: "worker_decision", id, choice: "once"});
      await expect(pending).resolves.toBe("once");
      await vi.waitFor(() => expect(app.messages).toContainEqual({type: "worker_review", id, details: null}));
    } finally {
      for (const socket of sockets) socket.terminate();
      bridge.close();
    }
  });

  it("enables bots by default, limits invalidations to compatible clients and disables live", async () => {
    const dir = mkdtempSync(join(tmpdir(), "sozoro-bots-ws-"));
    vi.stubEnv("SOZORO_BOTS_DIR", dir);
    vi.stubEnv("BRIDGE_BOTS", undefined);
    vi.stubEnv("BRIDGE_BOT_CALLS", undefined);
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    vi.spyOn(bridge as any, "refreshConnectionMetadata").mockImplementation(() => {});
    httpServer.listen(0, "127.0.0.1");
    await once(httpServer, "listening");
    const port = (httpServer.address() as { port: number }).port;
    const sockets: WebSocket[] = [];
    async function connect(supportedServerMessages: string[]) {
      const socket = new WebSocket("ws://127.0.0.1:" + port);
      sockets.push(socket);
      const messages: any[] = [];
      socket.on("message", data => messages.push(JSON.parse(data.toString())));
      await once(socket, "open");
      const send = (data: unknown) => socket.send(JSON.stringify(data));
      send({ type: "client_capabilities", protocolVersion: 1, minimumProtocolVersion: 1, supportedServerMessages });
      return { send, messages };
    }
    try {
      const legacy = await connect(["projects"]);
      const app = await connect(["bot_response", "bot_update"]);
      const command = { op: "create", config: { provider: "codex", projectIds: [], name: "Assistant" } };
      legacy.send({ type: "bot_request", command, requestId: "old" });
      app.send({ type: "bot_request", command, requestId: "new" });
      await vi.waitFor(() => expect(app.messages.some(m => m.requestId === "new")).toBe(true));
      const botId = app.messages.find(m => m.requestId === "new").result.bot.id;
      expect(legacy.messages.some(m => m.errorCode === "unsupported_message")).toBe(true);
      expect(legacy.messages.some(m => m.type.startsWith("bot_"))).toBe(false);
      expect(app.messages.some(m => m.type === "bot_update" && m.botId === botId)).toBe(true);
      expect(bridge.bots.capabilities).toEqual([
        "bots_v1", "bot_watches_v1", "bot_effort_v1", "bot_auto_close_workers_v1", "bot_persona_v1", "bot_schedules_v1",
        "bot_auto_delegate_v1", "bot_resume_v1", "bot_permissions_v1", "bot_order_v1", "bot_worker_defaults_v1",
        "bot_claude_workers_v1",
      ]);
      app.send({ type: "bot_request", requestId: "second",
        command: { ...command, config: { ...command.config, name: "Second" } } });
      await vi.waitFor(() => expect(app.messages.some(m => m.requestId === "second")).toBe(true));
      const secondId = app.messages.find(m => m.requestId === "second").result.bot.id;
      const peer = await connect(["bot_response", "bot_update"]);
      peer.send({ type: "bot_request", requestId: "initial", command: { op: "list" } });
      await vi.waitFor(() => expect(peer.messages.find(m => m.requestId === "initial")?.result.bots)
        .toMatchObject([{ id: botId }, { id: secondId }]));
      const workerDefaults = {
        version: 0, codex: { model: bridge.codexModels[0], effort: "", permissionMode: "default" },
        antigravity: { model: "", effort: "", permissionMode: "acceptEdits" },
      };
      // What this older app does not send keeps its value.
      const sharedDefaults = {
        ...workerDefaults, claude: { model: "", effort: "", permissionMode: "" }, autoCloseWorkers: true,
        copilot: { model: "", effort: "", permissionMode: "" },
      };
      app.send({ type: "bot_request", requestId: "defaults", command: { op: "setWorkerDefaults", workerDefaults } });
      await vi.waitFor(() => expect(peer.messages).toContainEqual({
        type: "bot_update", botId: "", reason: "worker_defaults",
      }));
      expect(app.messages.find(m => m.requestId === "defaults")?.result.workerDefaults)
        .toEqual({ ...sharedDefaults, version: 1 });
      expect(legacy.messages.some(m => m.type.startsWith("bot_"))).toBe(false);
      app.send({ type: "bot_request", requestId: "move", command: { op: "reorder", botId, beforeId: null } });
      await vi.waitFor(() => expect(peer.messages).toContainEqual({ type: "bot_update", botId }));
      peer.send({ type: "bot_request", requestId: "after", command: { op: "list" } });
      await vi.waitFor(() => expect(peer.messages.find(m => m.requestId === "after")?.result.bots)
        .toMatchObject([{ id: secondId }, { id: botId }]));
      expect(peer.messages.find(m => m.requestId === "after").result.workerDefaults)
        .toEqual({ ...sharedDefaults, version: 1 });
      app.send({ type: "bot_request", requestId: "invalid", command: { op: "chat", botId, text: "" } });
      await vi.waitFor(() => expect(app.messages).toContainEqual({
        type: "bot_response", requestId: "invalid", botId, error: "invalid_arguments",
      }));
      bridge.bots.setEnabled(false);
      expect(bridge.bots.capabilities).toEqual(["bot_worker_defaults_v1", "bot_claude_workers_v1"]);
      app.send({ type: "bot_request", requestId: "off", command: { op: "get", botId } });
      await vi.waitFor(() => expect(app.messages).toContainEqual({
        type: "bot_response", requestId: "off", botId, error: "disabled",
      }));
      // The workers of sessions use these settings without any bot.
      const claude = { model: "", effort: "", permissionMode: "bypassPermissions" };
      const change = { op: "setWorkerDefaults", workerDefaults: { ...workerDefaults, version: 1, claude, autoCloseWorkers: false } };
      app.send({ type: "bot_request", requestId: "unconfirmed", command: change });
      app.send({ type: "bot_request", requestId: "confirmed", command: { ...change, confirmFullAccess: true } });
      await vi.waitFor(() => expect(app.messages.some(m => m.requestId === "confirmed")).toBe(true));
      app.send({ type: "bot_request", requestId: "read", command: { op: "workerDefaults" } });
      await vi.waitFor(() => expect(app.messages.find(m => m.requestId === "read")?.result.workerDefaults)
        .toEqual({ ...sharedDefaults, version: 2, claude, autoCloseWorkers: false }));
      expect(app.messages.find(m => m.requestId === "unconfirmed").error).toBe("invalid_arguments");
      expect(JSON.parse(readFileSync(join(dir, "state.json"), "utf8")).workerDefaults)
        .toEqual({ ...workerDefaults, version: 2 });
    } finally {
      for (const socket of sockets) socket.terminate();
      for (const socket of (bridge as any).wss.clients) socket.terminate();
      bridge.close();
      rmSync(dir, { force: true, recursive: true });
    }
  });

  it("restores recovery over a real reconnect and cancels it through the protocol", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    vi.spyOn(bridge as any, "refreshConnectionMetadata").mockImplementation(() => {});
    const manager = (bridge as any).sessionManager;
    const id = manager.create("/tmp/recovery-test", undefined, undefined, undefined, "codex");
    const session = manager.get(id);
    const proc = new CodexProcess("linux");
    (proc as any)._threadId = "recovery-thread";
    session.process = proc; session.claudeSessionId = "recovery-thread";
    vi.spyOn(proc, "readRateLimits").mockResolvedValue({ rateLimits: {} });
    vi.spyOn(proc, "readThread").mockResolvedValue({ id: "recovery-thread", turns: [] });
    proc.on("message", (message) => (bridge as any).broadcastSessionMessage(id, message));
    httpServer.listen(0, "127.0.0.1"); await once(httpServer, "listening");
    const port = (httpServer.address() as { port: number }).port;
    const sockets: WebSocket[] = [];
    async function connect() {
      const socket = new WebSocket(`ws://127.0.0.1:${port}`); sockets.push(socket);
      const messages: any[] = [];
      socket.on("message", (data) => messages.push(JSON.parse(data.toString())));
      await once(socket, "open");
      socket.send(JSON.stringify({ type: "client_capabilities", protocolVersion: 1, minimumProtocolVersion: 1, supportedServerMessages: ["codex_recovery_state"] }));
      return { socket, messages };
    }
    try {
      const first = await connect();
      first.socket.send(JSON.stringify({ type: "set_codex_recovery", sessionId: id, enabled: true }));
      await vi.waitFor(() => expect(proc.getRecoveryState().enabled).toBe(true));
      (proc as any).recovery.schedule({ code: 429, retryAfterSeconds: 3600 }, { text: "task" });
      await vi.waitFor(() => expect(first.messages.some((m) => m.type === "codex_recovery_state" && m.recovery.phase === "waiting")).toBe(true));
      first.socket.close(); await once(first.socket, "close");
      expect(proc.getRecoveryState().phase).toBe("waiting");
      const second = await connect();
      second.socket.send(JSON.stringify({ type: "get_history", sessionId: id }));
      await vi.waitFor(() => expect(second.messages.some((m) => m.type === "codex_recovery_state" && m.recovery.phase === "waiting")).toBe(true));
      second.socket.send(JSON.stringify({ type: "cancel_codex_recovery", sessionId: id }));
      await vi.waitFor(() => expect(proc.getRecoveryState().phase).toBe("armed"));
      expect(proc.getRecoveryState().retryAt).toBeNull();
    } finally {
      sockets.forEach((socket) => socket.terminate());
      for (const socket of (bridge as any).wss.clients) socket.terminate();
      proc.stop(); bridge.close();
    }
  });

  it("delivers projected history over real sockets and restores details after reconnect", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const internal = bridge as any;
    vi.spyOn(internal, "refreshConnectionMetadata").mockImplementation(() => {});
    const manager = internal.sessionManager;
    const id = manager.create("/tmp/performance-test");
    const session = manager.get(id);
    const full = { type: "tool_result", toolUseId: "t1", content: "screenshot".repeat(100_000), images: [{ url: "/images/simulator" }] };
    session.history = [full];
    httpServer.listen(0, "127.0.0.1");
    await once(httpServer, "listening");
    const port = (httpServer.address() as { port: number }).port;
    const sockets: WebSocket[] = [];
    async function connect(enabled: boolean) {
      const socket = new WebSocket(`ws://127.0.0.1:${port}`);
      sockets.push(socket);
      const messages: any[] = [];
      socket.on("message", (data) => messages.push(JSON.parse(data.toString())));
      await once(socket, "open");
      socket.send(JSON.stringify({ type: "client_capabilities", performanceMode: enabled, deliveryRevision: 1 }));
      await vi.waitFor(() => expect(messages.some((m) => m.type === "performance_mode_state")).toBe(true));
      socket.send(JSON.stringify({ type: "get_history", sessionId: id }));
      await vi.waitFor(() => expect(messages.some((m) => m.type === "history")).toBe(true));
      return { socket, messages };
    }
    try {
      const first = await connect(true);
      const projected = first.messages.find((m) => m.type === "history");
      expect(projected.messages).toEqual([{ type: "tool_result", toolUseId: "t1", content: "" }]);
      expect(JSON.stringify(projected).length).toBeLessThan(200);
      first.socket.close();
      await once(first.socket, "close");
      const second = await connect(true);
      expect(second.messages.find((m) => m.type === "history").messages).toEqual(projected.messages);
      const standard = await connect(false);
      expect(standard.messages.find((m) => m.type === "history").messages).toEqual([full]);
      expect(session.history).toEqual([full]);
    } finally {
      sockets.forEach((socket) => socket.terminate());
      for (const socket of internal.wss.clients) socket.terminate();
      bridge.close();
    }
  });

  it.each([true, false])("delivers complete history with compression negotiated=%s", async (compressed) => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    // Exercise real transport without starting background agent processes.
    vi.spyOn(bridge as any, "handleConnection").mockImplementation(() => {});
    const payload = { type: "history", messages: Array.from({ length: 150 }, (_, i) => ({ text: `message-${i}: ${"history ".repeat(200)}` })) };
    const wss = (bridge as any).wss;
    wss.on("connection", (socket: WebSocket) => socket.send(JSON.stringify(payload)));
    httpServer.listen(0, "127.0.0.1");
    await once(httpServer, "listening");
    const address = httpServer.address() as { port: number };
    const client = new WebSocket(`ws://127.0.0.1:${address.port}`, { perMessageDeflate: compressed });
    try {
      const [data] = await once(client, "message");
      expect(JSON.parse(data.toString())).toEqual(payload);
      expect(client.extensions.includes("permessage-deflate")).toBe(compressed);
    } finally {
      client.terminate();
      for (const socket of wss.clients) socket.terminate();
      bridge.close();
    }
  });

  it("preserves more than 100 canonical messages and stable user identities", async () => {
    const history = Array.from({ length: 150 }, (_, i) => ({
      role: "user", uuid: `codex:user-turn:${i + 1}`,
      content: [{ type: "text", text: `prompt ${i + 1}` }],
    }));
    codexThreadToSessionHistoryMock.mockReturnValue(history);
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const manager = (bridge as any).sessionManager;
    const id = manager.create("/tmp/project-codex", undefined, undefined, undefined, "codex");
    const session = manager.get(id);
    session.claudeSessionId = "thread-large";
    try {
      const entries = await (bridge as any).codexCanonicalHistoryEntries(session);
      expect(entries).toHaveLength(150);
      expect(entries[0].message.userMessageUuid).toBe("codex:user-turn:1");
      expect(entries[149].message.userMessageUuid).toBe("codex:user-turn:150");
      expect(session.codexOrderedHistoryEntries).toHaveLength(100);
    } finally {
      bridge.close();
    }
  });

  it.each([
    ["keeps the send id of a Codex message with only an image", "[Image attached]", 1, "sent-1"],
    ["does not give the send id of a refused image to the next message", "Next question", undefined, undefined],
  ])("%s", async (_name, text, imageCount, sendId) => {
    codexThreadToSessionHistoryMock.mockReturnValue([{
      role: "user", uuid: "codex:user-turn:1", imageCount, content: [{ type: "text", text }],
    }]);
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const manager = (bridge as any).sessionManager;
    const id = manager.create("/tmp/project-codex", undefined, undefined, undefined, "codex");
    const session = manager.get(id);
    session.claudeSessionId = "thread-image";
    manager.appendHistory(id, {
      type: "user_input", text: "", imageCount: 1,
      userMessageUuid: "codex:user-turn:1", clientMessageId: "sent-1",
    });
    try {
      const entries = await (bridge as any).codexCanonicalHistoryEntries(session);
      expect(entries.map((entry: any) => entry.message.clientMessageId)).toEqual([sendId]);
    } finally {
      bridge.close();
    }
  });

  it("lists a thread split into rollout segments once", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const thread = (id: string, updatedAt: number) => ({
      id,
      preview: id,
      createdAt: updatedAt,
      updatedAt,
      cwd: "/tmp/p",
      agentNickname: null,
      agentRole: null,
      gitBranch: null,
      name: null,
    });
    const listThreads = vi.fn().mockResolvedValue({
      data: [thread("a", 300), thread("b", 200), thread("a", 100)],
      nextCursor: null,
    });
    vi.spyOn(bridge as any, "createStandaloneCodexProcess").mockResolvedValue({
      listThreads,
      stop: vi.fn(),
    });
    try {
      const page = await (bridge as any).listRecentCodexThreads({
        type: "list_recent_sessions",
        provider: "codex",
      });
      expect(page.sessions.map((s: any) => s.sessionId)).toEqual(["a", "b"]);
      expect(page.sessions[0].modified).toBe(new Date(300 * 1000).toISOString());
    } finally {
      bridge.close();
    }
  });

  it("stops dedicated discovery after a list failure", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const stop = vi.fn();
    const listThreads = vi.fn().mockRejectedValue(new Error("discovery failed"));
    vi.spyOn(bridge as any, "createStandaloneCodexProcess").mockResolvedValue({ listThreads, stop });
    try {
      await expect((bridge as any).listRecentCodexThreads({ type: "list_recent_sessions", provider: "codex" })).rejects.toThrow("discovery failed");
      expect(stop).toHaveBeenCalledTimes(1);
    } finally {
      bridge.close();
    }
  });

  it("acknowledges push registration only after relay success", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;
    const registerToken = vi.fn().mockResolvedValue(undefined);
    (bridge as any).pushRelay = { isConfigured: true, registerToken };

    await (bridge as any).handleClientMessage(
      {
        type: "client_capabilities",
        supportedServerMessages: ["push_registration_result"],
      },
      ws,
    );
    ws.send.mockClear();
    await (bridge as any).handleClientMessage(
      {
        type: "push_register",
        token: "token-1",
        platform: "ios",
        requestId: "request-1",
        locale: "ja",
      },
      ws,
    );
    await new Promise((resolve) => setTimeout(resolve, 0));

    expect(registerToken).toHaveBeenCalledWith("token-1", "ios", "ja");
    expect(ws.send).toHaveBeenCalledTimes(1);
    expect(JSON.parse(ws.send.mock.calls[0][0])).toEqual({
      type: "push_registration_result",
      token: "token-1",
      requestId: "request-1",
      success: true,
    });
    expect((bridge as any).tokenLocales.get("token-1")).toBe("ja");
  });

  it("reports relay registration failure to capable clients", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;
    (bridge as any).pushRelay = {
      isConfigured: true,
      registerToken: vi.fn().mockRejectedValue(new Error("relay offline")),
    };
    (bridge as any).tokenLocales.set("token-1", "en");

    await (bridge as any).handleClientMessage(
      {
        type: "client_capabilities",
        supportedServerMessages: ["push_registration_result"],
      },
      ws,
    );
    ws.send.mockClear();
    await (bridge as any).handleClientMessage(
      {
        type: "push_register",
        token: "token-1",
        platform: "ios",
        requestId: "request-1",
      },
      ws,
    );
    await new Promise((resolve) => setTimeout(resolve, 0));

    expect(ws.send).toHaveBeenCalledTimes(1);
    expect(JSON.parse(ws.send.mock.calls[0][0])).toEqual({
      type: "push_registration_result",
      token: "token-1",
      requestId: "request-1",
      success: false,
      error: "Failed to register push token: relay offline",
    });
    expect((bridge as any).tokenLocales.has("token-1")).toBe(false);
  });

  it("serializes same-token registration updates and ignores stale completion", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
    let completeFirst!: () => void;
    const firstRegistration = new Promise<void>((resolve) => {
      completeFirst = resolve;
    });
    const registerToken = vi
      .fn()
      .mockImplementationOnce(() => firstRegistration)
      .mockResolvedValueOnce(undefined);
    (bridge as any).pushRelay = { isConfigured: true, registerToken };
    await (bridge as any).handleClientMessage(
      {
        type: "client_capabilities",
        supportedServerMessages: ["push_registration_result"],
      },
      ws,
    );
    ws.send.mockClear();

    await (bridge as any).handleClientMessage(
      {
        type: "push_register",
        token: "token-1",
        platform: "ios",
        requestId: "request-1",
        locale: "en",
        privacyMode: false,
      },
      ws,
    );
    await (bridge as any).handleClientMessage(
      {
        type: "push_register",
        token: "token-1",
        platform: "ios",
        requestId: "request-2",
        locale: "ja",
        privacyMode: true,
        workerNotifications: "attention",
      },
      ws,
    );
    expect(registerToken).toHaveBeenCalledTimes(1);

    completeFirst();
    await new Promise((resolve) => setTimeout(resolve, 0));

    expect(registerToken).toHaveBeenCalledTimes(2);
    expect(ws.send).toHaveBeenCalledTimes(1);
    expect(JSON.parse(ws.send.mock.calls[0][0])).toMatchObject({
      type: "push_registration_result",
      token: "token-1",
      requestId: "request-2",
      success: true,
    });
    expect((bridge as any).tokenLocales.get("token-1")).toBe("ja");
    expect((bridge as any).tokenPrivacyMode.get("token-1")).toBe(true);
    expect((bridge as any).tokenWorkerNotifications.get("token-1")).toBe("attention");

    // A value this Bridge does not know keeps every notification.
    await (bridge as any).handleClientMessage(
      {
        type: "push_register",
        token: "token-1",
        platform: "ios",
        requestId: "request-3",
        workerNotifications: "someday",
      },
      ws,
    );
    await new Promise((resolve) => setTimeout(resolve, 0));
    expect((bridge as any).tokenLocales.has("token-1")).toBe(true);
    expect((bridge as any).tokenWorkerNotifications.has("token-1")).toBe(false);
  });

  it("does not revive a token when an older registration finishes after unregister", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
    let completeRegistration!: () => void;
    const registration = new Promise<void>((resolve) => {
      completeRegistration = resolve;
    });
    const unregisterToken = vi.fn().mockResolvedValue(undefined);
    (bridge as any).pushRelay = {
      isConfigured: true,
      registerToken: vi.fn(() => registration),
      unregisterToken,
    };
    await (bridge as any).handleClientMessage(
      {
        type: "client_capabilities",
        supportedServerMessages: ["push_registration_result"],
      },
      ws,
    );
    ws.send.mockClear();

    await (bridge as any).handleClientMessage(
      { type: "push_register", token: "token-1", platform: "ios" },
      ws,
    );
    await (bridge as any).handleClientMessage(
      { type: "push_unregister", token: "token-1" },
      ws,
    );
    expect(unregisterToken).not.toHaveBeenCalled();

    completeRegistration();
    await new Promise((resolve) => setTimeout(resolve, 0));

    expect(unregisterToken).toHaveBeenCalledTimes(1);
    expect(ws.send).not.toHaveBeenCalled();
    expect((bridge as any).tokenLocales.has("token-1")).toBe(false);
  });

  it("echoes recent session request metadata for project scoped requests", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;
    getAllRecentSessionsMock.mockResolvedValue({
      sessions: [{ sessionId: "s1", projectPath: "/tmp/project" }],
      hasMore: true,
    });

    (bridge as any).handleClientMessage(
      {
        type: "list_recent_sessions",
        limit: 20,
        offset: 40,
        projectPath: "/tmp/project",
        requestScope: "project",
        provider: "claude",
      },
      ws,
    );
    await Promise.resolve();
    await Promise.resolve();
    await new Promise((resolve) => setTimeout(resolve, 0));

    const recent = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "recent_sessions");
    expect(recent).toMatchObject({
      type: "recent_sessions",
      limit: 20,
      offset: 40,
      projectPath: "/tmp/project",
      requestScope: "project",
    });

    bridge.close();
  });

  it("returns pinned sessions with a first list page", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
    getAllRecentSessionsMock.mockReset();
    getAllRecentSessionsMock.mockResolvedValue({
      sessions: [{ provider: "claude", sessionId: "page", projectPath: "/tmp/p" }],
      hasMore: true,
      pinnedSessions: [
        { provider: "claude", sessionId: "old-pin", projectPath: "/tmp/p" },
      ],
    });

    (bridge as any).handleClientMessage(
      {
        type: "list_recent_sessions",
        limit: 20,
        offset: 0,
        provider: "claude",
        pinnedSessions: [
          { provider: "claude", sessionId: "old-pin" },
          { provider: "codex", sessionId: "other-provider" },
        ],
      },
      ws,
    );
    await new Promise((resolve) => setTimeout(resolve, 0));

    const options = getAllRecentSessionsMock.mock.calls[0][0];
    expect([...options.pinnedSessionKeys]).toEqual(["claude:old-pin"]);
    const recent = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "recent_sessions");
    expect(recent.sessions.map((s: any) => s.sessionId)).toEqual(["page"]);
    expect(recent.pinnedSessions).toEqual([
      expect.objectContaining({
        sessionId: "old-pin",
        workspace: expect.objectContaining({ kind: "unassigned" }),
      }),
    ]);

    bridge.close();
  });

  it("does not resolve pinned sessions for later pages or project pages", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
    getAllRecentSessionsMock.mockReset();
    getAllRecentSessionsMock.mockResolvedValue({ sessions: [], hasMore: false });
    const pinnedSessions = [{ provider: "claude", sessionId: "pin" }];

    (bridge as any).handleClientMessage(
      {
        type: "list_recent_sessions",
        limit: 20,
        offset: 20,
        provider: "claude",
        pinnedSessions,
      },
      ws,
    );
    (bridge as any).handleClientMessage(
      {
        type: "list_recent_sessions",
        limit: 20,
        offset: 0,
        projectPath: "/tmp/p",
        requestScope: "project",
        provider: "claude",
        pinnedSessions,
      },
      ws,
    );
    await new Promise((resolve) => setTimeout(resolve, 0));

    expect(getAllRecentSessionsMock).toHaveBeenCalledTimes(2);
    for (const [options] of getAllRecentSessionsMock.mock.calls) {
      expect(options.pinnedSessionKeys).toBeUndefined();
    }
    const recent = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .filter((m: any) => m.type === "recent_sessions");
    expect(recent).toHaveLength(2);
    for (const message of recent) {
      expect(message.pinnedSessions).toBeUndefined();
    }

    bridge.close();
  });

  it("returns pinned Codex sessions in thread/list shape for all-provider pages", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
    getAllRecentSessionsMock.mockReset();
    getAllRecentSessionsMock.mockResolvedValue({
      sessions: [],
      hasMore: false,
      pinnedSessions: [
        {
          provider: "codex",
          sessionId: "codex-pin",
          projectPath: "/tmp/repo",
          resumeCwd: "/tmp/repo/packages/app",
        },
      ],
    });
    vi.spyOn(bridge as any, "listRecentCodexSessions").mockResolvedValue({
      sessions: [],
      hasMore: false,
    });

    (bridge as any).handleClientMessage(
      {
        type: "list_recent_sessions",
        limit: 20,
        pinnedSessions: [{ provider: "codex", sessionId: "codex-pin" }],
      },
      ws,
    );
    await new Promise((resolve) => setTimeout(resolve, 0));

    const recent = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "recent_sessions");
    expect(recent.pinnedSessions).toEqual([
      expect.objectContaining({
        sessionId: "codex-pin",
        projectPath: "/tmp/repo/packages/app",
      }),
    ]);

    bridge.close();
  });

  it("looks up pinned Codex threads directly for thread/list pages", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
    vi.spyOn(bridge as any, "listRecentCodexThreads").mockResolvedValue({
      sessions: [{ provider: "codex", sessionId: "page", projectPath: "/tmp/p" }],
      hasMore: true,
    });
    getPinnedCodexSessionsMock.mockReset();
    getPinnedCodexSessionsMock.mockResolvedValue([
      { provider: "codex", sessionId: "old-thread", projectPath: "/tmp/p" },
    ]);

    (bridge as any).handleClientMessage(
      {
        type: "list_recent_sessions",
        limit: 20,
        offset: 0,
        provider: "codex",
        pinnedSessions: [
          { provider: "codex", sessionId: "old-thread" },
          { provider: "claude", sessionId: "claude-pin" },
        ],
      },
      ws,
    );
    await new Promise((resolve) => setTimeout(resolve, 0));

    expect(getPinnedCodexSessionsMock).toHaveBeenCalledWith(
      expect.objectContaining({
        threadIds: ["old-thread"],
      }),
    );
    const recent = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "recent_sessions");
    expect(recent.sessions.map((s: any) => s.sessionId)).toEqual(["page"]);
    expect(recent.pinnedSessions.map((s: any) => s.sessionId)).toEqual([
      "old-thread",
    ]);

    bridge.close();
  });

  describe("recent session filters (recent_sessions_filters_v1)", () => {
    const fixtureSessions = [
      {
        sessionId: "a-new",
        provider: "claude",
        projectPath: "/tmp/a",
        created: "2026-10-01T00:00:00.000Z",
        modified: "2026-11-02T10:00:00.000Z",
      },
      {
        sessionId: "b-mid",
        provider: "claude",
        projectPath: "/tmp/b",
        created: "2026-11-01T12:00:00.000Z",
        modified: "2026-11-01T12:00:00.000Z",
      },
      {
        sessionId: "c-old",
        provider: "claude",
        projectPath: "/tmp/c",
        created: "2026-10-30T00:00:00.000Z",
        modified: "2026-10-30T00:00:00.000Z",
      },
      {
        sessionId: "proj",
        provider: "claude",
        projectPath: "/tmp/elsewhere",
        created: "2026-10-29T00:00:00.000Z",
        modified: "2026-10-29T00:00:00.000Z",
      },
    ];
    const workspaceStore = {
      listProjects: vi.fn(() => [
        { id: "project-b", name: "B", rootPaths: ["/tmp/b"] },
        { id: "project-x", name: "X", rootPaths: ["/tmp/x"] },
      ]),
      resolveRecentWorkspace: vi.fn((_provider: string, sessionId: string) =>
        sessionId === "proj"
          ? { kind: "project", projectId: "project-x", rootPaths: ["/tmp/x"] }
          : undefined,
      ),
    };

    function mockIndexedListing(): void {
      getAllRecentSessionsMock.mockReset();
      getAllRecentSessionsMock.mockImplementation(async (options: any) => {
        const filtered = options.sessionFilter
          ? fixtureSessions.filter(options.sessionFilter)
          : fixtureSessions;
        return {
          sessions: filtered.slice(options.offset, options.offset + options.limit),
          hasMore: options.offset + options.limit < filtered.length,
        };
      });
    }

    async function list(bridge: any, msg: Record<string, unknown>) {
      return bridge.listRecentSessions({
        type: "list_recent_sessions",
        provider: "claude",
        limit: 20,
        offset: 0,
        ...msg,
      });
    }

    function ids(result: { sessions: any[] }): string[] {
      return result.sessions.map((session) => session.sessionId);
    }

    it("advertises the capability in session_list", () => {
      const bridge = new BridgeWebSocketServer({ server: httpServer });
      const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
      (bridge as any).sendSessionList(ws);
      const catalog = ws.send.mock.calls
        .map((call: unknown[]) => JSON.parse(call[0] as string))
        .find((message: any) => message.type === "session_list");
      expect(catalog.protocolCapabilities).toContain(
        "recent_sessions_filters_v1",
      );
      expect(catalog.protocolCapabilities).toContain("recent_session_origin_v1");
      expect(catalog.protocolCapabilities).toContain("file_index_sync_v1");
      expect(catalog.protocolCapabilities).toContain("worker_sessions_v2");
      bridge.close();
    });

    it("pages worker origins across providers and applies pins, project and bot filters before slicing", async () => {
      const bridge = new BridgeWebSocketServer({ server: httpServer, workspaceStore: workspaceStore as any });
      try {
        const internal = bridge as any;
        internal.availableAcpProviders.add("antigravity");
        const rows = fixtureSessions.map(row => ({ ...row, provider: "codex" }));
        getAllRecentSessionsMock.mockImplementation(async (options: any) => {
          const filtered = rows.filter(options.sessionFilter);
          return { sessions: filtered.slice(0, options.limit), hasMore: false };
        });
        vi.spyOn(bridge, "listRecentAntigravitySessions").mockResolvedValue(
          [1, 2].map(i => ({ ...rows[i], provider: "antigravity", sessionId: "agy" + i,
            modified: "2026-10-2" + (9 - i) + "T00:00:00Z" })) as any,
        );
        vi.spyOn(bridge.bots.store, "worker").mockImplementation((_, id) =>
          id === "a-new" ? undefined : { botId: id === "b-mid" ? "other" : "removed", id } as any);
        const request = { provider: undefined, includeAntigravity: true, sessionOrigin: "worker", originBotId: "removed" };
        const first = await list(bridge, { ...request, limit: 2 });
        expect(ids(first)).toEqual(["c-old", "proj"]);
        expect(first.hasMore).toBe(true);
        expect(first.sessions[0].botOrigin.deleted).toBe(true);
        const next = await list(bridge, { ...request, offset: 2, limit: 2 });
        expect(ids(next)).toEqual(["agy1", "agy2"]);
        expect(next.hasMore).toBe(false);
        expect(ids(await list(bridge, { ...request, projectId: "project-x", requestScope: "project" }))).toEqual(["proj"]);
        expect(ids(await list(bridge, { ...request, pinnedOnly: true, pinnedSessions: [
          { provider: "codex", sessionId: "b-mid" }, { provider: "antigravity", sessionId: "agy2" },
        ] }))).toEqual(["agy2"]);
        expect(ids(await list(bridge, { provider: "codex", sessionOrigin: "manual" }))).toEqual(["a-new"]);
        expect(ids(await list(bridge, { provider: "codex", sessionOrigin: "worker" }))).toEqual(["b-mid", "c-old", "proj"]);
      } finally {
        bridge.close();
      }
    });

    describe("Antigravity", () => {
      function catalogOf(bridge: BridgeWebSocketServer): any {
        const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
        (bridge as any).sendSessionList(ws);
        return ws.send.mock.calls
          .map((call: unknown[]) => JSON.parse(call[0] as string))
          .find((message: any) => message.type === "session_list");
      }

      it("advertises antigravity_v1 only once the CLI is detected", async () => {
        const absent = new BridgeWebSocketServer({ server: httpServer });
        await (absent as any).refreshAcpAvailability();
        expect(catalogOf(absent).protocolCapabilities).not.toContain(
          "antigravity_v1",
        );
        absent.close();

        const present = new BridgeWebSocketServer({
          server: httpServer,
          detectAntigravity: async () => true,
        });
        expect(catalogOf(present).protocolCapabilities).not.toContain(
          "antigravity_v1",
        );
        await (present as any).refreshAcpAvailability();
        expect(catalogOf(present).protocolCapabilities).toContain(
          "antigravity_v1",
        );
        present.close();
      });

      it("offers Copilot only where its CLI is found, and lists it only when asked", async () => {
        const bridge = new BridgeWebSocketServer({
          server: httpServer,
          detectAcpProvider: async (id) => id === "copilot",
        });
        const internal = bridge as any;
        const listRecent = vi.spyOn(acpProvider("copilot"), "listRecent").mockResolvedValue([
          { sessionId: "g1", provider: "copilot", modified: "2026-11-03T00:00:00Z", projectPath: "/p" },
        ]);
        vi.spyOn(internal, "listRecentClaudeAndCodexSessions").mockResolvedValue({ sessions: [], hasMore: false });
        const list = (msg: Record<string, unknown>) =>
          internal.listRecentSessions({ type: "list_recent_sessions", ...msg });
        try {
          expect(catalogOf(bridge).protocolCapabilities).not.toContain("copilot_v1");
          await internal.refreshAcpAvailability();
          expect(catalogOf(bridge).protocolCapabilities).toContain("copilot_v1");
          expect(catalogOf(bridge).protocolCapabilities).not.toContain("antigravity_v1");
          // Older apps would resume these rows as Claude sessions.
          expect(ids(await list({}))).toEqual([]);
          expect(ids(await list({ includeAntigravity: true }))).toEqual([]);
          expect(ids(await list({ includeProviders: ["copilot"] }))).toEqual(["g1"]);
          expect(ids(await list({ provider: "copilot" }))).toEqual(["g1"]);
        } finally {
          listRecent.mockRestore();
          bridge.close();
        }
      });

      it("merges Antigravity rows only for clients that ask for them", async () => {
        const bridge = new BridgeWebSocketServer({
          server: httpServer,
          detectAntigravity: async () => true,
        });
        const internal = bridge as any;
        await internal.refreshAcpAvailability();
        const claude = {
          sessionId: "c1",
          provider: "claude",
          modified: "2026-11-02T00:00:00Z",
        };
        const antigravity = [
          { sessionId: "a2", provider: "antigravity", modified: "2026-11-03T00:00:00Z", projectPath: "/p" },
          { sessionId: "a1", provider: "antigravity", modified: "2026-11-01T00:00:00Z", projectPath: "/p" },
        ];
        vi.spyOn(internal, "listRecentClaudeAndCodexSessions").mockResolvedValue({
          sessions: [claude],
          hasMore: true,
        });
        vi.spyOn(internal, "listRecentAntigravitySessions").mockResolvedValue(
          antigravity,
        );
        const list = (msg: Record<string, unknown>) =>
          internal.listRecentSessions({ type: "list_recent_sessions", ...msg });

        // Older apps would resume these rows as Claude sessions.
        expect(ids(await list({}))).toEqual(["c1"]);
        const merged = await list({ includeAntigravity: true });
        expect(ids(merged)).toEqual(["a2", "c1", "a1"]);
        expect(await list({ includeProviders: ["antigravity"] })).toEqual(merged);
        expect(await list({ includeProviders: ["antigravity"], includeAntigravity: true })).toEqual(merged);
        expect(merged.hasMore).toBe(true);
        // Later pages and filtered listings page Claude/Codex rows only.
        expect(ids(await list({ includeAntigravity: true, offset: 20 }))).toEqual(["c1"]);
        expect(
          ids(await list({ includeAntigravity: true, namedOnly: true })),
        ).toEqual(["c1"]);
        // Title searches and a project path are filters Antigravity can apply.
        expect(
          ids(await list({ includeAntigravity: true, searchQuery: "x" })),
        ).toEqual(["a2", "c1", "a1"]);

        const own = await list({ provider: "antigravity", limit: 1 });
        expect(ids(own)).toEqual(["a2"]);
        expect(own.hasMore).toBe(true);
        expect(
          ids(await list({ provider: "antigravity", limit: 1, offset: 1 })),
        ).toEqual(["a1"]);
        bridge.close();
      });

      it("advertises the ACP wire independently, then shares the cached catalog with both v1 paths", async () => {
        const dir = mkdtempSync(join(tmpdir(), "sozoro-acp-catalog-"));
        const catalog = {
          models: [{ id: "one", name: "One" }], modelOptions: [],
          authMode: "login" as const, permissionModes: ["default" as const],
        };
        const fetchCatalog = vi.fn(async () => catalog);
        const detect = vi.fn(async (id: string) => id === "antigravity");
        const store = new AntigravityStore(dir);
        const persisted = vi.spyOn(store, "setCatalog");
        const bridge = new BridgeWebSocketServer({
          server: httpServer, detectAcpProvider: detect,
          antigravityStore: store,
          fetchAntigravityCatalog: fetchCatalog,
        });
        const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
        const reply = () => JSON.parse(ws.send.mock.calls.at(-1)[0]);
        try {
          expect(catalogOf(bridge).protocolCapabilities).toContain("acp_providers_v1");
          expect(catalogOf(bridge)).not.toHaveProperty("providerCatalogs");
          const request = { type: "get_provider_catalog", provider: "antigravity", requestId: "r1" } as const;
          await bridge.handleClientMessage(request, ws);
          expect(reply()).toEqual({ ...request, type: "provider_catalog", error: expect.any(String) });
          await (bridge as any).refreshAcpAvailability();
          expect(detect).toHaveBeenCalledWith("antigravity");
          expect(catalogOf(bridge)).not.toHaveProperty("antigravityCatalog");
          expect(fetchCatalog).not.toHaveBeenCalled();
          await bridge.handleClientMessage(request, ws);
          expect(reply()).toEqual({ ...request, type: "provider_catalog", catalog });
          expect(catalogOf(bridge)).toMatchObject({
            providerCatalogs: { antigravity: catalog }, antigravityCatalog: catalog,
          });
          await bridge.handleClientMessage({ type: "get_antigravity_catalog", requestId: "old" }, ws);
          expect(reply()).toEqual({ type: "antigravity_catalog", requestId: "old", catalog });
          expect(fetchCatalog).toHaveBeenCalledTimes(1);
          detect.mockRejectedValue(new Error("uninstalled"));
          await (bridge as any).refreshAcpAvailability();
          expect(catalogOf(bridge)).not.toHaveProperty("providerCatalogs");
          expect(catalogOf(bridge).protocolCapabilities).not.toContain("antigravity_v1");
        } finally {
          bridge.close();
          await Promise.all(persisted.mock.results.map((result) => result.value));
          rmSync(dir, { recursive: true, force: true });
        }
      });

      it("returns provider-scoped catalog failures without substituting another provider", async () => {
        const dir = mkdtempSync(join(tmpdir(), "sozoro-acp-missing-"));
        const fetchCatalog = vi.fn().mockRejectedValue(new Error("sign in"));
        const bridge = new BridgeWebSocketServer({
          server: httpServer, detectAntigravity: async () => true,
          antigravityStore: new AntigravityStore(dir), fetchAntigravityCatalog: fetchCatalog,
        });
        try {
          await (bridge as any).refreshAcpAvailability();
          const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
          for (const provider of ["claude", "codex", "antigravity"] as const) {
            await bridge.handleClientMessage({ type: "get_provider_catalog", provider, requestId: provider }, ws);
            expect(JSON.parse(ws.send.mock.calls.at(-1)[0])).toEqual({
              type: "provider_catalog", provider, requestId: provider,
              error: provider === "antigravity" ? "sign in" : expect.any(String),
            });
          }
          expect(fetchCatalog).toHaveBeenCalledTimes(1);
        } finally {
          bridge.close();
          rmSync(dir, { recursive: true, force: true });
        }
      });

      it("applies ACP settings to the resolved session and resends the actual settings after partial rejection", async () => {
        const bridge = new BridgeWebSocketServer({ server: httpServer });
        const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
        const id = bridge.sessionManager.create("/tmp", {}, undefined, undefined, "antigravity");
        const proc = new AntigravityProcess();
        const session = bridge.sessionManager.get(id)!;
        session.process = proc;
        const setModel = vi.spyOn(proc, "setModel").mockResolvedValue();
        const setLevel = vi.spyOn(proc, "setThoughtLevel").mockRejectedValue(new Error("bad level"));
        const broadcast = vi.spyOn(bridge, "broadcastSessionList");
        try {
          await bridge.handleClientMessage({ type: "set_provider_settings", model: " family " }, ws);
          expect(setModel).toHaveBeenCalledWith("family");
          expect(broadcast).toHaveBeenCalledOnce();
          await bridge.handleClientMessage({
            type: "set_provider_settings", sessionId: id, model: "next", thoughtLevel: "bad",
          }, ws);
          expect(setModel).toHaveBeenCalledWith("next");
          expect(setLevel).toHaveBeenCalledWith("bad");
          const replies = ws.send.mock.calls.map(([body]: string[]) => JSON.parse(body));
          expect(replies).toMatchObject([
            { type: "error", errorCode: "set_provider_settings_rejected", sessionId: id },
            { type: "system", subtype: "antigravity_settings", sessionId: id,
              provider: "antigravity", acpSettings: proc.settings, antigravity: proc.settings },
          ]);
          ws.send.mockClear();
          await bridge.handleClientMessage({ type: "set_antigravity_settings", sessionId: id, thoughtLevel: "bad" }, ws);
          expect(JSON.parse(ws.send.mock.calls[0][0]).errorCode).toBe("set_antigravity_settings_rejected");
          const claude = bridge.sessionManager.create("/tmp");
          await bridge.handleClientMessage({ type: "set_provider_settings", sessionId: claude, model: "m" }, ws);
          expect(JSON.parse(ws.send.mock.calls.at(-1)[0]).errorCode).toBe("set_provider_settings_unsupported");
        } finally {
          bridge.close();
        }
      });

      it("advertises antigravity_v2 and serves the catalog without a session", async () => {
        const fetchAntigravityCatalog = vi.fn(async () => ({
          models: [{ id: "gemini-3.8-flash-high", name: "Flash (High)" }],
          modelOptions: [],
          permissionModes: ["default" as const],
          authMode: "login" as const,
          tier: { name: "Google AI Ultra" },
        }));
        const dir = mkdtempSync(join(tmpdir(), "ccpocket-agy-"));
        const bridge = new BridgeWebSocketServer({
          server: httpServer,
          detectAntigravity: async () => true,
          fetchAntigravityCatalog,
          antigravityStore: new AntigravityStore(dir),
        });
        await (bridge as any).refreshAcpAvailability();
        expect(catalogOf(bridge).protocolCapabilities).toContain("antigravity_v2");
        const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
        const ask = () =>
          (bridge as any).handleClientMessage(
            { type: "get_antigravity_catalog", requestId: "r1" },
            ws,
          );
        await ask();
        await ask();
        await vi.waitFor(() => expect(ws.send).toHaveBeenCalledTimes(2));
        expect(JSON.parse(ws.send.mock.calls[0][0])).toMatchObject({
          type: "antigravity_catalog",
          requestId: "r1",
          catalog: { tier: { name: "Google AI Ultra" } },
        });
        // One helper process answers both requests.
        expect(fetchAntigravityCatalog).toHaveBeenCalledTimes(1);
        bridge.close();

        // Each read leaves an empty conversation in the agy profile, so a
        // restarted Bridge reuses the stored catalog instead of reading again.
        await vi.waitFor(() =>
          expect(existsSync(join(dir, "antigravity-sessions.json"))).toBe(true),
        );
        const store = new AntigravityStore(dir);
        await store.init();
        const restarted = new BridgeWebSocketServer({
          server: httpServer,
          detectAntigravity: async () => true,
          fetchAntigravityCatalog,
          antigravityStore: store,
        });
        await expect((restarted as any).antigravityCatalog()).resolves.toMatchObject({
          tier: { name: "Google AI Ultra" },
        });
        expect(fetchAntigravityCatalog).toHaveBeenCalledTimes(1);
        restarted.close();
        rmSync(dir, { recursive: true, force: true });
      });

      it("manages Antigravity shared permissions and Bridge approval history over WebSocket", async () => {
        const dir = mkdtempSync(join(tmpdir(), "ccpocket-ag-perms-ws-"));
        const configPath = join(dir, "config.json");
        const permissionsStore = new AntigravityConfigPermissionsStore(configPath);
        const historyStore = new AntigravityApprovalHistoryStore(dir);
        await historyStore.init();
        historyStore.recordRequest(
          {
            toolUseId: "tu-1",
            toolKind: "execute",
            toolName: "Bash",
            command: "gh run list --limit 5",
            permissionMode: "auto",
          },
          { sessionId: "s-1", projectPath: "/repo" },
        );

        const bridge = new BridgeWebSocketServer({
          server: httpServer,
          detectAntigravity: async () => true,
          antigravityStore: new AntigravityStore(dir),
          antigravityPermissionsStore: permissionsStore,
          antigravityApprovalHistoryStore: historyStore,
        });
        await (bridge as any).refreshAcpAvailability();
        expect(catalogOf(bridge).protocolCapabilities).toContain(
          "antigravity_permissions_v1",
        );

        const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
        await (bridge as any).handleClientMessage(
          {
            type: "get_antigravity_permissions",
            requestId: "ag-perm-1",
            sessionId: "s-1",
          },
          ws,
        );
        const first = JSON.parse(ws.send.mock.calls.at(-1)[0]);
        expect(first).toMatchObject({
          type: "antigravity_permissions",
          requestId: "ag-perm-1",
          configPath,
          permissions: { allow: [], ask: [], deny: [] },
        });
        expect(first.history).toHaveLength(1);
        expect(first.history[0].suggestedRule).toBe("command(gh run list)");
        expect(first.history[0].alreadyAllowed).toBe(false);

        await (bridge as any).handleClientMessage(
          {
            type: "update_antigravity_permission",
            requestId: "ag-perm-2",
            action: "add",
            list: "allow",
            rule: "command(gh run list)",
            sessionId: "s-1",
          },
          ws,
        );
        const second = JSON.parse(ws.send.mock.calls.at(-1)[0]);
        expect(second).toMatchObject({
          type: "antigravity_permissions",
          requestId: "ag-perm-2",
          permissions: { allow: ["command(gh run list)"], ask: [], deny: [] },
        });
        expect(second.history[0].alreadyAllowed).toBe(true);

        await (bridge as any).handleClientMessage(
          {
            type: "dismiss_antigravity_approval_history",
            requestId: "ag-perm-3",
            id: second.history[0].id,
            sessionId: "s-1",
          },
          ws,
        );
        const third = JSON.parse(ws.send.mock.calls.at(-1)[0]);
        expect(third).toMatchObject({
          type: "antigravity_permissions",
          requestId: "ag-perm-3",
        });
        expect(third.history).toEqual([]);

        bridge.close();
        rmSync(dir, { recursive: true, force: true });
      });

      it("reads Antigravity usage when asked and reuses a recent reading", async () => {
        const fetchAntigravityUsage = vi.fn(async () => [
          {
            provider: "antigravity" as const,
            label: "Gemini Models",
            fiveHour: { utilization: 1, resetsAt: "2026-11-19T17:30:14Z" },
            sevenDay: null,
          },
        ]);
        const bridge = new BridgeWebSocketServer({
          server: httpServer,
          detectAntigravity: async () => true,
          fetchAntigravityUsage,
          antigravityConfig: { bin: "agy", requireApiKey: false },
        });
        const internal = bridge as any;
        await internal.refreshAcpAvailability();

        // Clients asking together share one read.
        const [first, second] = await Promise.all([
          internal.antigravityUsage(false),
          internal.antigravityUsage(false),
        ]);
        expect(first).toHaveLength(1);
        expect(second).toHaveLength(1);
        // Later requests, and refreshes within a minute, reuse the reading.
        expect(await internal.antigravityUsage(true)).toHaveLength(1);
        expect(fetchAntigravityUsage).toHaveBeenCalledTimes(1);

        // A tapped refresh reads again after a minute; other requests wait
        // fifteen.
        internal.antigravityUsageCache.at = Date.now() - 2 * 60_000;
        await internal.antigravityUsage(false);
        expect(fetchAntigravityUsage).toHaveBeenCalledTimes(1);
        fetchAntigravityUsage.mockResolvedValueOnce([]);
        // Who asks meanwhile gets the new reading too.
        const refreshed = internal.antigravityUsage(true);
        expect(await internal.antigravityUsage(false)).toEqual([]);
        await refreshed;
        expect(fetchAntigravityUsage).toHaveBeenCalledTimes(2);
        bridge.close();
      });

      it("keeps the name of a recent Antigravity conversation", async () => {
        const dir = mkdtempSync(join(tmpdir(), "ccpocket-agy-"));
        const bridge = new BridgeWebSocketServer({
          server: httpServer,
          detectAntigravity: async () => true,
          antigravityStore: new AntigravityStore(dir),
        });
        const internal = bridge as any;
        await internal.refreshAcpAvailability();
        internal.antigravitySessionsCache = {
          at: Date.now(),
          entries: Promise.resolve([
            { sessionId: "a1", projectPath: "/p", title: "agy title" },
          ]),
        };
        const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
        await internal.handleClientMessage(
          {
            type: "rename_session",
            sessionId: "a1",
            name: "My name",
            provider: "antigravity",
            providerSessionId: "a1",
            projectPath: "/p",
          },
          ws,
        );
        await vi.waitFor(() =>
          expect(
            ws.send.mock.calls
              .map((call: unknown[]) => JSON.parse(call[0] as string))
              .find((message: any) => message.type === "rename_result"),
          ).toMatchObject({ success: true, name: "My name" }),
        );
        const rows = await internal.listRecentAntigravitySessions({
          type: "list_recent_sessions",
        });
        expect(rows[0]).toMatchObject({ sessionId: "a1", name: "My name" });
        bridge.close();
        rmSync(dir, { recursive: true, force: true });
      });

      it("lists nothing for Antigravity while the CLI is unavailable", async () => {
        const bridge = new BridgeWebSocketServer({ server: httpServer });
        expect(
          await (bridge as any).listRecentAntigravitySessions({
            type: "list_recent_sessions",
          }),
        ).toEqual([]);
        bridge.close();
      });

      it("supports namedOnly, date filters, pinning, and resolve_session_link for Antigravity", async () => {
        const dir = mkdtempSync(join(tmpdir(), "ccpocket-agy-filter-"));
        const store = new AntigravityStore(dir);
        await store.setName("a2", "Pinned Named");
        await store.setPermissionMode("a2", "plan", "auto");
        const bridge = new BridgeWebSocketServer({
          server: httpServer,
          detectAntigravity: async () => true,
          antigravityStore: store,
        });
        const internal = bridge as any;
        await internal.refreshAcpAvailability();
        internal.antigravitySessionsCache = {
          at: Date.now(),
          entries: Promise.resolve([
            { sessionId: "a2", projectPath: "/p", title: "Title 2", updatedAt: "2026-11-10T00:00:00Z" },
            { sessionId: "a1", projectPath: "/p", title: "Title 1", updatedAt: "2026-11-01T00:00:00Z" },
          ]),
        };

        // namedOnly includes named Antigravity session
        const namedOnly = await internal.listRecentSessions({
          type: "list_recent_sessions",
          provider: "antigravity",
          namedOnly: true,
        });
        expect(ids(namedOnly)).toEqual(["a2"]);
        expect(namedOnly.sessions[0]).toMatchObject({
          sessionId: "a2",
          name: "Pinned Named",
          permissionMode: "plan",
        });

        // Date filter
        const dated = await internal.listRecentSessions({
          type: "list_recent_sessions",
          provider: "antigravity",
          modifiedAfter: "2026-11-05T00:00:00Z",
        });
        expect(ids(dated)).toEqual(["a2"]);

        // Pinned sessions & pinnedOnly
        const withPinned = await internal.listRecentSessions({
          type: "list_recent_sessions",
          provider: "antigravity",
          pinnedSessions: [{ provider: "antigravity", sessionId: "a1" }],
        });
        expect(withPinned.pinnedSessions?.map((s: any) => s.sessionId)).toEqual(["a1"]);

        const pinnedOnly = await internal.listRecentSessions({
          type: "list_recent_sessions",
          provider: "antigravity",
          pinnedSessions: [{ provider: "antigravity", sessionId: "a1" }],
          pinnedOnly: true,
        });
        expect(ids(pinnedOnly)).toEqual(["a1"]);

        // resolve_session_link for Antigravity
        const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
        await internal.handleClientMessage(
          {
            type: "resolve_session_link",
            requestId: "req-agy-link",
            sessionId: "a2",
            provider: "antigravity",
          },
          ws,
        );
        const linkMsg = ws.send.mock.calls
          .map((call: unknown[]) => JSON.parse(call[0] as string))
          .find((m: any) => m.type === "session_link_resolution");
        expect(linkMsg).toMatchObject({
          requestId: "req-agy-link",
          sourceSessionId: "a2",
          status: "recent",
          provider: "antigravity",
          recentSession: { sessionId: "a2", name: "Pinned Named" },
        });

        bridge.close();
        rmSync(dir, { recursive: true, force: true });
      });

      it("preserves default auto on start, persists/restores mode & worktree on resume, and serves Antigravity transcripts & cached commands", async () => {
        const dir = mkdtempSync(join(tmpdir(), "ccpocket-agy-flow-"));
        const worktreeDir = mkdtempSync(join(tmpdir(), "ccpocket-agy-wt-"));
        const store = new AntigravityStore(dir);
        await store.setModel("conv-r1", "gemini-3.8-flash-high");
        await store.setPermissionMode("conv-r1", "plan", "acceptEdits");
        await store.addCompaction("conv-r1", {
          afterUserTurns: 1,
          id: "cmp-r1",
          timestamp: "2026-11-20T00:00:00Z",
          trigger: "manual",
        });

        const bridge = new BridgeWebSocketServer({
          server: httpServer,
          detectAntigravity: async () => true,
          antigravityStore: store,
        });
        const internal = bridge as any;
        await internal.refreshAcpAvailability();
        vi.spyOn(internal.sessionManager, "getCachedCommands").mockReturnValue({
          slashCommands: ["compact", "plan"],
          slashCommandDescriptions: { compact: "Compact conversation" },
          skills: [],
          apps: [],
          plugins: [],
        });
        const createSpy = vi.spyOn(internal.sessionManager, "create");

        // 1. Start without mode fields -> passes permissionMode: undefined (allows default auto)
        const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
        await internal.handleClientMessage(
          { type: "start", projectPath: dir, provider: "antigravity" },
          ws,
        );
        expect(createSpy).toHaveBeenCalled();
        const startCall = createSpy.mock.calls[0] as unknown[];
        expect((startCall[7] as any).permissionMode).toBeUndefined();
        let createdMsg: any;
        await vi.waitFor(() => {
          createdMsg = ws.send.mock.calls
            .map((call: unknown[]) => JSON.parse(call[0] as string))
            .find((m: any) => m.type === "system" && m.subtype === "session_created");
          expect(createdMsg).toBeDefined();
        });
        expect(createdMsg).toMatchObject({
          provider: "antigravity",
          slashCommands: ["compact", "plan"],
          slashCommandDescriptions: { compact: "Compact conversation" },
        });

        // 2. broadcastSessionMessage persists permissionMode & modeBeforePlan
        const createdSession = internal.sessionManager.get(createdMsg.sessionId);
        createdSession.claudeSessionId = "conv-live";
        createdSession.provider = "antigravity";
        internal.broadcastSessionMessage(createdMsg.sessionId, {
          type: "system",
          subtype: "init",
          provider: "antigravity",
          sessionId: "conv-live",
          permissionMode: "auto",
          model: "gemini-3.8-flash-high",
        });
        internal.broadcastSessionMessage(createdMsg.sessionId, {
          type: "system",
          subtype: "antigravity_settings",
          provider: "antigravity",
          sessionId: "conv-live",
          permissionMode: "plan",
          model: "gemini-3.8-flash-high",
        });
        await vi.waitFor(() =>
          expect(store.get("conv-live")).toMatchObject({
            permissionMode: "plan",
            modeBeforePlan: "auto",
            model: "gemini-3.8-flash-high",
          }),
        );

        // 3. sendCachedCommands includes provider and slashCommandDescriptions
        ws.send.mockClear();
        internal.sendCachedCommands(ws, createdMsg.sessionId, createdSession);
        const cachedMsg = JSON.parse(ws.send.mock.calls[0][0]);
        expect(cachedMsg).toMatchObject({
          type: "system",
          subtype: "supported_commands",
          provider: "antigravity",
          slashCommands: ["compact", "plan"],
          slashCommandDescriptions: { compact: "Compact conversation" },
        });

        // Joining it approves nothing: the mode stays the one it runs in.
        const joined = createdSession.process;
        internal.sessionManager.waitForPendingMessages = async () => {};
        Object.setPrototypeOf(joined, AntigravityProcess.prototype);
        Object.defineProperty(joined, "permissionMode", { value: "default" });
        for (const fields of [{ permissionMode: "bypassPermissions" }, { executionMode: "fullAccess" }]) {
          ws.send.mockClear();
          await internal.handleClientMessage(
            { type: "resume_session", sessionId: "conv-live", projectPath: dir, provider: "antigravity", ...fields },
            ws,
          );
          expect(
            ws.send.mock.calls
              .map((call: unknown[]) => JSON.parse(call[0] as string))
              .find((m: any) => m.subtype === "session_created"),
          ).toMatchObject({ sessionId: createdMsg.sessionId, permissionMode: "default" });
        }
        expect(joined.setPermissionMode).not.toHaveBeenCalled();
        // An interrupt right behind a message finds it sent.
        joined.sendInput.mockReturnValue(true);
        joined.flushPendingOutput = vi.fn();
        const sending = [
          internal.handleClientMessage({ type: "input", sessionId: createdMsg.sessionId, text: "go" }, ws),
          internal.handleClientMessage({ type: "interrupt", sessionId: createdMsg.sessionId }, ws),
        ];
        await Promise.all(sending);
        expect(joined.sendInput.mock.invocationCallOrder[0])
          .toBeLessThan(joined.interrupt.mock.invocationCallOrder[0]);
        Object.setPrototypeOf(joined, Object.prototype);

        // 4. get_session_transcript returns provider: "antigravity" with untrimmed transcript
        createdSession.acpTranscript = Array.from({ length: 120 }, (_, i) => ({
          role: "user",
          content: [{ type: "text", text: `turn ${i}` }],
        }));
        ws.send.mockClear();
        await internal.handleClientMessage(
          {
            type: "get_session_transcript",
            requestId: "tr-agy",
            sessionId: createdMsg.sessionId,
            limit: 50,
          },
          ws,
        );
        const transcriptMsg = ws.send.mock.calls
          .map((call: unknown[]) => JSON.parse(call[0] as string))
          .find((m: any) => m.type === "session_transcript");
        expect(transcriptMsg).toMatchObject({
          requestId: "tr-agy",
          provider: "antigravity",
          total: 120,
          startIndex: 70,
          endIndex: 120,
        });
        expect(transcriptMsg.messages).toHaveLength(50);

        // 5. resume_session restores remembered permissionMode, modeBeforePlan, compactions, and worktree
        vi.spyOn(internal.worktreeStore, "get").mockReturnValue({
          sessionId: "conv-r1",
          worktreePath: worktreeDir,
          worktreeBranch: "feat/agy",
          projectPath: dir,
          createdAt: "2026-11-20T00:00:00Z",
        });
        createSpy.mockClear();
        await internal.handleClientMessage(
          {
            type: "resume_session",
            sessionId: "conv-r1",
            projectPath: dir,
            provider: "antigravity",
          },
          ws,
        );
        expect(createSpy).toHaveBeenCalledTimes(1);
        const resumeCall = createSpy.mock.calls[0] as unknown[];
        const resumeWtOpts = resumeCall[3];
        const resumeAgyOpts = resumeCall[7];
        expect(resumeAgyOpts).toMatchObject({
          sessionId: "conv-r1",
          model: "gemini-3.8-flash-high",
          permissionMode: "plan",
          modeBeforePlan: "acceptEdits",
          compactions: [{ afterUserTurns: 1, id: "cmp-r1", trigger: "manual" }],
        });
        expect(resumeWtOpts).toEqual({
          existingWorktreePath: worktreeDir,
          worktreeBranch: "feat/agy",
        });
        const resumeCreated = ws.send.mock.calls
          .map((call: unknown[]) => JSON.parse(call[0] as string))
          .findLast(
            (m: any) => m.type === "system" && m.subtype === "session_created",
          );
        expect(resumeCreated?.claudeSessionId).toBe("conv-r1");

        // 6. resume_session falls back to main repo path when worktree directory was deleted
        vi.spyOn(internal.worktreeStore, "get").mockReturnValue(undefined);
        createSpy.mockClear();
        await internal.handleClientMessage(
          {
            type: "resume_session",
            sessionId: "conv-deleted-wt",
            projectPath: join(dir, ".claude", "worktrees", "deleted-wt"),
            provider: "antigravity",
            // Antigravity never read the older mode fields.
            executionMode: "fullAccess",
          },
          ws,
        );
        expect(createSpy).toHaveBeenCalledTimes(1);
        expect(createSpy.mock.calls[0][0]).toBe(dir);
        expect((createSpy.mock.calls[0] as any[])[7].permissionMode).toBeUndefined();

        bridge.close();
        rmSync(dir, { recursive: true, force: true });
        rmSync(worktreeDir, { recursive: true, force: true });
      });
    });

    it("ORs projectFilters by path and project id", async () => {
      mockIndexedListing();
      const bridge = new BridgeWebSocketServer({
        server: httpServer,
        workspaceStore: workspaceStore as any,
      });

      const result = await list(bridge, {
        projectFilters: [
          { projectPath: "/tmp/a" },
          { projectId: "project-x" },
        ],
      });

      expect(ids(result)).toEqual(["a-new", "proj"]);
      expect(getAllRecentSessionsMock.mock.calls[0][0]).toMatchObject({
        offset: 0,
        limit: 21,
        sessionFilter: expect.any(Function),
      });
      expect(getAllRecentSessionsMock.mock.calls[0][0].projectPath).toBeUndefined();
      bridge.close();
    });

    it("leaves out hidden projects only when asked and enabled", async () => {
      mockIndexedListing();
      const dir = mkdtempSync(resolve(tmpdir(), "ccpocket-hidden-projects-"));
      const sharedStateStore = new SharedStateStore(
        resolve(dir, "shared-state.json"),
      );
      await sharedStateStore.set("hidden_projects", {
        patterns: ["/tmp/a", "/tmp/x/**"],
        tempDirs: false,
      });
      await sharedStateStore.init();
      const bridge = new BridgeWebSocketServer({
        server: httpServer,
        workspaceStore: workspaceStore as any,
        sharedStateStore,
        hiddenProjects: true,
      });
      const disabled = new BridgeWebSocketServer({
        server: httpServer,
        workspaceStore: workspaceStore as any,
        sharedStateStore,
      });
      const coalesced = (target: any, msg: Record<string, unknown>) =>
        target.listRecentSessionsCoalesced({
          type: "list_recent_sessions",
          provider: "claude",
          limit: 20,
          offset: 0,
          ...msg,
        });
      try {
        // "proj" belongs to project-x, whose primary root is hidden.
        expect(ids(await coalesced(bridge, { excludeHiddenProjects: true }))).toEqual([
          "b-mid",
          "c-old",
        ]);
        // Without the flag, for project scope, or on a Bridge without the
        // feature, nothing is hidden; a client cannot send patterns itself.
        expect(ids(await coalesced(bridge, {}))).toHaveLength(4);
        expect(
          ids(
            await coalesced(bridge, {
              excludeHiddenProjects: true,
              requestScope: "project",
              projectPath: "/tmp/a",
            }),
          ),
        ).toEqual(["a-new"]);
        expect(
          ids(await coalesced(disabled, { excludeHiddenProjects: true })),
        ).toHaveLength(4);
        expect(
          ids(await coalesced(disabled, { hiddenProjectPatterns: ["/tmp/**"] })),
        ).toHaveLength(4);
        // Pinned sessions stay visible.
        const pinned = await coalesced(bridge, {
          excludeHiddenProjects: true,
          pinnedSessions: [{ provider: "claude", sessionId: "a-new" }],
        });
        expect(ids(pinned)).toEqual(["a-new", "b-mid", "c-old"]);
      } finally {
        bridge.close();
        disabled.close();
        rmSync(dir, { recursive: true, force: true });
      }
    });

    it("keeps the fast path for plain listings until the snapshot is ready", async () => {
      mockIndexedListing();
      const bridge = new BridgeWebSocketServer({ server: httpServer });

      await list(bridge, { provider: "claude", dateField: "created" });

      expect(getAllRecentSessionsMock.mock.calls[0][0].sessionFilter).toBeUndefined();
      bridge.close();
    });

    it("switches plain listings to the index once the snapshot is ready", async () => {
      mockIndexedListing();
      const bridge = new BridgeWebSocketServer({ server: httpServer });
      const threadList = vi.spyOn(bridge as any, "listRecentCodexThreads");
      await (bridge as any).codexThreadSnapshot.get();

      await list(bridge, {});

      expect(threadList).not.toHaveBeenCalled();
      expect(getAllRecentSessionsMock.mock.calls[0][0].sessionFilter).toBeTypeOf(
        "function",
      );
      bridge.close();
    });

    it("routes single-project and named-only listings through the index", async () => {
      mockIndexedListing();
      const bridge = new BridgeWebSocketServer({ server: httpServer });

      await list(bridge, { projectPath: "/tmp/a", namedOnly: true });

      expect(getAllRecentSessionsMock.mock.calls[0][0].sessionFilter).toBeTypeOf(
        "function",
      );
      bridge.close();
    });

    it("filters by modified date range (after inclusive, before exclusive)", async () => {
      mockIndexedListing();
      const bridge = new BridgeWebSocketServer({ server: httpServer });

      const result = await list(bridge, {
        modifiedAfter: "2026-11-01T12:00:00.000Z",
        modifiedBefore: "2026-11-02T10:00:00.000Z",
      });

      expect(ids(result)).toEqual(["b-mid"]);
      bridge.close();
    });

    it("filters by created date when dateField is created", async () => {
      mockIndexedListing();
      const bridge = new BridgeWebSocketServer({ server: httpServer });

      const result = await list(bridge, {
        modifiedBefore: "2026-10-31T00:00:00.000Z",
        dateField: "created",
      });

      expect(ids(result)).toEqual(["a-new", "c-old", "proj"]);
      bridge.close();
    });

    it("lists only pinned sessions and pinned projects with pinnedOnly", async () => {
      mockIndexedListing();
      const bridge = new BridgeWebSocketServer({
        server: httpServer,
        workspaceStore: workspaceStore as any,
      });

      const result = await list(bridge, {
        pinnedOnly: true,
        pinnedSessions: [
          { provider: "claude", sessionId: "c-old" },
          { provider: "codex", sessionId: "a-new" },
        ],
        pinnedProjects: [{ projectPath: "/tmp/b" }, { projectId: "project-x" }],
      });

      expect(ids(result)).toEqual(["b-mid", "c-old", "proj"]);
      // The page already contains every pinned session.
      expect(result.pinnedSessions).toEqual([]);
      expect(getAllRecentSessionsMock.mock.calls[0][0].pinnedSessionKeys).toBeUndefined();
      bridge.close();
    });

    it("resolves pinnedOnly from the index without paging thread/list", async () => {
      mockIndexedListing();
      const bridge = new BridgeWebSocketServer({ server: httpServer });
      const createProcess = vi.fn();
      (bridge as any).createStandaloneCodexProcess = createProcess;

      const result = await list(bridge, {
        provider: "codex",
        pinnedOnly: true,
        pinnedSessions: [{ provider: "codex", sessionId: "a-new" }],
      });

      expect(createProcess).not.toHaveBeenCalled();
      expect(getAllRecentSessionsMock.mock.calls[0][0]).toMatchObject({
        provider: "codex",
      });
      expect(Array.isArray(result.sessions)).toBe(true);
      bridge.close();
    });

    it("returns nothing for pinnedOnly without pins", async () => {
      mockIndexedListing();
      const bridge = new BridgeWebSocketServer({ server: httpServer });

      const result = await list(bridge, { pinnedOnly: true });

      expect(result).toEqual({ sessions: [], hasMore: false });
      expect(getAllRecentSessionsMock).not.toHaveBeenCalled();
      bridge.close();
    });

    it("applies filters to project-scoped requests and ignores projectFilters there", async () => {
      mockIndexedListing();
      const bridge = new BridgeWebSocketServer({ server: httpServer });

      const result = await list(bridge, {
        requestScope: "project",
        offset: 20,
        projectPath: "/tmp/c",
        projectFilters: [{ projectPath: "/tmp/a" }],
        pinnedOnly: true,
        pinnedSessions: [{ provider: "claude", sessionId: "c-old" }],
        modifiedAfter: "2026-10-01T00:00:00.000Z",
      });
      const firstPage = await list(bridge, {
        requestScope: "project",
        projectPath: "/tmp/c",
        projectFilters: [{ projectPath: "/tmp/a" }],
        pinnedOnly: true,
        pinnedSessions: [{ provider: "claude", sessionId: "c-old" }],
        modifiedAfter: "2026-10-01T00:00:00.000Z",
      });

      expect(ids(result)).toEqual([]);
      expect(getAllRecentSessionsMock.mock.calls[0][0].limit).toBe(41);
      expect(ids(firstPage)).toEqual(["c-old"]);
      expect(firstPage.pinnedSessions).toBeUndefined();
      bridge.close();
    });

    it("continues content search past the previous page's file depth", async () => {
      getAllRecentSessionsMock.mockReset();
      getAllRecentSessionsMock.mockResolvedValue({
        sessions: [],
        hasMore: false,
        contentSearchIncomplete: true,
        contentSearchFilesRead: 400,
      });
      const bridge = new BridgeWebSocketServer({ server: httpServer });
      (bridge as any).createStandaloneCodexProcess = vi.fn();
      const query = { searchQuery: "needle", searchContent: true };

      const first = await list(bridge, query);
      await list(bridge, { ...query, offset: 5 });
      await list(bridge, { ...query, searchQuery: "other", offset: 5 });

      expect(first.hasMore).toBe(true);
      const maxFiles = getAllRecentSessionsMock.mock.calls.map(
        (call) => call[0].contentSearchLimits?.maxFiles,
      );
      // First page: base budget; next page of the same query: depth + budget;
      // a different query never inherits the depth.
      expect(maxFiles).toEqual([400, 800, 400]);
      (bridge as any).availableAcpProviders.add("antigravity");
      vi.spyOn(bridge, "listRecentAntigravitySessions").mockResolvedValue([]);
      const merged = { ...query, provider: undefined, includeAntigravity: true, sessionOrigin: "worker" };
      await list(bridge, merged);
      await list(bridge, { ...merged, offset: 3 });
      expect(getAllRecentSessionsMock.mock.calls.at(-1)![0].contentSearchLimits.maxFiles).toBe(800);
      bridge.close();
    });

    it("routes content search through the index for every provider", async () => {
      getAllRecentSessionsMock.mockReset();
      getAllRecentSessionsMock.mockResolvedValue({
        sessions: [
          {
            sessionId: "hit",
            provider: "codex",
            projectPath: "/tmp/a",
            searchMatch: { field: "content", snippet: "…needle…" },
          },
        ],
        hasMore: false,
        contentSearchIncomplete: true,
      });
      const bridge = new BridgeWebSocketServer({ server: httpServer });
      const createProcess = vi.fn();
      (bridge as any).createStandaloneCodexProcess = createProcess;

      const result = await list(bridge, {
        provider: "codex",
        searchQuery: "needle",
        searchContent: true,
      });

      expect(createProcess).not.toHaveBeenCalled();
      expect(getAllRecentSessionsMock.mock.calls[0][0]).toMatchObject({
        provider: "codex",
        searchQuery: "needle",
        searchContent: true,
      });
      expect(result.sessions[0].searchMatch).toEqual({
        field: "content",
        snippet: "…needle…",
      });
      // A content-search bound was hit, so more matches may exist.
      expect(result.hasMore).toBe(true);
      bridge.close();
    });

    it("ignores searchContent without a search query", () => {
      expect(
        recentSessionsFiltersRequested({
          type: "list_recent_sessions",
          searchContent: true,
          searchQuery: "  ",
        }),
      ).toBe(false);
    });

    it("adds compressed-only Codex threads from the snapshot to filtered listings", async () => {
      const thread = (id: string, updatedAt: number, branch = "feat/needle") => ({
        id,
        preview: `preview ${id}`,
        createdAt: updatedAt,
        updatedAt,
        cwd: "/tmp/a",
        agentNickname: null,
        agentRole: null,
        gitBranch: branch,
        name: null,
      });
      const after = Date.parse("2026-11-01T00:00:00.000Z") / 1000;
      const bridge = new BridgeWebSocketServer({ server: httpServer });
      const createProcess = vi.fn();
      (bridge as any).createStandaloneCodexProcess = createProcess;
      (bridge as any).loadAllCodexThreads = vi.fn(async (onPage: any) => {
        onPage({
          data: [
            thread("archived-new", after + 120),
            thread("indexed", after + 90),
            thread("other-branch", after + 60, "main"),
            thread("archived-old", after - 60),
          ],
          nextCursor: null,
        });
      });
      // "indexed" has a plain rollout, so the index entry wins.
      listIndexedCodexThreadIdsMock.mockResolvedValue(new Set(["indexed"]));
      getAllRecentSessionsMock.mockResolvedValue({
        sessions: [
          {
            sessionId: "indexed",
            provider: "codex",
            projectPath: "/tmp/a",
            modified: new Date((after + 90) * 1000).toISOString(),
            searchMatch: { field: "name" },
          },
        ],
        hasMore: false,
      });

      // Before the first load the listing answers from the index alone
      // without waiting, and starts loading the snapshot.
      const cold = await list(bridge, {
        provider: "codex",
        searchQuery: "needle",
        modifiedAfter: "2026-11-01T00:00:00.000Z",
      });
      expect(ids(cold)).toEqual(["indexed"]);
      await (bridge as any).codexThreadSnapshot.get();

      const result = await list(bridge, {
        provider: "codex",
        searchQuery: "needle",
        modifiedAfter: "2026-11-01T00:00:00.000Z",
      });

      expect(createProcess).not.toHaveBeenCalled();
      expect(ids(result)).toEqual(["archived-new", "indexed"]);
      expect(result.sessions[0]).toMatchObject({
        modified: new Date((after + 120) * 1000).toISOString(),
        searchMatch: { field: "branch" },
      });
      // The index entry, not the snapshot copy, represents "indexed".
      expect(result.sessions[1].searchMatch).toEqual({ field: "name" });
      bridge.close();
    });

    it("routes plain keyword searches through the index and snapshot", async () => {
      const bridge = new BridgeWebSocketServer({ server: httpServer });
      const listRecentCodexThreads = vi.spyOn(
        bridge as any,
        "listRecentCodexThreads",
      );

      await list(bridge, { searchQuery: "needle" });

      expect(listRecentCodexThreads).not.toHaveBeenCalled();
      expect(getAllRecentSessionsMock.mock.calls[0][0]).toMatchObject({
        searchQuery: "needle",
      });
      bridge.close();
    });

    it("computes searchMatch locally for thread/list pages", async () => {
      const bridge = new BridgeWebSocketServer({ server: httpServer });
      (bridge as any).createStandaloneCodexProcess = vi.fn(async () => ({
        listThreads: vi.fn(async () => ({
          data: [
            {
              id: "t1",
              preview: "Fix the Needle bug",
              createdAt: 1771492643,
              updatedAt: 1771496243,
              cwd: "/tmp/a",
              agentNickname: null,
              agentRole: null,
              gitBranch: "main",
              name: null,
            },
            {
              id: "t2",
              preview: "server-side match only",
              createdAt: 1771492643,
              updatedAt: 1771496243,
              cwd: "/tmp/a",
              agentNickname: null,
              agentRole: null,
              gitBranch: "main",
              name: null,
            },
          ],
          nextCursor: null,
        })),
        stop: vi.fn(),
      }));
      getCodexSessionIndexMetadataMock.mockResolvedValue(new Map());
      loadCodexSessionNamesMock.mockResolvedValue(new Map());

      const page = await (bridge as any).listRecentCodexThreads({
        type: "list_recent_sessions",
        provider: "codex",
        searchQuery: "needle",
      });

      expect(page.sessions[0].searchMatch).toEqual({ field: "firstPrompt" });
      expect(page.sessions[1]).not.toHaveProperty("searchMatch");
      bridge.close();
    });

    it("distinguishes every filter in the coalescing key", () => {
      const base = {
        type: "list_recent_sessions" as const,
        limit: 20,
        offset: 0,
      };
      const variants: Record<string, unknown>[] = [
        {},
        { projectFilters: [{ projectPath: "/tmp/a" }] },
        { projectFilters: [{ projectPath: "/tmp/b" }] },
        { modifiedAfter: "2026-11-01T00:00:00.000Z" },
        { modifiedBefore: "2026-11-01T00:00:00.000Z" },
        { modifiedBefore: "2026-11-01T00:00:00.000Z", dateField: "created" },
        { sessionOrigin: "manual" },
        { sessionOrigin: "worker" },
        { sessionOrigin: "worker", originBotId: "a" },
        { sessionOrigin: "worker", originBotId: "b" },
        { pinnedOnly: true, pinnedSessions: [{ provider: "claude", sessionId: "x" }] },
        { pinnedOnly: true, pinnedSessions: [{ provider: "claude", sessionId: "y" }] },
        { pinnedOnly: true, pinnedProjects: [{ projectPath: "/tmp/a" }] },
        { searchQuery: "q" },
        { searchQuery: "q", searchContent: true },
        { requestScope: "project" },
      ];
      const keys = variants.map((variant) =>
        recentSessionsCoalescingKey({ ...base, ...variant } as any),
      );
      expect(new Set(keys).size).toBe(variants.length);
      // Order of project filters does not matter.
      expect(
        recentSessionsCoalescingKey({
          ...base,
          projectFilters: [{ projectPath: "/tmp/a" }, { projectId: "p" }],
        }),
      ).toBe(
        recentSessionsCoalescingKey({
          ...base,
          projectFilters: [{ projectId: "p" }, { projectPath: "/tmp/a" }],
        }),
      );
    });

    it("coalesces identical filtered requests only", async () => {
      mockIndexedListing();
      const bridge = new BridgeWebSocketServer({ server: httpServer });
      const msg = {
        type: "list_recent_sessions",
        provider: "claude",
        modifiedAfter: "2026-11-01T00:00:00.000Z",
      };

      const first = (bridge as any).listRecentSessionsCoalesced(msg);
      const same = (bridge as any).listRecentSessionsCoalesced({ ...msg });
      const other = (bridge as any).listRecentSessionsCoalesced({
        ...msg,
        dateField: "created",
      });
      expect(same).toBe(first);
      expect(other).not.toBe(first);
      await Promise.all([first, other]);
      expect(getAllRecentSessionsMock).toHaveBeenCalledTimes(2);
      bridge.close();
    });
  });

  it("echoes gallery request correlation and canonical project path", async () => {
    const list = vi.fn().mockReturnValue([]);
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      galleryStore: { list } as any,
    });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    await (bridge as any).handleClientMessage(
      {
        type: "list_gallery",
        projectPath: "/tmp/project-a",
        project: "/tmp/project-a",
        sessionId: "session-a",
        requestId: "gallery-1",
      },
      ws,
    );

    expect(list).toHaveBeenCalledWith({
      projectPath: "/tmp/project-a",
      sessionId: "session-a",
    });
    expect(JSON.parse(ws.send.mock.calls[0][0])).toEqual({
      type: "gallery_list",
      images: [],
      projectPath: "/tmp/project-a",
      sessionId: "session-a",
      requestId: "gallery-1",
    });

    bridge.close();
  });

  it("uses the current Project name when listing existing recordings", async () => {
    const recordingStore = {
      init: vi.fn().mockResolvedValue(undefined),
      listRecordings: vi.fn().mockResolvedValue([
        {
          name: "recording-1",
          path: "/tmp/recording-1.jsonl",
          modified: "2026-09-01T00:00:00.000Z",
          sizeBytes: 10,
          meta: {
            bridgeSessionId: "recording-1",
            projectPath: "/tmp/project",
            projectId: "project-1",
            projectName: "Old name",
            createdAt: "2026-09-01T00:00:00.000Z",
          },
        },
      ]),
      extractInfoFromJsonl: vi.fn().mockResolvedValue({}),
    };
    const workspaceStore = {
      getProject: vi.fn(() => ({
        id: "project-1",
        name: "Current name",
        rootPaths: ["/tmp/project"],
      })),
    };
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      recordingStore: recordingStore as any,
      workspaceStore: workspaceStore as any,
    });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;

    await (bridge as any).handleClientMessage({ type: "list_recordings" }, ws);
    await vi.waitFor(() => expect(ws.send).toHaveBeenCalled());

    const message = ws.send.mock.calls
      .map((call: unknown[]) => JSON.parse(call[0] as string))
      .find((item: any) => item.type === "recording_list");
    expect(message.recordings[0].meta.projectName).toBe("Current name");

    bridge.close();
  });

  it("resolves a live Claude provider session id to its bridge session", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;
    const bridgeSessionId = (bridge as any).sessionManager.create(
      "/tmp/project",
      { sessionId: "claude-live-uuid" },
    );

    await (bridge as any).handleClientMessage(
      {
        type: "resolve_session_link",
        requestId: "req-live",
        sessionId: "claude-live-uuid",
        provider: "claude",
      },
      ws,
    );

    expect(
      ws.send.mock.calls
        .map((call: unknown[]) => JSON.parse(call[0] as string))
        .find((message: any) => message.type === "session_link_resolution"),
    ).toMatchObject({
      requestId: "req-live",
      sourceSessionId: "claude-live-uuid",
      status: "live",
      bridgeSessionId,
      provider: "claude",
    });
    expect(getAllRecentSessionsMock).not.toHaveBeenCalled();

    bridge.close();
  });

  it("returns canonical context for a live session", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;
    const sessionId = (bridge as any).sessionManager.create(
      "/tmp/project",
      { permissionMode: "acceptEdits", sandboxEnabled: true },
    );
    (bridge as any).pendingSessionWorkspaces.set(sessionId, {
      kind: "project",
      projectId: "project-1",
      projectName: "App and API",
      rootPaths: ["/tmp/project", "/tmp/api"],
    });

    await (bridge as any).handleClientMessage(
      { type: "get_session_context", sessionId },
      ws,
    );

    expect(
      ws.send.mock.calls
        .map((call: unknown[]) => JSON.parse(call[0] as string))
        .find((message: any) => message.type === "session_context"),
    ).toMatchObject({
      type: "session_context",
      sessionId,
      context: {
        id: sessionId,
        provider: "claude",
        projectPath: "/tmp/project",
        permissionMode: "acceptEdits",
        executionMode: "acceptEdits",
        sandboxEnabled: true,
        workspace: {
          kind: "project",
          projectId: "project-1",
          projectName: "App and API",
          rootPaths: ["/tmp/project", "/tmp/api"],
        },
      },
    });

    bridge.close();
  });

  it("returns session_not_found for missing session context", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    await (bridge as any).handleClientMessage(
      { type: "get_session_context", sessionId: "missing-session" },
      ws,
    );

    expect(JSON.parse(ws.send.mock.calls[0][0])).toEqual({
      type: "error",
      message: "Session missing-session not found",
      errorCode: "session_not_found",
      sessionId: "missing-session",
    });

    bridge.close();
  });

  it("resolves a non-live session from the recent sessions index", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;
    getAllRecentSessionsMock.mockResolvedValue({
      sessions: [
        {
          sessionId: "claude-recent-uuid",
          provider: "claude",
          projectPath: "/tmp/project",
          resumeCwd: "/tmp/project-worktree",
          firstPrompt: "continue this work",
        },
      ],
      hasMore: false,
    });

    await (bridge as any).handleClientMessage(
      {
        type: "resolve_session_link",
        requestId: "req-recent",
        sessionId: "claude-recent-uuid",
        provider: "claude",
      },
      ws,
    );

    expect(getAllRecentSessionsMock).toHaveBeenCalledWith(
      expect.objectContaining({
        limit: 1,
        provider: "claude",
        sessionId: "claude-recent-uuid",
      }),
    );
    expect(
      ws.send.mock.calls
        .map((call: unknown[]) => JSON.parse(call[0] as string))
        .find((message: any) => message.type === "session_link_resolution"),
    ).toMatchObject({
      requestId: "req-recent",
      sourceSessionId: "claude-recent-uuid",
      status: "recent",
      provider: "claude",
      recentSession: {
        sessionId: "claude-recent-uuid",
        projectPath: "/tmp/project",
        resumeCwd: "/tmp/project-worktree",
        workspace: {
          kind: "unassigned",
          rootPaths: ["/tmp/project"],
        },
      },
    });

    bridge.close();
  });

  it("enriches resolved non-antigravity session links with assigned workspace metadata", async () => {
    const workspaceStore = {
      resolveRecentWorkspace: vi.fn().mockReturnValue({
        kind: "project",
        projectId: "proj-sozoro",
        projectName: "sozoro",
        rootPaths: ["/tmp/sozoro"],
      }),
    } as any;
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      workspaceStore,
    });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;
    getAllRecentSessionsMock.mockResolvedValue({
      sessions: [
        {
          sessionId: "codex-worker-thread",
          provider: "codex",
          projectPath: "/tmp/sozoro",
          resumeCwd: "/tmp/worktrees/ccpocket-ab34508c",
          firstPrompt: "worker task",
        },
      ],
      hasMore: false,
    });

    await (bridge as any).handleClientMessage(
      {
        type: "resolve_session_link",
        requestId: "req-worker-link",
        sessionId: "codex-worker-thread",
        provider: "codex",
      },
      ws,
    );

    expect(
      ws.send.mock.calls
        .map((call: unknown[]) => JSON.parse(call[0] as string))
        .find((message: any) => message.type === "session_link_resolution"),
    ).toMatchObject({
      requestId: "req-worker-link",
      sourceSessionId: "codex-worker-thread",
      status: "recent",
      provider: "codex",
      recentSession: {
        sessionId: "codex-worker-thread",
        projectPath: "/tmp/sozoro",
        resumeCwd: "/tmp/worktrees/ccpocket-ab34508c",
        workspace: {
          kind: "project",
          projectId: "proj-sozoro",
          projectName: "sozoro",
          rootPaths: ["/tmp/sozoro"],
        },
      },
    });

    bridge.close();
  });

  it("returns unavailable for an unknown session link", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    await (bridge as any).handleClientMessage(
      {
        type: "resolve_session_link",
        requestId: "req-missing",
        sessionId: "missing-uuid",
        provider: "claude",
      },
      ws,
    );

    expect(
      ws.send.mock.calls
        .map((call: unknown[]) => JSON.parse(call[0] as string))
        .find((message: any) => message.type === "session_link_resolution"),
    ).toMatchObject({
      requestId: "req-missing",
      sourceSessionId: "missing-uuid",
      status: "unavailable",
      provider: "claude",
    });

    bridge.close();
  });

  it("scopes get_history not-found errors to the requested session", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    await (bridge as any).handleClientMessage(
      { type: "get_history", sessionId: "missing-session" },
      ws,
    );

    expect(
      ws.send.mock.calls
        .map((call: unknown[]) => JSON.parse(call[0] as string))
        .find((message: any) => message.type === "error"),
    ).toEqual({
      type: "error",
      message: "Session missing-session not found",
      errorCode: "session_not_found",
      sessionId: "missing-session",
    });

    bridge.close();
  });

  it("scopes a rejected input to the requested session", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;

    await (bridge as any).handleClientMessage(
      { type: "input", sessionId: "missing-session", text: "hello", clientMessageId: "missing" },
      ws,
    );

    expect(
      ws.send.mock.calls
        .map((call: unknown[]) => JSON.parse(call[0] as string))
        .find((message: any) => message.type === "error"),
    ).toMatchObject({
      type: "error",
      sessionId: "missing-session",
      message: "No active session. Send 'start' first.",
    });

    expect(ws.send.mock.calls.map(([body]: string[]) => JSON.parse(body))).toContainEqual(
      expect.objectContaining({
        type: "input_rejected",
        sessionId: "missing-session",
        clientMessageId: "missing",
      }),
    );

    bridge.close();
  });

  it("archives a Codex thread before recording the local archive marker", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const archiveProjectPath = resolvePlatformPath("/tmp/project-archive");
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;
    const order: string[] = [];

    await (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-archive",
        provider: "codex",
      },
      ws,
    );
    const session = (bridge as any).sessionManager.get("s-1");
    session.process.archiveThread.mockImplementation(async () => {
      order.push("rpc");
    });
    const archive = vi.fn(async () => {
      order.push("local");
    });
    (bridge as any).archiveStore = { archive };

    await (bridge as any).handleClientMessage(
      {
        type: "archive_session",
        sessionId: "codex-thread-1",
        provider: "codex",
        projectPath: "/tmp/project-archive",
      },
      ws,
    );
    await new Promise((resolve) => setTimeout(resolve, 0));

    expect(order).toEqual(["rpc", "local"]);
    expect(archive).toHaveBeenCalledWith(
      "codex-thread-1",
      "codex",
      archiveProjectPath,
    );
    expect(
      ws.send.mock.calls
        .map((call: unknown[]) => JSON.parse(call[0] as string))
        .find((message: any) => message.type === "archive_result"),
    ).toMatchObject({
      sessionId: "codex-thread-1",
      success: true,
    });

    bridge.close();
  });

  it("archives a Codex thread through a standalone process when none is active", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const archiveProjectPath = resolvePlatformPath(
      "/tmp/project-archive-standalone",
    );
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;
    const codexProcess = {
      archiveThread: vi.fn().mockResolvedValue(undefined),
      stop: vi.fn(),
    };
    const createStandalone = vi.spyOn(
      bridge as any,
      "createStandaloneCodexProcess",
    ).mockResolvedValue(codexProcess);
    const archive = vi.fn(async () => {});
    (bridge as any).archiveStore = { archive };

    await (bridge as any).handleClientMessage(
      {
        type: "archive_session",
        sessionId: "codex-thread-standalone",
        provider: "codex",
        projectPath:
          "/tmp/project-archive-standalone/../project-archive-standalone",
      },
      ws,
    );
    await new Promise((resolve) => setTimeout(resolve, 0));

    expect(codexProcess.archiveThread).toHaveBeenCalledWith(
      "codex-thread-standalone",
    );
    expect(createStandalone).toHaveBeenCalledWith(archiveProjectPath);
    expect(codexProcess.stop).toHaveBeenCalledTimes(1);
    expect(archive).toHaveBeenCalledWith(
      "codex-thread-standalone",
      "codex",
      archiveProjectPath,
    );
    bridge.close();
  });

  it("rejects standalone Codex archive outside allowed directories", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;
    (bridge as any).allowedDirs = ["/tmp/allowed"];
    const createStandalone = vi.spyOn(
      bridge as any,
      "createStandaloneCodexProcess",
    );
    const archive = vi.fn(async () => {});
    (bridge as any).archiveStore = { archive };

    await (bridge as any).handleClientMessage(
      {
        type: "archive_session",
        sessionId: "codex-thread-denied",
        provider: "codex",
        projectPath: "/tmp/denied",
      },
      ws,
    );

    expect(createStandalone).not.toHaveBeenCalled();
    expect(archive).not.toHaveBeenCalled();
    expect(
      ws.send.mock.calls
        .map((call: unknown[]) => JSON.parse(call[0] as string))
        .find((message: any) => message.type === "archive_result"),
    ).toMatchObject({
      sessionId: "codex-thread-denied",
      success: false,
      error: expect.stringContaining("Project path not allowed"),
    });
    bridge.close();
  });

  it("does not record a local archive marker when Codex rejects writer ownership", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    await (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-archive-conflict",
        provider: "codex",
      },
      ws,
    );
    const session = (bridge as any).sessionManager.get("s-1");
    session.process.archiveThread.mockRejectedValue(
      new CodexRpcError("thread/archive", {
        code: -32600,
        message: "thread codex-thread-1 already has an active writer",
      }),
    );
    const archive = vi.fn(async () => {});
    (bridge as any).archiveStore = { archive };

    await (bridge as any).handleClientMessage(
      {
        type: "archive_session",
        sessionId: "codex-thread-1",
        provider: "codex",
        projectPath: "/tmp/project-archive-conflict",
      },
      ws,
    );
    await new Promise((resolve) => setTimeout(resolve, 0));

    expect(archive).not.toHaveBeenCalled();
    expect(
      ws.send.mock.calls
        .map((call: unknown[]) => JSON.parse(call[0] as string))
        .find((message: any) => message.type === "archive_result"),
    ).toMatchObject({
      sessionId: "codex-thread-1",
      success: false,
      error:
        "This Codex thread is already open in Codex Desktop or the Codex App. Close it there, then try again.",
    });

    bridge.close();
  });

  it("returns a project scoped response when a list refresh follows", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;
    let resolveProject:
      | ((value: { sessions: any[]; hasMore: boolean }) => void)
      | undefined;
    let resolveList:
      | ((value: { sessions: any[]; hasMore: boolean }) => void)
      | undefined;
    getAllRecentSessionsMock
      .mockImplementationOnce(
        () =>
          new Promise((resolve) => {
            resolveProject = resolve;
          }),
      )
      .mockImplementationOnce(
        () =>
          new Promise((resolve) => {
            resolveList = resolve;
          }),
      );

    (bridge as any).handleClientMessage(
      {
        type: "list_recent_sessions",
        limit: 20,
        offset: 0,
        projectPath: "/tmp/project",
        requestScope: "project",
        requestId: "project-request",
        provider: "claude",
      },
      ws,
    );
    (bridge as any).handleClientMessage(
      {
        type: "list_recent_sessions",
        limit: 20,
        offset: 0,
        requestId: "list-fresh",
        provider: "claude",
      },
      ws,
    );

    resolveProject?.({
      sessions: [{ sessionId: "project", projectPath: "/tmp/project" }],
      hasMore: true,
    });
    await new Promise((resolve) => setTimeout(resolve, 0));
    let recentMessages = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .filter((m: any) => m.type === "recent_sessions");
    expect(recentMessages).toHaveLength(1);
    expect(recentMessages[0].sessions[0].sessionId).toBe("project");
    expect(recentMessages[0].requestId).toBe("project-request");

    resolveList?.({
      sessions: [{ sessionId: "fresh", projectPath: "/tmp/project" }],
      hasMore: false,
    });
    await new Promise((resolve) => setTimeout(resolve, 0));
    recentMessages = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .filter((m: any) => m.type === "recent_sessions");
    expect(recentMessages).toHaveLength(2);
    expect(recentMessages[1].sessions[0].sessionId).toBe("fresh");
    expect(recentMessages[1].requestId).toBe("list-fresh");

    bridge.close();
  });

  it("returns concurrent project scoped responses for different projects", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;
    let resolveFirst!:
      | ((value: { sessions: any[]; hasMore: boolean }) => void)
      | undefined;
    let resolveSecond!:
      | ((value: { sessions: any[]; hasMore: boolean }) => void)
      | undefined;
    getAllRecentSessionsMock
      .mockImplementationOnce(
        () =>
          new Promise((resolve) => {
            resolveFirst = resolve;
          }),
      )
      .mockImplementationOnce(
        () =>
          new Promise((resolve) => {
            resolveSecond = resolve;
          }),
      );

    void (bridge as any).handleClientMessage(
      {
        type: "list_recent_sessions",
        limit: 20,
        offset: 0,
        projectPath: "/tmp/first",
        requestScope: "project",
        requestId: "first-project",
        provider: "claude",
      },
      ws,
    );
    void (bridge as any).handleClientMessage(
      {
        type: "list_recent_sessions",
        limit: 20,
        offset: 0,
        projectPath: "/tmp/second",
        requestScope: "project",
        requestId: "second-project",
        provider: "claude",
      },
      ws,
    );

    resolveSecond({
      sessions: [{ sessionId: "second", projectPath: "/tmp/second" }],
      hasMore: false,
    });
    resolveFirst({
      sessions: [{ sessionId: "first", projectPath: "/tmp/first" }],
      hasMore: false,
    });
    await vi.waitFor(() => expect(ws.send).toHaveBeenCalledTimes(2));

    const recentMessages = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .filter((m: any) => m.type === "recent_sessions");
    expect(
      new Set(recentMessages.map((message: any) => message.requestId)),
    ).toEqual(new Set(["first-project", "second-project"]));

    bridge.close();
  });

  it("coalesces identical recent-session scans across clients and correlates each response", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const firstClient = { readyState: OPEN_STATE, send: vi.fn() } as any;
    const secondClient = { readyState: OPEN_STATE, send: vi.fn() } as any;
    let resolveScan!: (value: { sessions: any[]; hasMore: boolean }) => void;
    getAllRecentSessionsMock.mockReturnValueOnce(
      new Promise((resolve) => {
        resolveScan = resolve;
      }),
    );

    void (bridge as any).handleClientMessage(
      {
        type: "list_recent_sessions",
        limit: 20,
        offset: 0,
        provider: "claude",
        requestId: "first-request",
      },
      firstClient,
    );
    void (bridge as any).handleClientMessage(
      {
        type: "list_recent_sessions",
        limit: 20,
        offset: 0,
        provider: "claude",
        requestId: "second-request",
      },
      secondClient,
    );
    await Promise.resolve();

    expect(getAllRecentSessionsMock).toHaveBeenCalledTimes(1);
    resolveScan({
      sessions: [{ sessionId: "shared", projectPath: "/tmp/project" }],
      hasMore: false,
    });

    await vi.waitFor(() => {
      expect(firstClient.send).toHaveBeenCalledTimes(1);
      expect(secondClient.send).toHaveBeenCalledTimes(1);
    });
    expect(JSON.parse(firstClient.send.mock.calls[0][0])).toMatchObject({
      type: "recent_sessions",
      requestId: "first-request",
    });
    expect(JSON.parse(secondClient.send.mock.calls[0][0])).toMatchObject({
      type: "recent_sessions",
      requestId: "second-request",
    });

    bridge.close();
  });

  it("does not coalesce different recent-session queries", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
    getAllRecentSessionsMock.mockResolvedValue({ sessions: [], hasMore: false });

    await Promise.all([
      (bridge as any).handleClientMessage(
        {
          type: "list_recent_sessions",
          limit: 20,
          offset: 0,
          provider: "claude",
          requestId: "claude-request",
        },
        ws,
      ),
      (bridge as any).handleClientMessage(
        {
          type: "list_recent_sessions",
          limit: 20,
          offset: 0,
          provider: "claude",
          searchQuery: "different",
          requestId: "different-request",
        },
        ws,
      ),
    ]);
    await vi.waitFor(() => {
      expect(getAllRecentSessionsMock).toHaveBeenCalledTimes(2);
    });

    bridge.close();
  });

  it("evicts rejected recent-session scans so the same query can retry", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
    getAllRecentSessionsMock
      .mockRejectedValueOnce(new Error("scan failed"))
      .mockResolvedValueOnce({ sessions: [], hasMore: false });
    const request = {
      type: "list_recent_sessions",
      limit: 20,
      offset: 0,
      provider: "claude",
      requestId: "failed-request",
    };

    void (bridge as any).handleClientMessage(request, ws);
    await vi.waitFor(() => {
      expect(ws.send).toHaveBeenCalledTimes(1);
    });
    expect(JSON.parse(ws.send.mock.calls[0][0])).toMatchObject({
      type: "error",
      errorCode: "recent_sessions_failed",
      requestId: "failed-request",
      offset: 0,
    });
    expect((bridge as any).recentSessionsInFlight.size).toBe(0);

    void (bridge as any).handleClientMessage(
      { ...request, requestId: "retry-request" },
      ws,
    );
    await vi.waitFor(() => {
      expect(ws.send).toHaveBeenCalledTimes(2);
    });
    expect(getAllRecentSessionsMock).toHaveBeenCalledTimes(2);
    expect(JSON.parse(ws.send.mock.calls[1][0])).toMatchObject({
      type: "recent_sessions",
      requestId: "retry-request",
    });

    bridge.close();
  });

  it("does not send a coalesced result to a disconnected client", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const connectedClient = { readyState: OPEN_STATE, send: vi.fn() } as any;
    const disconnectedClient = { readyState: OPEN_STATE, send: vi.fn() } as any;
    let resolveScan!: (value: { sessions: any[]; hasMore: boolean }) => void;
    getAllRecentSessionsMock.mockReturnValueOnce(
      new Promise((resolve) => {
        resolveScan = resolve;
      }),
    );

    const request = {
      type: "list_recent_sessions",
      limit: 20,
      offset: 0,
      provider: "claude",
    };
    void (bridge as any).handleClientMessage(
      { ...request, requestId: "connected" },
      connectedClient,
    );
    void (bridge as any).handleClientMessage(
      { ...request, requestId: "disconnected" },
      disconnectedClient,
    );
    await Promise.resolve();
    disconnectedClient.readyState = 3;
    resolveScan({ sessions: [], hasMore: false });

    await vi.waitFor(() => {
      expect(connectedClient.send).toHaveBeenCalledTimes(1);
    });
    expect(disconnectedClient.send).not.toHaveBeenCalled();
    expect((bridge as any).recentSessionsInFlight.size).toBe(0);

    bridge.close();
  });

  it("sends version-free Claude alias fallback with display metadata", () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;

    (bridge as any).sendSessionList(ws);

    const sessionList = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((msg: any) => msg.type === "session_list");

    expect(sessionList.claudeModels).toEqual(["default", "opus", "sonnet", "haiku"]);
    expect(sessionList.claudeModelOptions[0]).toEqual({
      value: "default",
      displayName: "Default",
    });
    for (const model of sessionList.claudeModels) {
      expect(model).not.toMatch(/\d-\d/);
    }
    expect(sessionList.claudeModelEfforts.haiku).toEqual([]);

    bridge.close();
  });

  it("sends Claude model display metadata from the SDK", () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;

    (bridge as any).applyClaudeModels([
      {
        model: "opus",
        displayName: "Opus",
        description: "Opus 5.5 · Best for everyday, complex tasks",
        effortLevels: ["low", "high"],
      },
      { model: "claude-fable-5-1[1m]", displayName: "Fable", effortLevels: [] },
    ]);
    (bridge as any).sendSessionList(ws);

    const sessionList = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((msg: any) => msg.type === "session_list");

    expect(sessionList.claudeModels).toEqual(["opus", "claude-fable-5-1[1m]"]);
    expect(sessionList.claudeModelOptions).toEqual([
      {
        value: "opus",
        displayName: "Opus",
        description: "Opus 5.5 · Best for everyday, complex tasks",
      },
      { value: "claude-fable-5-1[1m]", displayName: "Fable" },
    ]);
    expect(sessionList.claudeModelEfforts.opus).toEqual(["low", "high"]);

    bridge.close();
  });

  it("sends codex model list without deprecated models", () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    (bridge as any).codexProfiles = ["ccpocket", "research"];
    (bridge as any).defaultCodexProfile = "ccpocket";

    (bridge as any).sendSessionList(ws);

    const sessionList = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((msg: any) => msg.type === "session_list");

    expect(sessionList.codexModels).toEqual([
      "gpt-5.6-sol",
      "gpt-5.6-terra",
      "gpt-5.6-luna",
      "gpt-5.5",
      "gpt-5.4",
      "gpt-5.4-mini",
      "gpt-5.3-codex",
      "gpt-5.3-codex-spark",
    ]);
    expect(sessionList.codexModels).not.toContain("gpt-5.2-codex");
    expect(sessionList.codexFallbackEffortModels).toEqual(sessionList.codexModels);
    expect(sessionList.codexModelReasoningEfforts["gpt-5.6-sol"]).toEqual([
      "low",
      "medium",
      "high",
      "xhigh",
      "max",
      "ultra",
    ]);
    expect(sessionList.codexModelReasoningEfforts["gpt-5.6-luna"]).toEqual([
      "low",
      "medium",
      "high",
      "xhigh",
      "max",
    ]);
    expect(sessionList.codexProfiles).toEqual(["ccpocket", "research"]);
    expect(sessionList.defaultCodexProfile).toBe("ccpocket");

    bridge.close();
  });

  it("updates codex model list from app-server model/list", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    const codexProcess = {
      readProfileConfig: vi.fn(async () => ({ profiles: [] })),
      listAvailableModelMetadata: vi.fn(async () => [
        {
          model: "gpt-dynamic-default",
          supportedReasoningEfforts: ["low", "medium", "high"],
        },
        {
          model: "gpt-dynamic-fast",
          supportedReasoningEfforts: ["low"],
        },
        { model: "gpt-without-levels", supportedReasoningEfforts: [] },
      ]),
      stop: vi.fn(),
    };
    vi.spyOn(bridge as any, "createStandaloneCodexProcess").mockResolvedValue(
      codexProcess,
    );

    await (bridge as any).refreshCodexMetadata("/tmp/project-models");
    (bridge as any).sendSessionList(ws);

    const sessionList = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((msg: any) => msg.type === "session_list");

    expect(codexProcess.listAvailableModelMetadata).toHaveBeenCalledTimes(1);
    expect(sessionList.codexModels).toEqual([
      "gpt-dynamic-default",
      "gpt-dynamic-fast",
      "gpt-without-levels",
    ]);
    expect(sessionList.codexFallbackEffortModels).toEqual(["gpt-without-levels"]);
    expect(sessionList.codexModelReasoningEfforts).toEqual({
      "gpt-without-levels": expect.arrayContaining(["low", "high"]),
      "gpt-dynamic-default": ["low", "medium", "high"],
      "gpt-dynamic-fast": ["low"],
    });

    bridge.close();
  });

  it("falls back to built-in codex model list when model/list fails", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    const codexProcess = {
      readProfileConfig: vi.fn(async () => ({ profiles: [] })),
      listAvailableModelMetadata: vi.fn(async () => {
        throw new Error("unsupported method");
      }),
      stop: vi.fn(),
    };
    vi.spyOn(bridge as any, "createStandaloneCodexProcess").mockResolvedValue(
      codexProcess,
    );

    await (bridge as any).refreshCodexMetadata("/tmp/project-models");
    (bridge as any).sendSessionList(ws);

    const sessionList = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((msg: any) => msg.type === "session_list");

    expect(sessionList.codexModels).toEqual([
      "gpt-5.6-sol",
      "gpt-5.6-terra",
      "gpt-5.6-luna",
      "gpt-5.5",
      "gpt-5.4",
      "gpt-5.4-mini",
      "gpt-5.3-codex",
      "gpt-5.3-codex-spark",
    ]);

    bridge.close();
  });

  it.each(["2026-11-03T02:40:00.000Z", undefined])("restores usage-limit queue metadata in reconnect snapshots (%s)", async (retryAt) => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
    await (bridge as any).handleClientMessage({
      type: "client_capabilities", supportedServerMessages: ["conversation_queue"],
    }, ws);
    ws.send.mockClear();
    (bridge as any).sendQueueState(ws, "limited-session", {
      queuedInput: {
        itemId: "q-limit", clientMessageId: "cm-limit", text: "after reset",
        createdAt: "2026-11-03T01:00:00.000Z", waitingForUsageLimit: true, retryAt,
        images: [{ base64: "private-payload", mimeType: "image/png" }],
        attachments: [{ base64: "private-pdf", name: "notes.pdf", mimeType: "application/pdf" }],
        attachmentSummaries: [{ name: "notes.pdf", mimeType: "application/pdf", size: 10 }],
      },
    });
    const snapshot = JSON.parse(ws.send.mock.calls.at(-1)![0]);
    expect(snapshot).toEqual({
      type: "conversation_queue", sessionId: "limited-session", limit: 1,
      items: [{ itemId: "q-limit", clientMessageId: "cm-limit", text: "after reset",
        createdAt: "2026-11-03T01:00:00.000Z", waitingForUsageLimit: true,
        attachmentSummaries: [{ name: "notes.pdf", mimeType: "application/pdf", size: 10 }],
        ...(retryAt ? { retryAt } : {}),
      }],
    });
    bridge.close();
  });

  it("suppresses conversation_queue for clients that did not opt in", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;
    const msg = {
      type: "conversation_queue",
      sessionId: "s-1",
      limit: 1,
      items: [],
    };

    (bridge as any).send(ws, msg);
    expect(ws.send).not.toHaveBeenCalled();

    await (bridge as any).handleClientMessage(
      {
        type: "client_capabilities",
        supportedServerMessages: ["conversation_queue"],
      },
      ws,
    );
    (bridge as any).send(ws, msg);
    expect(ws.send).toHaveBeenCalledWith(JSON.stringify(msg));

    bridge.close();
  });

  it("suppresses background_tasks for clients that did not opt in", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;
    const msg = {
      type: "background_tasks",
      sessionId: "s-1",
      tasks: [{ taskId: "b1", taskType: "local_bash" }],
    };

    (bridge as any).send(ws, msg);
    expect(ws.send).not.toHaveBeenCalled();

    await (bridge as any).handleClientMessage(
      {
        type: "client_capabilities",
        supportedServerMessages: ["background_tasks"],
      },
      ws,
    );
    (bridge as any).send(ws, msg);
    expect(ws.send).toHaveBeenCalledWith(JSON.stringify(msg));

    bridge.close();
  });

  it("sends the usage of a session before its history, to clients that know it", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
    const usage = {
      contextUsage: { used: 84_000, size: 200_000 },
      cost: { usd: 1.23, estimated: true },
    };
    const manager = (bridge as any).sessionManager;
    const sessionId = manager.create("/tmp/project-usage");
    manager.get(sessionId).usage = usage;
    const sync = async (request: object) => {
      ws.send.mockClear();
      await (bridge as any).handleClientMessage({ sessionId, ...request }, ws);
      return ws.send.mock.calls
        .map(([raw]: [string]) => JSON.parse(raw))
        .filter((m: any) => m.type === "session_usage" || m.type.startsWith("history"));
    };
    const requests = [{ type: "get_history" }, { type: "get_history_delta", sinceSeq: 0 }];
    for (const request of requests) {
      expect((await sync(request)).map((m: any) => m.type)).not.toContain("session_usage");
    }
    await (bridge as any).handleClientMessage(
      { type: "client_capabilities", supportedServerMessages: ["session_usage"] },
      ws,
    );
    for (const request of requests) {
      const [first, ...rest] = await sync(request);
      expect(first).toEqual({ type: "session_usage", sessionId, ...usage });
      expect(rest).toHaveLength(1);
      expect(rest[0].type).toMatch(/^history/);
    }
    bridge.close();
  });

  it("answers with the tokens used per day", async () => {
    const recent = vi.fn().mockResolvedValue({ today: "2026-12-31", days: [] });
    const bridge = new BridgeWebSocketServer({ server: httpServer, tokenUsageStore: { recent } as any });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
    await (bridge as any).handleClientMessage({ type: "get_token_usage" }, ws);
    expect(JSON.parse(ws.send.mock.calls.at(-1)[0])).toEqual({
      type: "token_usage_result", today: "2026-12-31", days: [],
    });
    bridge.close();
  });

  it("advertises the supported protocol range in session lists", () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    (bridge as any).promptHistoryStore = { bridgeInstanceId: "bridge-test" };
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    (bridge as any).sendSessionList(ws);

    const message = JSON.parse(ws.send.mock.calls[0][0]);
    expect(message).toMatchObject({
      type: "session_list",
      bridgeInstanceId: "bridge-test",
      protocolVersion: 1,
      minimumProtocolVersion: 1,
    });
    bridge.close();
  });

  it("rejects clients without an overlapping protocol version", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
      close: vi.fn(),
    } as any;

    await (bridge as any).handleClientMessage(
      {
        type: "client_capabilities",
        protocolVersion: 2,
        minimumProtocolVersion: 2,
      },
      ws,
    );

    expect(JSON.parse(ws.send.mock.calls[0][0])).toMatchObject({
      type: "error",
      errorCode: "incompatible_protocol",
      protocolVersion: 1,
      minimumProtocolVersion: 1,
    });
    expect(ws.close).toHaveBeenCalledWith(
      4406,
      "Incompatible protocol version",
    );

    ws.send.mockClear();
    await (bridge as any).handleClientMessage(
      { type: "list_sessions" },
      ws,
    );
    expect(ws.send).not.toHaveBeenCalled();
    bridge.close();
  });

  it("fails closed when client protocol metadata is malformed", () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const handlers = new Map<string, (data?: unknown) => void>();
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
      close: vi.fn(),
      on: vi.fn((event: string, handler: (data?: unknown) => void) => {
        handlers.set(event, handler);
      }),
    } as any;
    (bridge as any).handleConnection(ws);
    ws.send.mockClear();

    handlers.get("message")!(
      Buffer.from(
        JSON.stringify({
          type: "client_capabilities",
          minimumProtocolVersion: 1,
        }),
      ),
    );

    expect(JSON.parse(ws.send.mock.calls[0][0])).toMatchObject({
      type: "error",
      errorCode: "incompatible_protocol",
      protocolVersion: 1,
      minimumProtocolVersion: 1,
    });
    expect(ws.close).toHaveBeenCalledWith(
      4406,
      "Incompatible protocol version",
    );
    bridge.close();
  });

  it("reports handler rejections to the client instead of leaking them", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const handlers = new Map<string, (data?: unknown) => void>();
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
      close: vi.fn(),
      on: vi.fn((event: string, handler: (data?: unknown) => void) => {
        handlers.set(event, handler);
      }),
    } as any;
    (bridge as any).handleConnection(ws);
    ws.send.mockClear();

    const original = (bridge as any).handleClientMessage.bind(bridge);
    const spy = vi
      .spyOn(bridge as any, "handleClientMessage")
      .mockImplementation(async (...args: unknown[]) => {
        const msg = args[0] as { type: string };
        if (msg.type === "get_history") throw new Error("boom");
        return original(...args);
      });
    const errorSpy = vi.spyOn(console, "error").mockImplementation(() => {});

    handlers.get("message")!(
      Buffer.from(
        JSON.stringify({ type: "get_history", sessionId: "session-x" }),
      ),
    );
    await new Promise((r) => setImmediate(r));

    const sends = ws.send.mock.calls.map((c: unknown[]) =>
      JSON.parse(c[0] as string),
    );
    expect(sends).toContainEqual(
      expect.objectContaining({
        type: "error",
        sessionId: "session-x",
        message: expect.stringContaining("boom"),
      }),
    );
    expect(errorSpy).toHaveBeenCalled();

    spy.mockRestore();
    errorSpy.mockRestore();
    bridge.close();
  });

  it("suppresses guardian approvals unless the client opts in", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;
    const msg = {
      type: "guardian_approval",
      risk: "medium",
      reason: "Writes build files outside the workspace.",
    };

    (bridge as any).send(ws, msg);
    expect(ws.send).not.toHaveBeenCalled();

    await (bridge as any).handleClientMessage(
      {
        type: "client_capabilities",
        supportedServerMessages: ["guardian_approval"],
      },
      ws,
    );
    (bridge as any).send(ws, msg);
    expect(ws.send).toHaveBeenCalledWith(JSON.stringify(msg));

    bridge.close();
  });

  it("filters guardian approvals from history for legacy clients", () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;
    const msg = {
      type: "history_delta",
      fromSeq: 1,
      toSeq: 2,
      messages: [
        { seq: 1, message: { type: "status", status: "running" } },
        {
          seq: 2,
          message: {
            type: "guardian_approval",
            risk: "high",
            reason: "Changes files outside the workspace.",
          },
        },
      ],
    };

    (bridge as any).send(ws, msg);

    expect(ws.send).toHaveBeenCalledWith(
      JSON.stringify({ ...msg, messages: [msg.messages[0]] }),
    );
    bridge.close();
  });

  it("suppresses prompt_history_status for clients that did not opt in", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;
    const msg = {
      type: "prompt_history_status",
      bridgeInstanceId: "bridge-1",
      revision: 1,
      entryCount: 2,
    };

    (bridge as any).send(ws, msg);
    expect(ws.send).not.toHaveBeenCalled();

    await (bridge as any).handleClientMessage(
      {
        type: "client_capabilities",
        supportedServerMessages: ["prompt_history_status"],
      },
      ws,
    );
    (bridge as any).send(ws, msg);
    expect(ws.send).toHaveBeenCalledWith(JSON.stringify(msg));

    bridge.close();
  });

  it("shares pins between clients and seeds them from the first client", async () => {
    const dir = mkdtempSync(resolve(tmpdir(), "ccpocket-pins-ws-"));
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      pinStore: new PinStore(resolve(dir, "pins.json")),
    });
    vi.spyOn(bridge as any, "refreshConnectionMetadata").mockImplementation(() => {});
    httpServer.listen(0, "127.0.0.1");
    await once(httpServer, "listening");
    const port = (httpServer.address() as { port: number }).port;
    async function connect(supportedServerMessages: string[]) {
      const socket = new WebSocket(`ws://127.0.0.1:${port}`);
      const pins: any[] = [];
      socket.on("message", (data) => {
        const message = JSON.parse(data.toString());
        if (message.type === "pins") pins.push(message);
      });
      await once(socket, "open");
      socket.send(
        JSON.stringify({
          type: "client_capabilities",
          protocolVersion: 1,
          minimumProtocolVersion: 1,
          supportedServerMessages,
        }),
      );
      return { socket, pins };
    }
    const pin = (sessionId: string) => ({
      provider: "claude",
      sessionId,
      projectPath: "/p",
    });
    try {
      const first = await connect(["pins"]);
      const second = await connect(["pins"]);
      const legacy = await connect([]);

      // Nothing stored and nothing offered: an empty answer, still unseeded.
      second.socket.send(JSON.stringify({ type: "get_pins" }));
      await vi.waitFor(() => expect(second.pins).toHaveLength(1));
      expect(second.pins[0]).toMatchObject({ sessions: [], projects: [] });

      // The first non-empty seed becomes the Bridge's pins for everyone.
      first.socket.send(
        JSON.stringify({
          type: "get_pins",
          seed: { sessions: [pin("a")], projects: ["/p"] },
        }),
      );
      await vi.waitFor(() => expect(second.pins).toHaveLength(2));
      expect(first.pins).toEqual([
        { type: "pins", sessions: [pin("a")], projects: ["/p"] },
      ]);
      expect(second.pins[1]).toEqual(first.pins[0]);

      // A later seed is ignored and answered only to the sender.
      second.socket.send(
        JSON.stringify({ type: "get_pins", seed: { sessions: [pin("b")] } }),
      );
      await vi.waitFor(() => expect(second.pins).toHaveLength(3));
      expect(second.pins[2].sessions).toEqual([pin("a")]);
      expect(first.pins).toHaveLength(1);

      // Changes reach every opted-in client, including the sender.
      second.socket.send(
        JSON.stringify({ type: "set_session_pin", ...pin("b"), pinned: true }),
      );
      second.socket.send(
        JSON.stringify({ type: "set_project_pin", projectPath: "/p", pinned: false }),
      );
      await vi.waitFor(() => expect(first.pins).toHaveLength(3));
      await vi.waitFor(() => expect(second.pins).toHaveLength(5));
      expect(first.pins[2]).toEqual({
        type: "pins",
        sessions: [pin("a"), pin("b")],
        projects: [],
      });
      expect(legacy.pins).toEqual([]);
    } finally {
      for (const socket of (bridge as any).wss.clients) socket.terminate();
      bridge.close();
      rmSync(dir, { recursive: true, force: true });
    }
  });

  it("shares state between clients, echoes writes and adopts seeds", async () => {
    const dir = mkdtempSync(resolve(tmpdir(), "ccpocket-shared-state-ws-"));
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      sharedStateStore: new SharedStateStore(resolve(dir, "shared-state.json")),
    });
    vi.spyOn(bridge as any, "refreshConnectionMetadata").mockImplementation(() => {});
    httpServer.listen(0, "127.0.0.1");
    await once(httpServer, "listening");
    const port = (httpServer.address() as { port: number }).port;
    const types = ["shared_state", "shared_state_changed", "shared_state_seeded"];
    async function connect(supportedServerMessages: string[]) {
      const socket = new WebSocket(`ws://127.0.0.1:${port}`);
      const received: any[] = [];
      const capabilities: string[][] = [];
      socket.on("message", (data) => {
        const message = JSON.parse(data.toString());
        if (types.includes(message.type)) received.push(message);
        if (message.type === "session_list") capabilities.push(message.protocolCapabilities);
      });
      await once(socket, "open");
      socket.send(
        JSON.stringify({
          type: "client_capabilities",
          protocolVersion: 1,
          minimumProtocolVersion: 1,
          supportedServerMessages,
          performanceMode: true,
        }),
      );
      return { socket, received, capabilities };
    }
    try {
      const first = await connect(types);
      const second = await connect(types);
      const legacy = await connect([]);
      await vi.waitFor(() =>
        expect(first.capabilities.at(-1)).toContain("shared_state_v1"),
      );

      first.socket.send(JSON.stringify({ type: "get_shared_state" }));
      await vi.waitFor(() => expect(first.received).toHaveLength(1));
      const storeId = first.received[0].storeId;
      expect(first.received[0]).toEqual({ type: "shared_state", storeId, entries: {} });

      // A write is echoed to every client with its mutation id.
      first.socket.send(
        JSON.stringify({
          type: "set_shared_state",
          key: "auto_rename.claude",
          value: true,
          mutationId: "m1",
        }),
      );
      await vi.waitFor(() => expect(second.received).toHaveLength(1));
      const change = {
        type: "shared_state_changed",
        key: "auto_rename.claude",
        value: true,
        mutationId: "m1",
      };
      expect(second.received[0]).toEqual(change);
      expect(first.received[1]).toEqual(change);

      // max: the Bridge answers with the value it kept.
      second.socket.send(
        JSON.stringify({ type: "set_shared_state", key: "seen_at/s", value: "2", mode: "max" }),
      );
      second.socket.send(
        JSON.stringify({ type: "set_shared_state", key: "seen_at/s", value: "1", mode: "max", mutationId: "m2" }),
      );
      await vi.waitFor(() => expect(first.received).toHaveLength(4));
      expect(first.received[3]).toEqual({
        type: "shared_state_changed",
        key: "seen_at/s",
        value: "2",
        mutationId: "m2",
      });

      // A seed adds what is missing, tells everyone, then confirms.
      second.socket.send(
        JSON.stringify({
          type: "seed_shared_state",
          entries: { "auto_rename.claude": false, new_project_parent: "/work" },
        }),
      );
      await vi.waitFor(() => expect(second.received.at(-1)?.type).toBe("shared_state_seeded"));
      expect(second.received.at(-1)).toEqual({
        type: "shared_state_seeded",
        storeId,
        adopted: ["new_project_parent"],
      });
      await vi.waitFor(() => expect(first.received.at(-1)?.type).toBe("shared_state"));
      expect(first.received.at(-1).entries).toEqual({
        "auto_rename.claude": true,
        "seen_at/s": "2",
        new_project_parent: "/work",
      });

      // Deleting is a write of null.
      first.socket.send(
        JSON.stringify({ type: "set_shared_state", key: "new_project_parent", value: null }),
      );
      await vi.waitFor(() =>
        expect(second.received.at(-1)).toEqual({
          type: "shared_state_changed",
          key: "new_project_parent",
          value: null,
        }),
      );

      // Uses recorded by two devices at once are both counted.
      expect(first.capabilities.at(-1)).toContain("completion_usage_v1");
      const use = JSON.stringify({ type: "record_completion_use", kind: "command", name: "review" });
      first.socket.send(use);
      second.socket.send(use);
      await vi.waitFor(() =>
        expect(second.received.at(-1)).toMatchObject({
          type: "shared_state_changed",
          key: "completion_use/command:review",
          value: { score: expect.closeTo(2, 3), usedAt: expect.any(Number) },
        }),
      );
      expect(legacy.received).toEqual([]);
    } finally {
      for (const socket of (bridge as any).wss.clients) socket.terminate();
      bridge.close();
      rmSync(dir, { recursive: true, force: true });
    }
  });

  it("limits file list payloads and reports truncation", async () => {
    const repo = mkdtempSync(resolve(tmpdir(), "ccpocket-file-list-"));
    try {
      execFileSync("git", ["init"], { cwd: repo });
      writeFileSync(resolve(repo, "a.ts"), "a\n");
      writeFileSync(resolve(repo, "b.ts"), "b\n");
      writeFileSync(resolve(repo, "c.ts"), "c\n");
      const bridge = new BridgeWebSocketServer({
        server: httpServer,
        fileListMaxEntries: 2,
        fileListMaxBytes: 1024,
      });
      const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;

      await (bridge as any).handleClientMessage(
        { type: "list_files", projectPath: repo, requestId: "files-1" },
        ws,
      );
      for (let i = 0; i < 50 && ws.send.mock.calls.length === 0; i++) {
        await new Promise((resolvePromise) => setTimeout(resolvePromise, 10));
      }

      const message = ws.send.mock.calls
        .map((call: unknown[]) => JSON.parse(call[0] as string))
        .find((sent: { type: string }) => sent.type === "file_list");
      expect(message).toMatchObject({
        type: "file_list",
        projectPath: repo,
        requestId: "files-1",
        truncated: true,
      });
      expect(message.files).toHaveLength(2);
      expect(message.ignored).toEqual([false, false]);
      expect(message.modifiedAt).toEqual({});
      expect(message.totalFiles).toBeUndefined();
      bridge.close();
    } finally {
      rmSync(repo, { recursive: true, force: true });
    }
  });

  it("handles sync_file_index full, unchanged, delta, and disallowed paths", async () => {
    const repo = mkdtempSync(resolve(tmpdir(), "ccpocket-file-index-"));
    const nowSpy = vi.spyOn(Date, "now");
    let now = 1_000_000;
    nowSpy.mockImplementation(() => now);
    const waitForIndexResponse = async (
      ws: { send: ReturnType<typeof vi.fn> },
      requestId: string,
    ) => {
      for (let i = 0; i < 100; i++) {
        const match = ws.send.mock.calls
          .map((call: unknown[]) => JSON.parse(call[0] as string))
          .find(
            (sent: { type: string; requestId?: string }) =>
              sent.type === "file_index_sync" && sent.requestId === requestId,
          );
        if (match) return match;
        await new Promise((resolvePromise) => setTimeout(resolvePromise, 10));
      }
      throw new Error(`Timed out waiting for file_index_sync ${requestId}`);
    };
    try {
      execFileSync("git", ["init"], { cwd: repo });
      writeFileSync(resolve(repo, "a.ts"), "a\n");
      writeFileSync(resolve(repo, "b.ts"), "b\n");
      writeFileSync(resolve(repo, "c.ts"), "c\n");
      writeFileSync(resolve(repo, "d.ts"), "d\n");

      const bridge = new BridgeWebSocketServer({
        server: httpServer,
        allowedDirs: [repo],
        fileIndexMaxEntries: 20,
        fileIndexMaxBytes: 4096,
      });
      const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;

      await (bridge as any).handleClientMessage(
        { type: "sync_file_index", projectPath: repo, requestId: "sync-1" },
        ws,
      );
      const full = await waitForIndexResponse(ws, "sync-1");
      expect(full).toMatchObject({
        type: "file_index_sync",
        projectPath: repo,
        requestId: "sync-1",
        mode: "full",
        files: ["a.ts", "b.ts", "c.ts", "d.ts"],
        totalFiles: 4,
        truncated: false,
      });
      expect(full.revision).toMatch(/^[0-9a-f]{24}$/);

      await (bridge as any).handleClientMessage(
        {
          type: "sync_file_index",
          projectPath: repo,
          requestId: "sync-2",
          knownRevision: full.revision,
        },
        ws,
      );
      const unchanged = await waitForIndexResponse(ws, "sync-2");
      expect(unchanged).toMatchObject({
        type: "file_index_sync",
        projectPath: repo,
        requestId: "sync-2",
        mode: "unchanged",
        revision: full.revision,
        totalFiles: 4,
        truncated: false,
      });

      now += 2_000;
      writeFileSync(resolve(repo, "e.ts"), "e\n");
      await (bridge as any).handleClientMessage(
        {
          type: "sync_file_index",
          projectPath: repo,
          requestId: "sync-3",
          knownRevision: full.revision,
        },
        ws,
      );
      const delta = await waitForIndexResponse(ws, "sync-3");
      expect(delta).toMatchObject({
        type: "file_index_sync",
        projectPath: repo,
        requestId: "sync-3",
        mode: "delta",
        added: ["e.ts"],
        removed: [],
        totalFiles: 5,
        truncated: false,
      });
      expect(delta.revision).not.toBe(full.revision);

      await (bridge as any).handleClientMessage(
        {
          type: "sync_file_index",
          projectPath: "/denied",
          requestId: "sync-denied",
        },
        ws,
      );
      const denied = await waitForIndexResponse(ws, "sync-denied");
      expect(denied).toMatchObject({
        type: "file_index_sync",
        projectPath: "/denied",
        requestId: "sync-denied",
        mode: "full",
        files: [],
        error: expect.stringContaining("Project path not allowed"),
      });
      bridge.close();
    } finally {
      nowSpy.mockRestore();
      rmSync(repo, { recursive: true, force: true });
    }
  });

  it("returns correlated operation results for disallowed project paths", async () => {
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      allowedDirs: ["/allowed"],
    });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;

    await (bridge as any).handleClientMessage(
      {
        type: "list_files",
        projectPath: "/denied",
        requestId: "file-list-1",
      },
      ws,
    );
    await (bridge as any).handleClientMessage(
      {
        type: "git_push",
        projectPath: "/denied",
        requestId: "git-push-1",
      },
      ws,
    );

    const messages = ws.send.mock.calls.map((call: unknown[]) =>
      JSON.parse(call[0] as string),
    );
    expect(messages).toContainEqual(
      expect.objectContaining({
        type: "file_list",
        projectPath: "/denied",
        requestId: "file-list-1",
        files: [],
        error: expect.stringContaining("Project path not allowed"),
      }),
    );
    expect(messages).toContainEqual(
      expect.objectContaining({
        type: "git_push_result",
        projectPath: "/denied",
        requestId: "git-push-1",
        success: false,
        error: expect.stringContaining("Project path not allowed"),
      }),
    );
    bridge.close();
  });

  // The hooks are POSIX shell commands.
  describe.skipIf(process.platform === "win32")("remove_worktree", () => {
    let root: string;
    let project: string;
    let worktree: string;

    const git = (args: string[], cwd: string) =>
      execFileSync("git", args, { cwd, encoding: "utf-8", stdio: "pipe" });
    const remove = async (
      bridge: BridgeWebSocketServer,
      projectPath: string,
      worktreePath: string,
    ) => {
      const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
      await (bridge as any).handleClientMessage(
        { type: "remove_worktree", projectPath, worktreePath, requestId: "wt-remove-1" },
        ws,
      );
      expect(ws.send).toHaveBeenCalledTimes(1);
      return JSON.parse(ws.send.mock.calls[0][0] as string);
    };
    const bridgeFor = (allowedDirs: string[]) => {
      const bridge = new BridgeWebSocketServer({ server: httpServer, allowedDirs });
      const deleteByWorktreePath = vi.fn();
      (bridge as any).worktreeStore = { deleteByWorktreePath };
      return { bridge, deleteByWorktreePath };
    };

    beforeEach(() => {
      root = realpathSync(mkdtempSync(join(tmpdir(), "ws-remove-worktree-")));
      // Hook approvals of each test go to their own file, never to ~/.ccpocket.
      vi.stubEnv("SOZORO_WORKTREE_HOOK_TRUST_FILE", join(root, "hook-trust.json"));
      project = join(root, "project");
      worktree = join(root, "project-worktrees", "feature");
      mkdirSync(project);
      git(["init"], project);
      git(["config", "user.email", "test@test.com"], project);
      git(["config", "user.name", "Test"], project);
      writeFileSync(join(project, "README.md"), "# Test");
      git(["add", "."], project);
      git(["commit", "-m", "initial"], project);
      git(["worktree", "add", "-b", "feature", worktree], project);
      // Left in the main checkout, as a cloned repository would bring it.
      writeFileSync(
        join(project, ".gtrconfig"),
        ["[hooks]", "preRemove = touch ../preremove-ran.txt"].join("\n"),
      );
      vi.spyOn(console, "error").mockImplementation(() => {});
    });

    afterEach(() => {
      rmSync(root, { recursive: true, force: true });
    });

    it("refuses while the preRemove hooks are not approved and removes after approval", async () => {
      const { bridge, deleteByWorktreePath } = bridgeFor([root]);
      try {
        const refused = await remove(bridge, project, worktree);
        expect(refused).toMatchObject({
          type: "worktree_removed",
          worktreePath: worktree,
          requestId: "wt-remove-1",
          error: expect.stringContaining(trustHooksCommand(project)),
        });
        expect(refused.error).toContain("Worktree not removed");
        expect(existsSync(join(root, "project-worktrees", "preremove-ran.txt"))).toBe(false);
        expect(existsSync(worktree)).toBe(true);
        expect(deleteByWorktreePath).not.toHaveBeenCalled();

        approveHooks(project, getWorktreeConfig(project));
        const removed = await remove(bridge, project, worktree);
        expect(removed.error).toBeUndefined();
        expect(existsSync(join(root, "project-worktrees", "preremove-ran.txt"))).toBe(true);
        expect(existsSync(worktree)).toBe(false);
        expect(deleteByWorktreePath).toHaveBeenCalledWith(worktree);
      } finally {
        bridge.close();
      }
    });

    it("refuses a worktree path outside the allowed directories before any hook runs", async () => {
      approveHooks(project, getWorktreeConfig(project));
      // Only the project is allowed; its worktrees directory is a sibling.
      const { bridge, deleteByWorktreePath } = bridgeFor([project]);
      try {
        const reply = await remove(bridge, project, worktree);
        expect(reply.error).toContain(`"${worktree}" is not in the allowed directories`);
        expect(existsSync(join(root, "project-worktrees", "preremove-ran.txt"))).toBe(false);
        expect(existsSync(worktree)).toBe(true);
        expect(deleteByWorktreePath).not.toHaveBeenCalled();
      } finally {
        bridge.close();
      }
    });

    it("accepts the path list_worktrees reports when an allowed directory is a symlink", async () => {
      approveHooks(project, getWorktreeConfig(project));
      const link = join(tmpdir(), `ws-remove-worktree-link-${Date.now()}`);
      symlinkSync(root, link);
      const { bridge, deleteByWorktreePath } = bridgeFor([link]);
      try {
        // Git reports the worktree with the symlink resolved.
        const reply = await remove(bridge, join(link, "project"), worktree);
        expect(reply.error).toBeUndefined();
        expect(existsSync(worktree)).toBe(false);
        expect(deleteByWorktreePath).toHaveBeenCalledWith(worktree);
      } finally {
        bridge.close();
        rmSync(link, { force: true });
      }
    });

    it("refuses a symlink in the allowed directories that leads to a worktree outside them", async () => {
      approveHooks(project, getWorktreeConfig(project));
      const allowed = join(root, "allowed");
      mkdirSync(allowed);
      symlinkSync(project, join(allowed, "project"));
      symlinkSync(worktree, join(allowed, "feature"));
      const { bridge } = bridgeFor([allowed]);
      try {
        const reply = await remove(bridge, join(allowed, "project"), join(allowed, "feature"));
        expect(reply.error).toContain("is not in the allowed directories");
        expect(existsSync(join(root, "project-worktrees", "preremove-ran.txt"))).toBe(false);
        expect(existsSync(worktree)).toBe(true);
      } finally {
        bridge.close();
      }
    });

    it("runs no hook for a path that is not a worktree of the project", async () => {
      approveHooks(project, getWorktreeConfig(project));
      const notARepo = join(root, "not-a-repo");
      mkdirSync(notARepo);
      writeFileSync(
        join(notARepo, ".gtrconfig"),
        ["[hooks]", "preRemove = touch preremove-ran.txt"].join("\n"),
      );
      approveHooks(notARepo, getWorktreeConfig(notARepo));
      const { bridge, deleteByWorktreePath } = bridgeFor([root]);
      try {
        for (const [projectPath, worktreePath] of [
          [notARepo, notARepo],
          [project, project],
          [project, notARepo],
          [project, root],
        ]) {
          const reply = await remove(bridge, projectPath, worktreePath);
          expect(reply.error).toContain("is not a worktree of");
        }
        expect(existsSync(join(notARepo, "preremove-ran.txt"))).toBe(false);
        expect(existsSync(join(root, "preremove-ran.txt"))).toBe(false);
        expect(existsSync(join(root, "project-worktrees", "preremove-ran.txt"))).toBe(false);
        expect(existsSync(join(project, "README.md"))).toBe(true);
        expect(existsSync(worktree)).toBe(true);
        expect(deleteByWorktreePath).not.toHaveBeenCalled();
      } finally {
        bridge.close();
      }
    });
  });

  describe("GitHub triage requests", () => {
    const sentMessages = (ws: { send: ReturnType<typeof vi.fn> }) =>
      ws.send.mock.calls.map((call: unknown[]) =>
        JSON.parse(call[0] as string),
      );
    const waitForSend = async (
      ws: { send: ReturnType<typeof vi.fn> },
      count = 1,
    ) => {
      for (let i = 0; i < 50 && ws.send.mock.calls.length < count; i++) {
        await new Promise((resolvePromise) => setTimeout(resolvePromise, 5));
      }
    };

    beforeEach(() => {
      listGitHubItemsMock.mockReset();
      getGitHubItemMock.mockReset();
      listGitHubWorkflowRunsMock.mockReset();
      getGitHubWorkflowRunMock.mockReset();
    });

    it("answers github_list with the correlated repository and items", async () => {
      const items = [
        {
          number: 330,
          title: "chore(deps): bump ws",
          url: "https://github.com/K9i-0/ccpocket/pull/330",
          author: { login: "dependabot", isBot: true },
          labels: ["dependencies"],
          createdAt: "2026-11-10T01:00:00Z",
          updatedAt: "2026-11-10T01:05:00Z",
          isDraft: false,
          checks: "success",
        },
      ];
      listGitHubItemsMock.mockResolvedValue({
        repository: "K9i-0/ccpocket",
        items,
      });
      const bridge = new BridgeWebSocketServer({ server: httpServer });
      const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;

      await (bridge as any).handleClientMessage(
        { type: "github_list", projectPath: "/p", kind: "pr", requestId: "gh-1" },
        ws,
      );
      await waitForSend(ws);

      expect(listGitHubItemsMock).toHaveBeenCalledWith("/p", "pr");
      expect(sentMessages(ws)).toEqual([
        {
          type: "github_list_result",
          requestId: "gh-1",
          projectPath: "/p",
          kind: "pr",
          repository: "K9i-0/ccpocket",
          items,
        },
      ]);
      bridge.close();
    });

    it("answers github_list failures with the typed error", async () => {
      const { GitHubCliError } = await import("./github-cli.js");
      listGitHubItemsMock.mockRejectedValue(
        new GitHubCliError("gh_unauthenticated", "Run: gh auth login"),
      );
      const bridge = new BridgeWebSocketServer({ server: httpServer });
      const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;

      await (bridge as any).handleClientMessage(
        {
          type: "github_list",
          projectPath: "/p",
          kind: "issue",
          requestId: "gh-2",
        },
        ws,
      );
      await waitForSend(ws);

      expect(sentMessages(ws)).toEqual([
        {
          type: "github_list_result",
          requestId: "gh-2",
          projectPath: "/p",
          kind: "issue",
          error: { code: "gh_unauthenticated", message: "Run: gh auth login" },
        },
      ]);
      bridge.close();
    });

    it("answers github_item with the correlated detail", async () => {
      const item = {
        number: 327,
        title: "Issue",
        url: "https://github.com/K9i-0/ccpocket/issues/327",
        author: { login: "alex", isBot: false },
        labels: [],
        createdAt: "2026-11-10T01:00:00Z",
        updatedAt: "2026-11-10T01:05:00Z",
        body: "body",
        comments: [],
      };
      getGitHubItemMock.mockResolvedValue({
        repository: "K9i-0/ccpocket",
        item,
      });
      const bridge = new BridgeWebSocketServer({ server: httpServer });
      const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;

      await (bridge as any).handleClientMessage(
        {
          type: "github_item",
          projectPath: "/p",
          kind: "issue",
          number: 327,
          requestId: "gh-3",
        },
        ws,
      );
      await waitForSend(ws);

      expect(getGitHubItemMock).toHaveBeenCalledWith("/p", "issue", 327);
      expect(sentMessages(ws)).toEqual([
        {
          type: "github_item_result",
          requestId: "gh-3",
          projectPath: "/p",
          kind: "issue",
          number: 327,
          item,
        },
      ]);
      bridge.close();
    });

    it("answers github_item failures with the request number", async () => {
      getGitHubItemMock.mockRejectedValue(new Error("boom"));
      const bridge = new BridgeWebSocketServer({ server: httpServer });
      const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;

      await (bridge as any).handleClientMessage(
        {
          type: "github_item",
          projectPath: "/p",
          kind: "pr",
          number: 175,
          requestId: "gh-4",
        },
        ws,
      );
      await waitForSend(ws);

      expect(sentMessages(ws)).toEqual([
        {
          type: "github_item_result",
          requestId: "gh-4",
          projectPath: "/p",
          kind: "pr",
          number: 175,
          error: { code: "failed", message: "boom" },
        },
      ]);
      bridge.close();
    });

    it("answers github_runs and github_run with correlated payloads", async () => {
      const runs = [
        {
          id: 42,
          number: 7,
          workflowName: "Release App",
          displayTitle: "v1.210.0",
          status: "in_progress",
          event: "push",
          headBranch: "main",
          headSha: "1234567",
          url: "https://github.com/K9i-0/sozoro/actions/runs/42",
          createdAt: "2026-12-06T01:00:00Z",
          updatedAt: "2026-12-06T01:02:00Z",
        },
      ];
      listGitHubWorkflowRunsMock.mockResolvedValue({
        repository: "K9i-0/sozoro",
        runs,
      });
      getGitHubWorkflowRunMock.mockResolvedValue({
        repository: "K9i-0/sozoro",
        run: { ...runs[0], jobs: [] },
      });
      const bridge = new BridgeWebSocketServer({ server: httpServer });
      const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;

      await (bridge as any).handleClientMessage(
        { type: "github_runs", projectPath: "/p", requestId: "gh-runs-1" },
        ws,
      );
      await waitForSend(ws);
      await (bridge as any).handleClientMessage(
        {
          type: "github_run",
          projectPath: "/p",
          runId: 42,
          requestId: "gh-run-1",
        },
        ws,
      );
      await waitForSend(ws, 2);

      expect(listGitHubWorkflowRunsMock).toHaveBeenCalledWith("/p");
      expect(getGitHubWorkflowRunMock).toHaveBeenCalledWith("/p", 42);
      expect(sentMessages(ws)).toEqual([
        {
          type: "github_runs_result",
          requestId: "gh-runs-1",
          projectPath: "/p",
          repository: "K9i-0/sozoro",
          runs,
        },
        {
          type: "github_run_result",
          requestId: "gh-run-1",
          projectPath: "/p",
          runId: 42,
          run: { ...runs[0], jobs: [] },
        },
      ]);
      bridge.close();
    });

    it("keeps concurrent requests for two projects correlated", async () => {
      let releaseFirst: (value: unknown) => void = () => {};
      listGitHubItemsMock.mockImplementation((projectPath: string) =>
        projectPath === "/a"
          ? new Promise((resolvePromise) => {
              releaseFirst = resolvePromise;
            })
          : Promise.resolve({ repository: "o/b", items: [] }),
      );
      const bridge = new BridgeWebSocketServer({ server: httpServer });
      const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;

      await (bridge as any).handleClientMessage(
        { type: "github_list", projectPath: "/a", kind: "pr", requestId: "a-1" },
        ws,
      );
      await (bridge as any).handleClientMessage(
        { type: "github_list", projectPath: "/b", kind: "pr", requestId: "b-1" },
        ws,
      );
      await waitForSend(ws);
      releaseFirst({ repository: "o/a", items: [] });
      await waitForSend(ws, 2);

      expect(
        sentMessages(ws).map((message: Record<string, unknown>) => [
          message.requestId,
          message.projectPath,
          message.repository,
        ]),
      ).toEqual([
        ["b-1", "/b", "o/b"],
        ["a-1", "/a", "o/a"],
      ]);
      bridge.close();
    });

    it("rejects a disallowed project path without calling gh", async () => {
      const bridge = new BridgeWebSocketServer({
        server: httpServer,
        allowedDirs: ["/allowed"],
      });
      const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;

      await (bridge as any).handleClientMessage(
        {
          type: "github_list",
          projectPath: "/denied",
          kind: "pr",
          requestId: "gh-5",
        },
        ws,
      );
      await (bridge as any).handleClientMessage(
        {
          type: "github_item",
          projectPath: "/denied",
          kind: "pr",
          number: 1,
          requestId: "gh-6",
        },
        ws,
      );

      expect(listGitHubItemsMock).not.toHaveBeenCalled();
      expect(getGitHubItemMock).not.toHaveBeenCalled();
      expect(sentMessages(ws)).toEqual([
        {
          type: "github_list_result",
          requestId: "gh-5",
          projectPath: "/denied",
          kind: "pr",
          error: {
            code: "failed",
            message: expect.stringContaining("Project path not allowed"),
          },
        },
        {
          type: "github_item_result",
          requestId: "gh-6",
          projectPath: "/denied",
          kind: "pr",
          number: 1,
          error: {
            code: "failed",
            message: expect.stringContaining("Project path not allowed"),
          },
        },
      ]);
      bridge.close();
    });
  });

  it("lists only visible allowed directories", async () => {
    const root = mkdtempSync(resolve(tmpdir(), "ccpocket-directory-request-"));
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      allowedDirs: [root],
    });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
    try {
      mkdirSync(resolve(root, "zeta"));
      mkdirSync(resolve(root, "alpha"));
      mkdirSync(resolve(root, ".hidden"));
      writeFileSync(resolve(root, "file.txt"), "file");

      await (bridge as any).handleClientMessage(
        { type: "list_directory", path: root, requestId: "dir-success" },
        ws,
      );

      expect(ws.send).toHaveBeenCalledWith(
        JSON.stringify({
          type: "directory_listing",
          path: root,
          directories: [
            { name: "alpha", path: resolve(root, "alpha") },
            { name: "zeta", path: resolve(root, "zeta") },
          ],
          requestId: "dir-success",
        }),
      );
    } finally {
      bridge.close();
      rmSync(root, { recursive: true, force: true });
    }
  });

  it("lists hidden allowed directories when requested", async () => {
    const root = mkdtempSync(resolve(tmpdir(), "ccpocket-directory-hidden-"));
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      allowedDirs: [root],
    });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
    try {
      mkdirSync(resolve(root, ".hidden"));

      await (bridge as any).handleClientMessage(
        { type: "list_directory", path: root, includeHidden: true },
        ws,
      );

      expect(ws.send).toHaveBeenCalledWith(
        JSON.stringify({
          type: "directory_listing",
          path: root,
          directories: [
            { name: ".hidden", path: resolve(root, ".hidden") },
          ],
        }),
      );
    } finally {
      bridge.close();
      rmSync(root, { recursive: true, force: true });
    }
  });

  it("rejects directory listing requests that resolve outside allowed roots", async () => {
    const root = mkdtempSync(resolve(tmpdir(), "ccpocket-directory-root-"));
    const outside = mkdtempSync(resolve(tmpdir(), "ccpocket-directory-outside-"));
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      allowedDirs: [root],
    });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
    try {
      await (bridge as any).handleClientMessage(
        { type: "list_directory", path: outside, requestId: "dir-error" },
        ws,
      );

      expect(ws.send).toHaveBeenCalledWith(
        JSON.stringify({
          type: "error",
          errorCode: "directory_not_allowed",
          message: "Directory path is outside the allowed roots",
          path: outside,
          requestId: "dir-error",
        }),
      );
    } finally {
      bridge.close();
      rmSync(root, { recursive: true, force: true });
      rmSync(outside, { recursive: true, force: true });
    }
  });

  it("refreshes connection metadata initially and after the cooldown", () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const refreshCodexMetadata = vi
      .spyOn(bridge as any, "refreshCodexMetadata")
      .mockResolvedValue(undefined);
    const refreshClaudeModels = vi
      .spyOn(bridge as any, "refreshClaudeModels")
      .mockResolvedValue(undefined);

    (bridge as any).refreshConnectionMetadata(1_000);
    (bridge as any).refreshConnectionMetadata(2_000);
    (bridge as any).refreshConnectionMetadata(301_000);

    expect(refreshCodexMetadata).toHaveBeenCalledTimes(2);
    expect(refreshClaudeModels).toHaveBeenCalledTimes(2);
    bridge.close();
  });

  it("loads codex profiles and models with one standalone process", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const codexProcess = {
      readProfileConfig: vi.fn().mockResolvedValue({
        profiles: ["ccpocket"],
        defaultProfile: "ccpocket",
      }),
      listAvailableModelMetadata: vi.fn().mockResolvedValue([
        {
          model: "gpt-test",
          supportedReasoningEfforts: ["high"],
        },
      ]),
      readConfigRequirements: vi.fn().mockResolvedValue({
        autoReviewDisabled: true,
      }),
      stop: vi.fn(),
    };
    const createStandalone = vi
      .spyOn(bridge as any, "createStandaloneCodexProcess")
      .mockResolvedValue(codexProcess);
    vi.spyOn(bridge as any, "broadcastSessionList").mockImplementation(() => {});

    await (bridge as any).refreshCodexMetadata("/tmp/project-a");

    expect(createStandalone).toHaveBeenCalledTimes(1);
    expect(codexProcess.readProfileConfig).toHaveBeenCalledWith(
      "/tmp/project-a",
    );
    expect(codexProcess.listAvailableModelMetadata).toHaveBeenCalledTimes(1);
    expect(codexProcess.readConfigRequirements).toHaveBeenCalledTimes(1);
    expect(codexProcess.stop).toHaveBeenCalledTimes(1);
    expect((bridge as any).codexProfiles).toEqual(["ccpocket"]);
    expect((bridge as any).codexModels).toEqual(["gpt-test"]);
    expect((bridge as any).codexAutoReviewDisabled).toBe(true);
    expect((bridge as any).codexAutoReviewPolicyLoaded).toBe(true);
    bridge.close();
  });

  it("keeps codex models when profile metadata fails", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const codexProcess = {
      readProfileConfig: vi.fn().mockRejectedValue(new Error("profile failed")),
      listAvailableModelMetadata: vi.fn().mockResolvedValue([
        {
          model: "gpt-test",
          supportedReasoningEfforts: ["medium"],
        },
      ]),
      stop: vi.fn(),
    };
    vi.spyOn(bridge as any, "createStandaloneCodexProcess").mockResolvedValue(
      codexProcess,
    );
    vi.spyOn(bridge as any, "broadcastSessionList").mockImplementation(() => {});

    await (bridge as any).refreshCodexMetadata();

    expect((bridge as any).codexProfiles).toEqual([]);
    expect((bridge as any).codexModels).toEqual(["gpt-test"]);
    expect(codexProcess.stop).toHaveBeenCalledTimes(1);
    bridge.close();
  });

  it("runs a project metadata refresh after an in-flight connect refresh", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    let releaseFirst!: () => void;
    const firstGate = new Promise<void>((resolvePromise) => {
      releaseFirst = resolvePromise;
    });
    const paths: Array<string | undefined> = [];
    vi.spyOn(bridge as any, "loadAndApplyCodexMetadata").mockImplementation(
      async (projectPath?: string) => {
        paths.push(projectPath);
        if (paths.length === 1) await firstGate;
      },
    );

    const connectRefresh = (bridge as any).refreshCodexMetadata();
    const projectRefresh = (bridge as any).refreshCodexMetadata(
      "/tmp/project-a",
    );
    await Promise.resolve();
    expect(paths).toEqual([undefined]);

    releaseFirst();
    await Promise.all([connectRefresh, projectRefresh]);
    expect(paths).toEqual([undefined, "/tmp/project-a"]);
    bridge.close();
  });

  it("stops a standalone codex process when initialization fails", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const initializeOnly = vi
      .spyOn(CodexProcess.prototype, "initializeOnly")
      .mockRejectedValueOnce(new Error("initialize failed"));
    const stop = vi
      .spyOn(CodexProcess.prototype, "stop")
      .mockImplementation(() => {});
    try {
      await expect(
        (bridge as any).createStandaloneCodexProcess("/tmp/project-a"),
      ).rejects.toThrow("initialize failed");
      expect(initializeOnly).toHaveBeenCalledWith("/tmp/project-a");
      expect(stop).toHaveBeenCalledTimes(1);
    } finally {
      initializeOnly.mockRestore();
      stop.mockRestore();
      bridge.close();
    }
  });

  it("rejects start when selected codex profile does not exist", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    vi.spyOn(bridge as any, "validateCodexProfile").mockResolvedValue(false);

    await (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-a",
        provider: "codex",
        profile: "missing",
      },
      ws,
    );

    await Promise.resolve();

    const sends = ws.send.mock.calls.map((c: unknown[]) => JSON.parse(c[0] as string));
    expect(sends).toContainEqual(
      expect.objectContaining({
        type: "error",
        message: "Codex profile not found: missing",
      }),
    );

    bridge.close();
  });

  it("forwards selected codex profile on start", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    vi.spyOn(bridge as any, "validateCodexProfile").mockResolvedValue(true);

    await (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-a",
        provider: "codex",
        profile: "ccpocket",
      },
      ws,
    );

    await Promise.resolve();

    const session = (bridge as any).sessionManager.get("s-1");
    expect(session.codexOptions).toMatchObject({
      profile: "ccpocket",
    });

    bridge.close();
  });

  it("refreshes codex metadata after a codex session starts", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
    const refreshCodexMetadata = vi
      .spyOn(bridge as any, "refreshCodexMetadata")
      .mockResolvedValue(undefined);

    await (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-a",
        provider: "codex",
      },
      ws,
    );
    await Promise.resolve();
    await Promise.resolve();

    expect(refreshCodexMetadata).toHaveBeenCalledWith(resolve("/tmp/project-a"));
    bridge.close();
  });

  it("normalizes and forwards additional writable roots on codex start", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    await (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-a",
        provider: "codex",
        additionalWritableRoots: ["../shared", "/tmp/project-a/../shared"],
      },
      ws,
    );

    await Promise.resolve();

    const session = (bridge as any).sessionManager.get("s-1");
    expect(session.codexOptions).toMatchObject({
      additionalWritableRoots: [resolve("/tmp/shared")],
    });

    bridge.close();
  });

  it("rejects additional writable roots outside bridge allowed directories", async () => {
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      allowedDirs: ["/tmp/project-a"],
    });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    await (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-a",
        provider: "codex",
        additionalWritableRoots: ["/tmp/other"],
      },
      ws,
    );

    await Promise.resolve();

    expect((bridge as any).sessionManager.get("s-1")).toBeUndefined();
    const sends = ws.send.mock.calls.map((c: unknown[]) =>
      JSON.parse(c[0] as string),
    );
    expect(sends).toContainEqual(
      expect.objectContaining({
        type: "error",
        errorCode: "path_not_allowed",
      }),
    );

    bridge.close();
  });

  it("includes requestId when a Project root is outside bridge allowed directories", async () => {
    const workspaceStore = {
      getProject: vi.fn(() => ({
        id: "project-1",
        name: "Outside",
        rootPaths: ["/tmp/other"],
      })),
    };
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      allowedDirs: ["/tmp/project-a"],
      workspaceStore: workspaceStore as any,
    });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    await (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/other",
        projectId: "project-1",
        workspaceKind: "project",
        provider: "codex",
        requestId: "start-outside",
      },
      ws,
    );

    const sends = ws.send.mock.calls.map((c: unknown[]) =>
      JSON.parse(c[0] as string),
    );
    expect(sends).toContainEqual(
      expect.objectContaining({
        type: "error",
        errorCode: "path_not_allowed",
        requestId: "start-outside",
      }),
    );
    expect((bridge as any).sessionManager.get("s-1")).toBeUndefined();

    bridge.close();
  });

  it("forwards selected codex profile without an explicit permissions mode on resume", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    vi.spyOn(bridge as any, "loadCodexProfiles").mockResolvedValue({
      profiles: ["ccpocket"],
      defaultProfile: "ccpocket",
    });

    await (bridge as any).handleClientMessage(
      {
        type: "resume_session",
        sessionId: "thr_123",
        projectPath: "/tmp/project-a",
        provider: "codex",
        profile: "ccpocket",
      },
      ws,
    );

    await Promise.resolve();
    await Promise.resolve();

    const session = (bridge as any).sessionManager.get("s-1");
    expect(session.codexOptions).toMatchObject({
      threadId: "thr_123",
      profile: "ccpocket",
      approvalPolicy: "on-request",
      codexPermissionsMode: undefined,
    });

    bridge.close();
  });

  it("falls back to the default codex profile on resume when the saved profile no longer exists", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    vi.spyOn(bridge as any, "loadCodexProfiles").mockResolvedValue({
      profiles: ["ccpocket"],
      defaultProfile: "ccpocket",
    });

    await (bridge as any).handleClientMessage(
      {
        type: "resume_session",
        sessionId: "thr_123",
        projectPath: "/tmp/project-a",
        provider: "codex",
        profile: "research",
      },
      ws,
    );

    await Promise.resolve();
    await Promise.resolve();

    const session = (bridge as any).sessionManager.get("s-1");
    expect(session.codexOptions).toMatchObject({
      threadId: "thr_123",
      profile: "ccpocket",
    });
    expect(saveCodexSessionProfileMock).toHaveBeenCalledWith(
      "thr_123",
      "ccpocket",
    );
    expect(ws.send).not.toHaveBeenCalledWith(
      expect.stringContaining("Codex profile not found"),
    );

    bridge.close();
  });

  it("reports resume failure when the codex resume profile cannot be resolved", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    vi.spyOn(bridge as any, "loadCodexProfiles").mockImplementation(async () => {
      await Promise.resolve();
      expect(bridge.countWork().requests).toBe(1);
      throw new Error("config/read failed");
    });

    await (bridge as any).handleClientMessage(
      {
        type: "resume_session",
        sessionId: "thr_profile_fail",
        projectPath: "/tmp/project-a",
        provider: "codex",
        profile: "ccpocket",
        resumeRequestId: "resume-profile-fail",
      },
      ws,
    );

    const messages = ws.send.mock.calls.map((call: unknown[]) =>
      JSON.parse(call[0] as string),
    );
    expect(messages).toContainEqual(
      expect.objectContaining({
        type: "system",
        subtype: "session_resume_failed",
        provider: "codex",
        sourceSessionId: "thr_profile_fail",
        resumeRequestId: "resume-profile-fail",
      }),
    );
    expect(messages).toContainEqual(
      expect.objectContaining({
        type: "error",
        sessionId: "thr_profile_fail",
        requestId: "resume-profile-fail",
        message: expect.stringContaining("config/read failed"),
      }),
    );
    expect(bridge.countWork().requests).toBe(0);
    expect((bridge as any).sessionManager.get("s-1")).toBeUndefined();

    bridge.close();
  });

  it("correlates path_not_allowed with the rejected resume request", async () => {
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      allowedDirs: ["/tmp/allowed"],
    });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    await (bridge as any).handleClientMessage(
      {
        type: "resume_session",
        sessionId: "thr_outside",
        projectPath: "/tmp/outside/project",
        provider: "codex",
        resumeRequestId: "resume-outside",
      },
      ws,
    );

    const messages = ws.send.mock.calls.map((call: unknown[]) =>
      JSON.parse(call[0] as string),
    );
    expect(messages).toContainEqual(
      expect.objectContaining({
        type: "system",
        subtype: "session_resume_failed",
        sourceSessionId: "thr_outside",
        resumeRequestId: "resume-outside",
      }),
    );
    expect(messages).toContainEqual(
      expect.objectContaining({
        type: "error",
        errorCode: "path_not_allowed",
        path: "/tmp/outside/project",
        sessionId: "thr_outside",
        requestId: "resume-outside",
      }),
    );

    bridge.close();
  });

  it("forwards additional writable roots on codex resume", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    await (bridge as any).handleClientMessage(
      {
        type: "resume_session",
        sessionId: "thr_123",
        projectPath: "/tmp/project-a",
        provider: "codex",
        additionalWritableRoots: ["/tmp/shared"],
      },
      ws,
    );

    await Promise.resolve();
    await Promise.resolve();

    const session = (bridge as any).sessionManager.get("s-1");
    expect(session.codexOptions).toMatchObject({
      threadId: "thr_123",
      additionalWritableRoots: [resolve("/tmp/shared")],
    });

    bridge.close();
  });

  it("rejects resume when its Project identity is unavailable", async () => {
    const workspaceStore = {
      getAssignment: vi.fn(() => undefined),
      getProject: vi.fn(() => undefined),
    };
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      workspaceStore: workspaceStore as any,
    });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    await (bridge as any).handleClientMessage(
      {
        type: "resume_session",
        sessionId: "thr_missing_project",
        projectPath: "/tmp/project-a",
        projectId: "project-missing",
        workspaceKind: "project",
        provider: "codex",
        resumeRequestId: "resume-missing-project",
      },
      ws,
    );

    const messages = ws.send.mock.calls.map((call: unknown[]) =>
      JSON.parse(call[0] as string),
    );
    expect(messages).toContainEqual({
      type: "system",
      subtype: "session_resume_failed",
      provider: "codex",
      sourceSessionId: "thr_missing_project",
      projectPath: "/tmp/project-a",
      resumeRequestId: "resume-missing-project",
    });
    expect(messages).toContainEqual({
      type: "error",
      sessionId: "thr_missing_project",
      requestId: "resume-missing-project",
      errorCode: "project_not_found",
      message: "Project not found: project-missing",
    });
    expect((bridge as any).sessionManager.get("s-1")).toBeUndefined();

    bridge.close();
  });

  it("keeps a removed Project name snapshot when resuming its session", async () => {
    const workspaceStore = {
      getAssignment: vi.fn(() => ({
        provider: "codex",
        providerSessionId: "thr_removed",
        kind: "project",
        projectId: "project-removed",
        projectName: "Removed workspace",
        rootPaths: ["/tmp/project-a", "/tmp/shared"],
        assignedAt: "2026-09-01T00:00:00.000Z",
      })),
      getProject: vi.fn(() => undefined),
      assignSession: vi.fn().mockResolvedValue(undefined),
    };
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      workspaceStore: workspaceStore as any,
    });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    await (bridge as any).handleClientMessage(
      {
        type: "resume_session",
        sessionId: "thr_removed",
        projectPath: "/tmp/project-a",
        provider: "codex",
      },
      ws,
    );
    await Promise.resolve();
    await Promise.resolve();

    const created = ws.send.mock.calls
      .map((call: unknown[]) => JSON.parse(call[0] as string))
      .find(
        (message: any) =>
          message.type === "system" && message.subtype === "session_created",
      );
    expect(created.workspace).toEqual({
      kind: "project",
      projectId: "project-removed",
      projectName: "Removed workspace",
      rootPaths: ["/tmp/project-a", "/tmp/shared"],
    });

    bridge.close();
  });

  it("does not send past_history on resume_session and sends it on get_history with sessionId", async () => {
    getSessionHistoryMock.mockResolvedValue([
      {
        role: "user",
        content: [{ type: "text", text: "restored question" }],
      },
    ]);

    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    await (bridge as any).handleClientMessage(
      {
        type: "resume_session",
        sessionId: "claude-session-1",
        projectPath: "/tmp/project-a",
        provider: "claude",
        resumeRequestId: "link-request-claude",
      },
      ws,
    );

    await Promise.resolve();
    await Promise.resolve();
    const resumeSends = ws.send.mock.calls.map((c: unknown[]) => JSON.parse(c[0] as string));
    expect(resumeSends.some((m: any) => m.type === "past_history")).toBe(false);

    const created = resumeSends.find((m: any) => m.type === "system" && m.subtype === "session_created");
    expect(created).toBeDefined();
    expect(created.provider).toBe("claude");
    expect(created.sourceSessionId).toBeUndefined();
    expect(created.resumeRequestId).toBe("link-request-claude");
    const newSessionId = created.sessionId as string;

    ws.send.mockClear();
    await (bridge as any).handleClientMessage(
      { type: "get_history", sessionId: newSessionId },
      ws,
    );

    const historySends = ws.send.mock.calls.map((c: unknown[]) => JSON.parse(c[0] as string));
    expect(historySends[0]).toMatchObject({
      type: "past_history",
      sessionId: newSessionId,
    });
    expect(historySends[1]).toMatchObject({ type: "history", sessionId: newSessionId });
    expect(historySends[2]).toMatchObject({
      type: "system",
      subtype: "claude_settings",
      sessionId: newSessionId,
    });
    expect(historySends[3]).toMatchObject({ type: "status", sessionId: newSessionId });

    bridge.close();
  });

  describe("context compaction (context_compaction_v1)", () => {
    const compactedHistory = [
      { role: "user", uuid: "u1", content: [{ type: "text", text: "first" }] },
      { role: "assistant", uuid: "a1", content: [{ type: "text", text: "answer" }] },
      {
        role: "compaction",
        uuid: "b1",
        content: [],
        compaction: { trigger: "auto", preTokens: 180000, summary: "Earlier work" },
      },
      { role: "user", uuid: "u2", content: [{ type: "text", text: "second" }] },
      { role: "assistant", uuid: "a2", content: [{ type: "text", text: "reply" }] },
    ];

    async function resumeClaude(bridge: any, ws: any): Promise<string> {
      await bridge.handleClientMessage(
        {
          type: "resume_session",
          sessionId: "claude-session-compact",
          projectPath: "/tmp/project-a",
          provider: "claude",
        },
        ws,
      );
      await Promise.resolve();
      await Promise.resolve();
      const created = ws.send.mock.calls
        .map((c: unknown[]) => JSON.parse(c[0] as string))
        .find((m: any) => m.type === "system" && m.subtype === "session_created");
      ws.send.mockClear();
      return created.sessionId as string;
    }

    function sent(ws: any): any[] {
      return ws.send.mock.calls.map((c: unknown[]) => JSON.parse(c[0] as string));
    }

    it("advertises the capability", () => {
      const bridge = new BridgeWebSocketServer({ server: httpServer });
      const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
      (bridge as any).sendSessionList(ws);
      const catalog = sent(ws).find((m) => m.type === "session_list");
      expect(catalog.protocolCapabilities).toContain("context_compaction_v1");
      bridge.close();
    });

    it("strips compaction markers from past_history for older clients", async () => {
      getSessionHistoryMock.mockResolvedValue(compactedHistory);
      const bridge = new BridgeWebSocketServer({ server: httpServer });
      const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
      const sessionId = await resumeClaude(bridge, ws);

      await (bridge as any).handleClientMessage({ type: "get_history", sessionId }, ws);
      const past = sent(ws).find((m) => m.type === "past_history");
      expect(past.messages.map((m: any) => m.role)).toEqual([
        "user",
        "assistant",
        "user",
        "assistant",
      ]);
      bridge.close();
    });

    it("keeps compaction markers for clients that support them", async () => {
      getSessionHistoryMock.mockResolvedValue(compactedHistory);
      const bridge = new BridgeWebSocketServer({ server: httpServer });
      const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
      (bridge as any).clientSupportedServerMessages.set(
        ws,
        new Set(["context_compaction"]),
      );
      const sessionId = await resumeClaude(bridge, ws);

      await (bridge as any).handleClientMessage({ type: "get_history", sessionId }, ws);
      const past = sent(ws).find((m) => m.type === "past_history");
      expect(past.messages[2]).toMatchObject({
        role: "compaction",
        compaction: { trigger: "auto", summary: "Earlier work" },
      });
      bridge.close();
    });

    describe("for a client that loads older messages itself", () => {
      const capabilities = {
        type: "client_capabilities",
        supportedServerMessages: [
          "context_compaction",
          "history_delta",
          "history_snapshot",
        ],
      };

      async function claudeClient(historyWindow?: number) {
        getSessionHistoryMock.mockResolvedValue(compactedHistory);
        const bridge = new BridgeWebSocketServer({ server: httpServer }) as any;
        const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
        await bridge.handleClientMessage(
          { ...capabilities, ...(historyWindow ? { historyWindow } : {}) },
          ws,
        );
        const sessionId = await resumeClaude(bridge, ws);
        return { bridge, ws, sessionId };
      }

      it.each(["get_history", "get_history_delta"])(
        "sends only the newest restored messages on %s",
        async (type) => {
          const { bridge, ws, sessionId } = await claudeClient(2);
          await bridge.handleClientMessage({ type, sessionId, sinceSeq: 0 }, ws);
          const past = sent(ws).find((m) => m.type === "past_history");
          expect(past.messages.map((m: any) => m.uuid)).toEqual(["u2", "a2"]);
          expect(past.olderHistoryAvailable).toBe(true);
          bridge.close();
        },
      );

      it("does not announce older messages when all of them fit", async () => {
        const { bridge, ws, sessionId } = await claudeClient(5);
        await bridge.handleClientMessage({ type: "get_history", sessionId }, ws);
        const past = sent(ws).find((m) => m.type === "past_history");
        expect(past.messages).toHaveLength(5);
        expect(past).not.toHaveProperty("olderHistoryAvailable");
        bridge.close();
      });

      it("sends everything to a client that does not", async () => {
        const { bridge, ws, sessionId } = await claudeClient();
        await bridge.handleClientMessage({ type: "get_history", sessionId }, ws);
        const past = sent(ws).find((m) => m.type === "past_history");
        expect(past.messages).toHaveLength(5);
        expect(past).not.toHaveProperty("olderHistoryAvailable");
        bridge.close();
      });

      it("names a tool result without an id as its transcript page does", async () => {
        const rows = [
          ...compactedHistory.slice(0, 2),
          { role: "tool_result", content: "done" },
        ];
        getSessionHistoryMock.mockResolvedValue(rows);
        const bridge = new BridgeWebSocketServer({ server: httpServer }) as any;
        const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
        await bridge.handleClientMessage({ ...capabilities, historyWindow: 1 }, ws);
        const sessionId = await resumeClaude(bridge, ws);
        await bridge.handleClientMessage({ type: "get_history", sessionId }, ws);
        const past = sent(ws).find((m) => m.type === "past_history");
        expect(past.messages[0].toolUseId).toBe("past-tool-result-2");
        bridge.close();
      });

      it.each([
        ["get_history", "history"],
        ["get_history_delta", "history_snapshot"],
      ])("sends only the end of a Codex thread on %s", async (type, answer) => {
        const bridge = new BridgeWebSocketServer({ server: httpServer }) as any;
        const limited = { readyState: OPEN_STATE, send: vi.fn() } as any;
        const older = { readyState: OPEN_STATE, send: vi.fn() } as any;
        await bridge.handleClientMessage({ ...capabilities, historyWindow: 2 }, limited);
        await bridge.handleClientMessage(capabilities, older);
        const sessionId = bridge.sessionManager.create(
          "/tmp/project-codex",
          undefined,
          undefined,
          undefined,
          "codex",
        );
        bridge.sessionManager.get(sessionId).claudeSessionId = "thread-1";
        bridge.codexCanonicalHistoryEntries = vi.fn(async () =>
          ["one", "two", "three"].map((text, index) => ({
            seq: index + 1,
            message: { type: "user_input", text },
          })));
        for (const ws of [limited, older]) {
          ws.send.mockClear();
          await bridge.handleClientMessage({ type, sessionId, sinceSeq: 0 }, ws);
        }
        const texts = (ws: any) => {
          const message = sent(ws).find((m) => m.type === answer);
          return [
            message.messages.map((m: any) => (m.message ?? m).text),
            message.olderHistoryAvailable,
          ];
        };
        expect(texts(limited)).toEqual([["two", "three"], true]);
        expect(texts(older)).toEqual([["one", "two", "three"], undefined]);
        bridge.close();
      });

      it("starts a Codex thread at its latest compaction", async () => {
        const bridge = new BridgeWebSocketServer({ server: httpServer }) as any;
        const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
        await bridge.handleClientMessage({ ...capabilities, historyWindow: 200 }, ws);
        const sessionId = bridge.sessionManager.create(
          "/tmp/project-codex",
          undefined,
          undefined,
          undefined,
          "codex",
        );
        bridge.sessionManager.get(sessionId).claudeSessionId = "thread-1";
        bridge.codexCanonicalHistoryEntries = vi.fn(async () => [
          { seq: 1, message: { type: "user_input", text: "one" } },
          { seq: 2, message: { type: "context_compaction", id: "c1", provider: "codex" } },
          { seq: 3, message: { type: "user_input", text: "two" } },
        ]);
        ws.send.mockClear();
        await bridge.handleClientMessage({ type: "get_history", sessionId }, ws);
        const history = sent(ws).find((m) => m.type === "history");
        expect(history.messages.map((m: any) => m.type)).toEqual([
          "context_compaction",
          "user_input",
        ]);
        expect(history.olderHistoryAvailable).toBe(true);
        bridge.close();
      });
    });

    it("filters live context_compaction for older clients only", () => {
      const bridge = new BridgeWebSocketServer({ server: httpServer });
      const oldWs = { readyState: OPEN_STATE, send: vi.fn() } as any;
      const newWs = { readyState: OPEN_STATE, send: vi.fn() } as any;
      (bridge as any).clientSupportedServerMessages.set(
        newWs,
        new Set(["context_compaction"]),
      );
      const marker = { type: "context_compaction", provider: "claude", id: "b1" };
      const history = {
        type: "history_delta",
        sessionId: "s1",
        fromSeq: 1,
        toSeq: 1,
        messages: [{ seq: 1, message: marker }],
      };
      expect((bridge as any).prepareServerMessageForClient(oldWs, marker)).toBeNull();
      expect((bridge as any).prepareServerMessageForClient(newWs, marker)).toEqual(marker);
      expect(
        (bridge as any).prepareServerMessageForClient(oldWs, history).messages,
      ).toEqual([]);
      expect(
        (bridge as any).prepareServerMessageForClient(newWs, history).messages,
      ).toHaveLength(1);
      bridge.close();
    });

    it("pages the transcript from the latest compaction", async () => {
      getSessionHistoryMock.mockResolvedValue(compactedHistory);
      const bridge = new BridgeWebSocketServer({ server: httpServer });
      const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
      (bridge as any).clientSupportedServerMessages.set(
        ws,
        new Set(["context_compaction"]),
      );
      const sessionId = await resumeClaude(bridge, ws);

      await (bridge as any).handleClientMessage(
        {
          type: "get_session_transcript",
          sessionId,
          requestId: "t1",
          untilLatestCompaction: true,
          limit: 2,
        },
        ws,
      );
      const first = sent(ws).find((m) => m.type === "session_transcript");
      expect(first).toMatchObject({
        requestId: "t1",
        sessionId,
        provider: "claude",
        startIndex: 1,
        endIndex: 3,
        total: 5,
      });
      expect(first.messages.map((m: any) => m.uuid)).toEqual(["a1", "b1"]);
      expect(getSessionHistoryMock).toHaveBeenLastCalledWith("claude-session-compact");

      ws.send.mockClear();
      await (bridge as any).handleClientMessage(
        { type: "get_session_transcript", sessionId, requestId: "t2", beforeIndex: 1 },
        ws,
      );
      const older = sent(ws).find((m) => m.type === "session_transcript");
      expect(older).toMatchObject({ requestId: "t2", startIndex: 0, endIndex: 1 });
      expect(older.messages.map((m: any) => m.uuid)).toEqual(["u1"]);
      bridge.close();
    });

    it("pages the conversation of a sub-agent", async () => {
      const text = (uuid: string) => ({ role: "assistant", uuid, content: [{ type: "text", text: uuid }] });
      getSessionHistoryMock.mockResolvedValue(compactedHistory);
      getClaudeSubagentHistoryMock.mockResolvedValueOnce([text("a1"), text("a2"), text("a3")]);
      const bridge = new BridgeWebSocketServer({ server: httpServer });
      const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
      const sessionId = await resumeClaude(bridge, ws);
      const read = (requestId: string) => (bridge as any).handleClientMessage(
        { type: "get_subagent_transcript", sessionId, requestId, toolUseId: "toolu_1", limit: 2 },
        ws,
      );
      await read("t1");
      expect(sent(ws).at(-1)).toMatchObject({
        type: "session_transcript", requestId: "t1", startIndex: 1, endIndex: 3, total: 3,
        messages: [{ uuid: "a2" }, { uuid: "a3" }],
      });
      expect(getClaudeSubagentHistoryMock).toHaveBeenLastCalledWith(
        "claude-session-compact",
        { toolUseId: "toolu_1" },
      );
      getClaudeSubagentHistoryMock.mockResolvedValueOnce(undefined);
      await read("t2");
      expect(sent(ws).at(-1)).toMatchObject({
        type: "error", errorCode: "subagent_not_found", requestId: "t2",
      });
      bridge.close();
    });

    it("keeps synthetic result ids stable across overlapping transcript pages", async () => {
      getSessionHistoryMock.mockResolvedValue([
        compactedHistory[0],
        { role: "tool_result", content: "older output" },
        compactedHistory[1],
      ]);
      const bridge = new BridgeWebSocketServer({ server: httpServer });
      const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
      const sessionId = await resumeClaude(bridge, ws);
      const read = async (requestId: string, beforeIndex: number) => {
        ws.send.mockClear();
        await (bridge as any).handleClientMessage(
          { type: "get_session_transcript", sessionId, requestId, beforeIndex, limit: 2 },
          ws,
        );
        return sent(ws).find((m) => m.type === "session_transcript").messages;
      };
      const tail = await read("first", 3);
      const older = await read("older", 2);
      expect(tail[0]).toMatchObject({ role: "tool_result", toolUseId: expect.any(String) });
      expect(older[1]).toEqual(tail[0]);
      bridge.close();
    });

    it("converts Codex compaction history into a deduplicable marker", async () => {
      const bridge = new BridgeWebSocketServer({ server: httpServer });
      const marker = await (bridge as any).codexHistoryMessageToServerMessage(
        { id: "s1", provider: "codex" },
        { role: "compaction", uuid: "c1", content: [], compaction: {} },
      );
      expect(marker).toEqual({ type: "context_compaction", provider: "codex", id: "c1" });
      expect((bridge as any).codexHistoryMessageIdentityKeys(marker)).toEqual([
        "compaction:c1",
      ]);
      bridge.close();
    });

    it("reports a missing session to the transcript request", async () => {
      const bridge = new BridgeWebSocketServer({ server: httpServer });
      const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
      await (bridge as any).handleClientMessage(
        { type: "get_session_transcript", sessionId: "missing", requestId: "t3" },
        ws,
      );
      expect(sent(ws)).toContainEqual(
        expect.objectContaining({
          type: "error",
          errorCode: "session_not_found",
          requestId: "t3",
        }),
      );
      bridge.close();
    });
  });

  it("restores Claude history without a connected client or a new turn", async () => {
    const history = [{ type: "user", message: { role: "user", content: "previous" } }];
    getSessionHistoryMock.mockResolvedValueOnce(history);
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    try {
      await handleResumeSession(bridge, {
        type: "resume_session",
        provider: "claude",
        sessionId: "open-before-restart",
        projectPath: "/tmp/project-a",
      });
      expect(bridge.sessionManager.get("s-1")).toMatchObject({
        claudeSessionId: "open-before-restart",
        pastMessages: history,
        status: "idle",
      });
    } finally {
      bridge.close();
    }
  });

  it("queues input addressed to a Claude session while resume history loads", async () => {
    let resolveHistory!: (messages: unknown[]) => void;
    getSessionHistoryMock.mockReturnValue(
      new Promise<unknown[]>((resolve) => {
        resolveHistory = resolve;
      }),
    );
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    void (bridge as any).handleClientMessage(
      {
        type: "resume_session",
        sessionId: "claude-session-pending",
        projectPath: "/tmp/project-a",
        provider: "claude",
      },
      ws,
    );
    await (bridge as any).handleClientMessage(
      {
        type: "input",
        sessionId: "claude-session-pending",
        text: "hello while resuming",
        clientMessageId: "cm-pending",
      },
      ws,
    );
    await (bridge as any).handleClientMessage(
      {
        type: "input",
        sessionId: "claude-session-pending",
        text: "second queued input",
        clientMessageId: "cm-pending-2",
      },
      ws,
    );

    expect((bridge as any).sessionManager.get("s-1")).toBeUndefined();
    expect(ws.send).not.toHaveBeenCalledWith(
      expect.stringContaining("No active session"),
    );

    resolveHistory([]);
    await vi.waitFor(() => {
      const session = (bridge as any).sessionManager.get("s-1");
      expect(session.process.sendInput).toHaveBeenCalledWith(
        "hello while resuming",
      );
    });
    expect(
      (bridge as any).sessionManager.get("s-1").process.sendInput.mock.calls,
    ).toEqual([
      ["hello while resuming"],
      ["second queued input"],
    ]);

    const sends = ws.send.mock.calls.map((call: unknown[]) =>
      JSON.parse(call[0] as string),
    );
    const createdIndex = sends.findIndex(
      (message: any) =>
        message.type === "system" && message.subtype === "session_created",
    );
    const ackIndex = sends.findIndex(
      (message: any) =>
        message.type === "input_ack" &&
        message.clientMessageId === "cm-pending",
    );
    expect(createdIndex).toBeGreaterThanOrEqual(0);
    expect(ackIndex).toBeGreaterThan(createdIndex);
    expect(sends[ackIndex]).toMatchObject({
      sessionId: "s-1",
      clientMessageId: "cm-pending",
    });
    expect(
      sends.findIndex(
        (message: any) =>
          message.type === "input_ack" &&
          message.clientMessageId === "cm-pending-2",
      ),
    ).toBeGreaterThan(ackIndex);

    bridge.close();
  });

  it("joins a Claude resume from a reconnected client", async () => {
    let resolveHistory!: (messages: unknown[]) => void;
    getSessionHistoryMock.mockReturnValue(
      new Promise<unknown[]>((resolve) => {
        resolveHistory = resolve;
      }),
    );
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const firstWs = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;
    const reconnectWs = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;
    const request = {
      type: "resume_session",
      sessionId: "claude-session-idempotent",
      projectPath: "/tmp/project-a",
      provider: "claude",
    };
    await (bridge as any).handleClientMessage(request, firstWs);
    await (bridge as any).handleClientMessage(request, reconnectWs);

    expect(getSessionHistoryMock).toHaveBeenCalledTimes(1);
    resolveHistory([]);
    await vi.waitFor(() => {
      const reconnectCreated = reconnectWs.send.mock.calls
        .map((call: unknown[]) => JSON.parse(call[0] as string))
        .find(
          (message: any) =>
            message.type === "system" &&
            message.subtype === "session_created",
        );
      expect(reconnectCreated?.sessionId).toBe("s-1");
    });

    const firstCreated = firstWs.send.mock.calls
      .map((call: unknown[]) => JSON.parse(call[0] as string))
      .find(
        (message: any) =>
          message.type === "system" &&
          message.subtype === "session_created",
      );
    expect(firstCreated?.sessionId).toBe("s-1");
    expect(getSessionHistoryMock).toHaveBeenCalledTimes(1);

    bridge.close();
  });

  it("starts a new Claude resume when completed settings differ", async () => {
    getSessionHistoryMock.mockResolvedValue([]);
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    await (bridge as any).handleClientMessage(
      {
        type: "resume_session",
        sessionId: "claude-session-settings",
        projectPath: "/tmp/project-a",
        provider: "claude",
        model: "claude-sonnet",
      },
      ws,
    );
    await vi.waitFor(() => {
      expect(
        ws.send.mock.calls
          .map((call: unknown[]) => JSON.parse(call[0] as string))
          .some(
            (message: any) =>
              message.type === "system" &&
              message.subtype === "session_created" &&
              message.sessionId === "s-1",
          ),
      ).toBe(true);
    });

    await (bridge as any).handleClientMessage(
      {
        type: "resume_session",
        sessionId: "claude-session-settings",
        projectPath: "/tmp/project-a",
        provider: "claude",
        model: "claude-opus",
      },
      ws,
    );
    await vi.waitFor(() => {
      expect(
        ws.send.mock.calls
          .map((call: unknown[]) => JSON.parse(call[0] as string))
          .some(
            (message: any) =>
              message.type === "system" &&
              message.subtype === "session_created" &&
              message.sessionId === "s-2",
          ),
      ).toBe(true);
    });
    expect(getSessionHistoryMock).toHaveBeenCalledTimes(2);

    bridge.close();
  });

  it("does not reuse a completed Claude fork resume", async () => {
    getSessionHistoryMock.mockResolvedValue([]);
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;
    const request = {
      type: "resume_session",
      sessionId: "claude-session-fork",
      projectPath: "/tmp/project-a",
      provider: "claude",
      forkSession: true,
    };

    await (bridge as any).handleClientMessage(request, ws);
    await vi.waitFor(() => {
      expect((bridge as any).sessionManager.get("s-1")).toBeDefined();
    });
    await (bridge as any).handleClientMessage(request, ws);
    await vi.waitFor(() => {
      expect((bridge as any).sessionManager.get("s-2")).toBeDefined();
    });
    expect(getSessionHistoryMock).toHaveBeenCalledTimes(2);

    bridge.close();
  });

  it("counts a request that starts work until it has ended", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = Object.assign(new EventEmitter(), {
      readyState: OPEN_STATE,
      send: vi.fn(),
    }) as any;
    let end = () => {};
    vi.spyOn(bridge, "handleClientMessage").mockImplementation(
      () => new Promise<void>((resolve) => { end = resolve; }),
    );
    (bridge as any).handleConnection(ws);
    const receive = (message: object) =>
      ws.emit("message", Buffer.from(JSON.stringify(message)));

    receive({ type: "list_sessions" });
    expect(bridge.countWork().requests).toBe(0);
    receive({ type: "start", projectPath: "/tmp/project-a" });
    const endStart = end;
    receive({ type: "terminal_open", projectPath: "/tmp/project-a", requestId: "open", cols: 80, rows: 24 });
    expect(bridge.countWork().requests).toBe(2);
    endStart();
    end();
    await vi.waitFor(() => expect(bridge.countWork().requests).toBe(0));
    for (const change of [
      { type: "set_goal", sessionId: "s-1", objective: "Ship it" },
      { type: "update_project", projectId: "p-1", name: "App", rootPaths: ["/tmp/project-a"] },
      { type: "remove_project", projectId: "p-1" },
      { type: "update_antigravity_permission", action: "add", list: "allow", rule: "command(ls)" },
    ]) {
      receive(change);
      expect(bridge.countWork().requests, change.type).toBe(1);
      end();
      await vi.waitFor(() => expect(bridge.countWork().requests).toBe(0));
    }

    bridge.close();
  });

  it("counts a change until the agent or the disk has confirmed it", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = Object.assign(new EventEmitter(), {
      readyState: OPEN_STATE,
      send: vi.fn(),
    }) as any;
    (bridge as any).handleConnection(ws);
    const handle = (message: object) => (bridge as any).handleClientMessage(message, ws);
    await handle({ type: "start", projectPath: "/tmp/project-a", provider: "claude" });
    await handle({ type: "start", projectPath: "/tmp/project-a", provider: "codex" });
    const manager = (bridge as any).sessionManager;
    const [claude, codex] = ["claude", "codex"].map((provider) =>
      manager.get(manager.list().find((s: any) => s.provider === provider).id));
    codex.claudeSessionId = "thread-1";
    codex.history.push({ type: "user_input", text: "Hi" });

    let confirm = () => {};
    const pending = (result: unknown) => () =>
      new Promise<any>((resolve) => { confirm = () => resolve(result); });
    claude.process.setPermissionMode = vi.fn(pending("plan"));
    claude.claudeSessionId = "claude-1";
    getSessionHistoryMock.mockImplementationOnce(pending([]));
    takeScreenshotMock.mockImplementationOnce(pending({ filePath: "/tmp/none.png" }));
    vi.spyOn(manager, "rewindFiles").mockImplementation(pending({ canRewind: true }));
    (bridge as any).archiveStore = { archive: vi.fn(pending(undefined)) };
    (bridge as any).promptHistoryBackup = { save: vi.fn(pending({ backedUpAt: "now" })) };
    getCodexSessionHistoryMock.mockImplementationOnce(pending([]));

    for (const change of [
      { type: "set_permission_mode", sessionId: claude.id, mode: "plan" },
      { type: "rewind", sessionId: claude.id, targetUuid: "u-1", mode: "code" },
      { type: "archive_session", sessionId: "old", provider: "claude", projectPath: "/tmp/project-a" },
      { type: "backup_prompt_history", data: "AA==", appVersion: "1", dbVersion: 1 },
      { type: "fork", sessionId: claude.id, targetUuid: "u-1" },
      { type: "take_screenshot", mode: "fullscreen", projectPath: "/tmp/project-a" },
      { type: "set_sandbox_mode", sessionId: codex.id, sandboxMode: "off" },
    ]) {
      confirm = () => {};
      ws.emit("message", Buffer.from(JSON.stringify(change)));
      await new Promise((resolve) => setTimeout(resolve, 5));
      expect(bridge.countWork().requests, change.type).toBe(1);
      confirm();
      await vi.waitFor(() => expect(bridge.countWork().requests, change.type).toBe(0));
    }

    bridge.close();
  });

  it("times out a stalled resume and releases its waiters", async () => {
    vi.useFakeTimers();
    try {
      getSessionHistoryMock.mockReturnValue(new Promise(() => {}));
      const bridge = new BridgeWebSocketServer({ server: httpServer });
      const ws = {
        readyState: OPEN_STATE,
        send: vi.fn(),
      } as any;

      void (bridge as any).handleClientMessage(
        {
          type: "resume_session",
          sessionId: "claude-session-timeout",
          projectPath: "/tmp/project-a",
          provider: "claude",
        },
        ws,
      );
      expect(bridge.countWork().requests).toBe(1);
      await vi.advanceTimersByTimeAsync(5 * 60 * 1000);

      expect((bridge as any).resumeOperations.size).toBe(0);
      expect(bridge.countWork().requests).toBe(0);
      expect(
        ws.send.mock.calls
          .map((call: unknown[]) => JSON.parse(call[0] as string))
          .find((message: any) => message.type === "error")?.message,
      ).toContain("taking longer than expected");
      expect(
        ws.send.mock.calls
          .map((call: unknown[]) => JSON.parse(call[0] as string))
          .find(
            (message: any) =>
              message.type === "system" &&
              message.subtype === "session_resume_failed",
          ),
      ).toMatchObject({
        sourceSessionId: "claude-session-timeout",
        provider: "claude",
        projectPath: resolve("/tmp/project-a"),
      });
      bridge.close();
    } finally {
      vi.useRealTimers();
    }
  });

  it("discards a stale completion after a timed-out resume is retried", async () => {
    let resolveOldHistory!: (messages: unknown[]) => void;
    let resolveNewHistory!: (messages: unknown[]) => void;
    getSessionHistoryMock
      .mockReturnValueOnce(
        new Promise<unknown[]>((resolve) => {
          resolveOldHistory = resolve;
        }),
      )
      .mockReturnValueOnce(
        new Promise<unknown[]>((resolve) => {
          resolveNewHistory = resolve;
        }),
      );
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;
    const request = {
      type: "resume_session",
      sessionId: "claude-session-stale-completion",
      projectPath: "/tmp/project-a",
      provider: "claude",
    };
    const destroySpy = vi.spyOn(
      (bridge as any).sessionManager,
      "destroy",
    );

    vi.useFakeTimers();
    try {
      void (bridge as any).handleClientMessage(request, ws);
      await vi.advanceTimersByTimeAsync(5 * 60 * 1000);
    } finally {
      vi.useRealTimers();
    }

    void (bridge as any).handleClientMessage(request, ws);
    resolveNewHistory([]);
    await vi.waitFor(() => {
      expect((bridge as any).sessionManager.get("s-1")).toBeDefined();
    });

    resolveOldHistory([]);
    await vi.waitFor(() => {
      expect(destroySpy).toHaveBeenCalledWith("s-2");
    });
    expect((bridge as any).sessionManager.get("s-2")).toBeUndefined();

    const createdMessages = ws.send.mock.calls
      .map((call: unknown[]) => JSON.parse(call[0] as string))
      .filter(
        (message: any) =>
          message.type === "system" &&
          message.subtype === "session_created",
      );
    expect(createdMessages).toHaveLength(1);
    expect(createdMessages[0].sessionId).toBe("s-1");
    expect(
      [...(bridge as any).resumeOperations.values()][0].completed.sessionId,
    ).toBe("s-1");

    bridge.close();
  });

  it("prefers an existing bridge session id over a pending resume alias", async () => {
    let resolveHistory!: (messages: unknown[]) => void;
    getSessionHistoryMock.mockReturnValue(
      new Promise<unknown[]>((resolve) => {
        resolveHistory = resolve;
      }),
    );
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    await (bridge as any).handleClientMessage(
      { type: "start", projectPath: "/tmp/existing", provider: "claude" },
      ws,
    );
    void (bridge as any).handleClientMessage(
      {
        type: "resume_session",
        sessionId: "s-1",
        projectPath: "/tmp/resumed",
        provider: "claude",
      },
      ws,
    );
    await (bridge as any).handleClientMessage(
      { type: "input", sessionId: "s-1", text: "existing session input" },
      ws,
    );

    const existing = (bridge as any).sessionManager.get("s-1");
    expect(existing.process.sendInput).toHaveBeenCalledWith(
      "existing session input",
    );

    resolveHistory([]);
    await vi.waitFor(() => {
      expect((bridge as any).sessionManager.get("s-2")).toBeDefined();
    });
    const resumed = (bridge as any).sessionManager.get("s-2");
    expect(resumed.process.sendInput).not.toHaveBeenCalled();

    bridge.close();
  });

  it("does not deliver queued resume input after the client disconnects", async () => {
    let resolveHistory!: (messages: unknown[]) => void;
    getSessionHistoryMock.mockReturnValue(
      new Promise<unknown[]>((resolve) => {
        resolveHistory = resolve;
      }),
    );
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    void (bridge as any).handleClientMessage(
      {
        type: "resume_session",
        sessionId: "claude-session-disconnected",
        projectPath: "/tmp/project-a",
        provider: "claude",
      },
      ws,
    );
    await (bridge as any).handleClientMessage(
      {
        type: "input",
        sessionId: "claude-session-disconnected",
        text: "must not run after disconnect",
        clientMessageId: "cm-disconnected",
      },
      ws,
    );

    (bridge as any).clearPendingClaudeResumeInputs(ws);
    expect(
      [...(bridge as any).resumeOperations.values()][0].waiters.has(ws),
    ).toBe(false);
    resolveHistory([]);
    await vi.waitFor(() => {
      expect((bridge as any).sessionManager.get("s-1")).toBeDefined();
    });
    expect(
      (bridge as any).sessionManager.get("s-1").process.sendInput,
    ).not.toHaveBeenCalled();

    bridge.close();
  });

  it("rejects queued input and clears it when Claude resume fails", async () => {
    let rejectHistory!: (error: Error) => void;
    getSessionHistoryMock.mockReturnValue(
      new Promise<unknown[]>((_, reject) => {
        rejectHistory = reject;
      }),
    );
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    void (bridge as any).handleClientMessage(
      {
        type: "resume_session",
        sessionId: "claude-session-failed",
        projectPath: "/tmp/project-a",
        provider: "claude",
      },
      ws,
    );
    await (bridge as any).handleClientMessage(
      {
        type: "input",
        sessionId: "claude-session-failed",
        text: "input that cannot be delivered",
        clientMessageId: "cm-failed",
      },
      ws,
    );

    rejectHistory(new Error("history unavailable"));
    await vi.waitFor(() => {
      const sends = ws.send.mock.calls.map((call: unknown[]) =>
        JSON.parse(call[0] as string),
      );
      expect(sends).toContainEqual(
        expect.objectContaining({
          type: "input_rejected",
          sessionId: "claude-session-failed",
          clientMessageId: "cm-failed",
          reason: "Session resume failed",
        }),
      );
      expect(sends).toContainEqual(
        expect.objectContaining({
          type: "system",
          subtype: "session_resume_failed",
          sourceSessionId: "claude-session-failed",
          provider: "claude",
          projectPath: resolve("/tmp/project-a"),
        }),
      );
    });
    expect(
      (bridge as any).pendingClaudeResumeInputs
        .get(ws)
        ?.has("claude-session-failed"),
    ).toBe(false);

    bridge.close();
  });

  it("serves get_history_delta with sequenced messages", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    await (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-a",
        provider: "claude",
      },
      ws,
    );
    await Promise.resolve();

    const created = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    const sessionId = created.sessionId as string;
    const manager = (bridge as any).sessionManager;
    const first = manager.appendHistory(sessionId, {
      type: "status",
      status: "running",
    });
    const second = manager.appendHistory(sessionId, {
      type: "status",
      status: "idle",
    });

    ws.send.mockClear();
    await (bridge as any).handleClientMessage(
      {
        type: "get_history_delta",
        sessionId,
        sinceSeq: first.seq,
      },
      ws,
    );

    const delta = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "history_delta");
    expect(delta).toMatchObject({
      sessionId,
      fromSeq: second.seq,
      toSeq: second.seq,
      messages: [{ seq: second.seq, message: { type: "status", status: "idle" } }],
      status: "idle",
    });

    bridge.close();
  });

  it("re-sends cached commands with get_history_delta once init has left the history", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    await (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-a",
        provider: "claude",
      },
      ws,
    );
    await Promise.resolve();

    const created = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    const sessionId = created.sessionId as string;
    const internal = bridge as any;
    const session = internal.sessionManager.get(sessionId);
    vi.spyOn(internal.sessionManager, "getCachedCommands").mockReturnValue({
      slashCommands: ["compact", "swarm"],
      slashCommandDescriptions: { swarm: "Run a swarm" },
      skills: [],
      apps: [],
      plugins: [],
    });
    let last = { seq: 0 };
    for (let i = 0; i < 120; i++) {
      last = internal.sessionManager.appendHistory(sessionId, {
        type: "status",
        status: i % 2 === 0 ? "running" : "idle",
      });
    }
    expect(session.history).toHaveLength(100);

    for (const sinceSeq of [0, last.seq]) {
      ws.send.mockClear();
      await internal.handleClientMessage(
        { type: "get_history_delta", sessionId, sinceSeq },
        ws,
      );
      const sent = ws.send.mock.calls.map((c: unknown[]) =>
        JSON.parse(c[0] as string),
      );
      expect(
        sent.find(
          (m: any) => m.type === "system" && m.subtype === "supported_commands",
        ),
      ).toMatchObject({
        sessionId,
        slashCommands: ["compact", "swarm"],
        slashCommandDescriptions: { swarm: "Run a swarm" },
      });
    }

    bridge.close();
  });

  it("includes resume past_history before get_history_delta", async () => {
    getSessionHistoryMock.mockResolvedValue([
      {
        role: "user",
        content: [{ type: "text", text: "previous prompt" }],
      },
      {
        role: "assistant",
        content: [{ type: "text", text: "previous answer" }],
      },
    ]);
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    await (bridge as any).handleClientMessage(
      {
        type: "resume_session",
        sessionId: "claude-session-1",
        projectPath: "/tmp/project-a",
        provider: "claude",
      },
      ws,
    );
    await Promise.resolve();
    await Promise.resolve();

    const created = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    const sessionId = created.sessionId as string;

    ws.send.mockClear();
    await (bridge as any).handleClientMessage(
      {
        type: "get_history_delta",
        sessionId,
        sinceSeq: 1,
      },
      ws,
    );

    const sends = ws.send.mock.calls.map((c: unknown[]) =>
      JSON.parse(c[0] as string),
    );
    expect(sends[0]).toMatchObject({
      type: "past_history",
      sessionId,
      claudeSessionId: "claude-session-1",
      messages: [
        { role: "user" },
        { role: "assistant" },
      ],
    });
    expect(sends[1]).toMatchObject({
      type: "history_delta",
      sessionId,
    });

    bridge.close();
  });

  it("serves codex history deltas from canonical thread/read", async () => {
    codexThreadToSessionHistoryMock.mockReturnValue([
      {
        role: "user",
        uuid: "codex:user-turn:1",
        rawItemId: "raw-user-1",
        timestamp: "2026-05-29T00:00:00.000Z",
        content: [{ type: "text", text: "sync this thread" }],
      },
      {
        role: "assistant",
        uuid: "assistant-1",
        content: [{ type: "text", text: "synced" }],
      },
    ]);

    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    await (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-codex",
        provider: "codex",
        model: "gpt-5.3-codex",
      },
      ws,
    );
    await Promise.resolve();
    await Promise.resolve();

    const created = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    const sessionId = created.sessionId as string;
    const manager = (bridge as any).sessionManager;
    const session = manager.get(sessionId);
    session.claudeSessionId = "thr_codex_1";
    session.codexSettings = {
      model: "gpt-5.3-codex",
      modelReasoningEffort: "xhigh",
      serviceTier: "fast",
    };
    session.process.readThread.mockResolvedValue({
      id: "thr_codex_1",
      turns: [],
    });

    ws.send.mockClear();
    await (bridge as any).handleClientMessage(
      {
        type: "get_history_delta",
        sessionId,
        sinceSeq: 0,
      },
      ws,
    );

    expect(session.process.readThread).toHaveBeenCalledWith(
      "thr_codex_1",
      true,
    );
    const sends = ws.send.mock.calls.map((c: unknown[]) =>
      JSON.parse(c[0] as string),
    );
    expect(sends.some((m: any) => m.type === "history_delta")).toBe(false);
    expect(sends[0]).toMatchObject({
      type: "history_snapshot",
      sessionId,
      fromSeq: 1,
      toSeq: 2,
      status: "idle",
      reason: "reset",
      messages: [
        {
          seq: 1,
          message: {
            type: "user_input",
            text: "sync this thread",
            userMessageUuid: "codex:user-turn:1",
            timestamp: "2026-05-29T00:00:00.000Z",
          },
        },
        {
          seq: 2,
          message: {
            type: "assistant",
            messageUuid: "assistant-1",
            message: {
              role: "assistant",
              content: [{ type: "text", text: "synced" }],
              model: "gpt-5.3-codex",
            },
          },
        },
      ],
    });
    expect(sends[1]).toMatchObject({
      type: "system",
      subtype: "codex_settings",
      sessionId,
      model: "gpt-5.3-codex",
      modelReasoningEffort: "xhigh",
      serviceTier: "fast",
    });
    expect(session.pastMessages).toHaveLength(2);
    expect(session.history).toEqual([]);
    expect(session.historyEntries).toEqual([]);
    expect(session.historyRevision).toBe(2);
    expect(session.codexCanonicalHistoryRevision).toBe(2);
    expect(session.codexUserTurnUuidByRawId?.get("raw-user-1")).toBe(
      "codex:user-turn:1",
    );

    ws.send.mockClear();
    await (bridge as any).handleClientMessage(
      {
        type: "input",
        sessionId,
        text: "next turn",
      },
      ws,
    );

    const inputSends = ws.send.mock.calls.map((c: unknown[]) =>
      JSON.parse(c[0] as string),
    );
    expect(inputSends[0]).toMatchObject({
      type: "user_input",
      text: "next turn",
      userMessageUuid: "codex:user-turn:2",
      historySeq: 3,
    });

    ws.send.mockClear();
    await (bridge as any).handleClientMessage(
      {
        type: "get_history_delta",
        sessionId,
        sinceSeq: 2,
      },
      ws,
    );

    expect(session.process.readThread).toHaveBeenCalledTimes(1);
    const deltaSends = ws.send.mock.calls.map((c: unknown[]) =>
      JSON.parse(c[0] as string),
    );
    expect(deltaSends[0]).toMatchObject({
      type: "history_delta",
      sessionId,
      fromSeq: 3,
      toSeq: 3,
      messages: [
        {
          seq: 3,
          message: {
            type: "user_input",
            text: "next turn",
            userMessageUuid: "codex:user-turn:2",
            historySeq: 3,
          },
        },
      ],
    });
    expect(deltaSends[1]).toMatchObject({
      type: "system",
      subtype: "codex_settings",
      sessionId,
      model: "gpt-5.3-codex",
      modelReasoningEffort: "xhigh",
      serviceTier: "fast",
    });

    bridge.close();
  });

  it("serves codex get_history as legacy history from canonical thread/read", async () => {
    codexThreadToSessionHistoryMock.mockReturnValue([
      {
        role: "user",
        uuid: "codex:user-turn:1",
        timestamp: "2026-05-29T00:00:00.000Z",
        content: [{ type: "text", text: "restore legacy shape" }],
      },
      {
        role: "assistant",
        uuid: "assistant-legacy-1",
        content: [{ type: "text", text: "legacy history restored" }],
      },
    ]);

    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    await (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-codex",
        provider: "codex",
        model: "gpt-5.3-codex",
      },
      ws,
    );
    await Promise.resolve();
    await Promise.resolve();

    const created = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    const sessionId = created.sessionId as string;
    const session = (bridge as any).sessionManager.get(sessionId);
    session.claudeSessionId = "thr_codex_legacy";
    session.codexSettings = {
      model: "gpt-5.3-codex",
      modelReasoningEffort: "xhigh",
      serviceTier: "fast",
    };
    session.process.readThread.mockResolvedValue({
      id: "thr_codex_legacy",
      turns: [],
    });

    ws.send.mockClear();
    await (bridge as any).handleClientMessage(
      {
        type: "get_history",
        sessionId,
      },
      ws,
    );

    expect(session.process.readThread).toHaveBeenCalledWith(
      "thr_codex_legacy",
      true,
    );
    const sends = ws.send.mock.calls.map((c: unknown[]) =>
      JSON.parse(c[0] as string),
    );
    expect(sends.some((m: any) => m.type === "history_snapshot")).toBe(false);
    expect(sends[0]).toMatchObject({
      type: "history",
      sessionId,
      messages: [
        {
          type: "user_input",
          text: "restore legacy shape",
          userMessageUuid: "codex:user-turn:1",
          timestamp: "2026-05-29T00:00:00.000Z",
        },
        {
          type: "assistant",
          messageUuid: "assistant-legacy-1",
          message: {
            role: "assistant",
            content: [{ type: "text", text: "legacy history restored" }],
            model: "gpt-5.3-codex",
          },
        },
      ],
    });
    expect(sends[1]).toMatchObject({
      type: "system",
      subtype: "codex_settings",
      sessionId,
      provider: "codex",
      model: "gpt-5.3-codex",
      modelReasoningEffort: "xhigh",
      serviceTier: "fast",
    });
    expect(sends[2]).toMatchObject({
      type: "status",
      status: "idle",
      sessionId,
    });

    bridge.close();
  });

  it("replays cached Codex goal state with history responses", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    await (bridge as any).handleClientMessage(
      {
        type: "client_capabilities",
        supportedServerMessages: ["goal_state"],
      },
      ws,
    );
    await (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-codex",
        provider: "codex",
      },
      ws,
    );
    await Promise.resolve();

    const created = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    const sessionId = created.sessionId as string;
    const session = (bridge as any).sessionManager.get(sessionId);
    session.codexGoal = {
      threadId: "thread-goal",
      objective: "Keep this goal visible",
      status: "active",
      tokenBudget: null,
      tokensUsed: 10,
      timeUsedSeconds: 5,
      createdAt: 1,
      updatedAt: 2,
    };

    const expectGoalReplay = async (
      request: Record<string, unknown>,
      expectedHistoryType: string,
    ) => {
      ws.send.mockClear();
      await (bridge as any).handleClientMessage(request, ws);
      const sends = ws.send.mock.calls.map((c: unknown[]) =>
        JSON.parse(c[0] as string),
      );
      expect(sends.some((m: any) => m.type === expectedHistoryType)).toBe(true);
      const goalState = sends.find((m: any) => m.type === "goal_state");
      expect(goalState).toEqual({
        type: "goal_state",
        sessionId,
        goal: session.codexGoal,
      });
    };

    await expectGoalReplay({ type: "get_history", sessionId }, "history");
    await expectGoalReplay(
      { type: "get_history_delta", sessionId, sinceSeq: 0 },
      "history_delta",
    );

    session.claudeSessionId = "thread-goal";
    session.process.readThread.mockResolvedValue({
      id: "thread-goal",
      turns: [],
    });
    await expectGoalReplay({ type: "get_history", sessionId }, "history");
    session.codexCanonicalHistoryRevision = undefined;
    session.codexHistoryResetRevision = undefined;
    await expectGoalReplay(
      { type: "get_history_delta", sessionId, sinceSeq: 0 },
      "history_snapshot",
    );

    bridge.close();
  });

  it("reads codex history from the process that owns the target session", async () => {
    codexThreadToSessionHistoryMock.mockReturnValue([]);

    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    await (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-codex",
        provider: "codex",
      },
      ws,
    );
    await Promise.resolve();
    await Promise.resolve();

    const firstCreated = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    const firstSession = (bridge as any).sessionManager.get(
      firstCreated.sessionId,
    );
    firstSession.claudeSessionId = "thr_codex_first";
    firstSession.process.readThread.mockRejectedValue(
      new Error("thread not loaded: thr_codex_second"),
    );

    ws.send.mockClear();
    await (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-codex",
        provider: "codex",
      },
      ws,
    );
    await Promise.resolve();
    await Promise.resolve();

    const secondCreated = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    const secondSessionId = secondCreated.sessionId as string;
    const secondSession = (bridge as any).sessionManager.get(secondSessionId);
    secondSession.claudeSessionId = "thr_codex_second";
    secondSession.process.readThread.mockResolvedValue({
      id: "thr_codex_second",
      turns: [],
    });

    ws.send.mockClear();
    await (bridge as any).handleClientMessage(
      {
        type: "get_history",
        sessionId: secondSessionId,
      },
      ws,
    );

    expect(firstSession.process.readThread).not.toHaveBeenCalled();
    expect(secondSession.process.readThread).toHaveBeenCalledWith(
      "thr_codex_second",
      true,
    );
    const sends = ws.send.mock.calls.map((c: unknown[]) =>
      JSON.parse(c[0] as string),
    );
    expect(sends.some((m: any) => m.type === "error")).toBe(false);
    expect(sends[0]).toMatchObject({
      type: "history",
      sessionId: secondSessionId,
      messages: [],
    });

    bridge.close();
  });

  it("reads the full output of a Codex transcript page and rejects shifted rows", async () => {
    codexThreadToSessionHistoryMock.mockImplementation((thread: any) => thread.rows);
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
    await (bridge as any).handleClientMessage(
      { type: "start", projectPath: "/tmp/project-codex", provider: "codex" },
      ws,
    );
    await Promise.resolve();
    await Promise.resolve();
    const created = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    const session = (bridge as any).sessionManager.get(created.sessionId);
    session.claudeSessionId = "thr_transcript";
    session.codexInitialHistoryPending = false;
    const rows = (output: string, change?: "append" | "shift") => [
      ...(change === "shift" ? [{ role: "assistant", uuid: "x", content: [] }] : []),
      { role: "user", uuid: "codex:user-turn:1", content: [{ type: "text", text: "run" }] },
      {
        role: "assistant",
        uuid: "cmd1",
        content: [{ type: "tool_use", id: "cmd1", name: "Bash", input: { command: "ls" } }],
      },
      { role: "tool_result", toolUseId: "cmd1", toolName: "Bash", content: output },
      { role: "compaction", content: [], compaction: {} },
      ...(change === "append" ? [{ role: "assistant", content: [{ type: "text", text: "new" }] }] : []),
    ];
    let change: "append" | "shift" | undefined;
    session.process.readThread.mockImplementation(
      async (_id: string, _turns: boolean, options?: { fullItemIds?: Set<string> }) => ({
        rows: options?.fullItemIds?.has("cmd1")
          ? rows("full output", change)
          : rows("short"),
      }),
    );
    const read = async (requestId: string) => {
      ws.send.mockClear();
      await (bridge as any).handleClientMessage(
        {
          type: "get_session_transcript",
          sessionId: created.sessionId,
          requestId,
          untilLatestCompaction: true,
        },
        ws,
      );
      return ws.send.mock.calls.map((c: unknown[]) => JSON.parse(c[0] as string));
    };

    const page = (await read("t1")).find((m: any) => m.type === "session_transcript");
    expect(page).toMatchObject({ startIndex: 0, endIndex: 4, total: 4 });
    expect(page.messages[2]).toMatchObject({ toolUseId: "cmd1", content: "full output" });
    expect(session.process.readThread).toHaveBeenLastCalledWith(
      "thr_transcript",
      true,
      { fullItemIds: new Set(["cmd1"]) },
    );

    change = "append";
    const appended = (await read("t2")).find((m: any) => m.type === "session_transcript");
    expect(appended).toMatchObject({ startIndex: 0, endIndex: 4, total: 4 });
    expect(appended.messages[2]).toMatchObject({ content: "full output" });

    change = "shift";
    expect(await read("t3")).toContainEqual(expect.objectContaining({
      type: "error",
      errorCode: "session_transcript_failed",
      requestId: "t3",
    }));
    bridge.close();
  });

  it("reads the sub-agents of a Codex session, and no other thread", async () => {
    codexThreadToSessionHistoryMock.mockImplementation((thread: any) => thread.rows);
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
    await (bridge as any).handleClientMessage(
      { type: "start", projectPath: "/tmp/project-codex", provider: "codex" },
      ws,
    );
    await Promise.resolve();
    await Promise.resolve();
    const { sessionId } = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    const session = (bridge as any).sessionManager.get(sessionId);
    session.claudeSessionId = "thr_main";
    const parents: Record<string, object> = {
      child: { parentThreadId: "thr_main" },
      grandchild: { source: { subAgent: { thread_spawn: { parent_thread_id: "child" } } } },
      stranger: { parentThreadId: "thr_other" },
      thr_other: { parentThreadId: null, source: "cli" },
      loop: { parentThreadId: "loop" },
    };
    session.process.readThread.mockImplementation(async (id: string) => ({
      ...parents[id],
      rows: [{ role: "assistant", uuid: id, content: [{ type: "text", text: `I am ${id}` }] }],
    }));
    const read = async (ref: object) => {
      ws.send.mockClear();
      await (bridge as any).handleClientMessage(
        { type: "get_subagent_transcript", sessionId, requestId: "r1", ...ref },
        ws,
      );
      return ws.send.mock.calls.map((c: unknown[]) => JSON.parse(c[0] as string)).at(-1);
    };

    for (const agentId of ["child", "grandchild"]) {
      expect(await read({ agentId })).toMatchObject({
        type: "session_transcript", requestId: "r1", provider: "codex", total: 1,
        messages: [{ uuid: agentId }],
      });
    }
    for (const ref of [{ agentId: "stranger" }, { agentId: "loop" }, { agentId: "thr_main" }, { toolUseId: "t1" }]) {
      expect(await read(ref)).toMatchObject({
        type: "error", errorCode: "subagent_not_found", requestId: "r1", sessionId,
      });
    }

    // After its process has ended, one other process does all the reading.
    const { readThread } = session.process;
    const standalone = { readThread: vi.fn(readThread.getMockImplementation()), stop: vi.fn() };
    vi.spyOn(bridge as any, "getActiveCodexProcess").mockReturnValue(undefined);
    const create = vi.spyOn(bridge as any, "createStandaloneCodexProcess").mockResolvedValue(standalone);
    Object.defineProperty(session.process, "isRunning", { value: false, configurable: true });
    readThread.mockClear();
    expect(await read({ agentId: "grandchild" })).toMatchObject({
      type: "session_transcript", messages: [{ uuid: "grandchild" }],
    });
    expect(await read({ agentId: "stranger" })).toMatchObject({ errorCode: "subagent_not_found" });
    expect(readThread).not.toHaveBeenCalled();
    expect(create).toHaveBeenCalledTimes(2);
    expect(standalone.stop).toHaveBeenCalledTimes(2);
    bridge.close();
  });

  it("serves empty codex history for unmaterialized threads", async () => {
    codexThreadToSessionHistoryMock.mockReturnValue([]);

    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    await (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-codex",
        provider: "codex",
        model: "gpt-5.3-codex",
      },
      ws,
    );
    await Promise.resolve();
    await Promise.resolve();

    const created = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    const sessionId = created.sessionId as string;
    const manager = (bridge as any).sessionManager;
    const session = manager.get(sessionId);
    session.claudeSessionId = "thr_codex_empty";
    session.process.readThread.mockRejectedValue(
      new Error(
        "thread thr_codex_empty is not materialized yet; includeTurns is unavailable before first user message",
      ),
    );

    ws.send.mockClear();
    await (bridge as any).handleClientMessage(
      {
        type: "get_history_delta",
        sessionId,
        sinceSeq: 0,
      },
      ws,
    );

    expect(getCodexSessionHistoryMock).not.toHaveBeenCalled();
    const sends = ws.send.mock.calls.map((c: unknown[]) =>
      JSON.parse(c[0] as string),
    );
    expect(sends.some((m: any) => m.type === "error")).toBe(false);
    expect(sends[0]).toMatchObject({
      type: "history_snapshot",
      sessionId,
      messages: [],
      reason: "reset",
    });
    expect(sends[0].fromSeq).toBe(sends[0].toSeq + 1);
    expect(sends[0].toSeq).toBeGreaterThan(0);
    expect(session.pastMessages).toEqual([]);
    expect(session.history).toEqual([]);
    expect(session.historyRevision).toBe(sends[0].toSeq);
    expect(session.codexCanonicalHistoryRevision).toBe(0);

    const baselineRevision = session.historyRevision;
    manager.appendHistory(sessionId, {
      type: "user_input",
      text: "first materialized input",
      userMessageUuid: "codex:user-turn:1",
    });
    expect(session.historyRevision).toBe(baselineRevision + 1);

    bridge.close();
  });

  it("preserves codex live history when a canonical delta reset is needed", async () => {
    codexThreadToSessionHistoryMock.mockReturnValue([
      {
        role: "user",
        uuid: "codex:user-turn:1",
        timestamp: "2026-05-29T00:00:00.000Z",
        content: [{ type: "text", text: "restore this thread" }],
      },
    ]);

    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    await (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-codex",
        provider: "codex",
        model: "gpt-5.3-codex",
      },
      ws,
    );
    await Promise.resolve();
    await Promise.resolve();

    const created = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    const sessionId = created.sessionId as string;
    const manager = (bridge as any).sessionManager;
    const session = manager.get(sessionId);
    session.claudeSessionId = "thr_codex_live";
    session.codexSettings = { model: "gpt-5.3-codex" };
    session.process.readThread.mockResolvedValue({
      id: "thr_codex_live",
      turns: [],
    });
    manager.appendHistory(sessionId, {
      type: "assistant",
      message: {
        id: "live-assistant-1",
        role: "assistant",
        content: [{ type: "text", text: "live answer still streaming" }],
        model: "gpt-5.3-codex",
      },
      messageUuid: "live-assistant-1",
    });

    ws.send.mockClear();
    await (bridge as any).handleClientMessage(
      {
        type: "get_history_delta",
        sessionId,
        sinceSeq: 0,
      },
      ws,
    );

    const sends = ws.send.mock.calls.map((c: unknown[]) =>
      JSON.parse(c[0] as string),
    );
    expect(sends[0]).toMatchObject({
      type: "history_snapshot",
      sessionId,
      reason: "reset",
      messages: [
        {
          message: {
            type: "user_input",
            text: "restore this thread",
            userMessageUuid: "codex:user-turn:1",
          },
        },
        {
          message: {
            type: "assistant",
            messageUuid: "live-assistant-1",
            message: {
              id: "live-assistant-1",
              role: "assistant",
              content: [{ type: "text", text: "live answer still streaming" }],
              model: "gpt-5.3-codex",
            },
          },
        },
      ],
    });
    expect(sends[0].fromSeq).toBe(sends[0].messages[0].seq);
    expect(sends[0].toSeq).toBe(sends[0].messages[1].seq);
    expect(sends[0].fromSeq).toBeGreaterThan(1);
    expect(session.codexCanonicalHistoryRevision).toBe(
      sends[0].messages[0].seq,
    );
    expect(session.historyEntries).toMatchObject([
      {
        seq: sends[0].messages[1].seq,
        message: {
          type: "assistant",
          messageUuid: "live-assistant-1",
        },
      },
    ]);
    expect(session.historyRevision).toBe(sends[0].toSeq);

    bridge.close();
  });

  it("keeps omitted live tool logs before the final reply across canonical refreshes", async () => {
    codexThreadToSessionHistoryMock.mockReturnValue([
      {
        role: "user",
        uuid: "codex:user-turn:1",
        content: [{ type: "text", text: "delegate this task" }],
      },
      {
        role: "assistant",
        uuid: "commentary-1",
        content: [{ type: "text", text: "I will delegate this task." }],
      },
      {
        role: "assistant",
        uuid: "final-1",
        content: [{ type: "text", text: "The task is complete." }],
      },
    ]);

    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    await (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-codex",
        provider: "codex",
        model: "gpt-5.3-codex",
      },
      ws,
    );
    await Promise.resolve();
    await Promise.resolve();

    const created = ws.send.mock.calls
      .map((call: unknown[]) => JSON.parse(call[0] as string))
      .find(
        (message: any) =>
          message.type === "system" && message.subtype === "session_created",
      );
    const sessionId = created.sessionId as string;
    const manager = (bridge as any).sessionManager;
    const session = manager.get(sessionId);
    session.claudeSessionId = "thr_codex_subagent_order";
    session.codexSettings = { model: "gpt-5.3-codex" };
    session.status = "running";
    session.process.readThread.mockResolvedValue({
      id: "thr_codex_subagent_order",
      turns: [],
    });

    manager.appendHistory(sessionId, {
      type: "user_input",
      text: "delegate this task",
      userMessageUuid: "codex:user-turn:1",
    });
    manager.appendHistory(sessionId, {
      type: "assistant",
      messageUuid: "commentary-1",
      message: {
        id: "commentary-1",
        role: "assistant",
        content: [{ type: "text", text: "I will delegate this task." }],
        model: "gpt-5.3-codex",
      },
    });
    for (let index = 0; index < 101; index++) {
      manager.appendHistory(sessionId, {
        type: "tool_result",
        toolUseId: `background-${index}`,
        toolName: "SubAgent",
        content: `background result ${index}`,
      });
    }
    manager.appendHistory(sessionId, {
      type: "assistant",
      message: {
        id: "subagent-1",
        role: "assistant",
        content: [
          {
            type: "tool_use",
            id: "subagent-1",
            name: "SubAgent",
            input: { tool: "wait" },
          },
        ],
        model: "gpt-5.3-codex",
      },
    });
    manager.appendHistory(sessionId, {
      type: "tool_result",
      toolUseId: "subagent-1",
      toolName: "SubAgent",
      content: "status: completed",
    });
    manager.appendHistory(sessionId, {
      type: "assistant",
      messageUuid: "live-final-1",
      message: {
        id: "live-final-1",
        role: "assistant",
        content: [{ type: "text", text: "The task is complete." }],
        model: "gpt-5.3-codex",
      },
    });
    expect(
      session.history.some((message: any) => message.type === "user_input"),
    ).toBe(false);

    const readHistoryOrder = async (): Promise<string[]> => {
      ws.send.mockClear();
      await (bridge as any).handleClientMessage(
        { type: "get_history", sessionId },
        ws,
      );
      const sentMessages = ws.send.mock.calls
        .map((call: unknown[]) => JSON.parse(call[0] as string));
      const history = sentMessages.find(
        (message: any) => message.type === "history",
      );
      expect(history, JSON.stringify(sentMessages)).toBeDefined();
      return history.messages.map((message: any) => {
        if (message.type === "user_input") return "user";
        if (message.type === "tool_result") {
          return message.toolUseId === "subagent-1"
            ? "subagent-result"
            : "background-result";
        }
        const content = message.message.content[0];
        if (content.type === "tool_use") return "subagent-use";
        return content.text;
      });
    };

    const assertOrder = (order: string[]): void => {
      expect(order.slice(0, 2)).toEqual([
        "user",
        "I will delegate this task.",
      ]);
      expect(order.slice(-3)).toEqual([
        "subagent-use",
        "subagent-result",
        "The task is complete.",
      ]);
      expect(
        order.filter((item) => item === "The task is complete."),
      ).toHaveLength(1);
    };

    const firstOrder = await readHistoryOrder();
    assertOrder(firstOrder);
    const firstRevision = session.historyRevision;
    expect(session.codexCanonicalHistoryRevision).toBe(firstRevision);
    expect(firstRevision).toBeGreaterThan(firstOrder.length);
    expect(session.codexOrderedHistoryEntries).toHaveLength(100);

    const secondOrder = await readHistoryOrder();
    assertOrder(secondOrder);
    const secondRevision = session.historyRevision;
    expect(secondRevision).toBeGreaterThan(firstRevision);
    expect(session.codexOrderedHistoryEntries).toHaveLength(100);

    ws.send.mockClear();
    await (bridge as any).handleClientMessage(
      { type: "get_history_delta", sessionId, sinceSeq: firstRevision },
      ws,
    );
    expect(
      ws.send.mock.calls
        .map((call: unknown[]) => JSON.parse(call[0] as string))
        .find((message: any) => message.type === "history_snapshot"),
    ).toMatchObject({ reason: "reset" });

    const resetRevision = session.historyRevision;
    expect(resetRevision).toBeGreaterThan(secondRevision);
    manager.appendHistory(sessionId, {
      type: "tool_result",
      toolUseId: "after-refresh",
      toolName: "SubAgent",
      content: "new result",
    });
    ws.send.mockClear();
    await (bridge as any).handleClientMessage(
      { type: "get_history_delta", sessionId, sinceSeq: resetRevision },
      ws,
    );
    expect(
      ws.send.mock.calls
        .map((call: unknown[]) => JSON.parse(call[0] as string))
        .find((message: any) => message.type === "history_delta"),
    ).toMatchObject({
      fromSeq: resetRevision + 1,
      toSeq: resetRevision + 1,
      messages: [
        {
          seq: resetRevision + 1,
          message: { type: "tool_result", toolUseId: "after-refresh" },
        },
      ],
    });

    bridge.close();
  });

  it("keeps codex live assistant with same text as canonical assistant when ids differ", async () => {
    codexThreadToSessionHistoryMock.mockReturnValue([
      {
        role: "assistant",
        uuid: "canonical-ok",
        content: [{ type: "text", text: "OK" }],
      },
    ]);

    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    await (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-codex",
        provider: "codex",
        model: "gpt-5.3-codex",
      },
      ws,
    );
    await Promise.resolve();
    await Promise.resolve();

    const created = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    const sessionId = created.sessionId as string;
    const manager = (bridge as any).sessionManager;
    const session = manager.get(sessionId);
    session.claudeSessionId = "thr_codex_same_text";
    session.codexSettings = { model: "gpt-5.3-codex" };
    session.process.readThread.mockResolvedValue({
      id: "thr_codex_same_text",
      turns: [],
    });
    manager.appendHistory(sessionId, {
      type: "assistant",
      message: {
        id: "live-ok",
        role: "assistant",
        content: [{ type: "text", text: "OK" }],
        model: "gpt-5.3-codex",
      },
    });

    ws.send.mockClear();
    await (bridge as any).handleClientMessage(
      {
        type: "get_history_delta",
        sessionId,
        sinceSeq: 0,
      },
      ws,
    );

    const sends = ws.send.mock.calls.map((c: unknown[]) =>
      JSON.parse(c[0] as string),
    );
    expect(sends[0]).toMatchObject({
      type: "history_snapshot",
      sessionId,
      messages: [
        {
          message: {
            type: "assistant",
            messageUuid: "canonical-ok",
            message: {
              id: "canonical-ok",
              role: "assistant",
              content: [{ type: "text", text: "OK" }],
              model: "gpt-5.3-codex",
            },
          },
        },
        {
          message: {
            type: "assistant",
            message: {
              id: "live-ok",
              role: "assistant",
              content: [{ type: "text", text: "OK" }],
              model: "gpt-5.3-codex",
            },
          },
        },
      ],
    });
    expect(sends[0].fromSeq).toBe(sends[0].messages[0].seq);
    expect(sends[0].toSeq).toBe(sends[0].messages[1].seq);
    expect(sends[0].fromSeq).toBeGreaterThan(1);
    expect(session.historyEntries).toMatchObject([
      {
        seq: sends[0].messages[1].seq,
        message: {
          type: "assistant",
          message: {
            id: "live-ok",
          },
        },
      },
    ]);

    bridge.close();
  });

  it("deduplicates a live assistant from the same canonical user turn", async () => {
    codexThreadToSessionHistoryMock.mockReturnValue([
      {
        role: "user",
        uuid: "codex:user-turn:1",
        content: [{ type: "text", text: "Reply with OK" }],
      },
      {
        role: "assistant",
        uuid: "canonical-first",
        content: [{ type: "text", text: "FIRST" }],
      },
      {
        role: "user",
        uuid: "codex:user-turn:2",
        content: [{ type: "text", text: "Reply with SECOND" }],
      },
      {
        role: "assistant",
        uuid: "canonical-second",
        content: [{ type: "text", text: "SECOND" }],
      },
    ]);

    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    await (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-codex",
        provider: "codex",
        model: "gpt-5.3-codex",
      },
      ws,
    );
    await Promise.resolve();
    await Promise.resolve();

    const created = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    const sessionId = created.sessionId as string;
    const manager = (bridge as any).sessionManager;
    const session = manager.get(sessionId);
    session.claudeSessionId = "thr_codex_same_turn";
    session.codexSettings = { model: "gpt-5.3-codex" };
    session.process.readThread.mockResolvedValue({
      id: "thr_codex_same_turn",
      turns: [],
    });
    manager.appendHistory(sessionId, {
      type: "user_input",
      text: "Reply with OK",
      userMessageUuid: "codex:user-turn:1",
    });
    manager.appendHistory(sessionId, {
      type: "assistant",
      message: {
        id: "live-first",
        role: "assistant",
        content: [{ type: "text", text: "FIRST" }],
        model: "gpt-5.3-codex",
      },
    });
    manager.appendHistory(sessionId, {
      type: "user_input",
      text: "Reply with SECOND",
      userMessageUuid: "codex:user-turn:2",
    });
    manager.appendHistory(sessionId, {
      type: "assistant",
      messageUuid: "canonical-second",
      message: {
        id: "canonical-second",
        role: "assistant",
        content: [{ type: "text", text: "SECOND" }],
        model: "gpt-5.3-codex",
      },
    });
    manager.appendHistory(sessionId, {
      type: "assistant",
      message: {
        id: "live-second-extra",
        role: "assistant",
        content: [{ type: "text", text: "SECOND" }],
        model: "gpt-5.3-codex",
      },
    });

    ws.send.mockClear();
    await (bridge as any).handleClientMessage(
      {
        type: "get_history_delta",
        sessionId,
        sinceSeq: 0,
      },
      ws,
    );

    const snapshot = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((message: any) => message.type === "history_snapshot");
    expect(snapshot.messages).toHaveLength(5);
    expect(snapshot.messages.map((entry: any) => entry.message.type)).toEqual([
      "user_input",
      "assistant",
      "user_input",
      "assistant",
      "assistant",
    ]);
    expect(snapshot.messages[1].message).toMatchObject({
      type: "assistant",
      messageUuid: "canonical-first",
      message: { id: "canonical-first" },
    });
    expect(snapshot.messages[3].message).toMatchObject({
      type: "assistant",
      messageUuid: "canonical-second",
      message: { id: "canonical-second" },
    });
    expect(snapshot.messages[4].message).toMatchObject({
      type: "assistant",
      message: { id: "live-second-extra" },
    });
    expect(session.historyEntries).toMatchObject([
      {
        seq: snapshot.messages[4].seq,
        message: {
          type: "assistant",
          message: { id: "live-second-extra" },
        },
      },
    ]);

    bridge.close();
  });

  it("deduplicates codex live tool use by canonical item id", async () => {
    codexThreadToSessionHistoryMock.mockReturnValue([
      {
        role: "assistant",
        content: [
          {
            type: "tool_use",
            id: "cmd-1",
            name: "Bash",
            input: { command: "npm test" },
          },
        ],
      },
    ]);

    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    await (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-codex",
        provider: "codex",
        model: "gpt-5.3-codex",
      },
      ws,
    );
    await Promise.resolve();
    await Promise.resolve();

    const created = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    const sessionId = created.sessionId as string;
    const manager = (bridge as any).sessionManager;
    const session = manager.get(sessionId);
    session.claudeSessionId = "thr_codex_tool_dedupe";
    session.codexSettings = { model: "gpt-5.3-codex" };
    session.process.readThread.mockResolvedValue({
      id: "thr_codex_tool_dedupe",
      turns: [],
    });
    manager.appendHistory(sessionId, {
      type: "assistant",
      message: {
        id: "cmd-1",
        role: "assistant",
        content: [
          {
            type: "tool_use",
            id: "cmd-1",
            name: "Bash",
            input: { command: "npm test" },
          },
        ],
        model: "gpt-5.3-codex",
      },
    });

    ws.send.mockClear();
    await (bridge as any).handleClientMessage(
      {
        type: "get_history_delta",
        sessionId,
        sinceSeq: 0,
      },
      ws,
    );

    const sends = ws.send.mock.calls.map((c: unknown[]) =>
      JSON.parse(c[0] as string),
    );
    expect(sends[0]).toMatchObject({
      type: "history_snapshot",
      sessionId,
      messages: [
        {
          message: {
            type: "assistant",
            message: {
              id: "cmd-1",
              content: [
                {
                  type: "tool_use",
                  id: "cmd-1",
                  name: "Bash",
                },
              ],
            },
          },
        },
      ],
    });
    expect(sends[0].fromSeq).toBe(sends[0].toSeq);
    expect(sends[0].messages[0].seq).toBe(sends[0].toSeq);
    expect(sends[0].toSeq).toBeGreaterThan(1);
    expect(session.historyEntries).toEqual([]);
    expect(session.historyRevision).toBe(sends[0].toSeq);

    bridge.close();
  });

  it("deduplicates codex live tool result by canonical item id when content differs", async () => {
    codexThreadToSessionHistoryMock.mockReturnValue([
      {
        role: "tool_result",
        toolUseId: "cmd-1",
        toolName: "Bash",
        content: "status: completed\nexitCode: 0\nclean",
      },
    ]);

    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    await (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-codex",
        provider: "codex",
        model: "gpt-5.3-codex",
      },
      ws,
    );
    await Promise.resolve();
    await Promise.resolve();

    const created = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    const sessionId = created.sessionId as string;
    const manager = (bridge as any).sessionManager;
    const session = manager.get(sessionId);
    session.claudeSessionId = "thr_codex_tool_result_dedupe";
    session.codexSettings = { model: "gpt-5.3-codex" };
    session.process.readThread.mockResolvedValue({
      id: "thr_codex_tool_result_dedupe",
      turns: [],
    });
    manager.appendHistory(sessionId, {
      type: "tool_result",
      toolUseId: "cmd-1",
      toolName: "Bash",
      content: "clean",
    });

    ws.send.mockClear();
    await (bridge as any).handleClientMessage(
      {
        type: "get_history_delta",
        sessionId,
        sinceSeq: 0,
      },
      ws,
    );

    const sends = ws.send.mock.calls.map((c: unknown[]) =>
      JSON.parse(c[0] as string),
    );
    expect(sends[0]).toMatchObject({
      type: "history_snapshot",
      sessionId,
      messages: [
        {
          message: {
            type: "tool_result",
            toolUseId: "cmd-1",
            toolName: "Bash",
            content: "status: completed\nexitCode: 0\nclean",
          },
        },
      ],
    });
    expect(sends[0].fromSeq).toBe(sends[0].toSeq);
    expect(sends[0].messages[0].seq).toBe(sends[0].toSeq);
    expect(sends[0].toSeq).toBeGreaterThan(1);
    expect(session.historyEntries).toEqual([]);
    expect(session.historyRevision).toBe(sends[0].toSeq);

    bridge.close();
  });

  it("preserves codex live history appended while canonical read is pending", async () => {
    codexThreadToSessionHistoryMock.mockReturnValue([
      {
        role: "user",
        uuid: "codex:user-turn:1",
        content: [{ type: "text", text: "stored before pending read" }],
      },
    ]);

    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    await (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-codex",
        provider: "codex",
        model: "gpt-5.3-codex",
      },
      ws,
    );
    await Promise.resolve();
    await Promise.resolve();

    const created = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    const sessionId = created.sessionId as string;
    const manager = (bridge as any).sessionManager;
    const session = manager.get(sessionId);
    session.claudeSessionId = "thr_codex_pending";
    session.codexSettings = { model: "gpt-5.3-codex" };

    let resolveRead!: (thread: unknown) => void;
    const pendingRead = new Promise((resolve) => {
      resolveRead = resolve;
    });
    session.process.readThread.mockReturnValue(pendingRead);

    ws.send.mockClear();
    const pendingHistory = (bridge as any).handleClientMessage(
      {
        type: "get_history_delta",
        sessionId,
        sinceSeq: 0,
      },
      ws,
    );
    await Promise.resolve();

    manager.appendHistory(sessionId, {
      type: "assistant",
      message: {
        id: "live-during-read",
        role: "assistant",
        content: [{ type: "text", text: "arrived during read" }],
        model: "gpt-5.3-codex",
      },
      messageUuid: "live-during-read",
    });
    resolveRead({ id: "thr_codex_pending", turns: [] });
    await pendingHistory;

    const sends = ws.send.mock.calls.map((c: unknown[]) =>
      JSON.parse(c[0] as string),
    );
    expect(sends[0]).toMatchObject({
      type: "history_snapshot",
      sessionId,
      messages: [
        {
          message: {
            type: "user_input",
            text: "stored before pending read",
            userMessageUuid: "codex:user-turn:1",
          },
        },
        {
          message: {
            type: "assistant",
            messageUuid: "live-during-read",
            message: {
              id: "live-during-read",
              role: "assistant",
              content: [{ type: "text", text: "arrived during read" }],
              model: "gpt-5.3-codex",
            },
          },
        },
      ],
    });
    expect(sends[0].fromSeq).toBe(sends[0].messages[0].seq);
    expect(sends[0].toSeq).toBe(sends[0].messages[1].seq);
    expect(sends[0].fromSeq).toBeGreaterThan(1);
    expect(session.historyEntries).toMatchObject([
      {
        seq: sends[0].messages[1].seq,
        message: {
          type: "assistant",
          messageUuid: "live-during-read",
        },
      },
    ]);

    bridge.close();
  });

  it("keeps codex canonical tool result images in history snapshots", async () => {
    codexThreadToSessionHistoryMock.mockReturnValue([
      {
        role: "tool_result",
        toolUseId: "ig-1",
        toolName: "ImageGeneration",
        content: "status: completed",
        imageBase64: [{ data: "aGVsbG8=", mimeType: "image/png" }],
      },
    ]);
    const imageStore = {
      extractImagePaths: vi.fn(() => []),
      registerImages: vi.fn(async () => []),
      registerFromBase64: vi.fn(() => ({
        id: "img-canonical",
        url: "/images/img-canonical",
        mimeType: "image/png",
      })),
    };

    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      imageStore: imageStore as any,
    });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    await (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-codex",
        provider: "codex",
      },
      ws,
    );
    await Promise.resolve();
    await Promise.resolve();

    const created = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    const sessionId = created.sessionId as string;
    const session = (bridge as any).sessionManager.get(sessionId);
    session.claudeSessionId = "thr_codex_images";
    session.process.readThread.mockResolvedValue({
      id: "thr_codex_images",
      turns: [],
    });

    ws.send.mockClear();
    await (bridge as any).handleClientMessage(
      {
        type: "get_history_delta",
        sessionId,
        sinceSeq: 0,
      },
      ws,
    );

    expect(imageStore.registerFromBase64).toHaveBeenCalledWith(
      "aGVsbG8=",
      "image/png",
    );
    const sends = ws.send.mock.calls.map((c: unknown[]) =>
      JSON.parse(c[0] as string),
    );
    expect(sends[0]).toMatchObject({
      type: "history_snapshot",
      messages: [
        {
          message: {
            type: "tool_result",
            toolUseId: "ig-1",
            toolName: "ImageGeneration",
            images: [
              {
                id: "img-canonical",
                url: "/images/img-canonical",
                mimeType: "image/png",
              },
            ],
          },
        },
      ],
    });
    expect(sends[0].messages[0].seq).toBe(sends[0].toSeq);
    expect(sends[0].toSeq).toBeGreaterThan(1);

    bridge.close();
  });

  it("does not look up another provider's history or images using an ACP ID", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer, imageStore: new ImageStore() });
    const session = {
      provider: "test_cli",
      projectPath: "/workspace",
      claudeSessionId: "external-id",
    } as unknown as import("./session.js").SessionInfo;
    try {
      expect(await sessionTranscriptMessages(bridge, session)).toEqual([]);
      expect(await registerPastUserMessageImages(bridge, session, { uuid: "turn" })).toEqual([]);
      expect(getSessionHistoryMock).not.toHaveBeenCalled();
      expect(extractMessageImagesMock).not.toHaveBeenCalled();
    } finally {
      bridge.close();
    }
  });

  it("keeps reference images out of Antigravity generation results when paging history", async () => {
    const imageStore = new ImageStore();
    const output = { id: "result", url: "/images/result", mimeType: "image/png" };
    const register = vi.spyOn(imageStore, "registerImages").mockResolvedValue([output]);
    const bridge = new BridgeWebSocketServer({ server: httpServer, imageStore });
    try {
      const prompt = "status: completed\nrevisedPrompt: Use /workspace/input.png";
      const base = { role: "tool_result", toolName: "ImageGeneration" };
      const { pastMessages } = await bridge.preparePastHistoryMessages(
        { provider: "antigravity", projectPath: "/workspace" } as import("./session.js").SessionInfo,
        [
          { ...base, toolUseId: "a", content: prompt },
          { ...base, toolUseId: "b", content: prompt + "\nsavedPath: /workspace/output.png" },
        ],
      );
      expect(register.mock.calls).toEqual([[["/workspace/output.png"], "/workspace"]]);
      expect(pastMessages[0]).not.toHaveProperty("images");
      expect(pastMessages[1]).toMatchObject({ images: [output] });
    } finally {
      bridge.close();
    }
  });

  it("keeps codex canonical user image refs in history snapshots", async () => {
    codexThreadToSessionHistoryMock.mockReturnValue([
      {
        role: "user",
        uuid: "codex:user-turn:1",
        content: [{ type: "text", text: "look at this" }],
        imageCount: 2,
        imagePaths: ["/tmp/project-codex/local.png"],
        imageBase64: [{ data: "aGVsbG8=", mimeType: "image/png" }],
      },
    ]);
    const imageStore = {
      registerImages: vi.fn(async () => [
        {
          id: "img-local",
          url: "/images/img-local",
          mimeType: "image/png",
        },
      ]),
      registerFromBase64: vi.fn(() => ({
        id: "img-base64",
        url: "/images/img-base64",
        mimeType: "image/png",
      })),
    };

    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      imageStore: imageStore as any,
    });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    await (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-codex",
        provider: "codex",
      },
      ws,
    );
    await Promise.resolve();
    await Promise.resolve();

    const created = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    const sessionId = created.sessionId as string;
    const session = (bridge as any).sessionManager.get(sessionId);
    session.claudeSessionId = "thr_codex_user_images";
    session.process.readThread.mockResolvedValue({
      id: "thr_codex_user_images",
      turns: [],
    });

    ws.send.mockClear();
    await (bridge as any).handleClientMessage(
      {
        type: "get_history_delta",
        sessionId,
        sinceSeq: 0,
      },
      ws,
    );

    expect(imageStore.registerImages).toHaveBeenCalledWith(
      ["/tmp/project-codex/local.png"],
      resolve("/tmp/project-codex"),
    );
    expect(imageStore.registerFromBase64).toHaveBeenCalledWith(
      "aGVsbG8=",
      "image/png",
    );
    expect(extractMessageImagesMock).not.toHaveBeenCalled();
    const sends = ws.send.mock.calls.map((c: unknown[]) =>
      JSON.parse(c[0] as string),
    );
    expect(sends[0]).toMatchObject({
      type: "history_snapshot",
      messages: [
        {
          message: {
            type: "user_input",
            text: "look at this",
            imageCount: 2,
            images: [
              {
                id: "img-local",
                url: "/images/img-local",
                mimeType: "image/png",
              },
              {
                id: "img-base64",
                url: "/images/img-base64",
                mimeType: "image/png",
              },
            ],
          },
        },
      ],
    });
    expect(sends[0].messages[0].seq).toBe(sends[0].toSeq);
    expect(sends[0].toSeq).toBeGreaterThan(1);

    bridge.close();
  });

  it("reports codex canonical history read failures without JSONL fallback", async () => {
    codexThreadToSessionHistoryMock.mockReturnValue([]);

    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    await (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-codex",
        provider: "codex",
      },
      ws,
    );
    await Promise.resolve();
    await Promise.resolve();

    const created = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    const sessionId = created.sessionId as string;
    const session = (bridge as any).sessionManager.get(sessionId);
    session.claudeSessionId = "thr_codex_error";
    session.process.readThread.mockRejectedValue(new Error("rpc unavailable"));

    ws.send.mockClear();
    await (bridge as any).handleClientMessage(
      {
        type: "get_history",
        sessionId,
      },
      ws,
    );

    const sends = ws.send.mock.calls.map((c: unknown[]) =>
      JSON.parse(c[0] as string),
    );
    expect(getCodexSessionHistoryMock).not.toHaveBeenCalled();
    expect(sends).toEqual([
      {
        type: "error",
        sessionId,
        message:
          "Failed to read Codex thread history: rpc unavailable",
      },
    ]);

    bridge.close();
  });

  it("keeps restored image generation results in past history order", async () => {
    getSessionHistoryMock.mockResolvedValue([
      {
        role: "user",
        content: [{ type: "text", text: "$imagegen make a hero" }],
      },
      {
        role: "tool_result",
        toolUseId: "ig-1",
        toolName: "ImageGeneration",
        content: "status: completed\nsavedPath: /tmp/generated.png",
        imagePaths: ["/tmp/generated.png"],
      },
    ]);
    const imageStore = {
      extractImagePaths: vi.fn(() => []),
      registerImages: vi.fn(async () => [
        { id: "img-1", url: "/images/img-1", mimeType: "image/png" },
      ]),
    };

    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      imageStore: imageStore as any,
    });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    await (bridge as any).handleClientMessage(
      {
        type: "resume_session",
        sessionId: "claude-session-1",
        projectPath: "/tmp/project-a",
        provider: "claude",
      },
      ws,
    );

    await Promise.resolve();
    await Promise.resolve();
    const resumeSends = ws.send.mock.calls.map((c: unknown[]) =>
      JSON.parse(c[0] as string),
    );
    const created = resumeSends.find(
      (m: any) => m.type === "system" && m.subtype === "session_created",
    );
    const newSessionId = created.sessionId as string;

    ws.send.mockClear();
    await (bridge as any).handleClientMessage(
      { type: "get_history", sessionId: newSessionId },
      ws,
    );

    const historySends = ws.send.mock.calls.map((c: unknown[]) =>
      JSON.parse(c[0] as string),
    );
    expect(historySends[0]).toMatchObject({
      type: "past_history",
      messages: [
        { role: "user" },
        {
          role: "tool_result",
          toolUseId: "ig-1",
          toolName: "ImageGeneration",
          images: [{ id: "img-1", url: "/images/img-1", mimeType: "image/png" }],
        },
      ],
    });
    expect(historySends[1]).toMatchObject({ type: "history", messages: [] });

    bridge.close();
  });

  it("restores user message images into past history", async () => {
    getSessionHistoryMock.mockResolvedValue([
      {
        role: "user",
        uuid: "user-msg-1",
        content: [{ type: "text", text: "What is in this image?" }],
        imageCount: 1,
      },
    ]);
    extractMessageImagesMock.mockResolvedValue([
      { base64: "aGVsbG8=", mimeType: "image/png" },
    ]);
    const imageStore = {
      registerFromBase64: vi.fn(() => ({
        id: "img-user",
        url: "/images/img-user",
        mimeType: "image/png",
      })),
    };

    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      imageStore: imageStore as any,
    });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    await (bridge as any).handleClientMessage(
      {
        type: "resume_session",
        sessionId: "claude-session-1",
        projectPath: "/tmp/project-a",
        provider: "claude",
      },
      ws,
    );

    await Promise.resolve();
    await Promise.resolve();
    const resumeSends = ws.send.mock.calls.map((c: unknown[]) =>
      JSON.parse(c[0] as string),
    );
    const created = resumeSends.find(
      (m: any) => m.type === "system" && m.subtype === "session_created",
    );
    const newSessionId = created.sessionId as string;

    ws.send.mockClear();
    await (bridge as any).handleClientMessage(
      { type: "get_history", sessionId: newSessionId },
      ws,
    );

    const historySends = ws.send.mock.calls.map((c: unknown[]) =>
      JSON.parse(c[0] as string),
    );
    expect(extractMessageImagesMock).toHaveBeenCalledWith(
      "claude-session-1",
      "user-msg-1",
    );
    expect(historySends[0]).toMatchObject({
      type: "past_history",
      messages: [
        {
          role: "user",
          uuid: "user-msg-1",
          imageCount: 1,
          images: [
            { id: "img-user", url: "/images/img-user", mimeType: "image/png" },
          ],
        },
      ],
    });

    bridge.close();
  });

  it("registers restored image generation base64 results through regular history", async () => {
    getSessionHistoryMock.mockResolvedValue([
      {
        role: "tool_result",
        toolUseId: "ig-2",
        toolName: "ImageGeneration",
        content: "status: completed",
        imageBase64: [{ data: "aGVsbG8=", mimeType: "image/png" }],
      },
    ]);
    const imageStore = {
      extractImagePaths: vi.fn(() => []),
      registerImages: vi.fn(async () => []),
      registerFromBase64: vi.fn(() => ({
        id: "img-base64",
        url: "/images/img-base64",
        mimeType: "image/png",
      })),
    };

    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      imageStore: imageStore as any,
    });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    await (bridge as any).handleClientMessage(
      {
        type: "resume_session",
        sessionId: "claude-session-1",
        projectPath: "/tmp/project-a",
        provider: "claude",
      },
      ws,
    );

    await Promise.resolve();
    await Promise.resolve();
    const resumeSends = ws.send.mock.calls.map((c: unknown[]) =>
      JSON.parse(c[0] as string),
    );
    const created = resumeSends.find(
      (m: any) => m.type === "system" && m.subtype === "session_created",
    );
    const newSessionId = created.sessionId as string;

    ws.send.mockClear();
    await (bridge as any).handleClientMessage(
      { type: "get_history", sessionId: newSessionId },
      ws,
    );

    const historySends = ws.send.mock.calls.map((c: unknown[]) =>
      JSON.parse(c[0] as string),
    );
    expect(imageStore.registerFromBase64).toHaveBeenCalledWith(
      "aGVsbG8=",
      "image/png",
    );
    expect(historySends[0]).toMatchObject({
      type: "past_history",
      messages: [
        {
          role: "tool_result",
          toolUseId: "ig-2",
          toolName: "ImageGeneration",
          images: [
            {
              id: "img-base64",
              url: "/images/img-base64",
              mimeType: "image/png",
            },
          ],
        },
      ],
    });
    expect(historySends[1]).toMatchObject({ type: "history", messages: [] });

    bridge.close();
  });

  it("allows Windows subdirectories under BRIDGE_ALLOWED_DIRS", async () => {
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      allowedDirs: ["D:\\Users\\alice"],
      platform: "win32",
    });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    await (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "D:\\Users\\alice\\src\\ccpocket",
        provider: "claude",
      },
      ws,
    );

    await Promise.resolve();

    const sends = ws.send.mock.calls.map((c: unknown[]) => JSON.parse(c[0] as string));
    const created = sends.find(
      (m: any) => m.type === "system" && m.subtype === "session_created",
    );
    expect(created).toBeDefined();
    expect(created.projectPath).toBe("D:\\Users\\alice\\src\\ccpocket");

    bridge.close();
  });

  it("echoes a new project's automatic initial prompt to its Claude client", async () => {
    const projectPath = mkdtempSync(resolve(tmpdir(), "ccpocket-initial-prompt-"));
    const bridge = new BridgeWebSocketServer({ server: httpServer, allowedDirs: [projectPath] });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
    try {
      await (bridge as any).handleClientMessage({ type: "start", projectPath, provider: "claude", initialPrompt: "Build a Flutter app", requestId: "new-app" }, ws);
      await expect.poll(() => ws.send.mock.calls.map((c: unknown[]) => JSON.parse(c[0] as string)).find((m: any) => m.type === "user_input" && m.text === "Build a Flutter app")).toBeDefined();
    } finally { bridge.close(); rmSync(projectPath, { recursive: true, force: true }); }
  });

  it("counts a new session until its initial prompt is sent", async () => {
    let found!: (names: Map<string, string>) => void;
    loadCodexSessionNamesMock.mockImplementationOnce(
      () => new Promise((resolve) => { found = resolve; }),
    );
    const projectPath = mkdtempSync(resolve(tmpdir(), "ccpocket-initial-count-"));
    const bridge = new BridgeWebSocketServer({ server: httpServer, allowedDirs: [projectPath] });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
    const handle = vi.spyOn(bridge, "handleClientMessage");
    try {
      await bridge.handleClientMessage({ type: "start", projectPath, provider: "codex", sessionId: "thread-1", initialPrompt: "Build a Flutter app" }, ws);
      // The start has returned, but the saved name is still being read.
      expect(bridge.countWork().requests).toBe(1);
      found(new Map());
      await expect.poll(() => bridge.countWork().requests).toBe(0);
      expect(handle.mock.lastCall![0]).toMatchObject({ type: "input", text: "Build a Flutter app" });
    } finally { bridge.close(); rmSync(projectPath, { recursive: true, force: true }); }
  });

  it("converts dollar skills in a Claude initial prompt once skills arrive", async () => {
    const projectPath = mkdtempSync(resolve(tmpdir(), "ccpocket-initial-skill-"));
    const bridge = new BridgeWebSocketServer({ server: httpServer, allowedDirs: [projectPath] });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
    // The first lookups happen before the provider has reported its skills.
    vi.spyOn((bridge as any).sessionManager, "getCachedCommands")
      .mockReturnValueOnce(undefined)
      .mockReturnValueOnce(undefined)
      .mockReturnValueOnce(undefined)
      .mockReturnValue({ slashCommands: ["review-pr", "compact"], skills: ["review-pr"], apps: [], plugins: [] });
    try {
      await (bridge as any).handleClientMessage({ type: "start", projectPath, provider: "claude", initialPrompt: "$review-pr 42 costs $5 $compact", requestId: "skill" }, ws);
      await expect.poll(() => ws.send.mock.calls.map((c: unknown[]) => JSON.parse(c[0] as string)).find((m: any) => m.type === "user_input")?.text).toBe("/review-pr 42 costs $5 $compact");
    } finally { bridge.close(); rmSync(projectPath, { recursive: true, force: true }); }
  });

  it("bootstraps a project and returns correlated unborn diffs without restarting a session", async () => {
    const parentPath = mkdtempSync(resolve(tmpdir(), "ccpocket-new-project-"));
    const bridge = new BridgeWebSocketServer({ server: httpServer, allowedDirs: [parentPath] });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
    try {
      await (bridge as any).handleClientMessage({ type: "bootstrap_project", parentPath, name: "app", initializeGit: true, requestId: "create-1" }, ws);
      const setup = ws.send.mock.calls.map((c: unknown[]) => JSON.parse(c[0] as string)).find((m: any) => m.type === "project_setup_result");
      expect(setup).toMatchObject({ requestId: "create-1", projectPath: resolve(parentPath, "app") });
      expect(setup.error).toBeUndefined();
      writeFileSync(resolve(setup.projectPath, "new.txt"), "new file\n");
      for (const staged of [false, true, undefined]) {
        ws.send.mockClear();
        const pendingDiff = (bridge as any).handleClientMessage({ type: "get_diff", projectPath: setup.projectPath, staged, requestId: "diff-new" }, ws);
        expect(bridge.countWork().requests).toBe(1);
        await pendingDiff;
        await expect.poll(() => ws.send.mock.calls.map((c: unknown[]) => JSON.parse(c[0] as string)).find((m: any) => m.type === "diff_result")).toBeDefined();
        const result = ws.send.mock.calls.map((c: unknown[]) => JSON.parse(c[0] as string)).find((m: any) => m.type === "diff_result");
        expect(bridge.countWork().requests).toBe(0);
        expect(result).toMatchObject({ requestId: "diff-new", hasCommits: false });
        expect(result.error).toBeUndefined();
        if (staged !== true) expect(result.diff).toContain("new file");
      }
    } finally { bridge.close(); rmSync(parentPath, { recursive: true, force: true }); }
  });

  it("reports an error instead of throwing when the diff cwd no longer exists", async () => {
    const parentPath = mkdtempSync(resolve(tmpdir(), "ccpocket-diff-missing-"));
    const missingPath = resolve(parentPath, "deleted-worktree");
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    try {
      const result = await new Promise<{ diff: string; error?: string }>(
        (resolvePromise, reject) => {
          try {
            (bridge as any).collectGitDiff(missingPath, resolvePromise);
          } catch (err) {
            reject(err);
          }
        },
      );
      expect(result.diff).toBe("");
      expect(result.error).toEqual(expect.any(String));
    } finally {
      bridge.close();
      rmSync(parentPath, { recursive: true, force: true });
    }
  });

  it("returns unstaged diff for mixed ASCII and non-ASCII untracked paths", async () => {
    const projectPath = mkdtempSync(resolve(tmpdir(), "ccpocket-diff-"));
    execFileSync("git", ["init"], { cwd: projectPath });
    execFileSync("git", ["config", "user.email", "test@test.com"], {
      cwd: projectPath,
    });
    execFileSync("git", ["config", "user.name", "Test"], { cwd: projectPath });
    writeFileSync(resolve(projectPath, "initial.txt"), "initial\n");
    execFileSync("git", ["add", "initial.txt"], { cwd: projectPath });
    execFileSync("git", ["commit", "-m", "initial"], { cwd: projectPath });
    mkdirSync(resolve(projectPath, "docs"));
    writeFileSync(resolve(projectPath, "docs", "啊.md"), "hello\n");
    writeFileSync(resolve(projectPath, "normal.txt"), "normal\n");

    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      allowedDirs: [projectPath],
    });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    try {
      await (bridge as any).handleClientMessage(
        {
          type: "get_diff",
          projectPath,
          staged: false,
          requestId: "diff-1",
        },
        ws,
      );

      await expect
        .poll(() =>
          ws.send.mock.calls
            .map((c: unknown[]) => JSON.parse(c[0] as string))
            .find((m: any) => m.type === "diff_result"),
        )
        .toBeDefined();

      const diffResult = ws.send.mock.calls
        .map((c: unknown[]) => JSON.parse(c[0] as string))
        .find((m: any) => m.type === "diff_result");
      expect(diffResult.error).toBeUndefined();
      expect(diffResult).toMatchObject({
        projectPath,
        requestId: "diff-1",
        staged: false,
      });
      expect(diffResult.diff).toContain("diff --git a/docs/啊.md b/docs/啊.md");
      expect(diffResult.diff).toContain("diff --git a/normal.txt b/normal.txt");
      expect(diffResult.diff).not.toContain("\\345\\225");
    } finally {
      bridge.close();
      rmSync(projectPath, { recursive: true, force: true });
    }
  });

  it("returns all diff for mixed staged and non-ASCII untracked paths", async () => {
    const projectPath = mkdtempSync(resolve(tmpdir(), "ccpocket-diff-"));
    execFileSync("git", ["init"], { cwd: projectPath });
    execFileSync("git", ["config", "user.email", "test@test.com"], {
      cwd: projectPath,
    });
    execFileSync("git", ["config", "user.name", "Test"], { cwd: projectPath });
    writeFileSync(resolve(projectPath, "initial.txt"), "initial\n");
    execFileSync("git", ["add", "initial.txt"], { cwd: projectPath });
    execFileSync("git", ["commit", "-m", "initial"], { cwd: projectPath });
    writeFileSync(resolve(projectPath, "initial.txt"), "changed\n");
    execFileSync("git", ["add", "initial.txt"], { cwd: projectPath });
    mkdirSync(resolve(projectPath, "docs"));
    writeFileSync(resolve(projectPath, "docs", "啊.md"), "hello\n");

    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      allowedDirs: [projectPath],
    });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    try {
      await (bridge as any).handleClientMessage(
        {
          type: "get_diff",
          projectPath,
        },
        ws,
      );

      await expect
        .poll(() =>
          ws.send.mock.calls
            .map((c: unknown[]) => JSON.parse(c[0] as string))
            .find((m: any) => m.type === "diff_result"),
        )
        .toBeDefined();

      const diffResult = ws.send.mock.calls
        .map((c: unknown[]) => JSON.parse(c[0] as string))
        .find((m: any) => m.type === "diff_result");
      expect(diffResult.error).toBeUndefined();
      expect(diffResult.diff).toContain("diff --git a/initial.txt b/initial.txt");
      expect(diffResult.diff).toContain("diff --git a/docs/啊.md b/docs/啊.md");
      expect(diffResult.diff).not.toContain("\\345\\225");
    } finally {
      bridge.close();
      rmSync(projectPath, { recursive: true, force: true });
    }
  });

  it.skipIf(process.platform === "win32")("reveals an allowed local file and rejects remote proofs and escaping symlinks", async () => {
    const projectPath = mkdtempSync(resolve(tmpdir(), "ccpocket-bridge-"));
    const outside = mkdtempSync(resolve(tmpdir(), "ccpocket-outside-"));
    writeFileSync(resolve(projectPath, "movie.mp4"), "fixture");
    writeFileSync(resolve(outside, "secret.mp4"), "fixture");
    symlinkSync(resolve(outside, "secret.mp4"), resolve(projectPath, "link.mp4"));
    const bridge = new BridgeWebSocketServer({ server: httpServer, allowedDirs: [projectPath], platform: "darwin" });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
    const request = { type: "reveal_file", projectPath, filePath: "movie.mp4", requestId: "finder-1", proofPath: "/proof", proofToken: "a".repeat(64) };
    const send = async (patch = {}) => {
      ws.send.mockClear();
      await (bridge as any).handleClientMessage({ ...request, ...patch }, ws);
      await expect.poll(() => ws.send.mock.calls.length).toBe(1);
      return JSON.parse(ws.send.mock.calls[0][0]);
    };
    try {
      expect(await send()).toEqual({ type: "reveal_file_result", requestId: "finder-1" });
      expect(revealInFinderMock).toHaveBeenCalledTimes(1);
      expect(revealInFinderMock.mock.calls[0][0]).toMatch(/\/movie\.mp4$/);
      expect(await send({ type: "reveal_file_local", proofPort: 54321 })).toEqual({ type: "reveal_file_result", requestId: "finder-1" });
      expect(verifyFinderSocketProofMock).toHaveBeenCalledWith(54321, request.proofToken);
      verifyFinderSocketProofMock.mockResolvedValue(false);
      expect(await send({ type: "reveal_file_local", proofPort: 54321 })).toMatchObject({ errorCode: "not_local_mac" });
      expect(await send({ filePath: "link.mp4" })).toMatchObject({ errorCode: "path_not_allowed" });
      expect(await send({ filePath: resolve(outside, "secret.mp4") })).toMatchObject({ errorCode: "path_not_allowed" });
      consumeFinderProofMock.mockResolvedValue(false);
      expect(await send()).toMatchObject({ errorCode: "not_local_mac" });
      expect(revealInFinderMock).toHaveBeenCalledTimes(2);
    } finally {
      bridge.close();
      rmSync(projectPath, { recursive: true, force: true });
      rmSync(outside, { recursive: true, force: true });
    }
  });

  it("checks whether the connected Bridge is local using the loopback proof", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer, platform: "darwin" });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
    const request = {
      type: "check_local_bridge",
      requestId: "check-1",
      proofPort: 54321,
      proofToken: "a".repeat(64),
    };
    const send = async () => {
      ws.send.mockClear();
      await (bridge as any).handleClientMessage(request, ws);
      await expect.poll(() => ws.send.mock.calls.length).toBe(1);
      return JSON.parse(ws.send.mock.calls[0][0]);
    };
    try {
      expect(await send()).toEqual({
        type: "local_bridge_check_result",
        requestId: "check-1",
        isLocal: true,
        platform: "darwin",
      });
      expect(verifyFinderSocketProofMock).toHaveBeenCalledWith(54321, request.proofToken);

      verifyFinderSocketProofMock.mockResolvedValue(false);
      const remoteReply = await send();
      expect(remoteReply).toEqual({
        type: "local_bridge_check_result",
        requestId: "check-1",
        isLocal: false,
      });
      expect(remoteReply).not.toHaveProperty("platform");
    } finally {
      bridge.close();
    }
  });

  it.skipIf(process.platform === "win32")("opens safe local files and rejects remote proofs, disallowed paths, unsafe file types, and missing files", async () => {
    const projectPath = mkdtempSync(resolve(tmpdir(), "ccpocket-bridge-"));
    const outside = mkdtempSync(resolve(tmpdir(), "ccpocket-outside-"));
    writeFileSync(resolve(projectPath, "page.html"), "<h1>ok</h1>");
    writeFileSync(resolve(projectPath, "run.command"), "#!/bin/sh\necho hi\n");
    writeFileSync(resolve(projectPath, "script.sh"), "#!/bin/sh\necho hi\n");
    writeFileSync(resolve(projectPath, "binfile"), "binary", { mode: 0o755 });
    symlinkSync(resolve(projectPath, "script.sh"), resolve(projectPath, "link-to-sh.html"));
    writeFileSync(resolve(outside, "secret.html"), "<h1>secret</h1>");
    symlinkSync(resolve(outside, "secret.html"), resolve(projectPath, "link.html"));
    const bridge = new BridgeWebSocketServer({ server: httpServer, allowedDirs: [projectPath], platform: "darwin" });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
    const request = {
      type: "open_file_local",
      projectPath,
      filePath: "page.html",
      requestId: "open-1",
      proofPort: 54321,
      proofToken: "a".repeat(64),
    };
    const send = async (patch = {}) => {
      ws.send.mockClear();
      await (bridge as any).handleClientMessage({ ...request, ...patch }, ws);
      await expect.poll(() => ws.send.mock.calls.length).toBe(1);
      return JSON.parse(ws.send.mock.calls[0][0]);
    };
    try {
      expect(await send()).toEqual({ type: "open_file_result", requestId: "open-1" });
      expect(openFileExternallyMock).toHaveBeenCalledTimes(1);
      expect(openFileExternallyMock.mock.calls[0][0]).toMatch(/\/page\.html$/);

      verifyFinderSocketProofMock.mockResolvedValue(false);
      expect(await send()).toEqual({ type: "open_file_result", requestId: "open-1", errorCode: "not_local_mac" });

      verifyFinderSocketProofMock.mockResolvedValue(true);
      expect(await send({ filePath: "link.html" })).toEqual({ type: "open_file_result", requestId: "open-1", errorCode: "path_not_allowed" });
      expect(await send({ filePath: resolve(outside, "secret.html") })).toEqual({ type: "open_file_result", requestId: "open-1", errorCode: "path_not_allowed" });

      for (const unsafe of ["run.command", "script.sh", "binfile", "link-to-sh.html"]) {
        expect(await send({ filePath: unsafe }), unsafe).toEqual({
          type: "open_file_result",
          requestId: "open-1",
          errorCode: "unsafe_file_type",
        });
      }

      expect(await send({ filePath: "missing.html" })).toEqual({
        type: "open_file_result",
        requestId: "open-1",
        errorCode: "open_failed",
      });
      expect(openFileExternallyMock).toHaveBeenCalledTimes(1);
    } finally {
      bridge.close();
      rmSync(projectPath, { recursive: true, force: true });
      rmSync(outside, { recursive: true, force: true });
    }
  });

  it("rejects open_file_local on non-darwin servers even when proof succeeds", async () => {
    const projectPath = mkdtempSync(resolve(tmpdir(), "ccpocket-bridge-"));
    writeFileSync(resolve(projectPath, "page.html"), "<h1>ok</h1>");
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      allowedDirs: [projectPath],
      platform: "linux",
    });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
    try {
      verifyFinderSocketProofMock.mockResolvedValue(true);
      await (bridge as any).handleClientMessage(
        {
          type: "open_file_local",
          projectPath,
          filePath: "page.html",
          requestId: "open-linux",
          proofPort: 54321,
          proofToken: "a".repeat(64),
        },
        ws,
      );
      await expect.poll(() => ws.send.mock.calls.length).toBe(1);
      expect(JSON.parse(ws.send.mock.calls[0][0])).toEqual({
        type: "open_file_result",
        requestId: "open-linux",
        errorCode: "not_local_mac",
      });
      expect(openFileExternallyMock).not.toHaveBeenCalled();
    } finally {
      bridge.close();
      rmSync(projectPath, { recursive: true, force: true });
    }
  });

  it("returns base64 image data for image file peek", async () => {
    const projectPath = mkdtempSync(resolve(tmpdir(), "ccpocket-bridge-"));
    const pngBase64 =
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==";
    writeFileSync(resolve(projectPath, "pixel.png"), Buffer.from(pngBase64, "base64"));

    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      allowedDirs: [projectPath],
    });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    try {
      await (bridge as any).handleClientMessage(
        {
          type: "read_file",
          projectPath,
          filePath: "pixel.png",
        },
        ws,
      );

      await expect.poll(() => ws.send.mock.calls.length).toBeGreaterThan(0);

      const sends = ws.send.mock.calls.map((c: unknown[]) =>
        JSON.parse(c[0] as string),
      );
      expect(sends).toContainEqual({
        type: "file_content",
        projectPath,
        filePath: "pixel.png",
        kind: "image",
        content: "",
        base64: pngBase64,
        mimeType: "image/png",
        sizeBytes: Buffer.from(pngBase64, "base64").length,
      });
    } finally {
      bridge.close();
      rmSync(projectPath, { recursive: true, force: true });
    }
  });

  it("keeps text file peek responses as text content", async () => {
    const projectPath = mkdtempSync(resolve(tmpdir(), "ccpocket-bridge-"));
    writeFileSync(resolve(projectPath, "README.md"), "# Hello\n\nWorld\n");

    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      allowedDirs: [projectPath],
    });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    try {
      await (bridge as any).handleClientMessage(
        {
          type: "read_file",
          projectPath,
          filePath: "README.md",
        },
        ws,
      );

      await expect.poll(() => ws.send.mock.calls.length).toBeGreaterThan(0);

      const sends = ws.send.mock.calls.map((c: unknown[]) =>
        JSON.parse(c[0] as string),
      );
      expect(sends).toContainEqual({
        type: "file_content",
        projectPath,
        filePath: "README.md",
        kind: "text",
        content: "# Hello\n\nWorld\n",
        language: "markdown",
        totalLines: 4,
        truncated: false,
      });
    } finally {
      bridge.close();
      rmSync(projectPath, { recursive: true, force: true });
    }
  });

  it.each([
    ["report.pdf", "pdf", "application/pdf"],
    ["report.PDF", "pdf", "application/pdf"],
    ["sample.wav", "audio", "audio/wav"],
    ["sample.mp3", "audio", "audio/mpeg"],
    ["sample.m4a", "audio", "audio/mp4"],
    ["sample.aac", "audio", "audio/aac"],
    ["sample.flac", "audio", "audio/flac"],
    ["sample.ogg", "audio", "audio/ogg"],
    ["sample.opus", "audio", "audio/ogg"],
    ["sample.aif", "audio", "audio/aiff"],
    ["sample.aiff", "audio", "audio/aiff"],
    ["sample.aifc", "audio", "audio/aiff"],
    ["sample.mp4", "video", "video/mp4"],
    ["sample.mov", "video", "video/quicktime"],
    ["sample.m4v", "video", "video/x-m4v"],
    ["sample.webm", "video", "video/webm"],
    ["sample.mkv", "video", "video/x-matroska"],
    ["sample.avi", "video", "video/x-msvideo"],
    ["sample.mpg", "video", "video/mpeg"],
    ["sample.mpeg", "video", "video/mpeg"],
  ])("returns a streaming URL for %s file peek", async (fileName, kind, mimeType) => {
    const projectPath = mkdtempSync(resolve(tmpdir(), "ccpocket-bridge-"));
    const contents = Buffer.from("generated media contents");
    writeFileSync(resolve(projectPath, fileName), contents);
    const mediaStore = new MediaStore();
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      allowedDirs: [projectPath],
      mediaStore,
    });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    try {
      await (bridge as any).handleClientMessage(
        {
          type: "read_file",
          projectPath,
          filePath: fileName,
        },
        ws,
      );

      await expect.poll(() => ws.send.mock.calls.length).toBeGreaterThan(0);
      const response = ws.send.mock.calls
        .map((call: unknown[]) => JSON.parse(call[0] as string))
        .find((message: any) => message.type === "file_content");

      expect(response).toMatchObject({
        type: "file_content",
        filePath: fileName,
        kind,
        content: "",
        mimeType,
        sizeBytes: contents.length,
      });
      expect(response.mediaUrl).toMatch(/^\/api\/media\/[a-f0-9]{48}$/);
      expect(response.base64).toBeUndefined();
    } finally {
      bridge.close();
      rmSync(projectPath, { recursive: true, force: true });
    }
  });

  it.each([
    ["model.GLB", 32, undefined],
    ["limit.glb", 50 * 1024 * 1024, undefined],
    ["large.glb", 50 * 1024 * 1024 + 1, "model_too_large"],
    ["source.blend", 32, "Unsupported 3D file type. Use a GLB file."],
  ] as const)("handles GLB preview request for %s", async (filePath, size, error) => {
    const projectPath = mkdtempSync(resolve(tmpdir(), "ccpocket-glb-"));
    writeFileSync(resolve(projectPath, filePath), Buffer.alloc(size));
    const mediaStore = new MediaStore();
    const register = vi.spyOn(mediaStore, "register");
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      allowedDirs: [projectPath],
      mediaStore,
    });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;

    try {
      await (bridge as any).handleClientMessage({
        type: "read_model_file", projectPath, filePath, requestId: "model-1",
      }, ws);
      await expect.poll(() => ws.send.mock.calls.length).toBeGreaterThan(0);
      const response = JSON.parse(ws.send.mock.calls[0][0]);
      expect(response).toMatchObject({
        type: "file_content", projectPath, filePath, requestId: "model-1",
        kind: "model", content: "",
      });
      if (error) {
        expect(response.error).toBe(error);
        expect(response.mediaUrl).toBeUndefined();
        expect(register).not.toHaveBeenCalled();
      } else {
        expect(response.error).toBeUndefined();
        expect(response.mimeType).toBe("model/gltf-binary");
        expect(response.sizeBytes).toBe(size);
        expect(response.mediaUrl).toMatch(/^\/api\/media\/[a-f0-9]{48}$/);
        expect(register).toHaveBeenCalledOnce();
      }
    } finally {
      bridge.close();
      rmSync(projectPath, { recursive: true, force: true });
    }
  });

  it.each([
    ["small.jpg", 32, true, "inline"],
    ["large.jpg", 5 * 1024 * 1024 + 1, true, "url"],
    ["large-old-app.jpg", 5 * 1024 * 1024 + 1, undefined, "error"],
    ["large.svg", 5 * 1024 * 1024 + 1, true, "error"],
  ] as const)(
    "serves %s for read_file (largeImageUrl: %s) as %s",
    async (filePath, size, largeImageUrl, expected) => {
      const projectPath = mkdtempSync(resolve(tmpdir(), "ccpocket-large-image-"));
      writeFileSync(resolve(projectPath, filePath), Buffer.alloc(size));
      const mediaStore = new MediaStore();
      const register = vi.spyOn(mediaStore, "register");
      const bridge = new BridgeWebSocketServer({
        server: httpServer,
        allowedDirs: [projectPath],
        mediaStore,
      });
      const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;

      try {
        await (bridge as any).handleClientMessage({
          type: "read_file", projectPath, filePath, requestId: "image-1",
          largeImageUrl,
        }, ws);
        await expect.poll(() => ws.send.mock.calls.length).toBeGreaterThan(0);
        const response = JSON.parse(ws.send.mock.calls[0][0]);
        expect(response).toMatchObject({
          type: "file_content", filePath, requestId: "image-1",
          kind: "image", content: "", sizeBytes: size,
        });
        if (expected === "inline") {
          expect(response.base64).toBe(Buffer.alloc(size).toString("base64"));
          expect(response.mediaUrl).toBeUndefined();
          expect(register).not.toHaveBeenCalled();
        } else if (expected === "url") {
          expect(response.error).toBeUndefined();
          expect(response.base64).toBeUndefined();
          expect(response.mimeType).toBe("image/jpeg");
          expect(response.mediaUrl).toMatch(/^\/api\/media\/[a-f0-9]{48}$/);
          expect(register).toHaveBeenCalledOnce();
        } else {
          expect(response.error).toMatch(/too large/);
          expect(response.mediaUrl).toBeUndefined();
          expect(register).not.toHaveBeenCalled();
        }
      } finally {
        bridge.close();
        rmSync(projectPath, { recursive: true, force: true });
      }
    },
  );

  it("rejects GLB preview symlinks outside the allowed directory", async () => {
    const root = mkdtempSync(resolve(tmpdir(), "ccpocket-glb-policy-"));
    const projectPath = resolve(root, "project");
    mkdirSync(projectPath);
    writeFileSync(resolve(root, "private.glb"), "private");
    symlinkSync(resolve(root, "private.glb"), resolve(projectPath, "linked.glb"));
    const mediaStore = new MediaStore();
    const register = vi.spyOn(mediaStore, "register");
    const bridge = new BridgeWebSocketServer({
      server: httpServer, allowedDirs: [projectPath], mediaStore,
    });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
    try {
      await (bridge as any).handleClientMessage({
        type: "read_model_file", projectPath, filePath: "linked.glb", requestId: "model-2",
      }, ws);
      await expect.poll(() => ws.send.mock.calls.length).toBeGreaterThan(0);
      expect(JSON.parse(ws.send.mock.calls[0][0])).toMatchObject({
        type: "file_content", projectPath, filePath: "linked.glb",
        requestId: "model-2", content: "", error: "Path not allowed",
      });
      expect(register).not.toHaveBeenCalled();
    } finally {
      bridge.close();
      rmSync(root, { recursive: true, force: true });
    }
  });

  it("rejects media symlinks whose targets escape the allowed directory", async () => {
    const projectPath = mkdtempSync(resolve(tmpdir(), "ccpocket-bridge-"));
    const outsidePath = mkdtempSync(resolve(tmpdir(), "ccpocket-media-outside-"));
    writeFileSync(resolve(outsidePath, "private.mp4"), "private");
    symlinkSync(resolve(outsidePath, "private.mp4"), resolve(projectPath, "linked.mp4"));
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      allowedDirs: [projectPath],
      mediaStore: new MediaStore(),
    });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    try {
      await (bridge as any).handleClientMessage(
        {
          type: "read_file",
          projectPath,
          filePath: "linked.mp4",
        },
        ws,
      );

      await expect.poll(() => ws.send.mock.calls.length).toBeGreaterThan(0);
      const sends = ws.send.mock.calls.map((call: unknown[]) =>
        JSON.parse(call[0] as string),
      );
      expect(sends).toContainEqual({
        type: "file_content",
        projectPath,
        filePath: "linked.mp4",
        content: "",
        error: "Path not allowed",
      });
    } finally {
      bridge.close();
      rmSync(projectPath, { recursive: true, force: true });
      rmSync(outsidePath, { recursive: true, force: true });
    }
  });

  it("prepares a capability URL for downloading a regular project file", async () => {
    const projectPath = mkdtempSync(resolve(tmpdir(), "ccpocket-download-"));
    const contents = Buffer.from("generated report");
    writeFileSync(resolve(projectPath, "report.pdf"), contents);
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      allowedDirs: [projectPath],
      mediaStore: new MediaStore(),
    });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;

    try {
      await (bridge as any).handleClientMessage(
        {
          type: "prepare_file_download",
          projectPath,
          filePath: "report.pdf",
          requestId: "download-1",
        },
        ws,
      );

      await expect.poll(() => ws.send.mock.calls.length).toBeGreaterThan(0);
      const response = ws.send.mock.calls
        .map((call: unknown[]) => JSON.parse(call[0] as string))
        .find((message: any) => message.type === "file_download_ready");
      expect(response).toMatchObject({
        type: "file_download_ready",
        requestId: "download-1",
        filePath: "report.pdf",
        fileName: "report.pdf",
        mimeType: "application/pdf",
        sizeBytes: contents.length,
      });
      expect(response.downloadUrl).toMatch(/^\/api\/media\/[a-f0-9]{48}$/);
    } finally {
      bridge.close();
      rmSync(projectPath, { recursive: true, force: true });
    }
  });

  it.each([
    [false, "inside", "file_download_ready"],
    [false, "outside", "file_download_not_allowed"],
    [false, "link", "file_download_not_allowed"],
    [true, "outside", "file_download_ready"],
    [true, "relative", "file_download_ready"],
    [true, "link", "file_download_ready"],
    [true, "directory", "file_download_not_file"],
    [true, "missing", "file_download_not_found"],
    [true, "large", "file_download_too_large"],
    [true, "invalidProject", "file_download_not_allowed"],
  ] as const)("download allPaths=%s handles %s as %s", async (allPaths, kind, expected) => {
    const root = mkdtempSync(resolve(tmpdir(), "ccpocket-download-policy-"));
    const projectPath = resolve(root, "project");
    mkdirSync(projectPath);
    writeFileSync(resolve(projectPath, "inside.txt"), "ok");
    writeFileSync(resolve(root, "outside.txt"), "ok");
    writeFileSync(resolve(root, "large.txt"), "too large");
    symlinkSync(resolve(root, "outside.txt"), resolve(projectPath, "link.txt"));
    const paths = {
      inside: resolve(projectPath, "inside.txt"),
      outside: resolve(root, "outside.txt"), relative: "../outside.txt",
      link: resolve(projectPath, "link.txt"), directory: root,
      missing: resolve(root, "missing.txt"), large: resolve(root, "large.txt"),
      invalidProject: resolve(root, "outside.txt"),
    };
    const bridge = new BridgeWebSocketServer({
      server: httpServer, allowedDirs: [projectPath],
      fileDownloadAllowAllPaths: allPaths, fileDownloadMaxBytes: 4,
      mediaStore: new MediaStore(),
    });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
    try {
      await (bridge as any).handleClientMessage({
        type: "prepare_file_download",
        projectPath: kind === "invalidProject" ? root : projectPath,
        filePath: paths[kind], requestId: "policy",
      }, ws);
      await expect.poll(() => ws.send.mock.calls.length).toBeGreaterThan(0);
      const response = JSON.parse(ws.send.mock.calls[0][0]);
      expect(response.requestId).toBe("policy");
      if (expected === "file_download_ready") {
        expect(response.type).toBe(expected);
        expect(response.filePath).toBe(paths[kind]);
        expect(response.downloadUrl).toMatch(/^\/api\/media\/[a-f0-9]{48}$/);
      } else {
        expect(response.errorCode).toBe(expected);
      }
    } finally {
      bridge.close(); rmSync(root, { recursive: true, force: true });
    }
  });

  it("prepares a capability URL for uploading into the current project folder", async () => {
    const projectPath = mkdtempSync(resolve(tmpdir(), "ccpocket-upload-"));
    mkdirSync(resolve(projectPath, "docs"));
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      allowedDirs: [projectPath],
      uploadStore: new UploadStore(),
    });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;

    try {
      await (bridge as any).handleClientMessage(
        {
          type: "prepare_file_upload",
          projectPath,
          directoryPath: "docs",
          fileName: "report.pdf",
          sizeBytes: 123,
          conflictPolicy: "rename",
          requestId: "upload-1",
        },
        ws,
      );

      await expect.poll(() => ws.send.mock.calls.length).toBeGreaterThan(0);
      const response = ws.send.mock.calls
        .map((call: unknown[]) => JSON.parse(call[0] as string))
        .find((message: any) => message.type === "file_upload_ready");
      expect(response).toMatchObject({
        type: "file_upload_ready",
        requestId: "upload-1",
        fileName: "report.pdf",
        sizeBytes: 123,
      });
      expect(response.uploadUrl).toMatch(/^\/api\/uploads\/[a-f0-9]{48}$/);
      expect(response.uploadToken).toMatch(/^[a-f0-9]{48}$/);
    } finally {
      bridge.close();
      rmSync(projectPath, { recursive: true, force: true });
    }
  });

  it("rejects unsafe upload destinations, names, and configured size overflow", async () => {
    const root = mkdtempSync(resolve(tmpdir(), "ccpocket-upload-root-"));
    const projectPath = resolve(root, "project");
    mkdirSync(projectPath);
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      allowedDirs: [root],
      uploadStore: new UploadStore(),
      fileUploadMaxBytes: 4,
    });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;

    try {
      for (const [directoryPath, fileName, sizeBytes, requestId] of [
        ["..", "report.pdf", 1, "upload-escape"],
        ["", "../private.txt", 1, "upload-name"],
        ["", "large.zip", 5, "upload-large"],
      ] as const) {
        await (bridge as any).handleClientMessage(
          {
            type: "prepare_file_upload",
            projectPath,
            directoryPath,
            fileName,
            sizeBytes,
            conflictPolicy: "rename",
            requestId,
          },
          ws,
        );
      }
      await expect.poll(() => ws.send.mock.calls.length).toBe(3);
      const errors = ws.send.mock.calls.map((call: unknown[]) =>
        JSON.parse(call[0] as string),
      );
      expect(errors.map((error: any) => error.errorCode)).toEqual([
        "file_upload_not_allowed",
        "file_upload_not_allowed",
        "file_upload_too_large",
      ]);
    } finally {
      bridge.close();
      rmSync(root, { recursive: true, force: true });
    }
  });

  it.skipIf(process.platform === "win32")("toggles external previews, downloads and Finder without expanding projects", async () => {
    const projectPath = mkdtempSync(resolve(tmpdir(), "ccpocket-bridge-"));
    const readOnly = mkdtempSync(resolve(tmpdir(), "ccpocket-readonly-"));
    const outside = mkdtempSync(resolve(tmpdir(), "ccpocket-outside-"));
    const shot = resolve(readOnly, "shot.txt");
    writeFileSync(shot, "shot");
    writeFileSync(resolve(outside, "secret.txt"), "secret");
    symlinkSync(resolve(outside, "secret.txt"), resolve(projectPath, "link.txt"));
    const bridge = new BridgeWebSocketServer({
      server: httpServer, allowedDirs: [projectPath], fileDownloadAllowAllPaths: true,
      mediaStore: new MediaStore(), platform: "darwin",
    });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
    const send = async (message: Record<string, unknown>) => {
      ws.send.mockClear();
      await (bridge as any).handleClientMessage(message, ws);
      await expect.poll(() => ws.send.mock.calls.length).toBeGreaterThan(0);
      return JSON.parse(ws.send.mock.calls[0][0]);
    };
    const proof = { proofPath: "/proof", proofToken: "a".repeat(64) };
    try {
      expect(await send({ type: "read_file", projectPath, filePath: shot }))
        .toMatchObject({ type: "file_content", kind: "text", content: "shot" });
      expect(await send({ type: "prepare_file_download", projectPath, filePath: shot, requestId: "ro-1" }))
        .toMatchObject({ type: "file_download_ready", requestId: "ro-1" });
      expect(await send({ type: "prepare_file_download", projectPath: readOnly, filePath: "shot.txt", requestId: "ro-3" }))
        .toMatchObject({ errorCode: "file_download_not_allowed" });

      const revealsBefore = revealInFinderMock.mock.calls.length;
      expect(await send({ type: "reveal_file", projectPath, filePath: shot, requestId: "ro-4", ...proof }))
        .toEqual({ type: "reveal_file_result", requestId: "ro-4" });
      expect(revealInFinderMock).toHaveBeenCalledTimes(revealsBefore + 1);

      expect(await send({ type: "read_file", projectPath, filePath: "/dev/null" }))
        .toMatchObject({ type: "file_content", error: "Only regular files can be previewed." });

      bridge.fileDownloadAllowAllPaths = false;
      expect(await send({ type: "read_file", projectPath, filePath: resolve(projectPath, "link.txt") }))
        .toMatchObject({ type: "file_content", error: "Path not allowed" });
      expect(await send({ type: "read_file", projectPath, filePath: resolve(outside, "secret.txt") }))
        .toMatchObject({ type: "file_content", error: "Path not allowed" });

      expect(await send({ type: "prepare_file_download", projectPath, filePath: resolve(projectPath, "link.txt"), requestId: "ro-2" }))
        .toMatchObject({ errorCode: "file_download_not_allowed" });
      expect(await send({ type: "reveal_file", projectPath, filePath: resolve(projectPath, "link.txt"), requestId: "ro-5", ...proof }))
        .toMatchObject({ errorCode: "path_not_allowed" });

      const listed = await send({ type: "list_files", projectPath: readOnly });
      expect(listed).toMatchObject({ type: "file_list", files: [] });
      expect(listed.error).toContain("not in the allowed directories");
    } finally {
      bridge.close();
      for (const dir of [projectPath, readOnly, outside]) {
        rmSync(dir, { recursive: true, force: true });
      }
    }
  });

  it.skipIf(process.platform === "win32")("re-attaches markdown-embedded images when past history is restored", async () => {
    const projectPath = mkdtempSync(resolve(tmpdir(), "ccpocket-bridge-"));
    const readOnly = mkdtempSync(resolve(tmpdir(), "ccpocket-readonly-"));
    const outside = mkdtempSync(resolve(tmpdir(), "ccpocket-outside-"));
    const png = Buffer.from(
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==",
      "base64",
    );
    writeFileSync(resolve(projectPath, "a.png"), png);
    writeFileSync(resolve(readOnly, "shot.png"), png);
    writeFileSync(resolve(outside, "secret.png"), png);
    const bridge = new BridgeWebSocketServer({
      server: httpServer, allowedDirs: [projectPath], fileDownloadAllowAllPaths: true,
      imageStore: new ImageStore(),
    });
    const text = [
      "![案A](a.png)",
      `![検証](${resolve(readOnly, "shot.png")})`,
      `![外](${resolve(outside, "secret.png")})`,
      "[a.png](a.png)",
    ].join("\n");
    const plain = { role: "assistant", content: [{ type: "text", text: "[a.png](a.png)" }] };
    try {
      const { pastMessages } = await (bridge as any).preparePastHistoryMessages(
        { projectPath },
        [{ role: "assistant", uuid: "u1", content: [{ type: "text", text }] }, plain],
      );
      expect(pastMessages[0].images).toHaveLength(3);
      expect(pastMessages[0].images[0]).toMatchObject({
        path: resolve(projectPath, "a.png"), alt: "案A", mimeType: "image/png",
      });
      expect(pastMessages[0].images[1]).toMatchObject({
        path: resolve(readOnly, "shot.png"), alt: "検証",
      });
      expect(pastMessages[1]).toBe(plain);
      bridge.fileDownloadAllowAllPaths = false;
      const restricted = await (bridge as any).preparePastHistoryMessages(
        { projectPath },
        [{ role: "assistant", uuid: "u2", content: [{ type: "text", text }] }],
      );
      expect(restricted.pastMessages[0].images).toHaveLength(1);
    } finally {
      bridge.close();
      for (const dir of [projectPath, readOnly, outside]) {
        rmSync(dir, { recursive: true, force: true });
      }
    }
  });

  it("allows downloads from sibling projects within the allowed directories", async () => {
    const allowedRoot = mkdtempSync(resolve(tmpdir(), "ccpocket-download-sibling-"));
    const projectA = resolve(allowedRoot, "project-a");
    const projectB = resolve(allowedRoot, "project-b");
    mkdirSync(projectA);
    mkdirSync(projectB);
    const siblingFile = resolve(projectB, "preview.png");
    writeFileSync(siblingFile, "pngdata");
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      allowedDirs: [allowedRoot],
      mediaStore: new MediaStore(),
    });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;

    try {
      for (const [filePath, requestId] of [
        [siblingFile, "download-sibling-abs"],
        ["../project-b/preview.png", "download-sibling-rel"],
      ] as const) {
        ws.send.mockClear();
        await (bridge as any).handleClientMessage(
          {
            type: "prepare_file_download",
            projectPath: projectA,
            filePath,
            requestId,
          },
          ws,
        );
        await expect.poll(() => ws.send.mock.calls.length).toBeGreaterThan(0);
        const response = JSON.parse(ws.send.mock.calls[0][0]);
        expect(response).toMatchObject({
          type: "file_download_ready",
          requestId,
          filePath,
          fileName: "preview.png",
          sizeBytes: 7,
        });
      }
    } finally {
      bridge.close();
      rmSync(allowedRoot, { recursive: true, force: true });
    }
  });

  it("rejects downloads that escape the allowed directories", async () => {
    const outerRoot = mkdtempSync(resolve(tmpdir(), "ccpocket-download-outer-"));
    const allowedRoot = resolve(outerRoot, "workspace");
    const projectPath = resolve(allowedRoot, "project");
    mkdirSync(projectPath, { recursive: true });
    writeFileSync(resolve(outerRoot, "private.txt"), "private");
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      allowedDirs: [allowedRoot],
      mediaStore: new MediaStore(),
    });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;

    try {
      await (bridge as any).handleClientMessage(
        {
          type: "prepare_file_download",
          projectPath,
          filePath: "../../private.txt",
          requestId: "download-escape",
        },
        ws,
      );

      expect(ws.send).toHaveBeenCalledWith(
        JSON.stringify({
          type: "error",
          errorCode: "file_download_not_allowed",
          message: "The requested file is outside the allowed directories.",
          path: "../../private.txt",
          requestId: "download-escape",
        }),
      );
    } finally {
      bridge.close();
      rmSync(outerRoot, { recursive: true, force: true });
    }
  });

  it("rejects download symlinks whose targets escape the project", async () => {
    const projectPath = mkdtempSync(resolve(tmpdir(), "ccpocket-download-"));
    const outsidePath = mkdtempSync(resolve(tmpdir(), "ccpocket-download-outside-"));
    writeFileSync(resolve(outsidePath, "private.wav"), "private");
    symlinkSync(resolve(outsidePath, "private.wav"), resolve(projectPath, "linked.wav"));
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      allowedDirs: [projectPath],
      mediaStore: new MediaStore(),
    });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;

    try {
      await (bridge as any).handleClientMessage(
        {
          type: "prepare_file_download",
          projectPath,
          filePath: "linked.wav",
          requestId: "download-symlink",
        },
        ws,
      );

      await expect.poll(() => ws.send.mock.calls.length).toBeGreaterThan(0);
      const response = ws.send.mock.calls
        .map((call: unknown[]) => JSON.parse(call[0] as string))
        .find((message: any) => message.type === "error");
      expect(response).toMatchObject({
        errorCode: "file_download_not_allowed",
        path: "linked.wav",
        requestId: "download-symlink",
      });
    } finally {
      bridge.close();
      rmSync(projectPath, { recursive: true, force: true });
      rmSync(outsidePath, { recursive: true, force: true });
    }
  });

  it("rejects downloads larger than the configured limit", async () => {
    const projectPath = mkdtempSync(resolve(tmpdir(), "ccpocket-download-"));
    writeFileSync(resolve(projectPath, "large.zip"), "12345");
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      allowedDirs: [projectPath],
      mediaStore: new MediaStore(),
      fileDownloadMaxBytes: 4,
    });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;

    try {
      await (bridge as any).handleClientMessage(
        {
          type: "prepare_file_download",
          projectPath,
          filePath: "large.zip",
          requestId: "download-large",
        },
        ws,
      );

      await expect.poll(() => ws.send.mock.calls.length).toBeGreaterThan(0);
      const response = ws.send.mock.calls
        .map((call: unknown[]) => JSON.parse(call[0] as string))
        .find((message: any) => message.type === "error");
      expect(response).toMatchObject({
        errorCode: "file_download_too_large",
        path: "large.zip",
        requestId: "download-large",
      });
    } finally {
      bridge.close();
      rmSync(projectPath, { recursive: true, force: true });
    }
  });

  it("returns a friendly error for symbolic links to directories", async () => {
    const projectPath = mkdtempSync(resolve(tmpdir(), "ccpocket-bridge-"));
    const targetDir = resolve(projectPath, "target-dir");
    const symlinkPath = resolve(projectPath, "linked-dir");
    mkdirSync(targetDir);
    symlinkSync("target-dir", symlinkPath);

    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      allowedDirs: [projectPath],
    });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    try {
      (bridge as any).handleClientMessage(
        {
          type: "read_file",
          projectPath,
          filePath: "linked-dir",
        },
        ws,
      );

      await expect.poll(() => ws.send.mock.calls.length).toBeGreaterThan(0);

      const sends = ws.send.mock.calls.map((c: unknown[]) =>
        JSON.parse(c[0] as string),
      );
      expect(sends).toContainEqual({
        type: "file_content",
        projectPath,
        filePath: "linked-dir",
        content: "",
        error:
          "This symbolic link points to a directory (target-dir). Open the target directory instead.",
      });
    } finally {
      bridge.close();
      rmSync(projectPath, { recursive: true, force: true });
    }
  });

  it("normalizes extended Windows project paths during resume", async () => {
    getCodexSessionHistoryMock.mockResolvedValue([]);

    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      allowedDirs: ["D:\\Users\\alice"],
      platform: "win32",
    });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    await (bridge as any).handleClientMessage(
      {
        type: "resume_session",
        sessionId: "thr-win32",
        projectPath: "\\\\?\\D:\\Users\\alice\\src\\ccpocket",
        provider: "codex",
      },
      ws,
    );

    await Promise.resolve();
    await Promise.resolve();

    const sends = ws.send.mock.calls.map((c: unknown[]) => JSON.parse(c[0] as string));
    const created = sends.find(
      (m: any) => m.type === "system" && m.subtype === "session_created",
    );
    expect(created).toBeDefined();
    expect(created.projectPath).toBe("D:\\Users\\alice\\src\\ccpocket");

    bridge.close();
  });

  it("sends provider=codex on codex resume_session", async () => {
    getCodexSessionHistoryMock.mockResolvedValue([
      {
        role: "user",
        content: [{ type: "text", text: "restored codex question" }],
      },
    ]);

    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      platform: "darwin",
    });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;
    const sessionManager = (bridge as any).sessionManager;
    const createSpy = vi.spyOn(sessionManager, "create");
    const releaseSpy = vi.spyOn(
      sessionManager,
      "releaseDeferredProcessMessages",
    );

    await (bridge as any).handleClientMessage(
      {
        type: "resume_session",
        sessionId: "codex-thread-1",
        projectPath: "/tmp/project-codex",
        provider: "codex",
        resumeRequestId: "link-request-codex",
      },
      ws,
    );

    await Promise.resolve();
    await Promise.resolve();

    const sends = ws.send.mock.calls.map((c: unknown[]) => JSON.parse(c[0] as string));
    const created = sends.find((m: any) => m.type === "system" && m.subtype === "session_created");
    expect(created).toBeDefined();
    expect(created.provider).toBe("codex");
    expect(created.sourceSessionId).toBeUndefined();
    expect(created.resumeRequestId).toBe("link-request-codex");
    const resumeStartedIndex = sends.findIndex(
      (message: any) =>
        message.type === "system" &&
        message.subtype === "session_resume_started",
    );
    const sessionCreatedIndex = sends.findIndex(
      (message: any) =>
        message.type === "system" &&
        message.subtype === "session_created",
    );
    expect(resumeStartedIndex).toBeGreaterThanOrEqual(0);
    expect(resumeStartedIndex).toBeLessThan(sessionCreatedIndex);
    expect(sends[resumeStartedIndex]).toMatchObject({
      sourceSessionId: "codex-thread-1",
      provider: "codex",
      projectPath: "/tmp/project-codex",
      resumeRequestId: "link-request-codex",
    });
    expect(createSpy.mock.calls[0]?.[5].approvalPolicy).toBeUndefined();
    expect(createSpy.mock.calls[0]?.[5].sandboxMode).toBeUndefined();
    expect(createSpy.mock.calls[0]?.[6]).toEqual({
      deferProcessMessages: true,
    });
    expect(releaseSpy).toHaveBeenCalledWith(created.sessionId);
    expect(
      ws.send.mock.invocationCallOrder[sessionCreatedIndex],
    ).toBeLessThan(releaseSpy.mock.invocationCallOrder[0]);

    bridge.close();
  });

  it("reuses the Codex history loaded by resume for the first get_history", async () => {
    getCodexSessionHistoryMock.mockResolvedValue([
      {
        role: "user",
        content: [{ type: "text", text: "restored once" }],
      },
    ]);

    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      platform: "darwin",
    });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    await (bridge as any).handleClientMessage(
      {
        type: "resume_session",
        sessionId: "codex-thread-single-read",
        projectPath: "/tmp/project-codex",
        provider: "codex",
      },
      ws,
    );

    const created = ws.send.mock.calls
      .map((call: unknown[]) => JSON.parse(call[0] as string))
      .find(
        (message: any) =>
          message.type === "system" &&
          message.subtype === "session_created",
      );

    await (bridge as any).handleClientMessage(
      { type: "get_history", sessionId: created.sessionId },
      ws,
    );

    const session = (bridge as any).sessionManager.get(created.sessionId);
    expect(getCodexSessionHistoryMock).toHaveBeenCalledTimes(1);
    expect(session.process.readThread).not.toHaveBeenCalled();
    expect(session.codexInitialHistoryPending).toBe(false);
    const history = ws.send.mock.calls
      .map((call: unknown[]) => JSON.parse(call[0] as string))
      .find((message: any) => message.type === "history");
    expect(history.messages).toEqual(
      expect.arrayContaining([
        expect.objectContaining({
          type: "user_input",
          text: "restored once",
        }),
      ]),
    );

    bridge.close();
  });

  it("joins duplicate Codex resumes without loading or creating twice", async () => {
    let resolveHistory!: (history: unknown[]) => void;
    getCodexSessionHistoryMock.mockReturnValue(
      new Promise((resolve) => {
        resolveHistory = resolve;
      }),
    );

    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      platform: "darwin",
    });
    const firstWs = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;
    const reconnectWs = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;
    const request = {
      type: "resume_session",
      sessionId: "codex-thread-idempotent",
      projectPath: "/tmp/project-codex",
      provider: "codex",
    };

    const firstResume = (bridge as any).handleClientMessage(request, firstWs);
    const duplicateResume = (bridge as any).handleClientMessage(
      request,
      reconnectWs,
    );

    expect(getCodexSessionHistoryMock).toHaveBeenCalledTimes(1);
    resolveHistory([
      {
        role: "user",
        content: [{ type: "text", text: "restored once" }],
      },
    ]);
    await Promise.all([firstResume, duplicateResume]);

    const firstCreated = firstWs.send.mock.calls
      .map((call: unknown[]) => JSON.parse(call[0] as string))
      .find(
        (message: any) =>
          message.type === "system" &&
          message.subtype === "session_created",
      );
    const reconnectCreated = reconnectWs.send.mock.calls
      .map((call: unknown[]) => JSON.parse(call[0] as string))
      .find(
        (message: any) =>
          message.type === "system" &&
          message.subtype === "session_created",
      );

    expect(firstCreated.sessionId).toBe("s-1");
    expect(reconnectCreated.sessionId).toBe(firstCreated.sessionId);
    expect(getCodexSessionHistoryMock).toHaveBeenCalledTimes(1);

    bridge.close();
  });

  it("fails joined Codex resumes when another client owns the writer", async () => {
    let resolveHistory!: (history: unknown[]) => void;
    getCodexSessionHistoryMock.mockReturnValue(
      new Promise((resolve) => {
        resolveHistory = resolve;
      }),
    );

    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      platform: "darwin",
    });
    const sessionManager = (bridge as any).sessionManager;
    const realCreate = sessionManager.create.bind(sessionManager);
    const createSpy = vi
      .spyOn(sessionManager, "create")
      .mockImplementation((...args: any[]) => {
        const sessionId = realCreate(...args);
        sessionManager.get(sessionId).process.waitUntilReady = vi
          .fn()
          .mockRejectedValue(
            new CodexRpcError("thread/resume", {
              code: -32600,
              message: "thread codex-thread-owned already has an active writer",
            }),
          );
        return sessionId;
      });
    const firstWs = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;
    const reconnectWs = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;
    const request = {
      type: "resume_session",
      sessionId: "codex-thread-owned",
      projectPath: "/tmp/project-codex",
      provider: "codex",
      resumeRequestId: "resume-owned",
    };

    const firstResume = (bridge as any).handleClientMessage(request, firstWs);
    const duplicateResume = (bridge as any).handleClientMessage(
      request,
      reconnectWs,
    );
    resolveHistory([]);
    await Promise.all([firstResume, duplicateResume]);

    expect(getCodexSessionHistoryMock).toHaveBeenCalledTimes(1);
    expect(createSpy).toHaveBeenCalledTimes(1);
    for (const ws of [firstWs, reconnectWs]) {
      const sends = ws.send.mock.calls.map((call: unknown[]) =>
        JSON.parse(call[0] as string),
      );
      expect(sends).toContainEqual(
        expect.objectContaining({
          type: "system",
          subtype: "session_resume_failed",
          sourceSessionId: "codex-thread-owned",
        }),
      );
      expect(sends).toContainEqual({
        type: "error",
        errorCode: "codex_thread_writer_conflict",
        message:
          "This Codex thread is already open in Codex Desktop or the Codex App. Close it there, then try again.",
        sessionId: "codex-thread-owned",
        requestId: "resume-owned",
      });
      expect(
        sends.some(
          (message: any) =>
            message.type === "system" &&
            message.subtype === "session_created",
        ),
      ).toBe(false);
    }
    expect(sessionManager.get("s-1")).toBeUndefined();

    bridge.close();
  });

  it("reports a Codex restore failure after history has loaded", async () => {
    getCodexSessionHistoryMock.mockResolvedValue([]);
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      platform: "darwin",
    });
    const sessionManager = (bridge as any).sessionManager;
    const realCreate = sessionManager.create.bind(sessionManager);
    vi.spyOn(sessionManager, "create").mockImplementation(
      (...args: any[]) => {
        const sessionId = realCreate(...args);
        sessionManager.get(sessionId).process.waitUntilReady = vi
          .fn()
          .mockRejectedValue(new Error("initialize failed"));
        return sessionId;
      },
    );
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    await (bridge as any).handleClientMessage(
      {
        type: "resume_session",
        sessionId: "codex-thread-invalid",
        projectPath: "/tmp/project-codex",
        provider: "codex",
        resumeRequestId: "resume-invalid",
      },
      ws,
    );

    expect(
      ws.send.mock.calls
        .map((call: unknown[]) => JSON.parse(call[0] as string))
        .find((message: any) => message.type === "error"),
    ).toEqual({
      type: "error",
      message: "Failed to restore Codex session: Error: initialize failed",
      sessionId: "codex-thread-invalid",
      requestId: "resume-invalid",
    });
    expect(sessionManager.get("s-1")).toBeUndefined();

    bridge.close();
  });

  it("destroys a provisional Codex session when readiness times out", async () => {
    vi.useFakeTimers();
    getCodexSessionHistoryMock.mockResolvedValue([]);
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      platform: "darwin",
    });
    const sessionManager = (bridge as any).sessionManager;
    const realCreate = sessionManager.create.bind(sessionManager);
    vi.spyOn(sessionManager, "create").mockImplementation(
      (...args: any[]) => {
        const sessionId = realCreate(...args);
        sessionManager.get(sessionId).process.waitUntilReady = vi.fn(
          () => new Promise<void>(() => {}),
        );
        return sessionId;
      },
    );
    const destroySpy = vi.spyOn(sessionManager, "destroy");
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    void (bridge as any).handleClientMessage(
      {
        type: "resume_session",
        sessionId: "codex-thread-timeout",
        projectPath: "/tmp/project-codex",
        provider: "codex",
        resumeRequestId: "resume-timeout",
      },
      ws,
    );
    await Promise.resolve();
    await Promise.resolve();
    await vi.advanceTimersByTimeAsync(5 * 60 * 1000);

    expect(destroySpy).toHaveBeenCalledWith("s-1");
    expect(sessionManager.get("s-1")).toBeUndefined();
    expect((bridge as any).resumeOperations.size).toBe(0);
    expect(
      ws.send.mock.calls
        .map((call: unknown[]) => JSON.parse(call[0] as string))
        .find((message: any) => message.type === "error"),
    ).toMatchObject({
      message: expect.stringContaining("taking longer than expected"),
      sessionId: "codex-thread-timeout",
      requestId: "resume-timeout",
    });

    bridge.close();
  });

  it("does not reload an empty Codex history on the first get_history", async () => {
    getCodexSessionHistoryMock.mockResolvedValue([]);

    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      platform: "darwin",
    });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    await (bridge as any).handleClientMessage(
      {
        type: "resume_session",
        sessionId: "codex-thread-empty",
        projectPath: "/tmp/project-codex",
        provider: "codex",
      },
      ws,
    );

    const created = ws.send.mock.calls
      .map((call: unknown[]) => JSON.parse(call[0] as string))
      .find(
        (message: any) =>
          message.type === "system" &&
          message.subtype === "session_created",
      );

    await (bridge as any).handleClientMessage(
      { type: "get_history", sessionId: created.sessionId },
      ws,
    );

    expect(getCodexSessionHistoryMock).toHaveBeenCalledTimes(1);

    bridge.close();
  });

  it("preserves internal codex sandbox mode on resume_session", async () => {
    getCodexSessionHistoryMock.mockResolvedValue([
      {
        role: "user",
        content: [{ type: "text", text: "restored codex question" }],
      },
    ]);

    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    await (bridge as any).handleClientMessage(
      {
        type: "resume_session",
        sessionId: "codex-thread-danger",
        projectPath: "/tmp/project-codex",
        provider: "codex",
        sandboxMode: "danger-full-access",
      },
      ws,
    );

    await Promise.resolve();
    await Promise.resolve();

    const session = (bridge as any).sessionManager.get("s-1");
    expect(session.codexOptions?.sandboxMode).toBe("danger-full-access");

    const sends = ws.send.mock.calls.map((c: unknown[]) => JSON.parse(c[0] as string));
    const created = sends.find((m: any) => m.type === "system" && m.subtype === "session_created");
    expect(created?.sandboxMode).toBe("off");

    bridge.close();
  });

  it("uses stored worktree mapping for codex resume when available", async () => {
    getCodexSessionHistoryMock.mockResolvedValue([
      {
        role: "user",
        content: [{ type: "text", text: "restored codex question" }],
      },
    ]);

    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    const worktreeStore = (bridge as any).worktreeStore;
    vi.spyOn(worktreeStore, "get").mockReturnValue({
      worktreePath: "/tmp/project-main-worktrees/feature-x",
      worktreeBranch: "feature/x",
      projectPath: "/tmp/project-main",
    });

    await (bridge as any).handleClientMessage(
      {
        type: "resume_session",
        sessionId: "codex-thread-with-mapping",
        projectPath: "/tmp/incorrect-project-path",
        provider: "codex",
      },
      ws,
    );

    await Promise.resolve();
    await Promise.resolve();

    const sends = ws.send.mock.calls.map((c: unknown[]) => JSON.parse(c[0] as string));
    const created = sends.find((m: any) => m.type === "system" && m.subtype === "session_created");
    expect(created).toBeDefined();
    expect(created.provider).toBe("codex");
    expect(created.claudeSessionId).toBe("codex-thread-with-mapping");
    expect(created.projectPath).toBe(resolve("/tmp/project-main"));

    bridge.close();
  });

  it("forwards set_permission_mode to Claude session process", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-a",
        provider: "claude",
      },
      ws,
    );
    await Promise.resolve();

    const sends = ws.send.mock.calls.map((c: unknown[]) => JSON.parse(c[0] as string));
    const created = sends.find((m: any) => m.type === "system" && m.subtype === "session_created");
    expect(created).toBeDefined();
    const sessionId = created.sessionId as string;

    const session = (bridge as any).sessionManager.get(sessionId);
    const setPermissionModeMock = session.process.setPermissionMode as ReturnType<typeof vi.fn>;

    const callCountBefore = ws.send.mock.calls.length;
    (bridge as any).handleClientMessage(
      {
        type: "set_permission_mode",
        sessionId,
        mode: "plan",
      },
      ws,
    );
    await Promise.resolve();

    expect(setPermissionModeMock).toHaveBeenCalledTimes(1);
    expect(setPermissionModeMock).toHaveBeenCalledWith("plan");
    expect(ws.send.mock.calls).toHaveLength(callCountBefore);

    bridge.close();
  });

  it("falls back Claude auto mode to default on start when auto is unavailable", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    const sessionManager = (bridge as any).sessionManager;
    const realCreate = sessionManager.create.bind(sessionManager);
    let failFirstCreate = true;
    const createSpy = vi
      .spyOn(sessionManager, "create")
      .mockImplementation((...args: any[]) => {
        if (failFirstCreate) {
          failFirstCreate = false;
          throw new Error('Permission mode "auto" is unavailable for your plan');
        }
        return realCreate(...args);
      });

    (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-auto",
        provider: "claude",
        permissionMode: "auto",
      },
      ws,
    );
    await Promise.resolve();
    await Promise.resolve();

    expect(createSpy.mock.calls[0]?.[1]?.permissionMode).toBe("auto");
    expect(createSpy.mock.calls[1]?.[1]?.permissionMode).toBe("default");

    const sends = ws.send.mock.calls.map((c: unknown[]) => JSON.parse(c[0] as string));
    const created = sends.find((m: any) => m.type === "system" && m.subtype === "session_created");
    const tip = sends.find((m: any) => m.type === "system" && m.subtype === "tip");

    expect(created).toMatchObject({
      permissionMode: "default",
      executionMode: "default",
      planMode: false,
    });
    expect(tip).toMatchObject({
      tipCode: "auto_mode_fallback_default",
      sessionId: created.sessionId,
    });

    bridge.close();
  });

  it("falls back Claude auto mode to default on resume when auto is unavailable", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    getSessionHistoryMock.mockResolvedValue([]);

    const sessionManager = (bridge as any).sessionManager;
    const realCreate = sessionManager.create.bind(sessionManager);
    let failFirstCreate = true;
    const createSpy = vi
      .spyOn(sessionManager, "create")
      .mockImplementation((...args: any[]) => {
        if (failFirstCreate) {
          failFirstCreate = false;
          throw new Error('Permission mode "auto" is unavailable for your plan');
        }
        return realCreate(...args);
      });

    (bridge as any).handleClientMessage(
      {
        type: "resume_session",
        sessionId: "claude-resume-1",
        projectPath: "/tmp/project-auto",
        provider: "claude",
        permissionMode: "auto",
      },
      ws,
    );
    await Promise.resolve();
    await Promise.resolve();

    expect(createSpy.mock.calls[0]?.[1]?.permissionMode).toBe("auto");
    expect(createSpy.mock.calls[1]?.[1]?.permissionMode).toBe("default");

    const sends = ws.send.mock.calls.map((c: unknown[]) => JSON.parse(c[0] as string));
    const created = sends.find((m: any) => m.type === "system" && m.subtype === "session_created");
    const tip = sends.find((m: any) => m.type === "system" && m.subtype === "tip");

    expect(created).toMatchObject({
      permissionMode: "default",
      executionMode: "default",
      planMode: false,
      claudeSessionId: "claude-resume-1",
    });
    expect(tip).toMatchObject({
      tipCode: "auto_mode_fallback_default",
      sessionId: created.sessionId,
    });

    bridge.close();
  });

  it("returns structured error when Claude auto mode cannot be enabled in-session", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-a",
        provider: "claude",
      },
      ws,
    );
    await Promise.resolve();

    const sends = ws.send.mock.calls.map((c: unknown[]) => JSON.parse(c[0] as string));
    const created = sends.find((m: any) => m.type === "system" && m.subtype === "session_created");
    expect(created).toBeDefined();

    const sessionId = created.sessionId as string;
    const session = (bridge as any).sessionManager.get(sessionId);
    const setPermissionModeMock = session.process.setPermissionMode as ReturnType<typeof vi.fn>;
    setPermissionModeMock.mockRejectedValue(
      new Error('Permission mode "auto" is unavailable for your plan'),
    );

    (bridge as any).handleClientMessage(
      {
        type: "set_permission_mode",
        sessionId,
        mode: "auto",
      },
      ws,
    );
    await Promise.resolve();
    await Promise.resolve();

    const last = JSON.parse(ws.send.mock.calls.at(-1)?.[0] as string);
    expect(last).toEqual({
      type: "error",
      sessionId: "s-1",
      message:
        "Auto mode is unavailable in this environment. Keeping the current permission mode.",
      errorCode: "auto_mode_unavailable",
    });

    bridge.close();
  });

  it("maps set_permission_mode plan to collaborationMode for codex session in-place when idle", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-codex",
        provider: "codex",
      },
      ws,
    );
    await Promise.resolve();

    const sends = ws.send.mock.calls.map((c: unknown[]) => JSON.parse(c[0] as string));
    const created = sends.find((m: any) => m.type === "system" && m.subtype === "session_created");
    expect(created).toBeDefined();
    const sessionId = created.sessionId as string;

    const session = (bridge as any).sessionManager.get(sessionId);
    expect(session).toBeDefined();
    session.status = "idle";
    (session.process as any).setApprovalPolicy("on-request");

    (bridge as any).handleClientMessage(
      {
        type: "set_permission_mode",
        sessionId,
        mode: "plan",
      },
      ws,
    );

    const updatedSession = (bridge as any).sessionManager.get(sessionId);
    expect(updatedSession).toBeDefined();
    expect(updatedSession.id).toBe(sessionId);
    expect((bridge as any).sessionManager.list()).toHaveLength(1);

    bridge.close();
  });

  it("preserves codex auto-review when enabling plan mode in-place", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;
    (bridge as any).wss.clients.add(ws);
    (bridge as any).codexAutoReviewPolicyLoaded = true;

    (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-codex",
        provider: "codex",
        codexPermissionsMode: "autoReview",
      },
      ws,
    );
    await Promise.resolve();

    const sends = ws.send.mock.calls.map((c: unknown[]) =>
      JSON.parse(c[0] as string),
    );
    const created = sends.find(
      (m: any) => m.type === "system" && m.subtype === "session_created",
    );
    expect(created).toBeDefined();
    const sessionId = created.sessionId as string;

    const session = (bridge as any).sessionManager.get(sessionId);
    expect(session).toBeDefined();
    session.status = "idle";
    session.process.setApprovalPolicy("on-request");
    session.process.setApprovalsReviewer("auto_review");
    ws.send.mockClear();

    (bridge as any).handleClientMessage(
      {
        type: "set_permission_mode",
        sessionId,
        mode: "plan",
        executionMode: "default",
        planMode: true,
      },
      ws,
    );

    const updatedSession = (bridge as any).sessionManager.get(sessionId);
    expect(updatedSession).toBeDefined();
    expect(updatedSession.id).toBe(sessionId);
    expect(updatedSession.codexSettings).toMatchObject({
      approvalPolicy: "on-request",
      approvalsReviewer: "auto_review",
      codexPermissionsMode: "autoReview",
    });
    expect(updatedSession.process.collaborationMode).toBe("plan");

    const messages = ws.send.mock.calls.map((c: unknown[]) =>
      JSON.parse(c[0] as string),
    );
    const modeChanged = messages.find(
      (m: any) => m.type === "system" && m.subtype === "set_permission_mode",
    );
    expect(modeChanged).toMatchObject({
      approvalPolicy: "on-request",
      approvalsReviewer: "auto_review",
      codexPermissionsMode: "autoReview",
      planMode: true,
    });

    bridge.close();
  });

  it("restarts instead of applying auto-review in-place while policy is unknown", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;
    (bridge as any).wss.clients.add(ws);

    (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-codex-policy-unknown",
        provider: "codex",
        codexPermissionsMode: "autoReview",
      },
      ws,
    );
    await Promise.resolve();

    const created = ws.send.mock.calls
      .map((call: unknown[]) => JSON.parse(call[0] as string))
      .find(
        (message: any) =>
          message.type === "system" &&
          message.subtype === "session_created",
      );
    const oldSessionId = created.sessionId as string;
    const session = (bridge as any).sessionManager.get(oldSessionId);
    session.status = "idle";
    session.process.setApprovalPolicy("on-request");
    session.process.setApprovalsReviewer("auto_review");

    (bridge as any).handleClientMessage(
      {
        type: "set_permission_mode",
        sessionId: oldSessionId,
        mode: "plan",
        planMode: true,
      },
      ws,
    );

    expect((bridge as any).sessionManager.get(oldSessionId)).toBeUndefined();
    const newSessionSummary = (bridge as any).sessionManager.list()[0];
    const newSession = (bridge as any).sessionManager.get(newSessionSummary.id);
    expect(newSession.codexOptions.autoReviewDisabledByPolicy).toBeNull();
    bridge.close();
  });

  it("coerces auto-review settings when Browser Use policy disables it", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;
    (bridge as any).codexAutoReviewDisabled = true;
    (bridge as any).codexAutoReviewPolicyLoaded = true;

    await (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-codex-managed",
        provider: "codex",
        codexPermissionsMode: "autoReview",
        approvalsReviewer: "auto_review",
      },
      ws,
    );

    const created = ws.send.mock.calls
      .map((call: unknown[]) => JSON.parse(call[0] as string))
      .find(
        (message: any) =>
          message.type === "system" &&
          message.subtype === "session_created",
      );
    const session = (bridge as any).sessionManager.get(created.sessionId);
    expect(session.codexOptions).toMatchObject({
      approvalPolicy: "on-request",
      approvalsReviewer: "user",
      codexPermissionsMode: "default",
      sandboxMode: "workspace-write",
      autoReviewDisabledByPolicy: true,
    });

    session.status = "idle";
    session.process.setApprovalsReviewer("auto_review");
    session.codexSettings = {
      ...(session.codexSettings ?? {}),
      approvalPolicy: "on-request",
      approvalsReviewer: "auto_review",
      codexPermissionsMode: "autoReview",
      sandboxMode: "workspace-write",
    };
    (bridge as any).handleClientMessage(
      {
        type: "set_permission_mode",
        sessionId: session.id,
        mode: "plan",
        planMode: true,
      },
      ws,
    );
    expect(session.process.setApprovalsReviewer).toHaveBeenLastCalledWith(
      "user",
    );
    expect(session.codexSettings).toMatchObject({
      approvalsReviewer: "user",
      codexPermissionsMode: "default",
    });

    (bridge as any).sendSessionList(ws);
    const sessionList = ws.send.mock.calls
      .map((call: unknown[]) => JSON.parse(call[0] as string))
      .reverse()
      .find((message: any) => message.type === "session_list");
    expect(sessionList.codexAutoReviewDisabled).toBe(true);
    bridge.close();
  });

  it("preserves and coerces Codex review settings across sandbox restart", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;
    (bridge as any).codexAutoReviewDisabled = true;
    (bridge as any).codexAutoReviewPolicyLoaded = true;
    // The policy is set by hand above. Starting a session reloads it in the
    // background, and the mock would report it as not disabled.
    vi.spyOn(bridge as any, "refreshCodexMetadata").mockResolvedValue(undefined);

    await (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-codex-managed-sandbox",
        provider: "codex",
      },
      ws,
    );
    const created = ws.send.mock.calls
      .map((call: unknown[]) => JSON.parse(call[0] as string))
      .find(
        (message: any) =>
          message.type === "system" &&
          message.subtype === "session_created",
      );
    const oldSession = (bridge as any).sessionManager.get(created.sessionId);
    oldSession.codexSettings = {
      ...(oldSession.codexSettings ?? {}),
      approvalsReviewer: "auto_review",
      codexPermissionsMode: "autoReview",
      sandboxMode: "workspace-write",
    };

    (bridge as any).handleClientMessage(
      {
        type: "set_sandbox_mode",
        sessionId: oldSession.id,
        sandboxMode: "off",
      },
      ws,
    );

    const newSessionSummary = (bridge as any).sessionManager.list()[0];
    const newSession = (bridge as any).sessionManager.get(newSessionSummary.id);
    expect(newSession.codexOptions).toMatchObject({
      approvalsReviewer: "user",
      codexPermissionsMode: "default",
      sandboxMode: "danger-full-access",
      autoReviewDisabledByPolicy: true,
    });

    newSession.claudeSessionId = "thread-managed-sandbox";
    newSession.history.push({ type: "user_input", text: "hello" });
    (bridge as any).handleClientMessage(
      {
        type: "set_sandbox_mode",
        sessionId: newSession.id,
        sandboxMode: "on",
      },
      ws,
    );
    await new Promise((resolve) => setTimeout(resolve, 0));

    const resumedSummary = (bridge as any).sessionManager.list()[0];
    const resumedSession = (bridge as any).sessionManager.get(resumedSummary.id);
    expect(resumedSession.codexOptions).toMatchObject({
      threadId: "thread-managed-sandbox",
      approvalsReviewer: "user",
      codexPermissionsMode: "default",
      sandboxMode: "workspace-write",
      autoReviewDisabledByPolicy: true,
    });
    bridge.close();
  });

  it("preserves catalog tiers on start and speed changes, and rejects unsupported changes", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
    (bridge as any).wss.clients.add(ws);
    (bridge as any).applyCodexModels([
      { model: "gpt-6-astra", supportedReasoningEfforts: ["high"],
        supportedServiceTiers: ["fast", "ultrafast"],
        serviceTierMetadata: [{ id: "fast", name: "Fast" },
          { id: "ultrafast", name: "Ultrafast", description: "Fastest responses" }] },
      { model: "gpt-6-luna", supportedReasoningEfforts: ["high"],
        supportedServiceTiers: ["fast"], serviceTierMetadata: [{ id: "fast", name: "Fast" }] },
    ]);
    try {
      await (bridge as any).handleClientMessage({ type: "start", projectPath: "/tmp/tier-project",
        provider: "codex", model: "gpt-6-astra", serviceTier: "ultrafast" }, ws);
      const session = (bridge as any).sessionManager.list()[0];
      const stored = (bridge as any).sessionManager.get(session.id);
      expect(stored.codexOptions.serviceTier).toBe("ultrafast");
      (bridge as any).sendSessionList(ws);
      const catalog = ws.send.mock.calls.map((call: unknown[]) => JSON.parse(call[0] as string))
        .find((message: any) => message.type === "session_list");
      expect(catalog.protocolCapabilities).toContain("codex_service_tiers_v1");
      expect(catalog.codexModelServiceTierMetadata["gpt-6-astra"][1]).toEqual(
        { id: "ultrafast", name: "Ultrafast", description: "Fastest responses" });
      ws.send.mockClear();
      await (bridge as any).handleClientMessage({ type: "set_codex_speed", sessionId: session.id,
        serviceTier: "fast" }, ws);
      await (bridge as any).handleClientMessage({ type: "set_codex_speed", sessionId: session.id,
        serviceTier: "ultrafast" }, ws);
      expect(stored.process.setServiceTier).toHaveBeenLastCalledWith("ultrafast");
      expect(stored.codexSettings.serviceTier).toBe("ultrafast");
      ws.send.mockClear();
      await (bridge as any).handleClientMessage({ type: "set_codex_speed", sessionId: session.id,
        serviceTier: "imaginary-tier" }, ws);
      expect(JSON.parse(ws.send.mock.calls[0][0]).errorCode).toBe("set_codex_speed_rejected");
      expect(stored.codexSettings.serviceTier).toBe("ultrafast");
      ws.send.mockClear();
      await (bridge as any).handleClientMessage({ type: "set_codex_model", sessionId: session.id,
        model: "gpt-6-luna" }, ws);
      expect(JSON.parse(ws.send.mock.calls[0][0]).errorCode).toBe("set_codex_model_rejected");
      expect(stored.codexSettings.model).toBe("gpt-6-astra");
    } finally { bridge.close(); }
  });

  it("keeps legacy model-then-Standard changes compatible from Fast", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
    (bridge as any).wss.clients.add(ws);
    (bridge as any).applyCodexModels([
      { model: "gpt-6-astra", supportedReasoningEfforts: ["high"], supportedServiceTiers: ["fast"] },
      { model: "gpt-6-luna", supportedReasoningEfforts: ["high"], supportedServiceTiers: [] },
    ]);
    try {
      await (bridge as any).handleClientMessage({ type: "start", projectPath: "/tmp/tier-project",
        provider: "codex", model: "gpt-6-astra", serviceTier: "fast" }, ws);
      const { id: sessionId } = (bridge as any).sessionManager.list()[0];
      const session = (bridge as any).sessionManager.get(sessionId);
      ws.send.mockClear();
      await (bridge as any).handleClientMessage({ type: "set_codex_model", sessionId,
        model: "gpt-6-luna", modelReasoningEffort: "high" }, ws);
      await (bridge as any).handleClientMessage({ type: "set_codex_speed", sessionId,
        serviceTier: "standard" }, ws);
      expect(session.process.setModel).toHaveBeenCalledWith("gpt-6-luna", "high");
      expect(session.process.setServiceTier).toHaveBeenLastCalledWith("standard");
      expect(session.codexSettings).toMatchObject({ model: "gpt-6-luna", serviceTier: "standard" });
      expect(ws.send.mock.calls.map((call: unknown[]) => JSON.parse(call[0] as string))
        .filter((message: any) => message.type === "error")).toEqual([]);
    } finally { bridge.close(); }
  });

  it("rejects unsupported tiers before creating or resuming a session", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
    (bridge as any).applyCodexModels([{ model: "gpt-6-luna", supportedReasoningEfforts: ["high"],
      supportedServiceTiers: ["fast"] }]);
    try {
      await (bridge as any).handleClientMessage({ type: "start", projectPath: "/tmp/tier-project",
        provider: "codex", model: "gpt-6-luna", serviceTier: "ultrafast", requestId: "start-id" }, ws);
      expect((bridge as any).sessionManager.list()).toEqual([]);
      expect(JSON.parse(ws.send.mock.calls[0][0])).toMatchObject({
        type: "error", errorCode: "codex_service_tier_unavailable", requestId: "start-id" });
      ws.send.mockClear();
      await (bridge as any).handleClientMessage({ type: "resume_session", sessionId: "old-thread",
        projectPath: "/tmp/tier-project", provider: "codex", model: "gpt-6-luna",
        serviceTier: "ultrafast", resumeRequestId: "resume-id" }, ws);
      expect((bridge as any).sessionManager.list()).toEqual([]);
      expect(ws.send.mock.calls.map((call: unknown[]) => JSON.parse(call[0] as string))).toContainEqual(
        expect.objectContaining({ type: "error", errorCode: "codex_service_tier_unavailable",
          requestId: "resume-id" }));
    } finally { bridge.close(); }
  });

  it("updates codex model in-place and broadcasts session settings", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;
    (bridge as any).wss.clients.add(ws);

    (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-codex-model",
        provider: "codex",
        model: "gpt-5.5",
        modelReasoningEffort: "high",
      },
      ws,
    );
    await Promise.resolve();

    const sends = ws.send.mock.calls.map((c: unknown[]) =>
      JSON.parse(c[0] as string),
    );
    const created = sends.find(
      (m: any) => m.type === "system" && m.subtype === "session_created",
    );
    expect(created).toBeDefined();
    const sessionId = created.sessionId as string;

    const session = (bridge as any).sessionManager.get(sessionId);
    expect(session).toBeDefined();
    ws.send.mockClear();

    (bridge as any).handleClientMessage(
      {
        type: "set_codex_model",
        sessionId,
        model: "gpt-5.4-mini",
        modelReasoningEffort: "low",
      },
      ws,
    );

    expect(session.process.setModel).toHaveBeenCalledWith(
      "gpt-5.4-mini",
      "low",
    );
    expect(session.codexSettings).toMatchObject({
      model: "gpt-5.4-mini",
      modelReasoningEffort: "low",
    });

    const messages = ws.send.mock.calls.map((c: unknown[]) =>
      JSON.parse(c[0] as string),
    );
    expect(
      messages.find(
        (m: any) => m.type === "system" && m.subtype === "set_codex_model",
      ),
    ).toMatchObject({
      sessionId,
      provider: "codex",
      model: "gpt-5.4-mini",
      modelReasoningEffort: "low",
    });
    expect(
      messages.find((m: any) => m.type === "session_list"),
    ).toMatchObject({
      sessions: expect.arrayContaining([
        expect.objectContaining({
          id: sessionId,
          codexSettings: expect.objectContaining({
            model: "gpt-5.4-mini",
            modelReasoningEffort: "low",
          }),
        }),
      ]),
    });

    ws.send.mockClear();
    (bridge as any).handleClientMessage(
      {
        type: "set_codex_model",
        sessionId,
        model: "gpt-6-astra",
        modelReasoningEffort: "none",
      },
      ws,
    );

    expect(session.process.setModel).toHaveBeenLastCalledWith(
      "gpt-6-astra",
      "low",
    );
    expect(session.codexSettings).toMatchObject({
      model: "gpt-6-astra",
      modelReasoningEffort: "low",
    });

    ws.send.mockClear();
    (bridge as any).handleClientMessage(
      {
        type: "set_codex_speed",
        sessionId,
        serviceTier: "fast",
      },
      ws,
    );

    expect(session.process.setServiceTier).toHaveBeenCalledWith("fast");
    expect(session.codexSettings).toMatchObject({ serviceTier: "fast" });
    expect(
      ws.send.mock.calls
        .map((c: unknown[]) => JSON.parse(c[0] as string))
        .find(
          (m: any) => m.type === "system" && m.subtype === "set_codex_speed",
        ),
    ).toMatchObject({ sessionId, serviceTier: "fast" });

    bridge.close();
  });

  it("keeps background goal failures out of chat but reports manual failures", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
    const goal = { objective: "Keep existing goal" };
    const session = { id: "goal-session", provider: "codex", codexGoal: goal,
      process: { getGoal: vi.fn().mockRejectedValue(new Error("timed out")) } };
    vi.spyOn(bridge as any, "resolveSession").mockReturnValue(session);
    await (bridge as any).handleClientMessage(
      { type: "get_goal", sessionId: session.id, background: true }, ws);
    expect(ws.send).not.toHaveBeenCalled();
    expect(session.codexGoal).toBe(goal);
    await (bridge as any).handleClientMessage(
      { type: "get_goal", sessionId: session.id }, ws);
    expect(JSON.parse(ws.send.mock.calls[0][0])).toMatchObject({
      type: "error", errorCode: "goal_get_failed",
    });
    bridge.close();
  });

  it("gets, updates, and clears a Codex goal", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;
    (bridge as any).wss.clients.add(ws);
    await (bridge as any).handleClientMessage(
      {
        type: "client_capabilities",
        supportedServerMessages: ["goal_state"],
      },
      ws,
    );
    await (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-codex-goal",
        provider: "codex",
      },
      ws,
    );
    await Promise.resolve();

    const created = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    const sessionId = created.sessionId as string;
    const session = (bridge as any).sessionManager.get(sessionId);
    ws.send.mockClear();

    await (bridge as any).handleClientMessage(
      { type: "get_goal", sessionId },
      ws,
    );
    await (bridge as any).handleClientMessage(
      {
        type: "set_goal",
        sessionId,
        objective: "Ship Goal support",
        status: "active",
      },
      ws,
    );
    await (bridge as any).handleClientMessage(
      { type: "clear_goal", sessionId },
      ws,
    );

    expect(session.process.getGoal).toHaveBeenCalledOnce();
    expect(session.process.setGoal).toHaveBeenCalledWith({
      objective: "Ship Goal support",
      status: "active",
    });
    expect(session.process.clearGoal).toHaveBeenCalledOnce();
    const goals = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .filter((m: any) => m.type === "goal_state");
    expect(goals).toEqual([
      { type: "goal_state", sessionId, goal: null },
      expect.objectContaining({
        type: "goal_state",
        sessionId,
        goal: expect.objectContaining({ objective: "Ship Goal support" }),
      }),
      { type: "goal_state", sessionId, goal: null },
    ]);

    bridge.close();
  });

  it("includes Sozoro Project metadata in running session lists", async () => {
    const workspaceStore = {
      getProject: vi.fn(() => ({
        id: "project-1",
        name: "App and API",
        rootPaths: ["/tmp/project-codex", "/tmp/shared"],
      })),
      getAssignment: vi.fn(() => ({
        provider: "codex",
        providerSessionId: "thread-1",
        kind: "project",
        projectId: "project-1",
        rootPaths: ["/tmp/project-codex", "/tmp/shared"],
        assignedAt: "2026-09-01T00:00:00.000Z",
      })),
      assignSession: vi.fn().mockResolvedValue(undefined),
    };
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      workspaceStore: workspaceStore as any,
    });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-codex",
        projectId: "project-1",
        workspaceKind: "project",
        provider: "codex",
      },
      ws,
    );
    await Promise.resolve();

    const created = ws.send.mock.calls
      .map((call: unknown[]) => JSON.parse(call[0] as string))
      .find((message: any) =>
        message.type === "system" && message.subtype === "session_created"
      );
    expect(created.workspace).toEqual({
      kind: "project",
      projectId: "project-1",
      projectName: "App and API",
      rootPaths: [resolve("/tmp/project-codex"), resolve("/tmp/shared")],
    });
    const session = (bridge as any).sessionManager.get(created.sessionId);
    session.claudeSessionId = "thread-1";

    ws.send.mockClear();
    (bridge as any).sendSessionList(ws);

    const sessionList = ws.send.mock.calls
      .map((call: unknown[]) => JSON.parse(call[0] as string))
      .find((message: any) => message.type === "session_list");
    expect(sessionList.sessions[0].workspace).toEqual({
      kind: "project",
      projectId: "project-1",
      projectName: "App and API",
      rootPaths: [resolve("/tmp/project-codex"), resolve("/tmp/shared")],
    });

    bridge.close();
  });

  it("includes requested project workspace on claude resume before assignSession finishes", async () => {
    getSessionHistoryMock.mockResolvedValue([]);
    let finishAssign!: () => void;
    const assignPromise = new Promise<void>((res) => {
      finishAssign = res;
    });
    const workspaceStore = {
      getProject: vi.fn(() => ({
        id: "project-1",
        name: "App and API",
        rootPaths: ["/tmp/project-claude", "/tmp/shared"],
      })),
      getAssignment: vi.fn(() => undefined),
      assignSession: vi.fn(() => assignPromise),
    };
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      workspaceStore: workspaceStore as any,
    });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    await (bridge as any).handleClientMessage(
      {
        type: "resume_session",
        sessionId: "claude-old-1",
        projectPath: "/tmp/project-claude",
        projectId: "project-1",
        workspaceKind: "project",
        provider: "claude",
      },
      ws,
    );
    await vi.waitFor(() => {
      const sent = ws.send.mock.calls.map((call: unknown[]) =>
        JSON.parse(call[0] as string),
      );
      expect(
        sent.some(
          (message: any) =>
            message.type === "system" && message.subtype === "session_created",
        ),
      ).toBe(true);
    });

    const created = ws.send.mock.calls
      .map((call: unknown[]) => JSON.parse(call[0] as string))
      .find(
        (message: any) =>
          message.type === "system" && message.subtype === "session_created",
      );
    expect(created.workspace).toEqual({
      kind: "project",
      projectId: "project-1",
      projectName: "App and API",
      rootPaths: ["/tmp/project-claude", "/tmp/shared"],
    });

    ws.send.mockClear();
    (bridge as any).sendSessionList(ws);
    const sessionList = ws.send.mock.calls
      .map((call: unknown[]) => JSON.parse(call[0] as string))
      .find((message: any) => message.type === "session_list");
    expect(sessionList.sessions[0].workspace).toEqual({
      kind: "project",
      projectId: "project-1",
      projectName: "App and API",
      rootPaths: ["/tmp/project-claude", "/tmp/shared"],
    });

    finishAssign();
    await assignPromise;
    await Promise.resolve();
    expect((bridge as any).pendingSessionWorkspaces.has(created.sessionId)).toBe(
      false,
    );

    bridge.close();
  });

  it("maps set_permission_mode plan to collaborationMode for codex session with restart when active", async () => {
    const workspaceStore = {
      getProject: vi.fn(() => ({
        id: "project-1",
        name: "Multi root",
        rootPaths: ["/tmp/project-codex", "/tmp/shared"],
      })),
      getAssignment: vi.fn(),
      assignSession: vi.fn().mockResolvedValue(undefined),
    };
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      workspaceStore: workspaceStore as any,
    });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-codex",
        projectId: "project-1",
        workspaceKind: "project",
        provider: "codex",
      },
      ws,
    );
    await Promise.resolve();

    const sends = ws.send.mock.calls.map((c: unknown[]) => JSON.parse(c[0] as string));
    const created = sends.find((m: any) => m.type === "system" && m.subtype === "session_created");
    expect(created).toBeDefined();
    const oldSessionId = created.sessionId as string;

    const oldSession = (bridge as any).sessionManager.get(oldSessionId);
    expect(oldSession).toBeDefined();
    oldSession.status = "running";

    (bridge as any).handleClientMessage(
      {
        type: "set_permission_mode",
        sessionId: oldSessionId,
        mode: "plan",
      },
      ws,
    );

    expect((bridge as any).sessionManager.get(oldSessionId)).toBeUndefined();

    const sessions = (bridge as any).sessionManager.list();
    expect(sessions).toHaveLength(1);
    expect(sessions[0].id).not.toBe(oldSessionId);
    expect(sessions[0].provider).toBe("codex");
    const restarted = (bridge as any).sessionManager.get(sessions[0].id);
    expect(restarted.codexOptions.additionalWritableRoots).toEqual([
      resolve("/tmp/shared"),
    ]);
    expect(
      (bridge as any).pendingSessionWorkspaces.get(sessions[0].id),
    ).toMatchObject({
      projectId: "project-1",
      rootPaths: [resolve("/tmp/project-codex"), resolve("/tmp/shared")],
    });

    bridge.close();
  });

  it("maps set_permission_mode to approval_policy for codex session", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;
    (bridge as any).wss.clients.add(ws);
    (bridge as any).codexAutoReviewPolicyLoaded = true;

    (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-codex",
        provider: "codex",
      },
      ws,
    );
    await Promise.resolve();

    const sends = ws.send.mock.calls.map((c: unknown[]) => JSON.parse(c[0] as string));
    const created = sends.find((m: any) => m.type === "system" && m.subtype === "session_created");
    expect(created).toBeDefined();
    const sessionId = created.sessionId as string;
    const session = (bridge as any).sessionManager.get(sessionId);
    ws.send.mockClear();

    // Should not return an error — it maps to approval_policy internally
    (bridge as any).handleClientMessage(
      {
        type: "set_permission_mode",
        sessionId,
        mode: "bypassPermissions",
        approvalsReviewer: "auto_review",
      },
      ws,
    );

    const lastMessages = ws.send.mock.calls.map((c: unknown[]) => JSON.parse(c[0] as string));
    const errors = lastMessages.filter((m: any) => m.type === "error");
    // No errors should be produced for valid permission mode on codex
    expect(errors.length).toBe(0);
    expect(session.process.setApprovalsReviewer).toHaveBeenCalledWith(
      "auto_review",
    );
    expect(session.codexSettings).toMatchObject({
      approvalPolicy: "on-request",
      approvalsReviewer: "auto_review",
    });
    const sessionList = lastMessages.find(
      (m: any) => m.type === "session_list",
    );
    expect(sessionList?.sessions[0].codexSettings).toMatchObject({
      approvalsReviewer: "auto_review",
    });

    bridge.close();
  });

  it("starts codex custom permissions without bridge approval or sandbox overrides", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-codex",
        provider: "codex",
        codexPermissionsMode: "custom",
      },
      ws,
    );
    await Promise.resolve();

    const sends = ws.send.mock.calls.map((c: unknown[]) =>
      JSON.parse(c[0] as string),
    );
    const created = sends.find(
      (m: any) => m.type === "system" && m.subtype === "session_created",
    );
    expect(created).toMatchObject({
      provider: "codex",
      codexPermissionsMode: "custom",
    });
    const session = (bridge as any).sessionManager.get(created.sessionId);
    expect(session.codexOptions.codexPermissionsMode).toBe("custom");
    expect(session.codexOptions.approvalPolicy).toBeUndefined();
    expect(session.codexOptions.approvalsReviewer).toBeUndefined();
    expect(session.codexOptions.sandboxMode).toBeUndefined();

    bridge.close();
  });

  it("switches codex to custom permissions by recreating without stale reviewer", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;
    (bridge as any).wss.clients.add(ws);

    (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-codex",
        provider: "codex",
        codexPermissionsMode: "autoReview",
      },
      ws,
    );
    await Promise.resolve();

    const sends = ws.send.mock.calls.map((c: unknown[]) =>
      JSON.parse(c[0] as string),
    );
    const created = sends.find(
      (m: any) => m.type === "system" && m.subtype === "session_created",
    );
    const oldSessionId = created.sessionId as string;
    const oldSession = (bridge as any).sessionManager.get(oldSessionId);
    expect(oldSession.codexOptions.approvalsReviewer).toBe("auto_review");

    ws.send.mockClear();
    (bridge as any).handleClientMessage(
      {
        type: "set_permission_mode",
        sessionId: oldSessionId,
        mode: "default",
        codexPermissionsMode: "custom",
      },
      ws,
    );

    expect((bridge as any).sessionManager.get(oldSessionId)).toBeUndefined();
    const sessions = (bridge as any).sessionManager.list();
    expect(sessions).toHaveLength(1);
    const newSessionSummary = sessions[0];
    expect(newSessionSummary.id).not.toBe(oldSessionId);
    const newSession = (bridge as any).sessionManager.get(newSessionSummary.id);
    expect(newSession.codexOptions.codexPermissionsMode).toBe("custom");
    expect(newSession.codexOptions.approvalPolicy).toBeUndefined();
    expect(newSession.codexOptions.approvalsReviewer).toBeUndefined();
    expect(newSession.codexOptions.sandboxMode).toBeUndefined();

    const createdAfterSwitch = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    expect(createdAfterSwitch).toMatchObject({
      provider: "codex",
      codexPermissionsMode: "custom",
      sourceSessionId: oldSessionId,
    });
    expect(createdAfterSwitch.approvalsReviewer).toBeUndefined();
    expect(createdAfterSwitch.approvalPolicy).toBeUndefined();
    expect(createdAfterSwitch.sandboxMode).toBeUndefined();

    bridge.close();
  });

  it("includes explicit execution and plan modes when codex sandbox change recreates session", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-codex",
        provider: "codex",
        executionMode: "fullAccess",
        planMode: true,
      },
      ws,
    );
    await Promise.resolve();

    const initialMessages = ws.send.mock.calls.map((c: unknown[]) => JSON.parse(c[0] as string));
    const created = initialMessages.find((m: any) => m.type === "system" && m.subtype === "session_created");
    expect(created).toBeDefined();
    const oldSessionId = created.sessionId as string;
    const session = (bridge as any).sessionManager.get(oldSessionId);
    session.process.approvalPolicy = "never";
    session.process.collaborationMode = "plan";

    const buildSessionCreatedMessageSpy = vi.spyOn(
      bridge as any,
      "buildSessionCreatedMessage",
    );
    ws.send.mockClear();
    (bridge as any).handleClientMessage(
      {
        type: "set_sandbox_mode",
        sessionId: oldSessionId,
        sandboxMode: "off",
      },
      ws,
    );

    const params = buildSessionCreatedMessageSpy.mock.calls.at(-1)?.[0];
    expect(params).toBeDefined();
    expect(params.executionMode).toBe("fullAccess");
    expect(params.planMode).toBe(true);
    expect(params.permissionMode).toBe("plan");
    expect(params.sandboxMode).toBe("off");

    bridge.close();
  });

  it("includes permissionMode in codex session_created on start", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-codex",
        provider: "codex",
        permissionMode: "bypassPermissions",
        serviceTier: "fast",
      },
      ws,
    );
    await Promise.resolve();

    const sends = ws.send.mock.calls.map((c: unknown[]) => JSON.parse(c[0] as string));
    const created = sends.find((m: any) => m.type === "system" && m.subtype === "session_created");
    expect(created).toMatchObject({
      provider: "codex",
      permissionMode: "bypassPermissions",
      serviceTier: "fast",
    });

    bridge.close();
  });

  it("includes cached Codex completions in session_created", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;
    const getCachedCommands = vi
      .spyOn((bridge as any).sessionManager, "getCachedCommands")
      .mockReturnValue({
        slashCommands: [],
        skills: ["skill-creator"],
        skillMetadata: [
          {
            name: "skill-creator",
            path: "/tmp/skill-creator/SKILL.md",
          },
        ],
        apps: [],
        plugins: [],
      });

    (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-codex",
        provider: "codex",
      },
      ws,
    );
    await Promise.resolve();

    expect(getCachedCommands).toHaveBeenCalledWith(
      "codex",
      resolvePlatformPath("/tmp/project-codex"),
    );
    const sends = ws.send.mock.calls.map((call: unknown[]) =>
      JSON.parse(call[0] as string),
    );
    const created = sends.find(
      (message: any) =>
        message.type === "system" && message.subtype === "session_created",
    );
    expect(created).toMatchObject({
      provider: "codex",
      skills: ["skill-creator"],
      skillMetadata: [
        {
          name: "skill-creator",
          path: "/tmp/skill-creator/SKILL.md",
        },
      ],
    });

    bridge.close();
  });

  it("returns error when set_permission_mode is sent without active session", () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    (bridge as any).handleClientMessage(
      {
        type: "set_permission_mode",
        sessionId: "missing",
        mode: "plan",
      },
      ws,
    );

    const last = JSON.parse(ws.send.mock.calls.at(-1)?.[0] as string);
    expect(last).toEqual({
      type: "error",
      sessionId: "missing",
      message: "No active session.",
    });

    bridge.close();
  });

  it("can force set_permission_mode failure for testing", () => {
    vi.stubEnv("BRIDGE_FAIL_SET_PERMISSION_MODE", "1");
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    (bridge as any).handleClientMessage(
      {
        type: "set_permission_mode",
        sessionId: "s-1",
        mode: "plan",
      },
      ws,
    );

    const last = JSON.parse(ws.send.mock.calls.at(-1)?.[0] as string);
    expect(last).toEqual({
      type: "error",
      sessionId: "s-1",
      message: "Failed to set permission mode: forced test failure",
      errorCode: "set_permission_mode_rejected",
    });

    bridge.close();
  });

  it("can force set_sandbox_mode failure for testing", () => {
    vi.stubEnv("BRIDGE_FAIL_SET_SANDBOX_MODE", "1");
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    (bridge as any).handleClientMessage(
      {
        type: "set_sandbox_mode",
        sessionId: "s-1",
        sandboxMode: "off",
      },
      ws,
    );

    const last = JSON.parse(ws.send.mock.calls.at(-1)?.[0] as string);
    expect(last).toEqual({
      type: "error",
      sessionId: "s-1",
      message: "Failed to set sandbox mode: forced test failure",
      errorCode: "set_sandbox_mode_rejected",
    });

    bridge.close();
  });

  it("returns debug_bundle for an active session", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-a",
        provider: "claude",
      },
      ws,
    );
    await Promise.resolve();

    const sends = ws.send.mock.calls.map((c: unknown[]) => JSON.parse(c[0] as string));
    const created = sends.find((m: any) => m.type === "system" && m.subtype === "session_created");
    expect(created).toBeDefined();
    const sessionId = created.sessionId as string;

    const session = (bridge as any).sessionManager.get(sessionId);
    (bridge as any).sessionManager.appendHistory(session.id, {
      type: "status",
      status: "running",
    });

    ws.send.mockClear();
    (bridge as any).handleClientMessage(
      {
        type: "get_debug_bundle",
        sessionId,
        includeDiff: false,
        traceLimit: 50,
      },
      ws,
    );

    const bundle = JSON.parse(ws.send.mock.calls.at(-1)?.[0] as string);
    expect(bundle.type).toBe("debug_bundle");
    expect(bundle.sessionId).toBe(sessionId);
    expect(bundle.session.provider).toBe("claude");
    // History may contain a system/tip (git_not_available) before the running status
    expect(bundle.historySummary.some((s: string) => s.includes("running"))).toBe(true);
    expect(Array.isArray(bundle.debugTrace)).toBe(true);
    expect(typeof bundle.traceFilePath).toBe("string");
    expect(typeof bundle.savedBundlePath).toBe("string");
    expect(bundle.reproRecipe).toMatchObject({
      wsUrlHint: expect.any(String),
      resumeSessionMessage: expect.objectContaining({
        type: "resume_session",
        provider: "claude",
      }),
    });
    expect(typeof bundle.agentPrompt).toBe("string");

    bridge.close();
  });

  it("does not create debug trace buckets for unknown session ids", () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    (bridge as any).handleClientMessage(
      {
        type: "set_permission_mode",
        sessionId: "missing-session",
        mode: "plan",
      },
      ws,
    );

    expect((bridge as any).debugEvents.size).toBe(0);
    bridge.close();
  });

  it("cleans debug events when session is stopped", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-a",
        provider: "claude",
      },
      ws,
    );
    await Promise.resolve();

    const sends = ws.send.mock.calls.map((c: unknown[]) => JSON.parse(c[0] as string));
    const created = sends.find((m: any) => m.type === "system" && m.subtype === "session_created");
    const sessionId = created.sessionId as string;
    expect((bridge as any).debugEvents.has(sessionId)).toBe(true);

    (bridge as any).handleClientMessage(
      {
        type: "stop_session",
        sessionId,
      },
      ws,
    );

    expect((bridge as any).debugEvents.has(sessionId)).toBe(false);
    bridge.close();
  });

  it.each(["claude", "antigravity"])(
    "lists recent sessions afresh after a %s session is stopped",
    async (provider) => {
      const bridge = new BridgeWebSocketServer({ server: httpServer });
      const internal = bridge as any;
      const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
      const cache = { at: Date.now(), entries: Promise.resolve([]) };
      internal.antigravitySessionsCache = cache;
      const staleListing = new Promise(() => {});
      internal.recentSessionsInFlight.set("key", staleListing);
      vi.spyOn(internal.sessionManager, "get").mockReturnValue({
        id: "s1",
        provider,
      });
      const destroy = vi
        .spyOn(internal.sessionManager, "destroy")
        .mockReturnValue(true);

      await internal.handleClientMessage(
        { type: "stop_session", sessionId: "s1" },
        ws,
      );

      expect(destroy).toHaveBeenCalledWith("s1");
      expect(internal.recentSessionsInFlight.size).toBe(0);
      expect(internal.antigravitySessionsCache).toBe(
        provider === "antigravity" ? undefined : cache,
      );
      bridge.close();
    },
  );

  it("clearContext approve recreates session immediately with plan input", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-a",
        provider: "claude",
      },
      ws,
    );
    await Promise.resolve();

    const sends = ws.send.mock.calls.map((c: unknown[]) => JSON.parse(c[0] as string));
    const created = sends.find((m: any) => m.type === "system" && m.subtype === "session_created");
    const sessionId = created.sessionId as string;
    const session = (bridge as any).sessionManager.get(sessionId);
    session.claudeSessionId = "claude-session-1";
    session.process.permissionMode = "plan";
    session.process.modeBeforePlan = "acceptEdits";
    (session.process.getPendingPermission as ReturnType<typeof vi.fn>).mockReturnValue({
      toolUseId: "tool-exit-1",
      toolName: "ExitPlanMode",
      input: { plan: "original plan text" },
    });
    const broadcastSpy = vi.spyOn(bridge as any, "broadcast");

    (bridge as any).handleClientMessage(
      {
        type: "approve",
        id: "tool-exit-1",
        clearContext: true,
        sessionId,
      },
      ws,
    );

    expect((bridge as any).sessionManager.get(sessionId)).toBeUndefined();
    expect(session.process.approve).not.toHaveBeenCalled();

    const sessions = (bridge as any).sessionManager.list();
    expect(sessions).toHaveLength(1);
    const newSession = (bridge as any).sessionManager.get(sessions[0].id);
    expect(newSession.startOptions).toMatchObject({
      sessionId: "claude-session-1",
      initialInput: "original plan text",
      // Leaves plan mode for the mode used before planning.
      permissionMode: "acceptEdits",
    });
    // resume and continue together make the CLI load another conversation.
    expect(newSession.startOptions.continueMode).toBeUndefined();
    const clearContextCreated = broadcastSpy.mock.calls
      .map((call: unknown[]) => call[0] as Record<string, unknown>)
      .find(
        (m) =>
          m.type === "system" &&
          m.subtype === "session_created" &&
          m.clearContext === true,
      );
    expect(clearContextCreated).toMatchObject({
      sourceSessionId: sessionId,
    });

    bridge.close();
  });

  it("Claude sandbox change keeps the selected model, effort and fast mode", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    await (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-a",
        provider: "claude",
      },
      ws,
    );

    const created = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    const session = (bridge as any).sessionManager.get(created.sessionId);
    session.claudeSessionId = "claude-session-1";
    session.sandboxEnabled = false;
    session.process.model = "claude-opus-resolved-id";
    session.process.settings = {
      model: "opus",
      effort: "xhigh",
      fastMode: true,
    };

    (bridge as any).handleClientMessage(
      {
        type: "set_sandbox_mode",
        sessionId: created.sessionId,
        sandboxMode: "on",
      },
      ws,
    );

    const sessions = (bridge as any).sessionManager.list();
    expect(sessions).toHaveLength(1);
    const newSession = (bridge as any).sessionManager.get(sessions[0].id);
    expect(newSession.startOptions).toMatchObject({
      sessionId: "claude-session-1",
      model: "opus",
      effort: "xhigh",
      fastMode: true,
      sandboxEnabled: true,
    });

    bridge.close();
  });

  it("clearContext approve keeps Claude model settings and sandbox", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    await (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-a",
        provider: "claude",
      },
      ws,
    );

    const created = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    const sessionId = created.sessionId as string;
    const session = (bridge as any).sessionManager.get(sessionId);
    session.claudeSessionId = "claude-session-1";
    session.sandboxEnabled = true;
    session.process.model = "claude-opus-resolved-id";
    session.process.settings = {
      model: "opus",
      effort: "xhigh",
      fastMode: true,
    };

    (bridge as any).handleClientMessage(
      {
        type: "approve",
        id: "tool-exit-1",
        clearContext: true,
        sessionId,
      },
      ws,
    );

    const sessions = (bridge as any).sessionManager.list();
    expect(sessions).toHaveLength(1);
    const newSession = (bridge as any).sessionManager.get(sessions[0].id);
    expect(newSession.startOptions).toMatchObject({
      sessionId: "claude-session-1",
      model: "opus",
      effort: "xhigh",
      fastMode: true,
      sandboxEnabled: true,
    });

    bridge.close();
  });

  it("routes tool suggestion installation to the Codex process", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    await (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-tool-suggestion",
        provider: "codex",
      },
      ws,
    );

    const sends = ws.send.mock.calls.map((call: unknown[]) =>
      JSON.parse(call[0] as string),
    );
    const created = sends.find(
      (message: any) =>
        message.type === "system" && message.subtype === "session_created",
    );
    const session = (bridge as any).sessionManager.get(created.sessionId);

    await (bridge as any).handleClientMessage(
      {
        type: "install_tool_suggestion",
        toolUseId: "approval-0",
        sessionId: created.sessionId,
      },
      ws,
    );

    expect(session.process.installToolSuggestion).toHaveBeenCalledWith(
      "approval-0",
    );
    bridge.close();
  });

  it("correlates tool action errors with their session and tool", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;
    const missingSessionActions = [
      { type: "approve", id: "approve-1", sessionId: "missing" },
      {
        type: "approve_always",
        id: "approve-always-1",
        sessionId: "missing",
      },
      { type: "reject", id: "reject-1", sessionId: "missing" },
      {
        type: "answer",
        toolUseId: "answer-1",
        result: "yes",
        sessionId: "missing",
      },
      {
        type: "install_tool_suggestion",
        toolUseId: "install-1",
        sessionId: "missing",
      },
    ] as const;

    for (const action of missingSessionActions) {
      ws.send.mockClear();
      await (bridge as any).handleClientMessage(action, ws);
      const response = JSON.parse(ws.send.mock.calls.at(-1)[0] as string);
      expect(response).toMatchObject({
        type: "error",
        message: "No active session.",
        sessionId: "missing",
        toolUseId: "toolUseId" in action ? action.toolUseId : action.id,
      });
    }

    await (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-action-errors",
        provider: "codex",
      },
      ws,
    );
    const sends = ws.send.mock.calls.map((call: unknown[]) =>
      JSON.parse(call[0] as string),
    );
    const created = sends.find(
      (message: any) =>
        message.type === "system" && message.subtype === "session_created",
    );
    const session = (bridge as any).sessionManager.get(created.sessionId);

    ws.send.mockClear();
    session.process.approve.mockReturnValueOnce(false);
    await (bridge as any).handleClientMessage(
      {
        type: "approve",
        id: "invalid-approval",
        sessionId: created.sessionId,
      },
      ws,
    );
    expect(JSON.parse(ws.send.mock.calls.at(-1)[0] as string)).toMatchObject({
      type: "error",
      message: "No matching pending tool action.",
      sessionId: created.sessionId,
      toolUseId: "invalid-approval",
    });

    ws.send.mockClear();
    session.process.installToolSuggestion.mockRejectedValueOnce(
      new Error("installation failed"),
    );
    await (bridge as any).handleClientMessage(
      {
        type: "install_tool_suggestion",
        toolUseId: "install-failed",
        sessionId: created.sessionId,
      },
      ws,
    );
    expect(JSON.parse(ws.send.mock.calls.at(-1)[0] as string)).toMatchObject({
      type: "error",
      message: "installation failed",
      sessionId: created.sessionId,
      toolUseId: "install-failed",
    });
    bridge.close();
  });

  it("batches deltas for clients that were connected when each delta arrived", () => {
    vi.useFakeTimers();
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      deltaBatchMs: 100,
    });
    const first = { readyState: OPEN_STATE, send: vi.fn() } as any;
    const late = { readyState: OPEN_STATE, send: vi.fn() } as any;
    (bridge as any).wss.clients.add(first);

    (bridge as any).broadcastSessionMessage("s-1", {
      type: "stream_delta",
      text: "before ",
    });
    (bridge as any).wss.clients.add(late);
    (bridge as any).broadcastSessionMessage("s-1", {
      type: "stream_delta",
      text: "after",
    });
    vi.advanceTimersByTime(100);

    expect(first.send).toHaveBeenCalledTimes(1);
    expect(JSON.parse(first.send.mock.calls[0][0] as string)).toEqual({
      type: "stream_delta",
      text: "before after",
      sessionId: "s-1",
    });
    expect(late.send).toHaveBeenCalledTimes(1);
    expect(JSON.parse(late.send.mock.calls[0][0] as string)).toEqual({
      type: "stream_delta",
      text: "after",
      sessionId: "s-1",
    });

    bridge.close();
  });

  it("flushes alternating deltas before a non-delta session message", () => {
    vi.useFakeTimers();
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      deltaBatchMs: 100,
    });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
    (bridge as any).wss.clients.add(ws);

    (bridge as any).broadcastSessionMessage("s-1", {
      type: "stream_delta",
      text: "answer ",
    });
    (bridge as any).broadcastSessionMessage("s-1", {
      type: "thinking_delta",
      text: "thought",
    });
    (bridge as any).broadcastSessionMessage("s-1", {
      type: "stream_delta",
      text: "done",
    });
    (bridge as any).broadcastSessionMessage("s-1", {
      type: "status",
      status: "idle",
    });

    expect(
      ws.send.mock.calls.map((call: unknown[]) => JSON.parse(call[0] as string)),
    ).toEqual([
      { type: "stream_delta", text: "answer ", sessionId: "s-1" },
      { type: "thinking_delta", text: "thought", sessionId: "s-1" },
      { type: "stream_delta", text: "done", sessionId: "s-1" },
      { type: "status", status: "idle", sessionId: "s-1" },
    ]);
    vi.advanceTimersByTime(100);
    expect(ws.send).toHaveBeenCalledTimes(4);

    bridge.close();
  });

  it("keeps batches isolated by session", () => {
    vi.useFakeTimers();
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      deltaBatchMs: 100,
    });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
    (bridge as any).wss.clients.add(ws);

    (bridge as any).broadcastSessionMessage("s-1", {
      type: "stream_delta",
      text: "one",
    });
    (bridge as any).broadcastSessionMessage("s-2", {
      type: "stream_delta",
      text: "two",
    });
    (bridge as any).broadcastSessionMessage("s-1", {
      type: "status",
      status: "idle",
    });

    expect(
      ws.send.mock.calls.map((call: unknown[]) => JSON.parse(call[0] as string)),
    ).toEqual([
      { type: "stream_delta", text: "one", sessionId: "s-1" },
      { type: "status", status: "idle", sessionId: "s-1" },
    ]);
    vi.advanceTimersByTime(100);
    expect(JSON.parse(ws.send.mock.calls[2][0] as string)).toEqual({
      type: "stream_delta",
      text: "two",
      sessionId: "s-2",
    });

    bridge.close();
  });

  it("splits oversized deltas without breaking Unicode characters", () => {
    vi.useFakeTimers();
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      deltaBatchMs: 100,
      deltaBatchMaxChars: 2,
    });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
    (bridge as any).wss.clients.add(ws);

    (bridge as any).broadcastSessionMessage("s-1", {
      type: "stream_delta",
      text: "A😀BC",
    });
    vi.advanceTimersByTime(100);

    const messages = ws.send.mock.calls.map((call: unknown[]) =>
      JSON.parse(call[0] as string),
    );
    expect(messages.map((message: { text: string }) => message.text).join(""))
      .toBe("A😀BC");
    expect(
      messages.every(
        (message: { text: string }) => Array.from(message.text).length <= 2,
      ),
    ).toBe(true);

    bridge.close();
  });

  it("flushes pending deltas before excluding a client from a later delta", () => {
    vi.useFakeTimers();
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      deltaBatchMs: 100,
    });
    const included = { readyState: OPEN_STATE, send: vi.fn() } as any;
    const excluded = { readyState: OPEN_STATE, send: vi.fn() } as any;
    (bridge as any).wss.clients.add(included);
    (bridge as any).wss.clients.add(excluded);

    (bridge as any).broadcastSessionMessage("s-1", {
      type: "stream_delta",
      text: "first",
    });
    (bridge as any).broadcastSessionMessage(
      "s-1",
      { type: "stream_delta", text: "second" },
      excluded,
    );

    expect(
      included.send.mock.calls.map((call: unknown[]) =>
        JSON.parse(call[0] as string),
      ),
    ).toEqual([
      { type: "stream_delta", text: "first", sessionId: "s-1" },
      { type: "stream_delta", text: "second", sessionId: "s-1" },
    ]);
    expect(JSON.parse(excluded.send.mock.calls[0][0] as string)).toEqual({
      type: "stream_delta",
      text: "first",
      sessionId: "s-1",
    });

    bridge.close();
  });

  it("flushes pending deltas before destroying a session", () => {
    vi.useFakeTimers();
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      deltaBatchMs: 100,
    });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
    (bridge as any).wss.clients.add(ws);
    const destroy = vi.spyOn((bridge as any).sessionManager, "destroy");

    (bridge as any).broadcastSessionMessage("s-1", {
      type: "stream_delta",
      text: "final",
    });
    (bridge as any).destroySession("s-1");

    expect(JSON.parse(ws.send.mock.calls[0][0] as string)).toEqual({
      type: "stream_delta",
      text: "final",
      sessionId: "s-1",
    });
    expect(ws.send.mock.invocationCallOrder[0]).toBeLessThan(
      destroy.mock.invocationCallOrder[0],
    );

    bridge.close();
  });

  it("discards pending deltas when a client disconnects", () => {
    vi.useFakeTimers();
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      deltaBatchMs: 100,
    });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
    (bridge as any).wss.clients.add(ws);

    (bridge as any).broadcastSessionMessage("s-1", {
      type: "stream_delta",
      text: "discarded",
    });
    (bridge as any).discardClientDeltaBatches(ws);
    vi.advanceTimersByTime(100);

    expect(ws.send).not.toHaveBeenCalled();

    bridge.close();
  });

  it("records original deltas immediately instead of recording batches", () => {
    vi.useFakeTimers();
    const recordingStore = {
      init: vi.fn(async () => {}),
      record: vi.fn(),
      saveMeta: vi.fn(),
    };
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      deltaBatchMs: 100,
      recordingStore: recordingStore as any,
    });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
    (bridge as any).wss.clients.add(ws);

    (bridge as any).broadcastSessionMessage("s-1", {
      type: "stream_delta",
      text: "a",
    });
    (bridge as any).broadcastSessionMessage("s-1", {
      type: "stream_delta",
      text: "b",
    });

    expect(recordingStore.record.mock.calls).toEqual([
      ["s-1", "outgoing", { type: "stream_delta", text: "a" }],
      ["s-1", "outgoing", { type: "stream_delta", text: "b" }],
    ]);
    expect(ws.send).not.toHaveBeenCalled();
    vi.advanceTimersByTime(100);
    expect(JSON.parse(ws.send.mock.calls[0][0] as string).text).toBe("ab");

    bridge.close();
  });

  it("supports disabled batching and strict environment defaults", () => {
    vi.stubEnv("BRIDGE_DELTA_BATCH_MS", "100ms");
    vi.stubEnv("BRIDGE_DELTA_BATCH_MAX_CHARS", "-1");
    const fallbackBridge = new BridgeWebSocketServer({ server: httpServer });
    expect((fallbackBridge as any).deltaBatchMs).toBe(100);
    expect((fallbackBridge as any).deltaBatchMaxChars).toBe(4096);
    fallbackBridge.close();

    vi.stubEnv("BRIDGE_DELTA_BATCH_MS", "3000000000");
    const overflowBridge = new BridgeWebSocketServer({ server: httpServer });
    expect((overflowBridge as any).deltaBatchMs).toBe(100);
    overflowBridge.close();

    const overflowOptionBridge = new BridgeWebSocketServer({
      server: httpServer,
      deltaBatchMs: 3_000_000_000,
    });
    expect((overflowOptionBridge as any).deltaBatchMs).toBe(100);
    overflowOptionBridge.close();

    const disabledBridge = new BridgeWebSocketServer({
      server: httpServer,
      deltaBatchMs: 0,
    });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
    (disabledBridge as any).wss.clients.add(ws);
    (disabledBridge as any).broadcastSessionMessage("s-1", {
      type: "stream_delta",
      text: "now",
    });
    expect(JSON.parse(ws.send.mock.calls[0][0] as string).text).toBe("now");
    disabledBridge.close();
  });

  it("flushes every client batch during shutdown", () => {
    vi.useFakeTimers();
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      deltaBatchMs: 100,
    });
    const first = { readyState: OPEN_STATE, send: vi.fn() } as any;
    const second = { readyState: OPEN_STATE, send: vi.fn() } as any;
    (bridge as any).wss.clients.add(first);
    (bridge as any).wss.clients.add(second);

    (bridge as any).broadcastSessionMessage("s-1", {
      type: "thinking_delta",
      text: "closing",
    });
    bridge.close();

    expect(first.send).toHaveBeenCalledTimes(1);
    expect(second.send).toHaveBeenCalledTimes(1);
    vi.advanceTimersByTime(100);
    expect(first.send).toHaveBeenCalledTimes(1);
    expect(second.send).toHaveBeenCalledTimes(1);
  });

  it("sends push notification once per permission toolUseId", async () => {
    const fetchMock = vi.fn(async () => new Response("", { status: 200 }));
    globalThis.fetch = fetchMock as unknown as typeof globalThis.fetch;
    const mockAuth = {
      uid: "bridge-test",
      getIdToken: vi.fn(async () => "mock-token"),
      initialize: vi.fn(async () => {}),
    };

    const bridge = new BridgeWebSocketServer({ server: httpServer, firebaseAuth: mockAuth as any });
    (bridge as any).tokenLocales.set("token-1", "en");
    (bridge as any).broadcastSessionMessage("s-1", {
      type: "permission_request",
      toolUseId: "tool-1",
      toolName: "AskUserQuestion",
      input: {},
    });
    (bridge as any).broadcastSessionMessage("s-1", {
      type: "permission_request",
      toolUseId: "tool-1",
      toolName: "AskUserQuestion",
      input: {},
    });

    await Promise.resolve();
    await Promise.resolve();

    expect(fetchMock).toHaveBeenCalledTimes(1);
    const [, init] = fetchMock.mock.calls[0] as [string, RequestInit];
    const payload = JSON.parse(String(init.body)) as Record<string, unknown>;
    expect(payload).toMatchObject({
      op: "notify",
      bridgeId: "bridge-test",
      eventType: "ask_user_question",
    });

    bridge.close();
  });

  it("names the provider session in a permission push", async () => {
    const fetchMock = vi.fn(async () => new Response("", { status: 200 }));
    globalThis.fetch = fetchMock as unknown as typeof globalThis.fetch;
    const bridge = new BridgeWebSocketServer({ server: httpServer, firebaseAuth: {
      uid: "bridge-test", getIdToken: vi.fn(async () => "mock-token"),
      initialize: vi.fn(async () => {}),
    } as any });
    (bridge as any).tokenLocales.set("token-1", "en");
    // The runtime id stops resolving once the session ends or the Bridge
    // restarts, so the push also carries the id that outlives it.
    const bridgeSessionId = (bridge as any).sessionManager.create(
      "/tmp/project",
      { sessionId: "claude-live-uuid" },
    );
    (bridge as any).broadcastSessionMessage(bridgeSessionId, {
      type: "permission_request",
      toolUseId: "tool-1",
      toolName: "Bash",
      input: {},
    });

    await Promise.resolve();
    await Promise.resolve();

    expect(fetchMock).toHaveBeenCalledTimes(1);
    const [, init] = fetchMock.mock.calls[0] as unknown as [string, RequestInit];
    expect(JSON.parse(String(init.body)).data).toMatchObject({
      sessionId: bridgeSessionId,
      provider: "claude",
      providerSessionId: "claude-live-uuid",
    });

    bridge.close();
  });

  it("sends push notification for successful result and skips stopped result", async () => {
    const fetchMock = vi.fn(async () => new Response("", { status: 200 }));
    globalThis.fetch = fetchMock as unknown as typeof globalThis.fetch;
    const mockAuth = {
      uid: "bridge-test",
      getIdToken: vi.fn(async () => "mock-token"),
      initialize: vi.fn(async () => {}),
    };

    const bridge = new BridgeWebSocketServer({ server: httpServer, firebaseAuth: mockAuth as any });
    (bridge as any).tokenLocales.set("token-1", "en");
    (bridge as any).broadcastSessionMessage("s-1", {
      type: "result",
      subtype: "success",
      duration: 3.2,
      cost: 0.0045,
    });
    (bridge as any).broadcastSessionMessage("s-1", {
      type: "result",
      subtype: "stopped",
    });

    await Promise.resolve();
    await Promise.resolve();

    expect(fetchMock).toHaveBeenCalledTimes(1);
    const [, init] = fetchMock.mock.calls[0] as [string, RequestInit];
    const payload = JSON.parse(String(init.body)) as Record<string, unknown>;
    expect(payload).toMatchObject({
      op: "notify",
      bridgeId: "bridge-test",
      eventType: "session_completed",
    });

    bridge.close();
  });

  it("holds Claude completion pushes until background agents settle", async () => {
    vi.useFakeTimers();
    try {
      const fetchMock = vi.fn(async () => new Response("", { status: 200 }));
      globalThis.fetch = fetchMock as unknown as typeof globalThis.fetch;
      const bridge = new BridgeWebSocketServer({ server: httpServer, firebaseAuth: {
        uid: "bridge-test", getIdToken: vi.fn(async () => "mock-token"),
        initialize: vi.fn(async () => {}),
      } as any });
      (bridge as any).tokenLocales.set("token-1", "en");
      const session: Record<string, unknown> = {
        id: "s-1",
        provider: "claude",
        status: "running",
        backgroundTasks: [
          { taskId: "a1", taskType: "local_agent" },
          { taskId: "b1", taskType: "local_bash" },
        ],
      };
      vi.spyOn((bridge as any).sessionManager, "get").mockImplementation(
        (id: unknown) => (id === "s-1" ? session : undefined),
      );
      const send = (msg: Record<string, unknown>) =>
        (bridge as any).broadcastSessionMessage("s-1", msg);

      session.status = "idle";
      send({ type: "result", subtype: "success", result: "launched" });
      send({ type: "status", status: "idle" });
      session.status = "running";
      send({ type: "status", status: "running" });
      session.status = "idle";
      send({ type: "result", subtype: "success", result: "still waiting" });
      send({ type: "status", status: "idle" });
      await vi.advanceTimersByTimeAsync(10_000);
      expect(fetchMock).not.toHaveBeenCalled();

      // The agent finished; a long-lived shell (dev server) keeps running.
      const shellOnly = [{ taskId: "b1", taskType: "local_bash" }];
      session.backgroundTasks = shellOnly;
      send({ type: "background_tasks", tasks: shellOnly });
      await vi.advanceTimersByTimeAsync(2_000);

      expect(fetchMock).toHaveBeenCalledTimes(1);
      const [, init] = fetchMock.mock.calls[0] as unknown as [string, RequestInit];
      expect(JSON.parse(String(init.body))).toMatchObject({
        eventType: "session_completed",
        body: "still waiting",
      });
      bridge.close();
    } finally {
      vi.useRealTimers();
    }
  });

  it("holds Antigravity completion pushes while the agent is expected to carry on", async () => {
    vi.useFakeTimers();
    try {
      const fetchMock = vi.fn(async () => new Response("", { status: 200 }));
      globalThis.fetch = fetchMock as unknown as typeof globalThis.fetch;
      const bridge = new BridgeWebSocketServer({ server: httpServer, firebaseAuth: {
        uid: "bridge-test", getIdToken: vi.fn(async () => "mock-token"),
        initialize: vi.fn(async () => {}),
      } as any });
      (bridge as any).tokenLocales.set("token-1", "en");
      let expectsFollowUp = true;
      const process = Object.create(AntigravityProcess.prototype);
      Object.defineProperty(process, "expectsFollowUp", { get: () => expectsFollowUp });
      const tasks = [{ taskId: "t1", taskType: "antigravity_terminal", description: "flutter test" }];
      const session: Record<string, unknown> = {
        id: "s-1", provider: "antigravity", status: "idle", process, backgroundTasks: tasks,
      };
      vi.spyOn((bridge as any).sessionManager, "get").mockImplementation(
        (id: unknown) => (id === "s-1" ? session : undefined),
      );
      const send = (msg: Record<string, unknown>) =>
        (bridge as any).broadcastSessionMessage("s-1", msg);

      // A pause: the tests run in the background and the agent will return.
      send({ type: "result", subtype: "success", result: "running the tests" });
      send({ type: "status", status: "idle" });
      await vi.advanceTimersByTimeAsync(60_000);
      expect(fetchMock).not.toHaveBeenCalled();

      // The agent woke up and finished with nothing left open.
      session.status = "running";
      send({ type: "status", status: "running" });
      expectsFollowUp = false;
      session.status = "idle";
      send({ type: "result", subtype: "success", result: "all done" });
      await vi.advanceTimersByTimeAsync(0);
      expect(fetchMock).toHaveBeenCalledTimes(1);
      const [, init] = fetchMock.mock.calls[0] as unknown as [string, RequestInit];
      expect(JSON.parse(String(init.body))).toMatchObject({ body: "all done" });

      // A command that never ends: the wait runs out and the pause is reported.
      expectsFollowUp = true;
      send({ type: "result", subtype: "success", result: "server started" });
      send({ type: "status", status: "idle" });
      await vi.advanceTimersByTimeAsync(60_000);
      expect(fetchMock).toHaveBeenCalledTimes(1);
      expectsFollowUp = false;
      send({ type: "background_tasks", tasks });
      await vi.advanceTimersByTimeAsync(2_000);
      expect(fetchMock).toHaveBeenCalledTimes(2);
      bridge.close();
    } finally {
      vi.useRealTimers();
    }
  });

  it("does not hold Claude completion pushes for background shells", async () => {
    const fetchMock = vi.fn(async () => new Response("", { status: 200 }));
    globalThis.fetch = fetchMock as unknown as typeof globalThis.fetch;
    const bridge = new BridgeWebSocketServer({ server: httpServer, firebaseAuth: {
      uid: "bridge-test", getIdToken: vi.fn(async () => "mock-token"),
      initialize: vi.fn(async () => {}),
    } as any });
    (bridge as any).tokenLocales.set("token-1", "en");
    vi.spyOn((bridge as any).sessionManager, "get").mockImplementation(
      (id: unknown) => id === "s-1"
        ? {
          id: "s-1",
          provider: "claude",
          status: "idle",
          backgroundTasks: [
            { taskId: "b1", taskType: "local_bash" },
            { taskId: "m1", taskType: "monitor" },
          ],
        }
        : undefined,
    );
    (bridge as any).broadcastSessionMessage("s-1", {
      type: "result",
      subtype: "success",
      result: "done",
    });
    await vi.waitFor(() => expect(fetchMock).toHaveBeenCalledTimes(1));
    bridge.close();
  });

  it("does not hold Codex completion pushes for background terminals", async () => {
    const fetchMock = vi.fn(async () => new Response("", { status: 200 }));
    globalThis.fetch = fetchMock as unknown as typeof globalThis.fetch;
    const bridge = new BridgeWebSocketServer({ server: httpServer, firebaseAuth: {
      uid: "bridge-test", getIdToken: vi.fn(async () => "mock-token"),
      initialize: vi.fn(async () => {}),
    } as any });
    (bridge as any).tokenLocales.set("token-1", "en");
    vi.spyOn((bridge as any).sessionManager, "get").mockImplementation(
      (id: unknown) => id === "s-1"
        ? {
          id: "s-1",
          provider: "codex",
          status: "idle",
          backgroundTasks: [{ taskId: "cmd-1", taskType: "codex_terminal" }],
        }
        : undefined,
    );
    (bridge as any).broadcastSessionMessage("s-1", {
      type: "result",
      subtype: "success",
      result: "done",
    });
    await vi.waitFor(() => expect(fetchMock).toHaveBeenCalledTimes(1));
    bridge.close();
  });

  it("shares Goal policy with Push and uses distinct progress and completion copy", async () => {
    const fetchMock = vi.fn(async () => new Response("", { status: 200 }));
    globalThis.fetch = fetchMock as unknown as typeof globalThis.fetch;
    const bridge = new BridgeWebSocketServer({ server: httpServer, firebaseAuth: {
      uid: "bridge-test", getIdToken: vi.fn(async () => "mock-token"),
      initialize: vi.fn(async () => {}),
    } as any });
    (bridge as any).tokenLocales.set("token-1", "ja");
    for (const notification of ["none", "goal_progress"]) {
      (bridge as any).broadcastSessionMessage("s-1", { type: "result", subtype: "success", notification });
    }
    (bridge as any).broadcastSessionMessage("s-1", { type: "goal_state", goal: null, notification: "goal_complete" });
    await vi.waitFor(() => expect(fetchMock).toHaveBeenCalledTimes(2));
    const payloads = fetchMock.mock.calls.map(call => JSON.parse(String((call as unknown as [string, RequestInit])[1].body)));
    expect(payloads[0]).toMatchObject({ eventType: "goal_progress", title: "💬 中間応答・ゴール進行中" });
    expect(payloads[1]).toMatchObject({ eventType: "goal_complete", title: "✅ ゴール達成" });
    bridge.close();
  });

  it("does not notify the relay without an active token registration", async () => {
    const fetchMock = vi.fn(async () => new Response("", { status: 200 }));
    globalThis.fetch = fetchMock as unknown as typeof globalThis.fetch;
    const mockAuth = {
      uid: "bridge-test",
      getIdToken: vi.fn(async () => "mock-token"),
      initialize: vi.fn(async () => {}),
    };
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      firebaseAuth: mockAuth as any,
    });

    (bridge as any).broadcastSessionMessage("s-1", {
      type: "result",
      subtype: "success",
    });
    await Promise.resolve();
    await Promise.resolve();

    expect(fetchMock).not.toHaveBeenCalled();
    bridge.close();
  });

  it("excludes pending tokens from relay notification allowlists", async () => {
    const fetchMock = vi.fn(async () => new Response("", { status: 200 }));
    globalThis.fetch = fetchMock as unknown as typeof globalThis.fetch;
    const mockAuth = {
      uid: "bridge-test",
      getIdToken: vi.fn(async () => "mock-token"),
      initialize: vi.fn(async () => {}),
    };
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      firebaseAuth: mockAuth as any,
    });
    (bridge as any).tokenLocales.set("active-token", "en");
    // A relay registration may still exist for this token, but the Bridge map
    // excludes it while a newer registration operation is pending.
    (bridge as any).pushTokenGeneration.set("pending-token", 2);

    (bridge as any).broadcastSessionMessage("s-1", {
      type: "result",
      subtype: "success",
    });
    await Promise.resolve();
    await Promise.resolve();

    const [, init] = fetchMock.mock.calls[0] as [string, RequestInit];
    const payload = JSON.parse(String(init.body)) as Record<string, unknown>;
    expect(payload.tokenHashes).toEqual([
      createHash("sha256").update("active-token").digest("hex"),
    ]);
    expect(payload.tokenHashes).not.toContain(
      createHash("sha256").update("pending-token").digest("hex"),
    );
    bridge.close();
  });

  it("derives Codex permissions mode in session_created output", () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const complete = (bridge as any).buildSessionCreatedMessage({
      sessionId: "codex-read-only",
      provider: "codex",
      projectPath: "/tmp/project",
      session: {
        codexSettings: {
          approvalPolicy: "on-request",
          sandboxMode: "read-only",
        },
      },
    });
    const partial = (bridge as any).buildSessionCreatedMessage({
      sessionId: "codex-partial",
      provider: "codex",
      projectPath: "/tmp/project",
      session: { codexSettings: { approvalPolicy: "on-request" } },
    });

    expect(complete.codexPermissionsMode).toBe("custom");
    expect(partial.codexPermissionsMode).toBeUndefined();
    bridge.close();
  });

  it("claude busy input is acked as queued and interrupts current turn", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-a",
        provider: "claude",
      },
      ws,
    );
    await Promise.resolve();

    const sends = ws.send.mock.calls.map((c: unknown[]) => JSON.parse(c[0] as string));
    const created = sends.find((m: any) => m.type === "system" && m.subtype === "session_created");
    expect(created).toBeDefined();
    const sessionId = created.sessionId as string;

    const session = (bridge as any).sessionManager.get(sessionId);
    session.process.isWaitingForInput = false;
    session.process.sendInput.mockReturnValue(true);

    ws.send.mockClear();
    (bridge as any).handleClientMessage(
      {
        type: "input",
        sessionId,
        text: "interrupt this",
      },
      ws,
    );

    const inputAck = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "input_ack");
    expect(inputAck).toMatchObject({
      type: "input_ack",
      sessionId,
      queued: true,
    });

    expect(session.process.sendInput).toHaveBeenCalledWith("interrupt this");
    expect(session.process.interrupt).toHaveBeenCalledTimes(1);

    bridge.close();
  });

  it("claude input uses dispatch result for queued ack and interrupt", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-a",
        provider: "claude",
      },
      ws,
    );
    await Promise.resolve();

    const created = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    const sessionId = created.sessionId as string;
    const session = (bridge as any).sessionManager.get(sessionId);

    // Simulate race: snapshot says idle, but the SDK atomically decides to
    // queue and interrupt based on its current state.
    session.process.isWaitingForInput = true;
    session.process.dispatchInput = vi.fn(() => ({
      queued: true,
      shouldInterrupt: true,
    }));

    ws.send.mockClear();
    (bridge as any).handleClientMessage(
      {
        type: "input",
        sessionId,
        text: "race queued",
      },
      ws,
    );

    const inputAck = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "input_ack");
    expect(inputAck).toMatchObject({
      type: "input_ack",
      sessionId,
      queued: true,
    });
    expect(session.process.dispatchInput).toHaveBeenCalledWith("race queued");
    expect(session.process.interrupt).toHaveBeenCalledTimes(1);

    bridge.close();
  });

  it("does not interrupt queued Claude input while approval is pending", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-a",
        provider: "claude",
      },
      ws,
    );
    await Promise.resolve();

    const created = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    const sessionId = created.sessionId as string;
    const session = (bridge as any).sessionManager.get(sessionId);
    session.process.dispatchInput = vi.fn(() => ({
      queued: true,
      shouldInterrupt: false,
    }));

    ws.send.mockClear();
    (bridge as any).handleClientMessage(
      {
        type: "input",
        sessionId,
        text: "after approval",
      },
      ws,
    );

    const inputAck = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "input_ack");
    expect(inputAck).toMatchObject({
      type: "input_ack",
      sessionId,
      queued: true,
    });
    expect(session.process.dispatchInput).toHaveBeenCalledWith("after approval");
    expect(session.process.interrupt).not.toHaveBeenCalled();

    bridge.close();
  });

  it("echoes clientMessageId and acceptedSeq on input_ack", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-a",
        provider: "claude",
      },
      ws,
    );
    await Promise.resolve();

    const created = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    const sessionId = created.sessionId as string;

    ws.send.mockClear();
    (bridge as any).handleClientMessage(
      {
        type: "input",
        sessionId,
        text: "strict input",
        clientMessageId: "cm-1",
        baseSeq: 0,
      },
      ws,
    );

    const inputAck = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "input_ack");
    expect(inputAck).toMatchObject({
      type: "input_ack",
      sessionId,
      clientMessageId: "cm-1",
      acceptedSeq: expect.any(Number),
      queued: false,
    });
    expect(inputAck.acceptedSeq).toBeGreaterThan(0);

    bridge.close();
  });

  it("broadcasts accepted claude user input to other connected clients", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;
    const otherWs = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;
    (bridge as any).wss.clients.add(ws);
    (bridge as any).wss.clients.add(otherWs);

    (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-a",
        provider: "claude",
      },
      ws,
    );
    await Promise.resolve();

    const created = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    const sessionId = created.sessionId as string;

    ws.send.mockClear();
    otherWs.send.mockClear();
    (bridge as any).handleClientMessage(
      {
        type: "input",
        sessionId,
        text: "hello from phone",
        clientMessageId: "cm-phone-1",
      },
      ws,
    );

    const peerMessages = otherWs.send.mock.calls.map((c: unknown[]) =>
      JSON.parse(c[0] as string),
    );
    expect(peerMessages.find((m: any) => m.type === "user_input")).toMatchObject({
      type: "user_input",
      sessionId,
      text: "hello from phone",
      clientMessageId: "cm-phone-1",
      historySeq: expect.any(Number),
    });
    expect(
      ws.send.mock.calls
        .map((c: unknown[]) => JSON.parse(c[0] as string))
        .some((m: any) => m.type === "user_input"),
    ).toBe(false);

    bridge.close();
  });

  it("acknowledges a replayed client id without delivering it twice", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const internal = bridge as any;
    const first = { readyState: OPEN_STATE, send: vi.fn() };
    const retry = { readyState: OPEN_STATE, send: vi.fn() };
    const sessionId = internal.sessionManager.create("/tmp/project-a", {}, undefined, undefined, "claude");
    const session = internal.sessionManager.get(sessionId);
    const input = { type: "input", sessionId, text: "hello", clientMessageId: "stable", baseSeq: 0 };
    try {
      let resume!: () => void;
      const gate = new Promise<void>((resolve) => { resume = resolve; });
      internal.sessionManager.hasPendingMessages = vi.fn().mockReturnValueOnce(true);
      internal.sessionManager.waitForPendingMessages = () => gate;
      const initial = internal.handleClientMessage(input, first);
      const repeated = internal.handleClientMessage(input, retry);
      resume();
      await Promise.all([initial, repeated]);
      expect(session.history.filter((m: any) => m.type === "user_input")).toHaveLength(1);
      expect(session.process.sendInput).toHaveBeenCalledTimes(1);
      const acceptedSeq = session.historyRevision;
      internal.sessionManager.appendHistory(sessionId, { type: "user_input", text: "later" });
      await internal.handleClientMessage(input, retry);
      const replies = retry.send.mock.calls.map(([body]) => JSON.parse(body));
      expect(replies.filter((m) => m.type === "input_ack")).toEqual([
        expect.objectContaining({ acceptedSeq, clientMessageId: "stable", queued: false }),
        expect.objectContaining({ acceptedSeq, clientMessageId: "stable", queued: false }),
      ]);
      expect(replies.filter((m) => m.type === "input_rejected")).toHaveLength(0);
      expect(session.process.sendInput).toHaveBeenCalledTimes(1);
      await internal.handleClientMessage(
        { ...input, baseSeq: undefined, clientMessageId: "another" }, first,
      );
      for (let i = 0; i < 110; i++) {
        internal.sessionManager.appendHistory(sessionId, { type: "tool_result", toolUseId: String(i) });
      }
      expect(session.historyEntries.some((e: any) => e.message.clientMessageId === "stable")).toBe(false);
      retry.send.mockClear();
      await internal.handleClientMessage({ ...input, baseSeq: undefined }, retry);
      expect(JSON.parse(retry.send.mock.calls.at(-1)![0])).toMatchObject({
        type: "input_ack", acceptedSeq, clientMessageId: "stable", queued: false,
      });
      expect(session.process.sendInput).toHaveBeenCalledTimes(2);
    } finally {
      bridge.close();
    }
  });

  it("restores an already queued delivery without exposing the attachment payload", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const internal = bridge as any;
    const ws = { readyState: OPEN_STATE, send: vi.fn() };
    const sessionId = internal.sessionManager.create("/tmp/p", {}, undefined, undefined, "codex");
    const session = internal.sessionManager.get(sessionId);
    session.process.isWaitingForInput = false;
    const input = {
      type: "input", text: "queued", sessionId, clientMessageId: "queued",
      images: [{ mimeType: "image/png", base64: "AQID" }],
    };
    try {
      await internal.handleClientMessage({
        type: "client_capabilities", supportedServerMessages: ["conversation_queue"],
      }, ws);
      await internal.handleClientMessage(input, ws);
      const itemId = session.queuedInput.itemId;
      ws.send.mockClear();
      await internal.handleClientMessage(input, ws);
      const replies = ws.send.mock.calls.map(([body]) => JSON.parse(body));
      expect(replies).toContainEqual(expect.objectContaining({
        type: "conversation_queue",
        items: [expect.objectContaining({ itemId, imageCount: 1, clientMessageId: "queued" })],
      }));
      expect(replies).toContainEqual(expect.objectContaining({
        type: "input_ack", clientMessageId: "queued", queued: true,
      }));
      expect(JSON.stringify(replies)).not.toContain("AQID");
      expect(session.queuedInput.itemId).toBe(itemId);
      session.queuedInput = undefined;
      ws.send.mockClear();
      await internal.handleClientMessage(input, ws);
      expect(session.queuedInput).toBeUndefined();
      expect(JSON.parse(ws.send.mock.calls.at(-1)![0])).toMatchObject({
        type: "input_rejected", clientMessageId: "queued",
      });
    } finally {
      bridge.close();
    }
  });

  it("checks the Codex input slot after waiting for earlier history", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const internal = bridge as any;
    const ws = { readyState: OPEN_STATE, send: vi.fn() };
    const sessionId = internal.sessionManager.create("/tmp/p", {}, undefined, undefined, "codex");
    const session = internal.sessionManager.get(sessionId);
    let resume!: () => void;
    const gate = new Promise<void>((resolve) => { resume = resolve; });
    internal.sessionManager.hasPendingMessages = () => true;
    internal.sessionManager.waitForPendingMessages = () => gate;
    session.process.sendInput.mockImplementation(() => { session.process.isWaitingForInput = false; });
    try {
      const sends = ["one", "two"].map((id) => internal.handleClientMessage(
        { type: "input", text: id, sessionId, clientMessageId: id }, ws,
      ));
      resume();
      await Promise.all(sends);
      expect(session.process.sendInput).toHaveBeenCalledTimes(1);
      expect(session.history).toHaveLength(1);
      expect(session.history[0].text).toBe("one");
      expect(session.queuedInput).toMatchObject({ clientMessageId: "two", text: "two" });
      const replies = ws.send.mock.calls.map(([body]) => JSON.parse(body));
      expect(replies.filter((m) => m.type === "input_ack")).toEqual([
        expect.objectContaining({ clientMessageId: "one", queued: false }),
        expect.objectContaining({ clientMessageId: "two", queued: true }),
      ]);
    } finally {
      bridge.close();
    }
  });

  it.each([[" \n", ""], [" look ", " look "]])("records %j sent with an image as %j", async (text, recorded) => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const internal = bridge as any;
    const sessionId = internal.sessionManager.create("/tmp/p", {}, undefined, undefined, "codex");
    const session = internal.sessionManager.get(sessionId);
    session.process.sendInputStructured = vi.fn();
    try {
      await internal.handleClientMessage(
        { type: "input", text, sessionId, images: [{ base64: "AQID", mimeType: "image/png" }], clientMessageId: "cm-blank" },
        { readyState: OPEN_STATE, send: vi.fn() },
      );
      expect(session.history[0]).toMatchObject({ text: recorded, imageCount: 1 });
      expect(session.process.sendInputStructured.mock.calls[0][0]).toBe(recorded);
    } finally {
      bridge.close();
    }
  });

  it("does not acknowledge a legacy image as a text-only turn when the file is gone", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const internal = bridge as any;
    const ws = { readyState: OPEN_STATE, send: vi.fn() };
    const sessionId = internal.sessionManager.create("/tmp/p", {}, undefined, undefined, "codex");
    const session = internal.sessionManager.get(sessionId);
    session.process.sendInputStructured = vi.fn();
    internal.galleryStore = { getImageAsBase64: vi.fn(async () => null) };
    try {
      const input = { type: "input", text: "describe", sessionId, imageId: "photo", clientMessageId: "cm-gallery" };
      await internal.handleClientMessage(input, ws);
      expect(session.history).toHaveLength(0);
      expect(ws.send.mock.calls.map(([body]) => JSON.parse(body))).toContainEqual(
        expect.objectContaining({ type: "input_rejected", clientMessageId: "cm-gallery" }),
      );
      const image = { base64: "AQID", mimeType: "image/png" };
      internal.galleryStore.getImageAsBase64.mockResolvedValue(image);
      await internal.handleClientMessage({ ...input, clientMessageId: "cm-retry" }, ws);
      expect(session.process.sendInputStructured).toHaveBeenCalledWith(
        "describe", expect.objectContaining({ images: [image] }),
      );
      expect(session.history[0]).toMatchObject({ imageCount: 1 });
    } finally {
      bridge.close();
    }
  });

  it("rejects an input by id when Antigravity stops during replay", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const internal = bridge as any;
    const ws = { readyState: OPEN_STATE, send: vi.fn() };
    const sessionId = internal.sessionManager.create("/tmp/p", {}, undefined, undefined, "antigravity");
    const session = internal.sessionManager.get(sessionId);
    let running = true;
    session.process = Object.create(AntigravityProcess.prototype, {
      isRunning: { get: () => running },
      isReplaying: { get: () => true },
      isTurnActive: { get: () => false },
      waitUntilReady: { value: async () => { running = false; } },
      stop: { value: vi.fn() },
    });
    try {
      await internal.handleClientMessage(
        { type: "input", text: "prompt", sessionId, clientMessageId: "stopped" }, ws,
      );
      const replies = ws.send.mock.calls.map(([body]) => JSON.parse(body));
      expect(replies).toContainEqual(expect.objectContaining({
        type: "input_rejected", sessionId, clientMessageId: "stopped",
      }));
      expect(replies.some((m) => m.type === "input_ack")).toBe(false);
      expect(session.history).toHaveLength(0);
    } finally {
      bridge.close();
    }
  });

  it("rejects input for a Claude session whose query has ended", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-a",
        provider: "claude",
      },
      ws,
    );
    await Promise.resolve();

    const created = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    const sessionId = created.sessionId as string;
    const session = (bridge as any).sessionManager.get(sessionId);
    session.process.isRunning = false;
    const revisionBefore = session.historyRevision;

    ws.send.mockClear();
    await (bridge as any).handleClientMessage(
      {
        type: "input",
        sessionId,
        text: "into the void",
        clientMessageId: "cm-dead",
      },
      ws,
    );

    const sent = ws.send.mock.calls.map((c: unknown[]) =>
      JSON.parse(c[0] as string),
    );
    expect(sent.find((m: any) => m.type === "input_rejected")).toMatchObject({
      sessionId,
      clientMessageId: "cm-dead",
    });
    expect(sent.find((m: any) => m.type === "input_ack")).toBeUndefined();
    expect(session.historyRevision).toBe(revisionBefore);

    bridge.close();
  });

  it("rejects strict input when another user input exists after baseSeq", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-a",
        provider: "claude",
      },
      ws,
    );
    await Promise.resolve();

    const created = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    const sessionId = created.sessionId as string;
    const baseSeq = (bridge as any).sessionManager.get(sessionId).historyRevision;
    (bridge as any).sessionManager.appendHistory(sessionId, {
      type: "user_input",
      text: "from another client",
    });

    ws.send.mockClear();
    (bridge as any).handleClientMessage(
      {
        type: "input",
        sessionId,
        text: "offline input",
        clientMessageId: "cm-conflict",
        baseSeq,
      },
      ws,
    );

    const rejected = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "input_rejected");
    expect(rejected).toMatchObject({
      type: "input_rejected",
      sessionId,
      clientMessageId: "cm-conflict",
      reason: "conflict",
    });

    bridge.close();
  });

  it("rejects codex strict input older than canonical baseline", async () => {
    codexThreadToSessionHistoryMock.mockReturnValue([
      {
        role: "user",
        uuid: "codex:user-turn:1",
        content: [{ type: "text", text: "canonical turn" }],
      },
    ]);

    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    await (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-codex",
        provider: "codex",
      },
      ws,
    );
    await Promise.resolve();
    await Promise.resolve();

    const created = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    const sessionId = created.sessionId as string;
    const session = (bridge as any).sessionManager.get(sessionId);
    session.claudeSessionId = "thr_codex_base_seq";
    session.process.readThread.mockResolvedValue({
      id: "thr_codex_base_seq",
      turns: [],
    });

    ws.send.mockClear();
    await (bridge as any).handleClientMessage(
      {
        type: "get_history_delta",
        sessionId,
        sinceSeq: 0,
      },
      ws,
    );
    expect(session.codexCanonicalHistoryRevision).toBeGreaterThan(1);

    ws.send.mockClear();
    await (bridge as any).handleClientMessage(
      {
        type: "input",
        sessionId,
        text: "offline input",
        clientMessageId: "cm-codex-conflict",
        baseSeq: 0,
      },
      ws,
    );

    const rejected = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "input_rejected");
    expect(rejected).toMatchObject({
      type: "input_rejected",
      sessionId,
      clientMessageId: "cm-codex-conflict",
      reason: "conflict",
    });
    expect(
      ws.send.mock.calls
        .map((c: unknown[]) => JSON.parse(c[0] as string))
        .some((m: any) => m.type === "user_input"),
    ).toBe(false);

    bridge.close();
  });

  it("codex busy input is queued and included in session_list", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-codex",
        provider: "codex",
      },
      ws,
    );
    await Promise.resolve();

    const sends = ws.send.mock.calls.map((c: unknown[]) => JSON.parse(c[0] as string));
    const created = sends.find((m: any) => m.type === "system" && m.subtype === "session_created");
    expect(created).toBeDefined();
    const sessionId = created.sessionId as string;

    const session = (bridge as any).sessionManager.get(sessionId);
    session.process.isWaitingForInput = false;

    ws.send.mockClear();
    (bridge as any).handleClientMessage(
      {
        type: "input",
        sessionId,
        clientMessageId: "cm-busy-input",
        text: "while busy",
      },
      ws,
    );

    let sent = ws.send.mock.calls.map((c: unknown[]) => JSON.parse(c[0] as string));
    expect(sent.find((m: any) => m.type === "input_ack")).toMatchObject({
      type: "input_ack",
      sessionId,
      queued: true,
    });
    expect(session.queuedInput).toMatchObject({
      text: "while busy",
      clientMessageId: "cm-busy-input",
    });
    expect(session.process.sendInput).not.toHaveBeenCalled();
    (bridge as any).sendSessionList(ws);
    sent = ws.send.mock.calls.map((c: unknown[]) => JSON.parse(c[0] as string));
    const sessionList = sent.find((m: any) => m.type === "session_list");
    expect(sessionList.sessions[0].queuedInput).toMatchObject({
      text: "while busy",
    });

    bridge.close();
  });

  it("adds synthetic UUIDs to live codex user input", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-codex",
        provider: "codex",
      },
      ws,
    );
    await Promise.resolve();

    const created = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    const sessionId = created.sessionId as string;

    (bridge as any).handleClientMessage(
      {
        type: "input",
        sessionId,
        text: "first codex turn",
        clientMessageId: "cm-codex-1",
      },
      ws,
    );

    const session = (bridge as any).sessionManager.get(sessionId);
    const userInput = session.history.find((message: any) => message.type === "user_input");
    expect(userInput).toMatchObject({
      type: "user_input",
      text: "first codex turn",
      userMessageUuid: "codex:user-turn:1",
    });
    const echoedUserInput = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find(
        (m: any) =>
          m.type === "user_input" && m.clientMessageId === "cm-codex-1",
      );
    expect(echoedUserInput).toMatchObject({
      type: "user_input",
      sessionId,
      text: "first codex turn",
      userMessageUuid: "codex:user-turn:1",
      clientMessageId: "cm-codex-1",
    });

    bridge.close();
  });

  it("broadcasts accepted codex user input with UUID to other connected clients", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;
    const otherWs = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;
    (bridge as any).wss.clients.add(ws);
    (bridge as any).wss.clients.add(otherWs);

    (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-codex",
        provider: "codex",
      },
      ws,
    );
    await Promise.resolve();

    const created = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    const sessionId = created.sessionId as string;

    ws.send.mockClear();
    otherWs.send.mockClear();
    (bridge as any).handleClientMessage(
      {
        type: "input",
        sessionId,
        text: "codex from mac",
        clientMessageId: "cm-mac-1",
      },
      ws,
    );

    const peerMessages = otherWs.send.mock.calls.map((c: unknown[]) =>
      JSON.parse(c[0] as string),
    );
    expect(peerMessages.find((m: any) => m.type === "user_input")).toMatchObject({
      type: "user_input",
      sessionId,
      text: "codex from mac",
      clientMessageId: "cm-mac-1",
      userMessageUuid: "codex:user-turn:1",
      historySeq: expect.any(Number),
    });

    bridge.close();
  });

  it.each([1, 2])("rewinds codex before user turn %s using a new thread", async (target) => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;
    getCodexSessionHistoryMock.mockResolvedValue([
      {
        role: "user",
        uuid: "codex:user-turn:1",
        content: [{ type: "text", text: "first codex turn" }],
      },
    ]);

    (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-codex",
        provider: "codex",
      },
      ws,
    );
    await Promise.resolve();

    const created = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    const sessionId = created.sessionId as string;
    const session = (bridge as any).sessionManager.get(sessionId);
    session.claudeSessionId = "thread-rollback";
    session.process.sessionId = "thread-rollback";
    session.pastMessages = [
      {
        role: "user",
        uuid: "codex:user-turn:1",
        content: [{ type: "text", text: "first codex turn" }],
      },
      {
        role: "assistant",
        content: [{ type: "text", text: "first answer" }],
      },
      {
        role: "user",
        uuid: "codex:user-turn:2",
        content: [{ type: "text", text: "second codex turn" }],
      },
    ];
    const forkThread = session.process.forkThreadAtUserTurn;
    session.process.archiveThread = vi.fn(async () => {});

    ws.send.mockClear();
    await (bridge as any).handleClientMessage(
      {
        type: "rewind",
        sessionId,
        targetUuid: `codex:user-turn:${target}`,
        mode: "conversation",
      },
      ws,
    );
    await vi.waitFor(() => {
      expect(
        ws.send.mock.calls.some((c: unknown[]) =>
          String(c[0]).includes('"rewind_result"'),
        ),
      ).toBe(true);
    });

    // Like Codex App's edit-and-resend, the old thread leaves history.
    expect(session.process.archiveThread).toHaveBeenCalledWith("thread-rollback");
    if (target === 1) expect(forkThread).not.toHaveBeenCalled();
    else expect(forkThread).toHaveBeenCalledWith(1);
    expect(getCodexSessionHistoryMock).not.toHaveBeenCalled();

    const sends = ws.send.mock.calls.map((c: unknown[]) => JSON.parse(c[0] as string));
    expect(sends.find((m: any) => m.type === "rewind_result")).toMatchObject({
      success: true,
      mode: "conversation",
    });
    const newCreated = sends.find(
      (m: any) => m.type === "system" && m.subtype === "session_created",
    );
    expect(newCreated).toMatchObject({
      provider: "codex",
      projectPath: resolve("/tmp/project-codex"),
      sourceSessionId: sessionId,
    });
    const newSession = (bridge as any).sessionManager.get(newCreated.sessionId);
    expect(newSession.codexOptions.threadId).toBe(target === 1 ? undefined : "thread-forked");
    expect(newSession.pastMessages.filter((m: any) => m.role === "user")).toHaveLength(target - 1);

    bridge.close();
  });

  describe("edit_message", () => {
    const start = async (bridge: any, ws: any) => {
      bridge.handleClientMessage(
        { type: "start", projectPath: "/tmp/edit-test", provider: "claude" },
        ws,
      );
      await Promise.resolve();
      const created = ws.send.mock.calls
        .map((c: unknown[]) => JSON.parse(c[0] as string))
        .find((m: any) => m.type === "system" && m.subtype === "session_created");
      ws.send.mockClear();
      return created.sessionId as string;
    };

    it("rewinds in place, then sends the edited text as new input", async () => {
      const bridge = new BridgeWebSocketServer({ server: httpServer });
      const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
      const sessionId = await start(bridge, ws);
      const manager = (bridge as any).sessionManager;
      const handle = vi.spyOn(bridge as any, "handleClientMessage");

      await (bridge as any).handleClientMessage(
        { type: "edit_message", sessionId, targetUuid: "u2", text: "fixed", clientMessageId: "c1" },
        ws,
      );

      expect(manager.rewindInPlace).toHaveBeenCalledWith(sessionId, "u2");
      expect(handle).toHaveBeenCalledWith(
        { type: "input", sessionId, text: "fixed", clientMessageId: "c1" },
        ws,
      );
      bridge.close();
    });

    it("keeps the files attached to the edited message", async () => {
      const bridge = new BridgeWebSocketServer({ server: httpServer });
      const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
      const sessionId = await start(bridge, ws);
      const manager = (bridge as any).sessionManager;
      const block = "[sozoro attachments]\nNote\n- /a/f/i/a.csv (1 bytes, kept until 2027-01-30T00:00:00.000Z)";
      manager.get(sessionId).history = [{ type: "user_input", text: `typo\n\n${block}`, userMessageUuid: "u2" }];
      const handle = vi.spyOn(bridge as any, "handleClientMessage");

      await (bridge as any).handleClientMessage(
        { type: "edit_message", sessionId, targetUuid: "u2", text: "fixed", clientMessageId: "c1" },
        ws,
      );

      expect(handle).toHaveBeenCalledWith(
        { type: "input", sessionId, text: `fixed\n\n${block}`, clientMessageId: "c1" },
        ws,
      );
      bridge.close();
    });

    it("refuses while a turn is running", async () => {
      const bridge = new BridgeWebSocketServer({ server: httpServer });
      const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
      const sessionId = await start(bridge, ws);
      const manager = (bridge as any).sessionManager;
      manager.get(sessionId).status = "running";

      await (bridge as any).handleClientMessage(
        { type: "edit_message", sessionId, targetUuid: "u2", text: "fixed" },
        ws,
      );

      expect(manager.rewindInPlace).not.toHaveBeenCalled();
      const sends = ws.send.mock.calls.map((c: unknown[]) => JSON.parse(c[0] as string));
      expect(sends).toContainEqual(
        expect.objectContaining({ type: "error", errorCode: "edit_message_failed" }),
      );
      bridge.close();
    });

    it("reports a failed rewind without sending input", async () => {
      const bridge = new BridgeWebSocketServer({ server: httpServer });
      const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
      const sessionId = await start(bridge, ws);
      const manager = (bridge as any).sessionManager;
      manager.rewindInPlace.mockRejectedValueOnce(new Error("Rewind target not found"));
      const handle = vi.spyOn(bridge as any, "handleClientMessage");

      await (bridge as any).handleClientMessage(
        { type: "edit_message", sessionId, targetUuid: "zz", text: "fixed" },
        ws,
      );

      expect(handle).toHaveBeenCalledTimes(1);
      const sends = ws.send.mock.calls.map((c: unknown[]) => JSON.parse(c[0] as string));
      expect(sends).toContainEqual(
        expect.objectContaining({
          type: "error",
          errorCode: "edit_message_failed",
          message: "Rewind target not found",
        }),
      );
      bridge.close();
    });
  });

  it("forks codex conversation directly at a target turn", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-codex",
        provider: "codex",
      },
      ws,
    );
    await Promise.resolve();

    const created = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    const sessionId = created.sessionId as string;
    const session = (bridge as any).sessionManager.get(sessionId);
    session.process.sessionId = "thread-source";
    // The fork runs in a throwaway app-server that must release the forked
    // thread before the new session resumes it.
    const forker = {
      forkThreadAtUserTurn: vi.fn().mockResolvedValue({
        threadId: "thread-forked",
        thread: { id: "thread-forked", turns: [] },
      }),
      stop: vi.fn(),
      waitForShutdown: vi.fn(async () => {}),
    };
    vi.spyOn(bridge as any, "createStandaloneCodexProcess").mockResolvedValue(forker);
    session.history = [
      {
        type: "user_input",
        text: "first codex turn",
        userMessageUuid: "codex:user-turn:1",
      },
      {
        type: "assistant",
        message: {
          id: "a1",
          role: "assistant",
          content: [{ type: "text", text: "first answer" }],
          model: "",
        },
      },
      {
        type: "user_input",
        text: "second codex turn",
        userMessageUuid: "codex:user-turn:2",
      },
      {
        type: "assistant",
        message: { id: "a2", role: "assistant", content: [], model: "" },
      },
    ];

    ws.send.mockClear();
    await (bridge as any).handleClientMessage(
      {
        type: "fork",
        sessionId,
        targetUuid: "codex:user-turn:1",
      },
      ws,
    );
    await Promise.resolve();
    await Promise.resolve();
    await Promise.resolve();
    await Promise.resolve();

    expect(session.process.forkThreadAtUserTurn).not.toHaveBeenCalled();
    expect(forker.forkThreadAtUserTurn).toHaveBeenCalledWith(1, "thread-source");
    expect(forker.stop).toHaveBeenCalled();
    expect(forker.waitForShutdown).toHaveBeenCalled();
    expect(getCodexSessionHistoryMock).not.toHaveBeenCalled();

    const sends = ws.send.mock.calls.map((c: unknown[]) => JSON.parse(c[0] as string));
    const newCreated = sends.find(
      (m: any) => m.type === "system" && m.subtype === "session_created",
    );
    expect(newCreated).toMatchObject({
      provider: "codex",
      projectPath: resolve("/tmp/project-codex"),
      sourceSessionId: sessionId,
    });
    const oldSession = (bridge as any).sessionManager.get(sessionId);
    expect(oldSession).toBeDefined();
    const newSession = (bridge as any).sessionManager.get(newCreated.sessionId);
    expect(newSession.codexOptions).toMatchObject({ threadId: "thread-forked" });
    expect(newSession.pastMessages).toMatchObject([
      {
        role: "user",
        uuid: "codex:user-turn:1",
        content: [{ type: "text", text: "first codex turn" }],
      },
      {
        role: "assistant",
        uuid: undefined,
        content: [{ type: "text", text: "first answer" }],
      },
    ]);

    bridge.close();
  });

  describe("claude fork from an assistant message", () => {
    async function startClaude() {
      const bridge = new BridgeWebSocketServer({ server: httpServer });
      const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
      (bridge as any).handleClientMessage(
        { type: "start", projectPath: "/tmp/project-claude", provider: "claude" },
        ws,
      );
      await Promise.resolve();
      const created = ws.send.mock.calls
        .map((c: unknown[]) => JSON.parse(c[0] as string))
        .find(
          (m: any) => m.type === "system" && m.subtype === "session_created",
        );
      const sessionId = created.sessionId as string;
      const session = (bridge as any).sessionManager.get(sessionId);
      session.claudeSessionId = "claude-source";
      session.process.settings = { model: "opus", effort: "xhigh" };
      session.process.permissionMode = "acceptEdits";
      ws.send.mockClear();
      return { bridge, ws, sessionId, session };
    }

    async function flush() {
      for (let i = 0; i < 6; i++) await Promise.resolve();
    }

    it("creates a forked session that keeps the source", async () => {
      const { bridge, ws, sessionId } = await startClaude();
      getSessionHistoryMock.mockResolvedValueOnce([
        { role: "user", uuid: "u1", content: [{ type: "text", text: "one" }] },
        { role: "assistant", uuid: "a1", content: [{ type: "text", text: "1" }] },
        { role: "user", uuid: "u2", content: [{ type: "text", text: "two" }] },
        { role: "assistant", uuid: "a2", content: [{ type: "text", text: "2" }] },
      ]);

      await (bridge as any).handleClientMessage(
        { type: "fork", sessionId, targetUuid: "a1" },
        ws,
      );
      await flush();

      expect(getSessionHistoryMock).toHaveBeenCalledWith("claude-source");
      const newCreated = ws.send.mock.calls
        .map((c: unknown[]) => JSON.parse(c[0] as string))
        .find(
          (m: any) => m.type === "system" && m.subtype === "session_created",
        );
      expect(newCreated).toMatchObject({
        provider: "claude",
        sourceSessionId: sessionId,
        forked: true,
      });
      expect((bridge as any).sessionManager.get(sessionId)).toBeDefined();
      const forked = (bridge as any).sessionManager.get(newCreated.sessionId);
      expect(forked.startOptions).toMatchObject({
        sessionId: "claude-source",
        forkSession: true,
        resumeSessionAt: "a1",
        permissionMode: "acceptEdits",
        model: "opus",
        effort: "xhigh",
      });
      expect(forked.pastMessages.map((m: any) => m.uuid)).toEqual(["u1", "a1"]);
      bridge.close();
    });

    it("rejects unknown targets and running sessions", async () => {
      const { bridge, ws, sessionId, session } = await startClaude();
      getSessionHistoryMock.mockResolvedValueOnce([
        { role: "user", uuid: "u1", content: [] },
      ]);
      await (bridge as any).handleClientMessage(
        { type: "fork", sessionId, targetUuid: "u1" },
        ws,
      );
      await flush();
      expect(JSON.parse(ws.send.mock.calls.at(-1)?.[0] as string)).toMatchObject({
        type: "error",
        errorCode: "fork_failed",
        message: "Fork target not found in the Claude transcript",
      });

      session.status = "running";
      ws.send.mockClear();
      await (bridge as any).handleClientMessage(
        { type: "fork", sessionId, targetUuid: "a1" },
        ws,
      );
      await flush();
      expect(JSON.parse(ws.send.mock.calls.at(-1)?.[0] as string)).toMatchObject({
        errorCode: "fork_failed",
        message: "Cannot fork while Claude is running",
      });
      bridge.close();
    });

    it("rejects Claude fork when targetUuid is omitted", async () => {
      const { bridge, ws, sessionId } = await startClaude();
      await (bridge as any).handleClientMessage(
        { type: "fork", sessionId },
        ws,
      );
      await flush();
      expect(JSON.parse(ws.send.mock.calls.at(-1)?.[0] as string)).toMatchObject({
        type: "error",
        sessionId,
        errorCode: "fork_failed",
        message: "Fork target UUID is required for Claude sessions",
      });
      bridge.close();
    });
  });

  describe("Antigravity fork", () => {
    const flush = () => new Promise<void>((r) => setTimeout(r, 0));

    async function setupAntigravity(options?: {
      detectAntigravity?: boolean;
      supportsFork?: boolean;
      forkResult?: { sessionId: string; state: Record<string, unknown> };
    }) {
      const dir = mkdtempSync(join(tmpdir(), "ccpocket-agy-fork-"));
      const store = new AntigravityStore(dir);
      await store.setModel("agy-source-1", "gemini-3.8-flash-high");
      await store.setPermissionMode("agy-source-1", "plan", "acceptEdits");
      await store.addCompaction("agy-source-1", {
        afterUserTurns: 1,
        id: "cmp-fork-1",
        timestamp: "2026-12-08T00:00:00Z",
        trigger: "manual",
      });
      await store.setPermissionGrants("agy-source-1", {
        allowEdits: true,
        commands: ["prefix:git status"],
      });

      const bridge = new BridgeWebSocketServer({
        server: httpServer,
        detectAntigravity: async () => options?.detectAntigravity ?? true,
        antigravityStore: store,
      });
      await (bridge as any).refreshAcpAvailability();
      const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;

      const sessionId = (bridge as any).sessionManager.create(
        dir,
        {},
        undefined,
        undefined,
        "antigravity",
        undefined,
        undefined,
        { sessionId: "agy-source-1" },
      );
      const session = (bridge as any).sessionManager.get(sessionId);
      const forkSession = vi.fn(
        async () =>
          options?.forkResult ?? {
            sessionId: "agy-forked-2",
            state: {
              model: "gemini-3.8-flash-high",
              models: [],
              permissionMode: "default",
              permissionModes: ["default", "acceptEdits", "auto", "plan"],
            },
          },
      );
      const agyProc = Object.create(AntigravityProcess.prototype) as any;
      Object.defineProperties(agyProc, {
        status: { value: "idle", writable: true, configurable: true },
        isRunning: { value: true, writable: true, configurable: true },
        isReady: { value: true, writable: true, configurable: true },
        isTurnActive: { value: false, writable: true, configurable: true },
        sessionId: { value: "agy-source-1", writable: true, configurable: true },
        model: {
          value: "gemini-3.8-flash-high",
          writable: true,
          configurable: true,
        },
        permissionMode: { value: "plan", writable: true, configurable: true },
        currentModeBeforePlan: {
          value: "acceptEdits",
          writable: true,
          configurable: true,
        },
        additionalDirectories: {
          value: ["/extra/root"],
          writable: true,
          configurable: true,
        },
        supportsFork: {
          value: options?.supportsFork ?? true,
          writable: true,
          configurable: true,
        },
        settings: {
          value: {
            model: "gemini-3.8-flash-high",
            models: [],
            modelOptions: [],
            thoughtLevels: [],
            permissionMode: "plan",
            permissionModes: [
              "default",
              "acceptEdits",
              "auto",
              "plan",
              "bypassPermissions",
            ],
            authMode: "login",
            supportsFork: options?.supportsFork ?? true,
          },
          writable: true,
          configurable: true,
        },
        forkSession: { value: forkSession, writable: true, configurable: true },
        waitUntilReady: {
          value: vi.fn(async () => {}),
          writable: true,
          configurable: true,
        },
        stop: { value: vi.fn(), writable: true, configurable: true },
      });
      session.process = agyProc;
      session.status = "idle";
      session.claudeSessionId = "agy-source-1";
      session.history = [
        { type: "user_input", text: "Hello Antigravity", userMessageUuid: "u1" },
        {
          type: "assistant",
          message: {
            id: "a1",
            role: "assistant",
            model: "gemini-3.8-flash-high",
            content: [{ type: "text", text: "Hi from Antigravity!" }],
          },
        },
      ];
      session.acpTranscript = [
        { role: "user", uuid: "u1", content: "Hello Antigravity" },
        {
          role: "assistant",
          content: [{ type: "text", text: "Hi from Antigravity!" }],
        },
      ];

      return {
        dir,
        store,
        bridge,
        ws,
        sessionId,
        session,
        agyProc,
        forkSession,
        cleanup: () => {
          bridge.close();
          rmSync(dir, { recursive: true, force: true });
        },
      };
    }

    it("advertises antigravity_fork_v1 only when agy is available", async () => {
      const availableBridge = new BridgeWebSocketServer({
        server: httpServer,
        detectAntigravity: async () => true,
      });
      await (availableBridge as any).refreshAcpAvailability();
      expect((availableBridge as any).protocolCapabilities()).toContain(
        "antigravity_fork_v1",
      );
      availableBridge.close();

      const unavailableBridge = new BridgeWebSocketServer({
        server: httpServer,
        detectAntigravity: async () => false,
      });
      await (unavailableBridge as any).refreshAcpAvailability();
      expect((unavailableBridge as any).protocolCapabilities()).not.toContain(
        "antigravity_fork_v1",
      );
      unavailableBridge.close();
    });

    it("forks from the tail, preserves source session, copies store metadata and history, and emits session_created", async () => {
      const ctx = await setupAntigravity();
      try {
        await (ctx.bridge as any).handleClientMessage(
          { type: "fork", sessionId: ctx.sessionId },
          ctx.ws,
        );

        let sent: any[] = [];
        let created: any;
        await vi.waitFor(() => {
          sent = ctx.ws.send.mock.calls.map((c: unknown[]) =>
            JSON.parse(c[0] as string),
          );
          created = sent.find(
            (m: any) => m.type === "system" && m.subtype === "session_created",
          );
          expect(created).toBeDefined();
        });

        expect(ctx.forkSession).toHaveBeenCalledTimes(1);
        expect(created).toMatchObject({
          type: "system",
          subtype: "session_created",
          provider: "antigravity",
          projectPath: ctx.dir,
          permissionMode: "plan",
          sourceSessionId: ctx.sessionId,
          forked: true,
        });
        expect(sent.some((m: any) => m.type === "session_list")).toBe(true);

        // Also verify buildSessionCreatedMessage includes antigravity settings only when ready.
        const createdWithAgySettings = (ctx.bridge as any).buildSessionCreatedMessage({
          sessionId: ctx.sessionId,
          provider: "antigravity",
          projectPath: ctx.dir,
          session: ctx.session,
          permissionMode: "plan",
          sourceSessionId: "src-1",
          forked: true,
        });
        expect(createdWithAgySettings.antigravity).toMatchObject({
          model: "gemini-3.8-flash-high",
          supportsFork: true,
        });
        expect(createdWithAgySettings.model).toBe("gemini-3.8-flash-high");

        ctx.agyProc.isReady = false;
        const createdBeforeReady = (ctx.bridge as any).buildSessionCreatedMessage({
          sessionId: ctx.sessionId,
          provider: "antigravity",
          projectPath: ctx.dir,
          session: ctx.session,
          permissionMode: "plan",
        });
        expect(createdBeforeReady.antigravity).toBeUndefined();
        expect(createdBeforeReady.model).toBeUndefined();
        ctx.agyProc.isReady = true;

        // Source session keeps running untouched.
        expect((ctx.bridge as any).sessionManager.get(ctx.sessionId)).toBeDefined();
        expect(ctx.agyProc.stop).not.toHaveBeenCalled();

        // Forked session receives provider session ID, inherited options, and history.
        const forkedSession = (ctx.bridge as any).sessionManager.get(
          created.sessionId,
        );
        expect(forkedSession).toBeDefined();
        expect(forkedSession.claudeSessionId).toBe("agy-forked-2");
        expect(forkedSession.antigravityOptions).toMatchObject({
          sessionId: "agy-forked-2",
          model: "gemini-3.8-flash-high",
          permissionMode: "plan",
          modeBeforePlan: "acceptEdits",
          additionalDirectories: ["/extra/root"],
          permissionGrants: {
            allowEdits: true,
            commands: ["prefix:git status"],
          },
        });
        expect(forkedSession.history).toHaveLength(2);
        expect(forkedSession.acpTranscript).toHaveLength(2);

        // Store metadata copied for future resumes.
        const storedFork = ctx.store.get("agy-forked-2");
        expect(storedFork).toMatchObject({
          model: "gemini-3.8-flash-high",
          permissionMode: "plan",
          modeBeforePlan: "acceptEdits",
          permissionGrants: {
            allowEdits: true,
            commands: ["prefix:git status"],
          },
        });
        expect(storedFork?.compactions).toHaveLength(1);
      } finally {
        ctx.cleanup();
      }
    });

    it("rejects non-empty targetUuid, unsupported agy, running sessions, and queued input", async () => {
      const ctx = await setupAntigravity();
      try {
        // 1. Non-empty targetUuid rejected (tail-only fork)
        await (ctx.bridge as any).handleClientMessage(
          { type: "fork", sessionId: ctx.sessionId, targetUuid: "u1" },
          ctx.ws,
        );
        await flush();
        expect(JSON.parse(ctx.ws.send.mock.calls.at(-1)?.[0] as string)).toMatchObject({
          type: "error",
          sessionId: ctx.sessionId,
          errorCode: "fork_failed",
          message: expect.stringMatching(/end of the conversation/i),
        });

        // 2. Running session rejected
        ctx.session.status = "running";
        ctx.ws.send.mockClear();
        await (ctx.bridge as any).handleClientMessage(
          { type: "fork", sessionId: ctx.sessionId },
          ctx.ws,
        );
        await flush();
        expect(JSON.parse(ctx.ws.send.mock.calls.at(-1)?.[0] as string)).toMatchObject({
          type: "error",
          sessionId: ctx.sessionId,
          errorCode: "fork_failed",
          message: "Cannot fork while Antigravity is running",
        });
        ctx.session.status = "idle";

        // 3. Queued input rejected
        ctx.session.queuedInput = { itemId: "q1", text: "next", createdAt: "2026-12-08T00:00:00Z" };
        ctx.ws.send.mockClear();
        await (ctx.bridge as any).handleClientMessage(
          { type: "fork", sessionId: ctx.sessionId },
          ctx.ws,
        );
        await flush();
        expect(JSON.parse(ctx.ws.send.mock.calls.at(-1)?.[0] as string)).toMatchObject({
          type: "error",
          sessionId: ctx.sessionId,
          errorCode: "fork_failed",
          message: "Cannot fork while Antigravity has queued input",
        });
        ctx.session.queuedInput = undefined;

        // 4. Older agy lacking sessionCapabilities.fork rejected clearly
        ctx.agyProc.supportsFork = false;
        ctx.ws.send.mockClear();
        await (ctx.bridge as any).handleClientMessage(
          { type: "fork", sessionId: ctx.sessionId },
          ctx.ws,
        );
        await flush();
        expect(JSON.parse(ctx.ws.send.mock.calls.at(-1)?.[0] as string)).toMatchObject({
          type: "error",
          sessionId: ctx.sessionId,
          errorCode: "fork_failed",
          message: expect.stringMatching(/does not support session fork/i),
        });
        expect(ctx.forkSession).not.toHaveBeenCalled();
      } finally {
        ctx.cleanup();
      }
    });

    it("destroys the new session and keeps the source session if attaching the fork fails", async () => {
      const ctx = await setupAntigravity();
      try {
        const origCreate = (ctx.bridge as any).sessionManager.create.bind(
          (ctx.bridge as any).sessionManager,
        );
        let createdId: string | undefined;
        vi.spyOn((ctx.bridge as any).sessionManager, "create").mockImplementation(
          (...args: unknown[]) => {
            createdId = origCreate(...args);
            const created = (ctx.bridge as any).sessionManager.get(createdId);
            created.process.waitUntilReady = vi.fn(async () => {
              throw new Error("session/load failed");
            });
            return createdId!;
          },
        );
        const destroySpy = vi.spyOn((ctx.bridge as any).sessionManager, "destroy");

        await (ctx.bridge as any).handleClientMessage(
          { type: "fork", sessionId: ctx.sessionId },
          ctx.ws,
        );

        await vi.waitFor(() => {
          expect(createdId).toBeDefined();
          expect(destroySpy).toHaveBeenCalledWith(createdId);
          expect(
            JSON.parse(ctx.ws.send.mock.calls.at(-1)?.[0] as string),
          ).toMatchObject({
            type: "error",
            sessionId: ctx.sessionId,
            errorCode: "fork_failed",
            message: "session/load failed",
          });
        });
        expect((ctx.bridge as any).sessionManager.get(ctx.sessionId)).toBeDefined();
      } finally {
        ctx.cleanup();
      }
    });
  });

  it("rejects codex code rewind modes", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-codex",
        provider: "codex",
      },
      ws,
    );
    await Promise.resolve();

    const created = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    ws.send.mockClear();

    await (bridge as any).handleClientMessage(
      {
        type: "rewind",
        sessionId: created.sessionId,
        targetUuid: "codex:user-turn:1",
        mode: "code",
      },
      ws,
    );

    const result = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "rewind_result");
    expect(result).toMatchObject({
      success: false,
      mode: "code",
      error: "Codex only supports conversation rewind",
    });

    bridge.close();
  });

  it("codex busy input is rejected when the queue is full", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-codex",
        provider: "codex",
      },
      ws,
    );
    await Promise.resolve();

    const created = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    const sessionId = created.sessionId as string;
    const session = (bridge as any).sessionManager.get(sessionId);
    session.process.isWaitingForInput = false;
    session.queuedInput = {
      itemId: "queued-1",
      text: "already queued",
      createdAt: new Date().toISOString(),
    };

    ws.send.mockClear();
    (bridge as any).handleClientMessage(
      {
        type: "input",
        sessionId,
        text: "second",
      },
      ws,
    );

    const last = JSON.parse(ws.send.mock.calls.at(-1)?.[0] as string);
    expect(last).toMatchObject({
      type: "input_rejected",
      sessionId,
      reason: "Queue is full",
    });
    expect(session.process.sendInput).not.toHaveBeenCalled();

    bridge.close();
  });

  it("updates and cancels codex queued input", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-codex",
        provider: "codex",
      },
      ws,
    );
    await Promise.resolve();

    const created = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    const sessionId = created.sessionId as string;
    const session = (bridge as any).sessionManager.get(sessionId);
    session.queuedInput = {
      itemId: "queued-1",
      text: "original",
      createdAt: new Date().toISOString(),
    };

    (bridge as any).handleClientMessage(
      {
        type: "update_queued_input",
        sessionId,
        itemId: "queued-1",
        text: "edited",
      },
      ws,
    );
    expect(session.queuedInput.text).toBe("edited");

    (bridge as any).handleClientMessage(
      {
        type: "cancel_queued_input",
        sessionId,
        itemId: "queued-1",
      },
      ws,
    );
    expect(session.queuedInput).toBeUndefined();

    bridge.close();
  });

  it("steers codex queued input and clears the queue", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;
    const otherWs = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;
    (bridge as any).wss.clients.add(ws);
    (bridge as any).wss.clients.add(otherWs);

    (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-codex",
        provider: "codex",
      },
      ws,
    );
    await Promise.resolve();

    const created = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    const sessionId = created.sessionId as string;
    const session = (bridge as any).sessionManager.get(sessionId);
    session.queuedInput = {
      itemId: "queued-1",
      text: "steer now",
      createdAt: new Date().toISOString(),
      userMessageUuid: "codex:user-turn:1",
      skills: [{ name: "skill", path: "/skills/skill" }],
    };
    ws.send.mockClear();
    otherWs.send.mockClear();

    await (bridge as any).handleClientMessage(
      {
        type: "steer_queued_input",
        sessionId,
        itemId: "queued-1",
      },
      ws,
    );

    expect(session.process.steerInputStructured).toHaveBeenCalledWith(
      "steer now",
      {
        images: undefined,
        skills: [{ name: "skill", path: "/skills/skill" }],
        mentions: undefined,
      },
    );
    expect(session.queuedInput).toBeUndefined();
    const peerMessages = otherWs.send.mock.calls.map((c: unknown[]) =>
      JSON.parse(c[0] as string),
    );
    expect(peerMessages.find((m: any) => m.type === "user_input")).toMatchObject({
      type: "user_input",
      sessionId,
      text: "steer now",
      userMessageUuid: "codex:user-turn:1",
      historySeq: expect.any(Number),
    });

    bridge.close();
  });

  it("keeps codex queued input when steer fails", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-codex",
        provider: "codex",
      },
      ws,
    );
    await Promise.resolve();

    const created = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    const sessionId = created.sessionId as string;
    const session = (bridge as any).sessionManager.get(sessionId);
    session.queuedInput = {
      itemId: "queued-1",
      text: "steer now",
      createdAt: new Date().toISOString(),
    };
    session.process.steerInputStructured.mockRejectedValueOnce(
      new Error("No active Codex turn to steer"),
    );

    ws.send.mockClear();
    await (bridge as any).handleClientMessage(
      {
        type: "steer_queued_input",
        sessionId,
        itemId: "queued-1",
      },
      ws,
    );

    expect(session.queuedInput?.text).toBe("steer now");
    const error = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "error");
    expect(error).toMatchObject({
      type: "error",
      errorCode: "queued_input_steer_failed",
    });

    bridge.close();
  });

  it("steers claude queued input into the running turn", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;
    (bridge as any).wss.clients.add(ws);

    (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-claude",
        provider: "claude",
      },
      ws,
    );
    await Promise.resolve();

    const created = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    const sessionId = created.sessionId as string;
    const session = (bridge as any).sessionManager.get(sessionId);
    session.queuedInput = {
      itemId: "queued-1",
      text: "steer claude",
      createdAt: new Date().toISOString(),
    };

    ws.send.mockClear();
    await (bridge as any).handleClientMessage(
      {
        type: "steer_queued_input",
        sessionId,
        itemId: "queued-1",
      },
      ws,
    );

    expect(session.process.steerInput).toHaveBeenCalledWith(
      "steer claude",
      undefined,
    );
    expect(session.process.steerInputStructured).not.toHaveBeenCalled();
    expect(session.queuedInput).toBeUndefined();

    bridge.close();
  });

  it("steers waiting session messages via steer_session_messages and reports errors", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const manager = (bridge as any).sessionManager;
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
    (bridge as any).wss.clients.add(ws);

    (bridge as any).handleClientMessage(
      { type: "start", projectPath: "/tmp/project-sm", provider: "claude" },
      ws,
    );
    await Promise.resolve();
    const created = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    const sessionId = created.sessionId as string;

    manager.steerSessionMessages = vi
      .fn()
      .mockResolvedValueOnce({ ok: true })
      .mockResolvedValueOnce({ ok: false, error: "Waiting message not found." })
      .mockResolvedValueOnce({ ok: false, error: "Session is waiting for approval." });

    ws.send.mockClear();
    await (bridge as any).handleClientMessage(
      { type: "steer_session_messages", sessionId, itemId: "m1" },
      ws,
    );
    expect(manager.steerSessionMessages).toHaveBeenCalledWith(sessionId, "m1");
    expect(
      ws.send.mock.calls
        .map((c: unknown[]) => JSON.parse(c[0] as string))
        .some((m: any) => m.type === "session_list"),
    ).toBe(true);

    // Asking to steer a missing message reports session_message_not_found.
    ws.send.mockClear();
    await (bridge as any).handleClientMessage(
      { type: "steer_session_messages", sessionId, itemId: "missing" },
      ws,
    );
    expect(
      ws.send.mock.calls
        .map((c: unknown[]) => JSON.parse(c[0] as string))
        .find((m: any) => m.type === "error"),
    ).toMatchObject({
      type: "error",
      sessionId,
      errorCode: "session_message_not_found",
    });

    // Other steer failures report session_message_steer_failed.
    ws.send.mockClear();
    await (bridge as any).handleClientMessage(
      { type: "steer_session_messages", sessionId },
      ws,
    );
    expect(
      ws.send.mock.calls
        .map((c: unknown[]) => JSON.parse(c[0] as string))
        .find((m: any) => m.type === "error"),
    ).toMatchObject({
      type: "error",
      sessionId,
      errorCode: "session_message_steer_failed",
    });

    bridge.close();
  });

  it("changes Claude model, effort and fast mode mid-session", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
    (bridge as any).wss.clients.add(ws);
    (bridge as any).handleClientMessage(
      { type: "start", projectPath: "/tmp/project-claude", provider: "claude" },
      ws,
    );
    await Promise.resolve();
    const created = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    const sessionId = created.sessionId as string;
    const session = (bridge as any).sessionManager.get(sessionId);
    ws.send.mockClear();

    await (bridge as any).handleClientMessage(
      {
        type: "set_claude_settings",
        sessionId,
        model: "opus",
        effort: "xhigh",
        fastMode: true,
      },
      ws,
    );

    expect(session.process.updateSettings).toHaveBeenCalledWith({
      model: "opus",
      effort: "xhigh",
      fastMode: true,
    });
    const messages = ws.send.mock.calls.map((c: unknown[]) =>
      JSON.parse(c[0] as string),
    );
    expect(
      messages.find(
        (m: any) => m.type === "system" && m.subtype === "claude_settings",
      ),
    ).toMatchObject({
      sessionId,
      provider: "claude",
      model: "opus",
      effort: "xhigh",
      fastMode: true,
    });
    bridge.close();
  });

  it("reports rejected Claude settings and re-sends current settings", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
    (bridge as any).handleClientMessage(
      { type: "start", projectPath: "/tmp/project-claude", provider: "claude" },
      ws,
    );
    await Promise.resolve();
    const created = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    const sessionId = created.sessionId as string;
    const session = (bridge as any).sessionManager.get(sessionId);
    session.process.updateSettings.mockRejectedValueOnce(new Error("nope"));
    ws.send.mockClear();

    await (bridge as any).handleClientMessage(
      { type: "set_claude_settings", sessionId, model: "haiku" },
      ws,
    );

    const messages = ws.send.mock.calls.map((c: unknown[]) =>
      JSON.parse(c[0] as string),
    );
    expect(messages.find((m: any) => m.type === "error")).toMatchObject({
      errorCode: "set_claude_settings_rejected",
    });
    expect(
      messages.find(
        (m: any) => m.type === "system" && m.subtype === "claude_settings",
      ),
    ).toMatchObject({ model: "sonnet", effort: "high", fastMode: false });
    bridge.close();
  });

  it("rejects set_claude_settings for codex sessions", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
    (bridge as any).handleClientMessage(
      { type: "start", projectPath: "/tmp/project-codex", provider: "codex" },
      ws,
    );
    await Promise.resolve();
    const created = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    ws.send.mockClear();
    await (bridge as any).handleClientMessage(
      {
        type: "set_claude_settings",
        sessionId: created.sessionId,
        effort: "low",
      },
      ws,
    );
    expect(JSON.parse(ws.send.mock.calls.at(-1)?.[0] as string)).toMatchObject({
      type: "error",
      errorCode: "set_claude_settings_unsupported",
    });
    bridge.close();
  });

  describe("claude input delivery while a turn is active", () => {
    async function startBusyClaude() {
      const bridge = new BridgeWebSocketServer({ server: httpServer });
      const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
      (bridge as any).wss.clients.add(ws);
      (bridge as any).handleClientMessage(
        { type: "start", projectPath: "/tmp/project-claude", provider: "claude" },
        ws,
      );
      await Promise.resolve();
      const created = ws.send.mock.calls
        .map((c: unknown[]) => JSON.parse(c[0] as string))
        .find(
          (m: any) => m.type === "system" && m.subtype === "session_created",
        );
      const sessionId = created.sessionId as string;
      const session = (bridge as any).sessionManager.get(sessionId);
      session.process.isTurnActive = true;
      session.process.dispatchInput = vi.fn(() => ({
        queued: true,
        shouldInterrupt: true,
      }));
      ws.send.mockClear();
      return { bridge, ws, sessionId, session };
    }

    function sent(ws: any) {
      return ws.send.mock.calls.map((c: unknown[]) =>
        JSON.parse(c[0] as string),
      );
    }

    it.each(["claude", "codex"])("queues %s input during a usage limit even with steer selected", async (provider) => {
      const { bridge, ws, sessionId, session } = await startBusyClaude();
      session.provider = provider;
      session.process.isTurnActive = false;
      session.process.isWaitingForInput = true;
      session.usageLimitUntil = Date.now() + 3600000;
      session.process.sendInputStructured = vi.fn();
      session.process.steerInput = vi.fn();
      await (bridge as any).handleClientMessage({
        type: "input", sessionId, text: "after limit", clientMessageId: "limit-1", delivery: "steer",
      }, ws);
      expect(session.queuedInput).toMatchObject({ text: "after limit", clientMessageId: "limit-1" });
      expect(session.process.dispatchInput).not.toHaveBeenCalled();
      expect(session.process.sendInputStructured).not.toHaveBeenCalled();
      expect(session.process.steerInput).not.toHaveBeenCalled();
      expect(sent(ws).find((m: any) => m.type === "input_ack")).toMatchObject({ queued: true });
      bridge.close();
    });

    it("holds queue delivery without interrupting the turn", async () => {
      const { bridge, ws, sessionId, session } = await startBusyClaude();
      await (bridge as any).handleClientMessage(
        {
          type: "input",
          sessionId,
          text: "next turn please",
          clientMessageId: "c-1",
          delivery: "queue",
        },
        ws,
      );
      expect(session.queuedInput).toMatchObject({
        text: "next turn please",
        clientMessageId: "c-1",
      });
      expect(session.queuedInput.userMessageUuid).toBeUndefined();
      expect(session.process.interrupt).not.toHaveBeenCalled();
      expect(session.process.dispatchInput).not.toHaveBeenCalled();
      expect(sent(ws).find((m: any) => m.type === "input_ack")).toMatchObject({
        clientMessageId: "c-1",
        queued: true,
      });
      bridge.close();
    });

    it("rejects queue delivery when the queue is occupied", async () => {
      const { bridge, ws, sessionId, session } = await startBusyClaude();
      session.queuedInput = {
        itemId: "queued-1",
        text: "first",
        createdAt: new Date().toISOString(),
      };
      await (bridge as any).handleClientMessage(
        {
          type: "input",
          sessionId,
          text: "second",
          clientMessageId: "c-2",
          delivery: "queue",
        },
        ws,
      );
      expect(sent(ws).find((m: any) => m.type === "input_rejected")).toMatchObject({
        clientMessageId: "c-2",
        reason: "Queue is full",
      });
      bridge.close();
    });

    it("steers into the running turn even when a message is queued", async () => {
      const { bridge, ws, sessionId, session } = await startBusyClaude();
      session.queuedInput = {
        itemId: "queued-1",
        text: "first",
        createdAt: new Date().toISOString(),
      };
      await (bridge as any).handleClientMessage(
        {
          type: "input",
          sessionId,
          text: "steer now",
          clientMessageId: "c-3",
          delivery: "steer",
        },
        ws,
      );
      expect(session.process.steerInput).toHaveBeenCalledWith(
        "steer now",
        undefined,
      );
      expect(session.process.interrupt).not.toHaveBeenCalled();
      expect(session.queuedInput.text).toBe("first");
      expect(sent(ws).find((m: any) => m.type === "input_ack")).toMatchObject({
        clientMessageId: "c-3",
        queued: false,
      });
      bridge.close();
    });

    it("keeps the legacy interrupt path when delivery is omitted", async () => {
      const { bridge, ws, sessionId, session } = await startBusyClaude();
      await (bridge as any).handleClientMessage(
        { type: "input", sessionId, text: "legacy", clientMessageId: "c-4" },
        ws,
      );
      expect(session.process.dispatchInput).toHaveBeenCalledWith("legacy");
      expect(session.process.interrupt).toHaveBeenCalled();
      expect(session.queuedInput).toBeUndefined();
      bridge.close();
    });
  });

  describe("interrupt target", () => {
    const startClaude = async (bridge: any, ws: any) => {
      bridge.handleClientMessage(
        { type: "start", projectPath: "/tmp/interrupt-target", provider: "claude" },
        ws,
      );
      await Promise.resolve();
      const created = ws.send.mock.calls
        .map((c: unknown[]) => JSON.parse(c[0] as string))
        .find((m: any) => m.type === "system" && m.subtype === "session_created");
      return bridge.sessionManager.get(created.sessionId as string);
    };

    it("stops only background tasks, even while a turn runs", async () => {
      const bridge = new BridgeWebSocketServer({ server: httpServer });
      const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
      const session = await startClaude(bridge, ws);
      session.status = "running";

      await (bridge as any).handleClientMessage(
        { type: "interrupt", sessionId: session.id, target: "background_tasks" },
        ws,
      );

      expect(session.process.stopBackgroundTasks).toHaveBeenCalledOnce();
      expect(session.process.interrupt).not.toHaveBeenCalled();
      expect(session.process.interruptTurn).not.toHaveBeenCalled();
      bridge.close();
    });

    it("interrupts only the turn for target turn", async () => {
      const bridge = new BridgeWebSocketServer({ server: httpServer });
      const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
      const session = await startClaude(bridge, ws);

      await (bridge as any).handleClientMessage(
        { type: "interrupt", sessionId: session.id, target: "turn" },
        ws,
      );

      expect(session.process.interruptTurn).toHaveBeenCalledOnce();
      expect(session.process.interrupt).not.toHaveBeenCalled();
      expect(session.process.stopBackgroundTasks).not.toHaveBeenCalled();
      bridge.close();
    });
  });

  describe("interrupt with retract", () => {
    const startClaude = async (bridge: any, ws: any) => {
      bridge.handleClientMessage(
        { type: "start", projectPath: "/tmp/retract-test", provider: "claude" },
        ws,
      );
      await Promise.resolve();
      const created = ws.send.mock.calls
        .map((c: unknown[]) => JSON.parse(c[0] as string))
        .find((m: any) => m.type === "system" && m.subtype === "session_created");
      const sessionId = created.sessionId as string;
      const session = bridge.sessionManager.get(sessionId);
      session.status = "running";
      session.process.interrupt = vi.fn(() => {
        session.status = "idle";
      });
      ws.send.mockClear();
      return { sessionId, session };
    };
    const flush = async () => {
      for (let i = 0; i < 5; i++) await Promise.resolve();
    };
    const sent = (ws: any) =>
      ws.send.mock.calls.map((c: unknown[]) => JSON.parse(c[0] as string));

    it("rewinds in place and hands the prompt back", async () => {
      const bridge = new BridgeWebSocketServer({ server: httpServer });
      const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
      const { sessionId, session } = await startClaude(bridge, ws);
      const manager = (bridge as any).sessionManager;
      manager.retractableUserInput.mockReturnValue({ text: "typo", historySeq: 3 });

      (bridge as any).handleClientMessage(
        { type: "interrupt", sessionId, retract: true },
        ws,
      );
      await flush();

      expect(session.process.interrupt).toHaveBeenCalledOnce();
      expect(manager.rewindInPlace).toHaveBeenCalledWith(sessionId, null);
      const messages = sent(ws);
      expect(messages).toContainEqual({ type: "input_retracted", sessionId, text: "typo" });
      expect(
        messages.some((m: any) => m.type === "system" && m.subtype === "session_created"),
      ).toBe(false);
      expect(manager.get(sessionId)).toBe(session);
      bridge.close();
    });

    it("only interrupts an ACP session, which cannot drop a turn", async () => {
      const bridge = new BridgeWebSocketServer({ server: httpServer });
      const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
      const { sessionId, session } = await startClaude(bridge, ws);
      session.process = new CopilotProcess();
      const interrupt = vi.spyOn(session.process, "interrupt");
      const manager = (bridge as any).sessionManager;
      manager.retractableUserInput.mockReturnValue({ text: "typo", historySeq: 3 });
      (bridge as any).handleClientMessage({ type: "interrupt", sessionId, retract: true }, ws);
      await flush();
      expect(interrupt).toHaveBeenCalledOnce();
      expect(manager.rewindInPlace).not.toHaveBeenCalled();
      bridge.close();
    });

    it("says which mode is left when an ACP session cannot switch to auto or another mode", async () => {
      const bridge = new BridgeWebSocketServer({ server: httpServer });
      const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
      const { sessionId, session } = await startClaude(bridge, ws);
      const proc = new CopilotProcess();
      session.process = proc;
      let mode = "bypassPermissions";
      vi.spyOn(proc, "permissionMode", "get").mockImplementation(() => mode as any);
      vi.spyOn(proc, "setPermissionMode").mockImplementation(async () => {
        mode = "default";
        throw new Error("refused");
      });
      (bridge as any).handleClientMessage({ type: "set_permission_mode", sessionId, mode: "auto" }, ws);
      await flush();
      expect(sent(ws)).toContainEqual(expect.objectContaining({
        errorCode: "auto_mode_unavailable", message: expect.stringContaining("now in default mode"),
      }));

      ws.send.mockClear();
      mode = "plan";
      (bridge as any).handleClientMessage({ type: "set_permission_mode", sessionId, mode: "bypassPermissions" }, ws);
      await flush();
      expect(sent(ws)).toContainEqual(expect.objectContaining({
        errorCode: "set_permission_mode_rejected",
        message: expect.stringContaining("The session is now in default mode."),
      }));
      bridge.close();
    });

    it("waits for a just-sent prompt's turn to start before retracting", async () => {
      const bridge = new BridgeWebSocketServer({ server: httpServer });
      const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
      const { sessionId, session } = await startClaude(bridge, ws);
      const manager = (bridge as any).sessionManager;
      manager.retractableUserInput.mockReturnValue({ text: "typo", historySeq: 3 });
      const events = new EventEmitter();
      session.process.on = events.on.bind(events);
      session.process.off = events.off.bind(events);
      session.status = "idle";

      (bridge as any).handleClientMessage(
        { type: "interrupt", sessionId, retract: true },
        ws,
      );
      await flush();
      expect(session.process.interrupt).not.toHaveBeenCalled();

      session.status = "running";
      events.emit("status", "running");
      await flush();

      expect(session.process.interrupt).toHaveBeenCalledOnce();
      expect(manager.rewindInPlace).toHaveBeenCalledWith(sessionId, null);
      bridge.close();
    });

    it("keeps the prompt when output arrived before the abort landed", async () => {
      const bridge = new BridgeWebSocketServer({ server: httpServer });
      const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
      const { sessionId, session } = await startClaude(bridge, ws);
      const manager = (bridge as any).sessionManager;
      manager.retractableUserInput
        .mockReturnValueOnce({ text: "typo", historySeq: 3 })
        .mockReturnValueOnce(null);

      (bridge as any).handleClientMessage(
        { type: "interrupt", sessionId, retract: true },
        ws,
      );
      await flush();

      expect(session.process.interrupt).toHaveBeenCalledOnce();
      expect(sent(ws).some((m: any) => m.type === "input_retracted")).toBe(false);
      expect(manager.get(sessionId)).toBe(session);
      bridge.close();
    });

    it("only interrupts when the prompt is not retractable", async () => {
      const bridge = new BridgeWebSocketServer({ server: httpServer });
      const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
      const { sessionId, session } = await startClaude(bridge, ws);

      (bridge as any).handleClientMessage(
        { type: "interrupt", sessionId, retract: true },
        ws,
      );
      await flush();

      expect(session.process.interrupt).toHaveBeenCalledOnce();
      expect(sent(ws)).toEqual([]);
      bridge.close();
    });
  });

  it("includes sourceSessionId in rewind conversation session_created", async () => {
    vi.useFakeTimers();
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      deltaBatchMs: 100,
    });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;
    (bridge as any).wss.clients.add(ws);

    // Create a session first
    (bridge as any).handleClientMessage(
      { type: "start", projectPath: "/tmp/rewind-test", provider: "claude" },
      ws,
    );
    await Promise.resolve();

    const sends = ws.send.mock.calls.map((c: unknown[]) => JSON.parse(c[0] as string));
    const created = sends.find((m: any) => m.type === "system" && m.subtype === "session_created");
    const sessionId = created.sessionId as string;

    ws.send.mockClear();

    (bridge as any).broadcastSessionMessage(sessionId, {
      type: "stream_delta",
      text: "before rewind",
    });

    // Send rewind (conversation mode)
    (bridge as any).handleClientMessage(
      { type: "rewind", sessionId, targetUuid: "user-msg-1", mode: "conversation" },
      ws,
    );
    await Promise.resolve();
    await Promise.resolve();

    const rewindSends = ws.send.mock.calls.map((c: unknown[]) => JSON.parse(c[0] as string));
    expect(rewindSends[0]).toEqual({
      type: "stream_delta",
      text: "before rewind",
      sessionId,
    });
    const rewindCreated = rewindSends.find(
      (m: any) => m.type === "system" && m.subtype === "session_created",
    );
    expect(rewindCreated).toBeDefined();
    expect(rewindCreated.sourceSessionId).toBe(sessionId);

    bridge.close();
  });

  it("includes sourceSessionId in rewind both session_created", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = { readyState: OPEN_STATE, send: vi.fn() } as any;

    (bridge as any).handleClientMessage(
      { type: "start", projectPath: "/tmp/rewind-both-test", provider: "claude" },
      ws,
    );
    await Promise.resolve();

    const sends = ws.send.mock.calls.map((c: unknown[]) => JSON.parse(c[0] as string));
    const created = sends.find((m: any) => m.type === "system" && m.subtype === "session_created");
    const sessionId = created.sessionId as string;

    ws.send.mockClear();

    // Send rewind (both mode)
    (bridge as any).handleClientMessage(
      { type: "rewind", sessionId, targetUuid: "user-msg-1", mode: "both" },
      ws,
    );
    await Promise.resolve();
    await Promise.resolve();

    const rewindSends = ws.send.mock.calls.map((c: unknown[]) => JSON.parse(c[0] as string));
    const rewindCreated = rewindSends.find(
      (m: any) => m.type === "system" && m.subtype === "session_created",
    );
    expect(rewindCreated).toBeDefined();
    expect(rewindCreated.sourceSessionId).toBe(sessionId);

    bridge.close();
  });

  it("skips stopped codex processes when selecting an active process", () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const sessionManager = (bridge as any).sessionManager;
    const deadId = sessionManager.create(
      "/tmp/project-codex-dead",
      undefined,
      undefined,
      undefined,
      "codex",
    );
    const healthyId = sessionManager.create(
      "/tmp/project-codex-healthy",
      undefined,
      undefined,
      undefined,
      "codex",
    );
    sessionManager.get(deadId).process.isRunning = false;
    const healthyProcess = sessionManager.get(healthyId).process;

    expect((bridge as any).getActiveCodexProcess()).toBe(healthyProcess);

    bridge.close();
  });

  it("isolates recent-session discovery from a blocked active Codex process", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-codex",
        provider: "codex",
      },
      ws,
    );

    await Promise.resolve();
    await Promise.resolve();

    const created = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    const session = (bridge as any).sessionManager.get(created.sessionId);
    const listThreads = vi.fn().mockResolvedValue({
      data: [
        {
          id: "thr_codex_1",
          preview: "Investigate crash",
          createdAt: 1771492643,
          updatedAt: 1771496243,
          cwd: "/tmp/project-codex",
          agentNickname: "Atlas",
          agentRole: "explorer",
          gitBranch: "feat/protocol",
          name: "Crash triage",
        },
      ],
      nextCursor: null,
    });
    const stop = vi.fn();
    vi.spyOn(bridge as any, "createStandaloneCodexProcess").mockResolvedValue({ listThreads, stop });
    session.process.listThreads.mockImplementation(() => new Promise(() => {}));
    getCodexSessionIndexMetadataMock.mockResolvedValue(
      new Map([
        [
          "thr_codex_1",
          {
            codexSettings: {
              approvalPolicy: "never",
              sandboxMode: "danger-full-access",
              model: "gpt-5.3-codex",
            },
            resumeCwd: "/tmp/project-codex-worktree",
            firstPrompt: "Investigate crash in the parser",
            lastPrompt: "add a regression test",
            summary: "Fixed the off-by-one in the tokenizer",
          },
        ],
      ]),
    );

    loadCodexSessionNamesMock.mockResolvedValue(new Map([["thr_codex_1", "Local title"]]));
    const payload = await (bridge as any).listRecentCodexThreads(
      {
        type: "list_recent_sessions",
        provider: "codex",
        projectPath: "/tmp/project-codex",
      },
    );

    expect(listThreads).toHaveBeenCalledWith({
      limit: 20,
      cwd: "/tmp/project-codex",
      searchTerm: undefined,
      sourceKinds: ["cli", "vscode", "appServer"],
    });
    expect(getCodexSessionIndexMetadataMock).toHaveBeenCalledWith([
      "thr_codex_1",
    ]);
    expect(getAllRecentSessionsMock).not.toHaveBeenCalled();
    expect(payload.sessions).toHaveLength(1);
    expect(payload.sessions[0]).toMatchObject({
      provider: "codex",
      sessionId: "thr_codex_1",
      name: "Local title",
      agentNickname: "Atlas",
      agentRole: "explorer",
      gitBranch: "feat/protocol",
      projectPath: "/tmp/project-codex",
      resumeCwd: "/tmp/project-codex-worktree",
      // Rollout-parsed texts win over the thread/list preview blob.
      firstPrompt: "Investigate crash in the parser",
      lastPrompt: "add a regression test",
      summary: "Fixed the off-by-one in the tokenizer",
      codexSettings: {
        approvalPolicy: "never",
        sandboxMode: "danger-full-access",
        model: "gpt-5.3-codex",
      },
    });

    expect(session.process.listThreads).not.toHaveBeenCalled();
    expect(stop).toHaveBeenCalledTimes(1);
    bridge.close();
  });

  it("uses standalone codex app-server when all codex processes have stopped", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const stop = vi.fn();
    const sessionManager = (bridge as any).sessionManager;
    const deadId = sessionManager.create(
      "/tmp/project-codex",
      undefined,
      undefined,
      undefined,
      "codex",
    );
    sessionManager.get(deadId).process.isRunning = false;

    (bridge as any).createStandaloneCodexProcess = vi.fn(async () => ({
      listThreads: vi.fn(async () => ({
        data: [
          {
            id: "thr_codex_2",
            preview: "Review failing tests",
            createdAt: 1771492643,
            updatedAt: 1771496243,
            cwd: "/tmp/project-codex",
            agentNickname: null,
            agentRole: null,
            gitBranch: "fix/tests",
            name: "Test failures",
          },
        ],
        nextCursor: null,
      })),
      stop,
    }));

    const payload = await (bridge as any).listRecentCodexThreads(
      {
        type: "list_recent_sessions",
        provider: "codex",
        projectPath: "/tmp/project-codex",
      },
    );

    expect((bridge as any).createStandaloneCodexProcess).toHaveBeenCalledWith(
      "/tmp/project-codex",
    );
    expect(stop).toHaveBeenCalledTimes(1);
    expect(getCodexSessionIndexMetadataMock).toHaveBeenCalledWith([
      "thr_codex_2",
    ]);
    expect(getAllRecentSessionsMock).not.toHaveBeenCalled();
    expect(payload.sessions[0]).toMatchObject({
      provider: "codex",
      sessionId: "thr_codex_2",
      name: "Test failures",
      gitBranch: "fix/tests",
      projectPath: "/tmp/project-codex",
    });

    bridge.close();
  });

  it("merges codex thread/list into all-provider recent sessions without dropping scan-only codex sessions", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-codex",
        provider: "codex",
      },
      ws,
    );

    await Promise.resolve();
    await Promise.resolve();

    const created = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    const session = (bridge as any).sessionManager.get(created.sessionId);
    const listThreads = vi.fn().mockResolvedValue({
      data: [
        {
          id: "thr_codex_all",
          preview: "Codex canonical result",
          createdAt: 1771492643,
          updatedAt: 1771496243,
          cwd: "/tmp/project-codex",
          agentNickname: null,
          agentRole: null,
          gitBranch: "main",
          name: "Codex thread",
        },
      ],
      nextCursor: null,
    });
    const stop = vi.fn();
    vi.spyOn(bridge as any, "createStandaloneCodexProcess").mockResolvedValue({ listThreads, stop });
    session.process.listThreads.mockImplementation(() => new Promise(() => {}));
    getAllRecentSessionsMock.mockClear();
    getAllRecentSessionsMock.mockResolvedValue({
      sessions: [
        {
          sessionId: "scan_codex_only",
          provider: "codex",
          firstPrompt: "Codex scan-only result",
          created: "2026-03-01T00:00:00.000Z",
          modified: "2026-03-01T00:00:00.000Z",
          gitBranch: "main",
          projectPath: "/tmp/project-codex",
          isSidechain: false,
        },
        {
          sessionId: "thr_codex_all",
          provider: "codex",
          firstPrompt: "Stale scan duplicate",
          created: "2026-01-01T00:00:00.000Z",
          modified: "2026-01-01T00:00:00.000Z",
          gitBranch: "main",
          projectPath: "/tmp/project-codex",
          isSidechain: false,
        },
        {
          sessionId: "claude_recent",
          provider: "claude",
          firstPrompt: "Claude result",
          created: "2026-01-01T00:00:00.000Z",
          modified: "2026-01-01T00:00:00.000Z",
          gitBranch: "main",
          projectPath: "/tmp/project-claude",
          isSidechain: false,
        },
      ],
      hasMore: false,
    });
    getCodexSessionIndexMetadataMock.mockResolvedValue(new Map());

    const payload = await (bridge as any).listRecentSessions({
      type: "list_recent_sessions",
      limit: 20,
    });

    expect(getAllRecentSessionsMock).toHaveBeenCalledTimes(1);
    const scanOptions = getAllRecentSessionsMock.mock.calls[0][0];
    expect(scanOptions).toMatchObject({
      limit: 20,
      offset: 0,
    });
    expect(scanOptions).not.toHaveProperty("provider");
    expect(listThreads).toHaveBeenCalledWith({
      limit: 20,
      cwd: undefined,
      searchTerm: undefined,
      sourceKinds: ["cli", "vscode", "appServer"],
    });
    expect(payload.hasMore).toBe(false);
    expect(payload.sessions.map((s: any) => s.sessionId)).toEqual([
      "scan_codex_only",
      "thr_codex_all",
      "claude_recent",
    ]);
    expect(payload.sessions[1]).toMatchObject({
      sessionId: "thr_codex_all",
      provider: "codex",
      name: "Codex thread",
      firstPrompt: "Codex canonical result",
    });

    expect(session.process.listThreads).not.toHaveBeenCalled();
    expect(stop).toHaveBeenCalledTimes(1);
    bridge.close();
  });

  it("rejects git_commit autoGenerate without sessionId", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    (bridge as any).handleClientMessage(
      {
        type: "git_commit",
        projectPath: "/tmp/project-a",
        autoGenerate: true,
      },
      ws,
    );

    const sends = ws.send.mock.calls.map((c: unknown[]) => JSON.parse(c[0] as string));
    expect(sends).toContainEqual({
      type: "git_commit_result",
      projectPath: "/tmp/project-a",
      success: false,
      error: "git_commit with autoGenerate=true requires sessionId",
    });

    bridge.close();
  });

  it("rejects git_commit autoGenerate when projectPath does not match session cwd", async () => {
    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-a",
        provider: "claude",
      },
      ws,
    );
    await Promise.resolve();

    const created = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    const sessionId = created.sessionId as string;

    ws.send.mockClear();
    (bridge as any).handleClientMessage(
      {
        type: "git_commit",
        sessionId,
        projectPath: "/tmp/other-project",
        autoGenerate: true,
      },
      ws,
    );

    const sends = ws.send.mock.calls.map((c: unknown[]) => JSON.parse(c[0] as string));
    expect(sends).toContainEqual({
      type: "git_commit_result",
      projectPath: "/tmp/other-project",
      success: false,
      error: "git_commit projectPath must match the active session cwd",
    });

    bridge.close();
  });

  it("auto-generates commit message for claude session", async () => {
    generateCommitMessageMock.mockReturnValue("feat: generated by claude");
    gitCommitMock.mockReturnValue({
      hash: "abc1234",
      message: "feat: generated by claude",
    });

    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-a",
        provider: "claude",
      },
      ws,
    );
    await Promise.resolve();

    const created = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    const sessionId = created.sessionId as string;

    ws.send.mockClear();
    await (bridge as any).handleClientMessage(
      {
        type: "git_commit",
        sessionId,
        projectPath: "/tmp/project-a",
        autoGenerate: true,
      },
      ws,
    );

    expect(generateCommitMessageMock).toHaveBeenCalledWith({
      provider: "claude",
      projectPath: "/tmp/project-a",
      model: undefined,
    });
    expect(gitCommitMock).toHaveBeenCalledWith(
      "/tmp/project-a",
      "feat: generated by claude",
    );

    const sends = ws.send.mock.calls.map((c: unknown[]) => JSON.parse(c[0] as string));
    expect(sends).toContainEqual({
      type: "git_commit_result",
      projectPath: "/tmp/project-a",
      success: true,
      commitHash: "abc1234",
      message: "feat: generated by claude",
    });

    bridge.close();
  });

  it("filters Project-scoped indexed sessions in one filesystem scan", async () => {
    const workspaceStore = {
      getProject: vi.fn(() => ({
        id: "project-1",
        name: "Target",
        rootPaths: ["/tmp/shared"],
      })),
      resolveRecentWorkspace: vi.fn(
        (_provider: string, sessionId: string) => ({
          kind: "project",
          projectId: sessionId === "target" ? "project-1" : "project-2",
          projectName: sessionId === "target" ? "Target" : "Other",
          rootPaths: ["/tmp/shared"],
        }),
      ),
    };
    getAllRecentSessionsMock.mockImplementationOnce(async (options: any) => {
      const allSessions = [
        ...Array.from({ length: 500 }, (_, index) => ({
          sessionId: `other-${index}`,
          provider: "claude",
          projectPath: "/tmp/shared",
        })),
        {
          sessionId: "target",
          provider: "claude",
          projectPath: "/tmp/shared",
        },
      ];
      const filtered = options.sessionFilter
        ? allSessions.filter(options.sessionFilter)
        : allSessions;
      return {
        sessions: filtered.slice(options.offset, options.offset + options.limit),
        hasMore: options.offset + options.limit < filtered.length,
      };
    });
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      workspaceStore: workspaceStore as any,
    });

    const result = await (bridge as any).listRecentSessions({
      type: "list_recent_sessions",
      provider: "claude",
      projectId: "project-1",
      workspaceKind: "project",
      limit: 20,
      offset: 0,
    });

    expect(getAllRecentSessionsMock).toHaveBeenCalledTimes(1);
    expect(getAllRecentSessionsMock.mock.calls[0][0].offset).toBe(0);
    expect(getAllRecentSessionsMock.mock.calls[0][0].limit).toBe(21);
    expect(getAllRecentSessionsMock.mock.calls[0][0].sessionFilter).toEqual(
      expect.any(Function),
    );
    expect(getAllRecentSessionsMock.mock.calls[0][0].projectPath).toBeUndefined();
    expect(result.sessions).toHaveLength(1);
    expect(result.sessions[0]).toMatchObject({ sessionId: "target" });
    expect(result.hasMore).toBe(false);
    bridge.close();
  });

  it("includes assigned Project sessions when filtering by its primary root", async () => {
    const workspaceStore = {
      listProjects: vi.fn(() => [
        {
          id: "project-1",
          name: "Target",
          rootPaths: ["/tmp/primary", "/tmp/secondary"],
        },
      ]),
      resolveRecentWorkspace: vi.fn(
        (_provider: string, sessionId: string) => {
          if (sessionId === "assigned") {
            return {
              kind: "project",
              projectId: "project-1",
              projectName: "Target",
              rootPaths: ["/tmp/old-primary", "/tmp/secondary"],
            };
          }
          return {
            kind: "unassigned",
            rootPaths: [
              sessionId === "primary-unassigned" ? "/tmp/primary" : "/tmp/other",
            ],
          };
        },
      ),
    };
    getAllRecentSessionsMock.mockImplementationOnce(async (options: any) => {
      const allSessions = [
        {
          sessionId: "assigned",
          provider: "claude",
          projectPath: "/tmp/worktree",
        },
        {
          sessionId: "primary-unassigned",
          provider: "claude",
          projectPath: "/tmp/primary",
        },
        {
          sessionId: "other",
          provider: "claude",
          projectPath: "/tmp/other",
        },
      ];
      const filtered = options.sessionFilter
        ? allSessions.filter(options.sessionFilter)
        : allSessions;
      return {
        sessions: filtered.slice(options.offset, options.offset + options.limit),
        hasMore: options.offset + options.limit < filtered.length,
      };
    });
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      workspaceStore: workspaceStore as any,
    });

    const result = await (bridge as any).listRecentSessions({
      type: "list_recent_sessions",
      provider: "claude",
      projectPath: "/tmp/primary",
      limit: 20,
      offset: 0,
    });

    expect(getAllRecentSessionsMock).toHaveBeenCalledTimes(1);
    expect(getAllRecentSessionsMock.mock.calls[0][0].projectPath).toBeUndefined();
    expect(getAllRecentSessionsMock.mock.calls[0][0].sessionFilter).toEqual(
      expect.any(Function),
    );
    expect(result.sessions.map((session: any) => session.sessionId)).toEqual([
      "assigned",
      "primary-unassigned",
    ]);
    expect(result.hasMore).toBe(false);
    bridge.close();
  });

  it("pages every Codex thread once into the snapshot for Project-scoped listings", async () => {
    // Use the real snapshot loader (spied in beforeEach) with a fake app-server.
    (BridgeWebSocketServer.prototype as any).loadAllCodexThreads.mockRestore();
    const workspaceStore = {
      resolveRecentWorkspace: vi.fn(
        (_provider: string, sessionId: string) => ({
          kind: "project",
          projectId: sessionId === "target" ? "project-1" : "project-2",
          projectName: sessionId === "target" ? "Target" : "Other",
          rootPaths: ["/tmp/shared"],
        }),
      ),
    };
    const thread = (id: string) => ({
      id,
      preview: id,
      createdAt: 1771492643,
      updatedAt: 1771496243,
      cwd: "/tmp/shared",
      agentNickname: null,
      agentRole: null,
      gitBranch: "main",
      name: null,
    });
    const listThreads = vi.fn(async (request: { cursor?: string }) => {
      if (request.cursor === "cursor-2") {
        return { data: [thread("target")], nextCursor: null };
      }
      const page = request.cursor === "cursor-1" ? 2 : 1;
      return {
        data: Array.from({ length: 500 }, (_, index) =>
          thread(`other-${page}-${index}`),
        ),
        nextCursor: `cursor-${page}`,
      };
    });
    const stop = vi.fn();
    const bridge = new BridgeWebSocketServer({
      server: httpServer,
      workspaceStore: workspaceStore as any,
    });
    (bridge as any).createStandaloneCodexProcess = vi.fn(async () => ({
      listThreads,
      stop,
    }));

    await (bridge as any).codexThreadSnapshot.get();
    const result = await (bridge as any).listRecentSessions({
      type: "list_recent_sessions",
      provider: "codex",
      projectId: "project-1",
      workspaceKind: "project",
      limit: 20,
      offset: 0,
    });

    expect(listThreads).toHaveBeenCalledTimes(3);
    expect(listThreads.mock.calls.map(([request]) => request.cursor)).toEqual([
      undefined,
      "cursor-1",
      "cursor-2",
    ]);
    expect(listThreads).toHaveBeenNthCalledWith(1, {
      limit: 500,
      sourceKinds: ["cli", "vscode", "appServer"],
    });
    expect(result.sessions).toHaveLength(1);
    expect(result.sessions[0]).toMatchObject({ sessionId: "target" });
    expect(result.hasMore).toBe(false);
    expect(stop).toHaveBeenCalledTimes(1);
    bridge.close();
  });

  it("auto-generates commit message for codex session", async () => {
    generateCommitMessageMock.mockReturnValue("fix: generated by codex");
    gitCommitMock.mockReturnValue({
      hash: "def5678",
      message: "fix: generated by codex",
    });

    const bridge = new BridgeWebSocketServer({ server: httpServer });
    const ws = {
      readyState: OPEN_STATE,
      send: vi.fn(),
    } as any;

    (bridge as any).handleClientMessage(
      {
        type: "start",
        projectPath: "/tmp/project-codex",
        provider: "codex",
        model: "gpt-5.4",
      },
      ws,
    );
    await Promise.resolve();

    const created = ws.send.mock.calls
      .map((c: unknown[]) => JSON.parse(c[0] as string))
      .find((m: any) => m.type === "system" && m.subtype === "session_created");
    const sessionId = created.sessionId as string;

    ws.send.mockClear();
    await (bridge as any).handleClientMessage(
      {
        type: "git_commit",
        sessionId,
        projectPath: "/tmp/project-codex",
        autoGenerate: true,
      },
      ws,
    );

    expect(generateCommitMessageMock).toHaveBeenCalledWith({
      provider: "codex",
      projectPath: "/tmp/project-codex",
      model: "gpt-5.4",
    });
    expect(gitCommitMock).toHaveBeenCalledWith(
      "/tmp/project-codex",
      "fix: generated by codex",
    );

    const sends = ws.send.mock.calls.map((c: unknown[]) => JSON.parse(c[0] as string));
    expect(sends).toContainEqual({
      type: "git_commit_result",
      projectPath: "/tmp/project-codex",
      success: true,
      commitHash: "def5678",
      message: "fix: generated by codex",
    });

    bridge.close();
  });
});

describe("performance mode delivery", () => {
  it("filters before serialization per socket and restores full payloads after acknowledgement", async () => {
    const server = createServer();
    const bridge = new BridgeWebSocketServer({ server });
    const internal = bridge as any;
    const standard = { readyState: 1, send: vi.fn() } as any;
    const performance = { readyState: 1, send: vi.fn() } as any;
    const tool = { type: "tool_use", id: "t1", name: "Screenshot", input: { data: "x".repeat(100_000) } };
    const assistant = { type: "assistant", message: { id: "a", role: "assistant", content: [tool] } };
    const result = { type: "tool_result", toolUseId: "t1", content: "large".repeat(100_000), images: [{ url: "/images/screenshot" }] };
    const history = { type: "history_snapshot", sessionId: "s1", fromSeq: 1, toSeq: 2, messages: [{ seq: 1, message: assistant }, { seq: 2, message: result }] };
    try {
      await internal.handleClientMessage({ type: "client_capabilities", performanceMode: true, deliveryRevision: 1, sessionPerformanceModes: { full: false } }, performance);
      expect(JSON.parse(performance.send.mock.calls[0][0])).toEqual({ type: "performance_mode_state", deliveryRevision: 1 });
      performance.send.mockClear();
      internal.send(performance, history);
      internal.send(standard, history);
      expect(performance.send.mock.calls[0][0].length).toBeLessThan(300);
      expect(JSON.parse(standard.send.mock.calls[0][0])).toEqual(history);
      expect(JSON.parse(performance.send.mock.calls[0][0])).toMatchObject({ filtered: true, fromSeq: 1, toSeq: 2, messages: [{ seq: 2, message: { content: "" } }] });
      internal.send(performance, { ...history, sessionId: "full" });
      expect(JSON.parse(performance.send.mock.calls[1][0]).messages).toEqual(history.messages);
      // Thinking deltas remain delivered while omitted tool events emit throttled session_activity.
      internal.queueDeltaForClient(performance, "s1", "thinking_delta", internal.splitDeltaText("STEP"));
      internal.flushClientDeltaBatch(performance, "s1");
      expect(JSON.parse(performance.send.mock.calls[2][0])).toEqual({
        type: "thinking_delta",
        text: "STEP",
        sessionId: "s1",
      });
      internal.send(performance, { type: "tool_use_summary", summary: "many tools", sessionId: "s1" });
      const activity = JSON.parse(performance.send.mock.calls[3][0]);
      expect(activity.type).toBe("session_activity");
      internal.send(performance, { type: "tool_use_summary", summary: "throttled", sessionId: "s1" });
      expect(performance.send.mock.calls).toHaveLength(4);
      await internal.handleClientMessage({ type: "client_capabilities", performanceMode: false, deliveryRevision: 2 }, performance);
      internal.send(performance, history);
      expect(JSON.parse(performance.send.mock.calls.at(-1)![0])).toEqual(history);
      expect(history.messages).toHaveLength(2);
    } finally { bridge.close(); server.close(); }
  });

  it("applies v2 performanceFilter per session including tasks and thinking_delta suppression", async () => {
    const server = createServer();
    const bridge = new BridgeWebSocketServer({ server });
    const internal = bridge as any;
    const client = { readyState: 1, send: vi.fn() } as any;
    const todo = { type: "tool_use", id: "todo1", name: "TodoWrite", input: { todos: [{ content: "Ship", status: "in_progress" }] } };
    const bash = { type: "tool_use", id: "b1", name: "Bash", input: { command: "ls" } };
    const assistant = { type: "assistant", sessionId: "s1", message: { id: "a", role: "assistant", content: [todo, bash] } };
    try {
      await internal.handleClientMessage({
        type: "client_capabilities",
        deliveryRevision: 1,
        performanceMode: false,
        performanceFilter: {
          tasks: true,
          thinking: false,
          subagents: true,
          codeEdits: false,
          otherTools: false,
          toolResults: false,
        },
        sessionPerformanceFilters: {
          full: {
            tasks: true,
            thinking: true,
            subagents: true,
            codeEdits: true,
            otherTools: true,
            toolResults: true,
          },
        },
      }, client);
      client.send.mockClear();

      internal.send(client, assistant);
      expect(JSON.parse(client.send.mock.calls[0][0])).toEqual({
        ...assistant,
        message: { ...assistant.message, content: [todo] },
      });

      // thinking: false suppresses thinking_delta and emits session_activity instead.
      internal.queueDeltaForClient(client, "s1", "thinking_delta", internal.splitDeltaText("STEP"));
      internal.flushClientDeltaBatch(client, "s1");
      expect(JSON.parse(client.send.mock.calls[1][0]).type).toBe("session_activity");

      // Session override with all=true sends the full unprojected message.
      internal.send(client, { ...assistant, sessionId: "full" });
      expect(JSON.parse(client.send.mock.calls[2][0])).toEqual({ ...assistant, sessionId: "full" });
    } finally { bridge.close(); server.close(); }
  });

  it("validates and forwards Antigravity media attachments while rejecting unsupported providers", async () => {
    const server = createServer();
    const bridge = new BridgeWebSocketServer({ server });
    const internal = bridge as any;
    const ws = { readyState: 1, send: vi.fn() } as any;
    internal.wss.clients.add(ws);
    try {
      // 1. Claude session rejects media attachments without recording history.
      await internal.handleClientMessage(
        { type: "start", projectPath: "/tmp/claude-media", provider: "claude" },
        ws,
      );
      const claudeCreated = ws.send.mock.calls
        .map((c: unknown[]) => JSON.parse(c[0] as string))
        .find((m: any) => m.type === "system" && m.subtype === "session_created");
      const claudeSessionId = claudeCreated.sessionId as string;
      const claudeSession = internal.sessionManager.get(claudeSessionId);
      const beforeCount = claudeSession.history.length;
      ws.send.mockClear();

      await internal.handleClientMessage(
        {
          type: "input",
          sessionId: claudeSessionId,
          text: "read pdf",
          clientMessageId: "cm-1",
          attachments: [
            { base64: Buffer.from("hello").toString("base64"), mimeType: "application/pdf", name: "doc.pdf" },
          ],
        },
        ws,
      );
      const claudeReplies = ws.send.mock.calls.map((c: unknown[]) => JSON.parse(c[0] as string));
      expect(claudeReplies.some((m: any) => m.type === "input_rejected" && m.clientMessageId === "cm-1")).toBe(true);
      expect(claudeReplies.some((m: any) => m.type === "error" && /Antigravity/.test(m.message))).toBe(true);
      expect(claudeSession.history.length).toBe(beforeCount);

      // 2. Antigravity session with supportsMediaAttachments forwards attachments and stores summaries (no base64).
      const sendInput = vi.fn().mockReturnValue(true);
      let supportsMediaAttachments = true;
      const fakeProc = Object.create(AntigravityProcess.prototype, {
        isRunning: { get: () => true, configurable: true },
        isReplaying: { get: () => false, configurable: true },
        isTurnActive: { get: () => false, configurable: true },
        isReady: { get: () => true, configurable: true },
        supportsMediaAttachments: {
          get: () => supportsMediaAttachments,
          configurable: true,
        },
        flushPendingOutput: { value: vi.fn(), configurable: true },
        sendInput: { value: sendInput, configurable: true },
      });
      const agySession = {
        id: "agy-media-1",
        provider: "antigravity",
        projectPath: "/tmp/agy-media",
        process: fakeProc,
        status: "idle",
        history: [] as any[],
        historyEntries: [] as any[],
        historyRevision: 0,
        lastActivityAt: new Date(),
      };
      internal.sessionManager.sessions.set("agy-media-1", agySession);
      ws.send.mockClear();

      const payloadBase64 = Buffer.from("%PDF-1.4 sample").toString("base64");
      await internal.handleClientMessage(
        {
          type: "input",
          sessionId: "agy-media-1",
          text: "summarize",
          clientMessageId: "cm-2",
          attachments: [
            { base64: payloadBase64, mimeType: "application/pdf", name: "report.pdf" },
          ],
        },
        ws,
      );

      expect(sendInput).toHaveBeenCalledWith(
        "summarize",
        undefined,
        [{ base64: payloadBase64, mimeType: "application/pdf", name: "report.pdf" }],
      );
      const userInput = agySession.history.find((m: any) => m.type === "user_input");
      expect(userInput?.attachments).toEqual([
        { name: "report.pdf", mimeType: "application/pdf", size: 15 },
      ]);
      expect(JSON.stringify(userInput)).not.toContain(payloadBase64);

      const expectMediaEcho = (id: string, seq: number, fields: object) => {
        const replies = ws.send.mock.calls.map(([body]: [string]) => JSON.parse(body));
        expect(replies.filter((m: any) => m.type === "user_input" || m.type === "input_ack")).toMatchObject([
          { type: "user_input", clientMessageId: id, historySeq: seq, ...fields },
          { type: "input_ack", clientMessageId: id, acceptedSeq: seq },
        ]);
      };
      expectMediaEcho("cm-2", 1, { attachments: userInput.attachments });
      ws.send.mockClear();
      await internal.handleClientMessage({
        type: "input", sessionId: "agy-media-1", text: "describe", clientMessageId: "cm-image",
        images: [{ base64: "AQID", mimeType: "image/png" }],
      }, ws);
      expectMediaEcho("cm-image", 2, { imageCount: 1 });

      // 3. Antigravity session on older agy (supportsMediaAttachments = false) rejects cleanly.
      supportsMediaAttachments = false;
      sendInput.mockClear();
      ws.send.mockClear();
      await internal.handleClientMessage(
        {
          type: "input",
          sessionId: "agy-media-1",
          text: "summarize",
          clientMessageId: "cm-3",
          attachments: [
            { base64: payloadBase64, mimeType: "application/pdf", name: "report.pdf" },
          ],
        },
        ws,
      );
      expect(sendInput).not.toHaveBeenCalled();
      const oldAgyReplies = ws.send.mock.calls.map((c: unknown[]) => JSON.parse(c[0] as string));
      expect(oldAgyReplies.some((m: any) => m.type === "input_rejected" && /1\.5\.27\+/.test(m.reason))).toBe(true);
    } finally {
      bridge.close();
      server.close();
    }
  });
});
