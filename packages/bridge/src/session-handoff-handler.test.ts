import { beforeEach, describe, expect, it, vi } from "vitest";

const {
  handleStartMock,
  stopSessionAndNotifyMock,
  transcriptMock,
  writeTranscriptMock,
  waitRunningMock,
  waitIdleMock,
  workspaceMock,
  renameClaudeMock,
} = vi.hoisted(() => ({
  renameClaudeMock: vi.fn(),
  handleStartMock: vi.fn(),
  stopSessionAndNotifyMock: vi.fn(),
  transcriptMock: vi.fn(),
  writeTranscriptMock: vi.fn(),
  waitRunningMock: vi.fn(),
  waitIdleMock: vi.fn(),
  workspaceMock: vi.fn(),
}));

vi.mock("./websocket/handlers/session-start.js", () => ({
  handleStart: handleStartMock,
}));
vi.mock("./websocket/handlers/session-catalog.js", () => ({
  stopSessionAndNotify: stopSessionAndNotifyMock,
}));
vi.mock("./websocket/session-history.js", () => ({
  sessionTranscriptMessages: transcriptMock,
}));
vi.mock("./websocket/rewind-fork.js", () => ({
  waitForSessionRunning: waitRunningMock,
  waitForSessionIdle: waitIdleMock,
}));
vi.mock("./websocket/workspaces.js", () => ({
  workspaceForRuntimeSession: workspaceMock,
}));
vi.mock("./sessions-index.js", () => ({
  renameClaudeSession: renameClaudeMock,
}));
vi.mock("./codex-process.js", () => ({
  CodexProcess: class CodexProcess {
    cancelRecovery() {}
  },
}));
vi.mock("./session-handoff.js", async () => {
  const actual = await vi.importActual<typeof import("./session-handoff.js")>(
    "./session-handoff.js",
  );
  return {
    ...actual,
    writeHandoffTranscript: writeTranscriptMock,
    writeHandoffFiles: async (files: unknown[]) => files.map((_, i) => `/tmp/handoffs/q${i}.png`),
  };
});

import {
  handleHandoffSession,
  handoffTimings,
  persistSessionName,
} from "./websocket/handlers/session-handoff.js";
import { acpProvider } from "./acp-provider-registry.js";
import { AntigravityProcess } from "./antigravity-process.js";
import { CodexProcess } from "./codex-process.js";
import { CopilotProcess } from "./copilot-process.js";

const NOTE = "Goal: ship the login form. Done: markup. Remaining: validation and tests.";

function setup(overrides: Record<string, unknown> = {}) {
  const session: any = {
    id: "s-1",
    provider: "claude",
    projectPath: "/tmp/project",
    status: "idle",
    historyEntries: [] as Array<{ seq: number; message: any }>,
    process: { status: "idle", isRunning: true, interrupt: vi.fn() },
    ...overrides,
  };
  const sessions = new Map<string, any>([[session.id, session]]);
  const sent: any[] = [];
  /** What the source agent does when it receives the note request. */
  let reply: (seq: number) => void = (seq) => {
    session.historyEntries.push({
      seq: seq + 1,
      message: {
        type: "assistant",
        message: { content: [{ type: "text", text: NOTE }] },
      },
    });
    session.historyEntries.push({
      seq: seq + 2,
      message: { type: "result", subtype: "success" },
    });
  };
  const server: any = {
    sessionManager: {
      get: (id: string) => sessions.get(id),
      list: () => [{ id: session.id, executionMode: "acceptEdits" }],
      isUsageLimited: vi.fn(() => false),
      releaseQueue: vi.fn(),
      holdQueuedInput: vi.fn(() => server.sessionManager.releaseQueue),
      cancelQueuedInput: vi.fn(),
    },
    broadcastSessionList: vi.fn(),
    finishBeforeRestart: vi.fn((work: Promise<unknown>) => work),
    send: (_ws: unknown, msg: unknown) => sent.push(msg),
    handleClientMessage: vi.fn(async (msg: any) => {
      const seq = session.historyEntries.length + 1;
      session.historyEntries.push({
        seq,
        message: {
          type: "user_input",
          text: msg.text,
          clientMessageId: msg.clientMessageId,
        },
      });
      session.userInputRevision = (session.userInputRevision ?? 0) + 1;
      session.inputReceipts = new Map([[msg.clientMessageId, seq]]);
      reply(seq);
    }),
    antigravityStore: { setName: vi.fn() },
    codexAutoReviewDisabled: false,
    antigravityCatalog: vi.fn(async () => ({
      permissionModes: ["default", "acceptEdits", "auto", "plan", "bypassPermissions"],
    })),
  };
  return {
    session,
    sessions,
    server,
    sent,
    ws: {} as any,
    setReply: (fn: (seq: number) => void) => {
      reply = fn;
    },
  };
}

beforeEach(() => {
  vi.clearAllMocks();
  // Reading its models would start an installed CLI.
  vi.stubEnv("SOZORO_COPILOT_BIN", "/nonexistent/copilot");
  handleStartMock.mockResolvedValue("s-2");
  transcriptMock.mockResolvedValue([
    { role: "user", content: [{ type: "text", text: "Add a login form" }] },
    { role: "assistant", content: [{ type: "text", text: "Markup done." }] },
  ]);
  writeTranscriptMock.mockResolvedValue("/tmp/handoffs/t.md");
  waitRunningMock.mockResolvedValue(true);
  waitIdleMock.mockResolvedValue(true);
  workspaceMock.mockReturnValue(undefined);
  renameClaudeMock.mockResolvedValue(true);
  handoffTimings.namePersistPollMs = 1;
  handoffTimings.namePersistWaitMs = 500;
});

describe("handleHandoffSession", () => {
  it("asks for a note, starts the target with it and stops the source", async () => {
    const { server, ws, sent } = setup();

    await handleHandoffSession(
      server,
      { type: "handoff_session", sessionId: "s-1", targetProvider: "codex" },
      ws,
    );

    const noteRequest = server.handleClientMessage.mock.calls[0];
    expect(noteRequest[0]).toMatchObject({ type: "input", sessionId: "s-1" });
    expect(noteRequest[0].text).toContain("handed over to Codex");
    // Echoed, because the app did not add the bubble itself.
    expect(noteRequest[2]).toBe(true);

    expect(handleStartMock).toHaveBeenCalledOnce();
    const [, start, , internal] = handleStartMock.mock.calls[0];
    expect(start).toMatchObject({
      type: "start",
      projectPath: "/tmp/project",
      provider: "codex",
      executionMode: "acceptEdits",
    });
    expect(start.initialPrompt).toContain("[sozoro handoff: Claude Code → Codex]");
    expect(start.initialPrompt).toContain(NOTE);
    expect(start.initialPrompt).toContain("Add a login form");
    expect(start.initialPrompt).toContain("/tmp/handoffs/t.md");
    // The note request and its reply are not part of the quoted conversation.
    expect(start.initialPrompt).not.toContain("Write a handoff note");
    // The unnamed source is titled after its first request.
    expect(internal).toEqual({
      handoffSourceSessionId: "s-1",
      rawInitialPrompt: true,
      name: "Add a login form",
    });
    expect(stopSessionAndNotifyMock).toHaveBeenCalledWith(server, "s-1");
    expect(sent).toEqual([]);
  });

  it("passes the instruction, worktree, workspace and name on", async () => {
    const { server, ws } = setup({
      provider: "codex",
      name: "Login form",
      worktreePath: "/tmp/project-worktrees/login",
      worktreeBranch: "login",
    });
    workspaceMock.mockReturnValue({
      kind: "adhoc",
      rootPaths: ["/tmp/project", "/tmp/shared"],
    });

    await handleHandoffSession(
      server,
      {
        type: "handoff_session",
        sessionId: "s-1",
        targetProvider: "antigravity",
        instruction: "Only write the tests.",
      },
      ws,
    );

    const [, start, , internal] = handleStartMock.mock.calls[0];
    expect(start).toMatchObject({
      provider: "antigravity",
      existingWorktreePath: "/tmp/project-worktrees/login",
      worktreeBranch: "login",
      additionalWritableRoots: ["/tmp/shared"],
      autoRename: false,
    });
    // Sent once the ACP session is ready.
    expect(server.handleClientMessage.mock.lastCall[0]).toMatchObject({
      sessionId: "s-2",
      text: expect.stringContaining("Only write the tests."),
    });
    expect(internal).toMatchObject({ name: "Login form" });
    // A restart waits until the name is saved.
    expect(server.finishBeforeRestart).toHaveBeenCalledOnce();
  });

  it("starts in the project of a project workspace", async () => {
    const { server, ws } = setup();
    workspaceMock.mockReturnValue({
      kind: "project",
      projectId: "p-1",
      rootPaths: ["/tmp/project", "/tmp/shared"],
    });

    await handleHandoffSession(
      server,
      { type: "handoff_session", sessionId: "s-1", targetProvider: "codex" },
      ws,
    );

    const [, start] = handleStartMock.mock.calls[0];
    expect(start.projectId).toBe("p-1");
    expect(start.additionalWritableRoots).toBeUndefined();
  });

  it.each(["normal", "queued"])("keeps the source when %s input arrives during interruption", async (kind) => {
    const { server, ws, session, sent } = setup({ status: "running" });
    waitIdleMock.mockImplementationOnce(async () => {
      if (kind === "queued") session.queuedInput = { itemId: "q", text: "Wait" };
      else session.userInputRevision = 1;
      session.status = "idle";
      return true;
    });

    await handleHandoffSession(
      server,
      { type: "handoff_session", sessionId: "s-1", targetProvider: "codex" },
      ws,
    );

    expect(session.process.interrupt).toHaveBeenCalledOnce();
    expect(transcriptMock).not.toHaveBeenCalled();
    expect(handleStartMock).not.toHaveBeenCalled();
    expect(stopSessionAndNotifyMock).not.toHaveBeenCalled();
    expect(sent).toEqual([expect.objectContaining({ sessionId: "s-1", errorCode: "handoff_failed" })]);
  });

  it("interrupts a running turn before asking for the note", async () => {
    const { server, ws, session } = setup({ status: "running" });
    session.process.interrupt = vi.fn(() => {
      session.status = "idle";
    });

    await handleHandoffSession(
      server,
      { type: "handoff_session", sessionId: "s-1", targetProvider: "codex" },
      ws,
    );

    expect(session.process.interrupt).toHaveBeenCalledOnce();
    expect(server.handleClientMessage).toHaveBeenCalledOnce();
    expect(handleStartMock).toHaveBeenCalledOnce();
  });

  it.each([
    ["the usage limit is reached", (ctx: ReturnType<typeof setup>) => {
      ctx.server.sessionManager.isUsageLimited.mockReturnValue(true);
    }],
    ["the agent process is gone", (ctx: ReturnType<typeof setup>) => {
      ctx.session.process.isRunning = false;
    }],
  ])("hands off without asking when %s", async (_name, arrange) => {
    const ctx = setup();
    arrange(ctx);

    await handleHandoffSession(
      ctx.server,
      { type: "handoff_session", sessionId: "s-1", targetProvider: "codex" },
      ctx.ws,
    );

    expect(ctx.server.handleClientMessage).not.toHaveBeenCalled();
    const [, start] = handleStartMock.mock.calls[0];
    expect(start.initialPrompt).not.toContain("## Handoff note");
    expect(start.initialPrompt).toContain("Add a login form");
    expect(stopSessionAndNotifyMock).toHaveBeenCalledOnce();
  });

  it.each([
    ["the note turn fails", (seq: number, session: any) => {
      session.historyEntries.push({
        seq: seq + 1,
        message: { type: "result", subtype: "error", error: "overloaded" },
      });
    }],
    ["the reply is empty", (seq: number, session: any) => {
      session.historyEntries.push({
        seq: seq + 1,
        message: { type: "assistant", message: { content: [{ type: "text", text: "ok" }] } },
      });
    }],
  ])("falls back to the Bridge-built context when %s", async (_name, reply) => {
    const ctx = setup();
    ctx.setReply((seq) => reply(seq, ctx.session));

    await handleHandoffSession(
      ctx.server,
      { type: "handoff_session", sessionId: "s-1", targetProvider: "codex" },
      ctx.ws,
    );

    const [, start] = handleStartMock.mock.calls[0];
    expect(start.initialPrompt).not.toContain("## Handoff note");
    expect(stopSessionAndNotifyMock).toHaveBeenCalledOnce();
  });

  it("interrupts and falls back when the note takes too long", async () => {
    const ctx = setup();
    ctx.setReply(() => {});
    waitIdleMock.mockResolvedValueOnce(false).mockResolvedValue(true);

    await handleHandoffSession(
      ctx.server,
      { type: "handoff_session", sessionId: "s-1", targetProvider: "codex" },
      ctx.ws,
    );

    expect(ctx.session.process.interrupt).toHaveBeenCalledOnce();
    expect(handleStartMock).toHaveBeenCalledOnce();
    expect(stopSessionAndNotifyMock).toHaveBeenCalledOnce();
  });

  it("keeps the source when the user interrupts the note turn", async () => {
    const ctx = setup();
    ctx.setReply((seq) => {
      ctx.session.historyEntries.push({
        seq: seq + 1,
        message: { type: "result", subtype: "interrupted" },
      });
    });

    await handleHandoffSession(
      ctx.server,
      { type: "handoff_session", sessionId: "s-1", targetProvider: "codex" },
      ctx.ws,
    );

    expect(handleStartMock).not.toHaveBeenCalled();
    expect(stopSessionAndNotifyMock).not.toHaveBeenCalled();
    expect(ctx.sent).toEqual([
      expect.objectContaining({ type: "error", errorCode: "handoff_failed" }),
    ]);
  });

  it("keeps the source when the target cannot be started", async () => {
    const ctx = setup();
    handleStartMock.mockResolvedValue(undefined);

    await handleHandoffSession(
      ctx.server,
      { type: "handoff_session", sessionId: "s-1", targetProvider: "codex" },
      ctx.ws,
    );

    expect(stopSessionAndNotifyMock).not.toHaveBeenCalled();
  });

  it("keeps the source when an ACP target ends while it starts", async () => {
    const start = async (ready: Promise<void>, isRunning = true, arrive = (_: any) => {}) => {
      const { server, session, ws, sent, sessions } = setup();
      handleStartMock.mockImplementation(async (_server, message) => {
        expect(message.initialPrompt).toBeUndefined();
        arrive(session);
        return "s-2";
      });
      const process = Object.assign(Object.create(AntigravityProcess.prototype), {
        waitUntilReady: () => ready,
      });
      Object.defineProperty(process, "isRunning", { value: isRunning });
      sessions.set("s-2", { id: "s-2", provider: "antigravity", process });
      await handleHandoffSession(
        server,
        { type: "handoff_session", sessionId: "s-1", targetProvider: "antigravity" },
        ws,
      );
      prompts.push(...server.handleClientMessage.mock.calls
        .map(([message]: any) => message)
        .filter((message: any) => message.sessionId === "s-2"));
      return sent;
    };
    const prompts: any[] = [];

    expect(await start(Promise.reject(new Error("Not signed in")))).toEqual([
      expect.objectContaining({
        sessionId: "s-1",
        errorCode: "handoff_failed",
        message: "Handoff failed: Not signed in",
      }),
    ]);
    expect(await start(Promise.resolve(), false)).toHaveLength(1);
    expect(stopSessionAndNotifyMock).not.toHaveBeenCalled();

    // It hangs: neither the source nor the client waits for ever.
    handoffTimings.targetReadyWaitMs = 5;
    const late = await start(new Promise(() => {}));
    handoffTimings.targetReadyWaitMs = 5_000;
    expect(late.map(({ sessionId }: any) => sessionId)).toEqual(["s-2", "s-1"]);
    expect(stopSessionAndNotifyMock.mock.calls.map(([, id]) => id)).toEqual(["s-2"]);
    expect(prompts).toEqual([]);

    // Called off: the target must not have begun.
    await start(Promise.resolve(), true, (session) => {
      session.userInputRevision = (session.userInputRevision ?? 0) + 1;
    });
    expect(prompts).toEqual([]);
    stopSessionAndNotifyMock.mockClear();

    expect(await start(Promise.resolve())).toEqual([]);
    expect(stopSessionAndNotifyMock).toHaveBeenCalledOnce();
    expect(prompts).toEqual([expect.objectContaining({ type: "input", text: expect.stringContaining(NOTE) })]);
  });

  it("goes on in the source when the target is stopped while it starts", async () => {
    const { server, ws, sent, sessions } = setup();
    vi.spyOn(acpProvider("copilot"), "catalog").mockResolvedValueOnce({ permissionModes: ["default"] } as any);
    let interrupted = false;
    const process = Object.assign(Object.create(CopilotProcess.prototype), {
      admitInput: () => ({ refused: undefined, get interrupted() { return interrupted; } }),
      waitUntilReady: async () => { interrupted = true; },
    });
    Object.defineProperty(process, "isRunning", { value: true });
    sessions.set("s-2", { id: "s-2", provider: "copilot", process });
    await handleHandoffSession(
      server,
      { type: "handoff_session", sessionId: "s-1", targetProvider: "copilot" },
      ws,
    );
    expect(stopSessionAndNotifyMock.mock.calls.map(([, id]) => id)).toEqual(["s-2"]);
    expect(server.handleClientMessage.mock.calls.map(([message]: any) => message.sessionId))
      .not.toContain("s-2");
    expect(sent.at(-1)).toMatchObject({ sessionId: "s-1", errorCode: "handoff_failed" });
  });

  it.each([
    ["its transcript is read", 0],
    ["it writes the note", 1],
    ["the transcript is saved", 1],
  ])("goes on in the source when it gets a message while %s", async (moment, requests) => {
    const { server, session, ws, sent } = setup();
    const arrive = () => { session.userInputRevision = (session.userInputRevision ?? 0) + 1; };
    if (requests === 0) {
      transcriptMock.mockImplementation(async () => { arrive(); return []; });
    } else if (moment === "it writes the note") {
      const answer = server.handleClientMessage.getMockImplementation()!;
      server.handleClientMessage.mockImplementation(async (msg: any) => { await answer(msg); arrive(); });
    } else {
      writeTranscriptMock.mockImplementationOnce(async () => { arrive(); return "/tmp/t.md"; });
    }
    await handleHandoffSession(
      server,
      { type: "handoff_session", sessionId: "s-1", targetProvider: "codex" },
      ws,
    );
    expect(sent.at(-1)).toMatchObject({ sessionId: "s-1", errorCode: "handoff_failed" });
    expect(server.handleClientMessage).toHaveBeenCalledTimes(requests);
    expect(handleStartMock).not.toHaveBeenCalled();
    expect(stopSessionAndNotifyMock).not.toHaveBeenCalled();
  });

  it("goes on in the source when it gets a message while the target starts", async () => {
    const handoffWhile = async (arrive: (session: any) => void, overrides = {}) => {
      const { server, session, ws, sent } = setup(overrides);
      stopSessionAndNotifyMock.mockClear();
      handleStartMock.mockImplementation(async () => {
        arrive(session);
        return "s-2";
      });
      await handleHandoffSession(
        server,
        { type: "handoff_session", sessionId: "s-1", targetProvider: "codex" },
        ws,
      );
      return { sent, stopped: stopSessionAndNotifyMock.mock.calls.map(([, id]) => id) };
    };
    // While the usage limit is reached, input is queued outside the history.
    for (const arrive of [
      (session: any) => { session.userInputRevision = (session.userInputRevision ?? 0) + 1; },
      (session: any) => { session.queuedInput = { itemId: "q-2", text: "Wait" }; },
    ]) {
      const { sent, stopped } = await handoffWhile(arrive);
      expect(stopped).toEqual(["s-2"]);
      expect(sent).toEqual([
        expect.objectContaining({ type: "error", sessionId: "s-2" }),
        expect.objectContaining({ sessionId: "s-1", errorCode: "handoff_failed" }),
      ]);
    }

    // Old inputs get new numbers when a Codex history is read again.
    expect(await handoffWhile((session) => {
      session.historyEntries = [{ seq: 500, message: { type: "user_input", text: "Earlier" } }];
    })).toEqual({ sent: [], stopped: ["s-1"] });

    // Queued before the handoff, and only rescheduled during it.
    expect(await handoffWhile((session) => {
      session.queuedInput = { ...session.queuedInput, waitingForUsageLimit: true };
    }, { queuedInput: { itemId: "q-1", text: "Earlier" } }))
      .toEqual({ sent: [], stopped: ["s-1"] });
  });

  describe("with keepSource", () => {
    const keep = (ctx: ReturnType<typeof setup>, extra = {}) =>
      handleHandoffSession(
        ctx.server,
        {
          type: "handoff_session", sessionId: "s-1", targetProvider: "codex",
          keepSource: true, ...extra,
        },
        ctx.ws,
      );

    it("asks for no note and leaves the source open", async () => {
      const ctx = setup();
      ctx.session.usageLimitUntil = 0;
      ctx.server.sessionManager.sessionMessenger = { poke: vi.fn() };
      await keep(ctx);
      expect(ctx.server.handleClientMessage).not.toHaveBeenCalled();
      expect(stopSessionAndNotifyMock).not.toHaveBeenCalled();
      expect(ctx.session.process.interrupt).not.toHaveBeenCalled();
      const prompt = handleStartMock.mock.calls[0][1].initialPrompt;
      expect(prompt).toContain("That session stays open");
      expect(prompt).toContain("Markup done.");
      expect(prompt).toContain("still open with the id s-1");
      expect(prompt).toContain("reached its usage limit");
      expect(ctx.sent).toEqual([]);
    });

    it("does not name the source while session messaging is off", async () => {
      const ctx = setup();
      await keep(ctx);
      expect(handleStartMock.mock.calls[0][1].initialPrompt).not.toContain("## Previous session");
    });

    it("moves the queued message to the target, held until then", async () => {
      const ctx = setup({
        queuedInput: { itemId: "q-1", text: "Then add tests", images: [{ base64: "", mimeType: "image/png" }] },
      });
      const manager = ctx.server.sessionManager;
      handleStartMock.mockImplementation(async () => {
        expect(manager.holdQueuedInput).toHaveBeenCalledWith("s-1");
        expect(manager.releaseQueue).not.toHaveBeenCalled();
        expect(manager.cancelQueuedInput).not.toHaveBeenCalled();
        return "s-2";
      });
      await keep(ctx);
      const prompt = handleStartMock.mock.calls[0][1].initialPrompt;
      expect(prompt).toContain("Then add tests");
      expect(prompt).toContain("/tmp/handoffs/q0.png");
      expect(manager.cancelQueuedInput).toHaveBeenCalledWith("s-1", "q-1");
      expect(manager.cancelQueuedInput.mock.invocationCallOrder[0])
        .toBeLessThan(manager.releaseQueue.mock.invocationCallOrder[0]);
    });

    it("goes on in the source when the queued message is withdrawn meanwhile", async () => {
      const ctx = setup({ queuedInput: { itemId: "q-1", text: "Then add tests" } });
      handleStartMock.mockImplementation(async () => {
        ctx.session.queuedInput = undefined;
        return "s-2";
      });
      await keep(ctx);
      expect(stopSessionAndNotifyMock.mock.calls.map(([, id]) => id)).toEqual(["s-2"]);
      expect(ctx.sent.at(-1)).toMatchObject({ sessionId: "s-1", errorCode: "handoff_failed" });
    });

    it.each([true, false])("drops the queued message only if an ACP target took it (%s)", async (taken) => {
      const ctx = setup({ queuedInput: { itemId: "q-1", text: "Then add tests" } });
      const target: any = { id: "s-2", provider: "antigravity", inputReceipts: new Map() };
      ctx.sessions.set("s-2", target);
      ctx.server.handleClientMessage.mockImplementation(async (msg: any) => {
        if (taken) target.inputReceipts.set(msg.clientMessageId, 1);
      });
      await keep(ctx, { targetProvider: "antigravity" });
      expect(ctx.server.sessionManager.cancelQueuedInput).toHaveBeenCalledTimes(taken ? 1 : 0);
      expect(ctx.sent.length).toBe(taken ? 0 : 1);
    });

    it("does not start the target beside a turn that cannot be interrupted", async () => {
      waitIdleMock.mockResolvedValue(false);
      const ctx = setup({ status: "running" });
      await keep(ctx);
      expect(handleStartMock).not.toHaveBeenCalled();
      expect(ctx.sent).toHaveLength(1);
    });

    it("keeps the queued message in the source when the target does not start", async () => {
      handleStartMock.mockResolvedValue(undefined);
      const ctx = setup({ queuedInput: { itemId: "q-1", text: "Then add tests" } });
      await keep(ctx);
      expect(ctx.server.sessionManager.cancelQueuedInput).not.toHaveBeenCalled();
      expect(ctx.server.sessionManager.releaseQueue).toHaveBeenCalledOnce();
    });

    it("interrupts a running turn and calls off the recovery of Codex", async () => {
      const process: any = Object.assign(new CodexProcess() as any, {
        status: "running", isRunning: true, interrupt: vi.fn(), cancelRecovery: vi.fn(),
      });
      const ctx = setup({ provider: "codex", status: "running", process });
      waitIdleMock.mockImplementationOnce(async () => {
        ctx.session.status = process.status = "idle";
        return true;
      });
      await keep(ctx, { targetProvider: "claude" });
      expect(process.interrupt).toHaveBeenCalledOnce();
      expect(process.cancelRecovery).toHaveBeenCalledOnce();
      expect(stopSessionAndNotifyMock).not.toHaveBeenCalled();
    });
  });

  it("passes on extra folders that belong to no project", async () => {
    const { server, ws } = setup({ additionalRoots: ["/tmp/shared"] });
    await handleHandoffSession(server, {
      type: "handoff_session", sessionId: "s-1", targetProvider: "codex",
    }, ws);
    const [, start] = handleStartMock.mock.calls[0];
    expect(start.additionalWritableRoots).toEqual(["/tmp/shared"]);
  });

  it("tells the source chat when the target could not be started", async () => {
    handleStartMock.mockResolvedValue(undefined);
    const { server, ws, sent } = setup();
    await handleHandoffSession(server, {
      type: "handoff_session", sessionId: "s-1", targetProvider: "codex",
    }, ws);
    expect(sent).toEqual([
      expect.objectContaining({ sessionId: "s-1", message: expect.stringContaining("could not be started") }),
    ]);
  });

  it("still hands off when the transcript cannot be read or saved", async () => {
    const ctx = setup();
    transcriptMock.mockRejectedValue(new Error("rpc failed"));

    await handleHandoffSession(
      ctx.server,
      { type: "handoff_session", sessionId: "s-1", targetProvider: "codex" },
      ctx.ws,
    );

    expect(writeTranscriptMock).not.toHaveBeenCalled();
    const [, start] = handleStartMock.mock.calls[0];
    expect(start.initialPrompt).toContain(NOTE);
    expect(start.initialPrompt).not.toContain("## Full transcript");
  });

  it("hands off the messages the session still holds when the rest cannot be read", async () => {
    const ctx = setup();
    Object.assign(ctx.session, { acpTranscript: [{ role: "user", content: "the latest wish" }] });
    transcriptMock.mockRejectedValue(new Error("timed out"));
    await handleHandoffSession(
      ctx.server,
      { type: "handoff_session", sessionId: "s-1", targetProvider: "codex" },
      ctx.ws,
    );
    expect(handleStartMock.mock.calls[0][1].initialPrompt).toContain("the latest wish");
  });

  it("rejects an unknown session, the same provider and a second request", async () => {
    const ctx = setup();
    await handleHandoffSession(
      ctx.server,
      { type: "handoff_session", sessionId: "missing", targetProvider: "codex" },
      ctx.ws,
    );
    await handleHandoffSession(
      ctx.server,
      { type: "handoff_session", sessionId: "s-1", targetProvider: "claude" },
      ctx.ws,
    );
    expect(ctx.sent.map((m) => m.message)).toEqual([
      "Session missing not found",
      "This session already runs in Claude Code",
    ]);

    let release!: () => void;
    transcriptMock.mockReturnValue(
      new Promise((resolve) => {
        release = () => resolve([]);
      }),
    );
    const first = handleHandoffSession(
      ctx.server,
      { type: "handoff_session", sessionId: "s-1", targetProvider: "codex" },
      ctx.ws,
    );
    await handleHandoffSession(
      ctx.server,
      { type: "handoff_session", sessionId: "s-1", targetProvider: "codex" },
      ctx.ws,
    );
    expect(ctx.sent.at(-1).message).toBe(
      "A handoff of this session is already in progress",
    );
    release();
    await first;
    expect(handleStartMock).toHaveBeenCalledOnce();
  });

  describe("mode and model of the target", () => {
    const run = async (
      ctx: ReturnType<typeof setup>,
      target: "claude" | "codex" | "antigravity",
      start?: Record<string, unknown>,
    ) => {
      await handleHandoffSession(
        ctx.server,
        {
          type: "handoff_session",
          sessionId: "s-1",
          targetProvider: target,
          ...(start ? { start } : {}),
        },
        ctx.ws,
      );
      return handleStartMock.mock.calls[0][1];
    };
    const claudeIn = (permissionMode: string) => {
      const ctx = setup();
      ctx.session.process.permissionMode = permissionMode;
      return ctx;
    };

    it("carries Claude auto over to Antigravity auto and keeps the model", async () => {
      const start = await run(claudeIn("auto"), "antigravity", {
        model: "gemini-3.8-pro",
        effort: "high",
        permissionMode: "default",
        projectPath: "/elsewhere",
      });
      expect(start).toMatchObject({
        provider: "antigravity",
        projectPath: "/tmp/project",
        model: "gemini-3.8-pro",
        effort: "high",
        permissionMode: "auto",
      });
      expect(start.executionMode).toBeUndefined();
    });

    it("carries Claude auto over to Codex auto review", async () => {
      const start = await run(claudeIn("auto"), "codex", {
        model: "gpt-6",
        codexPermissionsMode: "default",
        approvalPolicy: "on-request",
        sandboxMode: "workspace-write",
      });
      expect(start).toMatchObject({ model: "gpt-6", codexPermissionsMode: "autoReview" });
      expect(start.approvalPolicy).toBeUndefined();
      expect(start.sandboxMode).toBeUndefined();
    });

    it("carries Codex auto review over to Claude auto", async () => {
      const ctx = setup({
        provider: "codex",
        codexSettings: { codexPermissionsMode: "autoReview" },
      });
      const start = await run(ctx, "claude", { model: "opus", permissionMode: "default" });
      expect(start).toMatchObject({ model: "opus", permissionMode: "auto" });
    });

    it("uses the remembered mode when the target has no counterpart", async () => {
      // Codex has no accept-edits mode.
      const start = await run(claudeIn("acceptEdits"), "codex", {
        model: "gpt-6",
        codexPermissionsMode: "fullAccess",
      });
      expect(start).toMatchObject({ model: "gpt-6", codexPermissionsMode: "fullAccess" });
    });

    it("uses the remembered mode when Antigravity does not offer auto", async () => {
      const ctx = claudeIn("auto");
      ctx.server.antigravityCatalog.mockResolvedValue({
        permissionModes: ["default", "acceptEdits", "plan", "bypassPermissions"],
      });
      const start = await run(ctx, "antigravity", {
        model: "gemini-3.1-pro",
        permissionMode: "acceptEdits",
      });
      expect(start).toMatchObject({ model: "gemini-3.1-pro", permissionMode: "acceptEdits" });
    });

    it("uses the remembered mode when auto review is switched off", async () => {
      const ctx = claudeIn("auto");
      ctx.server.codexAutoReviewDisabled = true;
      const start = await run(ctx, "codex", { codexPermissionsMode: "default" });
      expect(start.codexPermissionsMode).toBe("default");
    });

    it("carries the mode over for an app that sends no start options", async () => {
      const start = await run(claudeIn("auto"), "antigravity");
      expect(start.permissionMode).toBe("auto");
    });

    it("drops remembered options that are not valid but keeps the mode", async () => {
      const start = await run(claudeIn("auto"), "antigravity", {
        model: 5,
        permissionMode: "default",
      });
      expect(start.permissionMode).toBe("auto");
      expect(start.model).toBeUndefined();
    });
  });

  describe("carried-over name", () => {
    it("keeps the name in memory for a provider without a name store", async () => {
      const ctx = setup({
        provider: "test_cli",
        name: "Login form",
        claudeSessionId: "external-id",
      });
      await persistSessionName(ctx.server, "s-1", "Login form");
      expect(renameClaudeMock).not.toHaveBeenCalled();
      expect(ctx.server.antigravityStore.setName).not.toHaveBeenCalled();
    });

    const handoff = (ctx: ReturnType<typeof setup>, target: "claude" | "codex") =>
      handleHandoffSession(
        ctx.server,
        { type: "handoff_session", sessionId: "s-1", targetProvider: target },
        ctx.ws,
      );

    it("is saved once the Claude transcript exists", async () => {
      const ctx = setup({ provider: "codex", name: "Login form" });
      const target: any = {
        id: "s-2",
        provider: "claude",
        projectPath: "/tmp/project",
        name: "Login form",
        process: {},
      };
      ctx.sessions.set("s-2", target);
      renameClaudeMock.mockResolvedValueOnce(false).mockResolvedValue(true);

      await handoff(ctx, "claude");
      expect(renameClaudeMock).not.toHaveBeenCalled();

      target.claudeSessionId = "claude-new";
      await vi.waitFor(() => expect(renameClaudeMock).toHaveBeenCalledTimes(2));
      expect(renameClaudeMock).toHaveBeenLastCalledWith(
        "/tmp/project",
        "claude-new",
        "Login form",
      );
    });

    it("is retried while the Codex rollout is still empty", async () => {
      const ctx = setup({ name: "Login form" });
      const process: any = new (CodexProcess as any)();
      process.sessionId = "thread-new";
      process.renameThread = vi
        .fn()
        .mockRejectedValueOnce(new Error("rollout is empty"))
        .mockResolvedValue(undefined);
      ctx.sessions.set("s-2", {
        id: "s-2",
        provider: "codex",
        projectPath: "/tmp/project",
        name: "Login form",
        process,
      });

      await handoff(ctx, "codex").catch(() => {});
      await vi.waitFor(() => expect(process.renameThread).toHaveBeenCalledTimes(2));
      expect(process.renameThread).toHaveBeenLastCalledWith("Login form");
    });

    it("is left alone after the user renamed the session", async () => {
      const ctx = setup({ provider: "codex", name: "Login form" });
      ctx.sessions.set("s-2", {
        id: "s-2",
        provider: "claude",
        projectPath: "/tmp/project",
        name: "Renamed by the user",
        claudeSessionId: "claude-new",
        process: {},
      });

      await handoff(ctx, "claude");
      await new Promise((resolve) => setTimeout(resolve, 20));
      expect(renameClaudeMock).not.toHaveBeenCalled();
    });
  });
});
