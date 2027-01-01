import { afterEach, beforeEach, describe, it, expect, vi } from "vitest";
import { mkdirSync, mkdtempSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { trustClaudeProject } from "./claude-project-trust.js";
import {
  canArmBypassPermissions,
  buildAskUserAnswers,
  resolvePermissionMode,
  ACCEPT_EDITS_AUTO_APPROVE,
  buildSessionToolServer,
  extractTokenUsage,
  buildThinkingOptions,
  extractStreamingToolHint,
  isFileEditToolName,
  sdkMessageToServerMessage,
  sdkMessageToServerMessages,
  hasExplicitClaudeCredential,
  isClaudeOAuthOptInEnabled,
  canStartClaudeSdk,
  listAvailableClaudeModels,
  stripClaudeModelPricing,
  backgroundTasksFromSdk,
  SdkProcess,
} from "./sdk-process.js";
import type { ServerMessage } from "./parser.js";

const { mockSdkQuery } = vi.hoisted(() => ({
  mockSdkQuery: vi.fn(),
}));

vi.mock("@anthropic-ai/claude-agent-sdk", async (importOriginal) => ({
  ...(await importOriginal<typeof import("@anthropic-ai/claude-agent-sdk")>()),
  query: mockSdkQuery,
}));

// ---- Session tools ----

describe("buildSessionToolServer", () => {
  const host = {
    definitions: [
      { name: "list_sessions", description: "List", params: {}, readOnly: true },
      {
        name: "send_message",
        description: "Send",
        params: {
          to: { type: "string" as const, description: "who", required: true },
          expect_reply: { type: "boolean" as const, description: "reply?" },
        },
      },
    ],
    call: vi.fn(async () => ({ text: "ok" })),
  };

  it("allows the Bridge's own tools up front, outside the permission flow", () => {
    const built = buildSessionToolServer(host);
    expect(built.allowedTools).toEqual([
      "mcp__sozoro__list_sessions",
      "mcp__sozoro__send_message",
    ]);
    expect(Object.keys(built.mcpServers)).toEqual(["sozoro"]);
    expect(built.mcpServers.sozoro).toMatchObject({
      type: "sdk",
      name: "sozoro",
    });
  });

  it("makes a new server for every query", () => {
    expect(buildSessionToolServer(host).mcpServers.sozoro.instance).not.toBe(
      buildSessionToolServer(host).mcpServers.sozoro.instance,
    );
  });
});

// ---- ACCEPT_EDITS_AUTO_APPROVE ----

describe("ACCEPT_EDITS_AUTO_APPROVE", () => {
  it("contains file operation tools", () => {
    expect(ACCEPT_EDITS_AUTO_APPROVE.has("Read")).toBe(true);
    expect(ACCEPT_EDITS_AUTO_APPROVE.has("Edit")).toBe(true);
    expect(ACCEPT_EDITS_AUTO_APPROVE.has("Write")).toBe(true);
    expect(ACCEPT_EDITS_AUTO_APPROVE.has("Glob")).toBe(true);
    expect(ACCEPT_EDITS_AUTO_APPROVE.has("Grep")).toBe(true);
  });

  it("contains task tools", () => {
    expect(ACCEPT_EDITS_AUTO_APPROVE.has("TaskCreate")).toBe(true);
    expect(ACCEPT_EDITS_AUTO_APPROVE.has("TaskUpdate")).toBe(true);
    expect(ACCEPT_EDITS_AUTO_APPROVE.has("TaskList")).toBe(true);
    expect(ACCEPT_EDITS_AUTO_APPROVE.has("TaskGet")).toBe(true);
  });

  it("does not contain Bash", () => {
    expect(ACCEPT_EDITS_AUTO_APPROVE.has("Bash")).toBe(false);
  });

  it("does not contain ExitPlanMode", () => {
    expect(ACCEPT_EDITS_AUTO_APPROVE.has("ExitPlanMode")).toBe(false);
  });
});


describe("canArmBypassPermissions", () => {
  it("arms non-root processes", () => {
    expect(canArmBypassPermissions(501, {})).toBe(true);
    expect(canArmBypassPermissions(undefined, {})).toBe(true);
  });

  it("arms root only inside a sandbox", () => {
    expect(canArmBypassPermissions(0, {})).toBe(false);
    expect(canArmBypassPermissions(0, { IS_SANDBOX: "1" })).toBe(true);
  });
});

describe("isFileEditToolName", () => {
  it("returns true for file mutation tools", () => {
    expect(isFileEditToolName("Edit")).toBe(true);
    expect(isFileEditToolName("Write")).toBe(true);
    expect(isFileEditToolName("MultiEdit")).toBe(true);
    expect(isFileEditToolName("NotebookEdit")).toBe(true);
  });

  it("returns false for non-file tools", () => {
    expect(isFileEditToolName("Read")).toBe(false);
    expect(isFileEditToolName("Bash")).toBe(false);
  });
});

describe("extractTokenUsage", () => {
  it("extracts snake_case usage fields", () => {
    expect(
      extractTokenUsage({
        input_tokens: 1200,
        cached_input_tokens: 300,
        output_tokens: 450,
      }),
    ).toEqual({
      inputTokens: 1200,
      cachedInputTokens: 300,
      outputTokens: 450,
    });
  });

  it("extracts camelCase usage fields", () => {
    expect(
      extractTokenUsage({
        inputTokens: 10,
        cacheReadInputTokens: 4,
        outputTokens: 20,
      }),
    ).toEqual({
      inputTokens: 10,
      cachedInputTokens: 4,
      outputTokens: 20,
    });
  });

  it("returns empty object for invalid usage payload", () => {
    expect(extractTokenUsage(null)).toEqual({});
    expect(extractTokenUsage("invalid")).toEqual({});
    expect(extractTokenUsage([])).toEqual({});
  });
});

describe("buildThinkingOptions", () => {
  it("forces adaptive summarized thinking for claude-opus-4-7+", () => {
    expect(buildThinkingOptions("claude-opus-4-7")).toEqual({
      thinking: { type: "adaptive", display: "summarized" },
    });
    expect(buildThinkingOptions("claude-opus-4-8")).toEqual({
      thinking: { type: "adaptive", display: "summarized" },
    });
  });

  it("forces adaptive summarized thinking for claude-opus-4-7[1m]", () => {
    expect(buildThinkingOptions("claude-opus-4-7[1m]")).toEqual({
      thinking: { type: "adaptive", display: "summarized" },
    });
  });

  it("returns empty options for other models", () => {
    expect(buildThinkingOptions("claude-sonnet-4-6")).toEqual({});
  });
});

// ---- sdkMessageToServerMessage ----

describe("sdkMessageToServerMessage", () => {
  describe("assistant thinking filtering", () => {
    it("removes whitespace-only thinking while preserving visible content", () => {
      const sdkMsg = {
        type: "assistant" as const,
        message: {
          role: "assistant",
          content: [
            { type: "thinking", thinking: " \n\t " },
            { type: "text", text: "Visible response" },
          ],
        },
        session_id: "test-session",
      };

      expect(sdkMessageToServerMessage(sdkMsg as any)).toMatchObject({
        type: "assistant",
        message: {
          content: [{ type: "text", text: "Visible response" }],
        },
      });
    });

    it("drops assistant messages containing only whitespace thinking", () => {
      const sdkMsg = {
        type: "assistant" as const,
        message: {
          role: "assistant",
          content: [{ type: "thinking", thinking: "\n  " }],
        },
        session_id: "test-session",
      };

      expect(sdkMessageToServerMessage(sdkMsg as any)).toBeNull();
    });

    it("delivers narration thinking as visible text", () => {
      const sdkMsg = {
        type: "assistant" as const,
        message: {
          role: "assistant",
          content: [
            { type: "thinking", thinking: "" },
            { type: "thinking", thinking: "Tag is missing; releasing now.\n\n" },
            { type: "tool_use", id: "tu-1", name: "Bash", input: {} },
          ],
        },
        narration_block_indexes: [1],
        session_id: "test-session",
      };

      expect(sdkMessageToServerMessage(sdkMsg as any)).toMatchObject({
        type: "assistant",
        message: {
          content: [
            { type: "text", text: "Tag is missing; releasing now." },
            { type: "tool_use", id: "tu-1" },
          ],
        },
      });
    });
  });

  describe("tool_use_summary handling", () => {
    it("converts SDKToolUseSummaryMessage to ServerMessage", () => {
      const sdkMsg = {
        type: "tool_use_summary" as const,
        summary: "Read 3 files and analyzed code",
        preceding_tool_use_ids: ["tu-1", "tu-2", "tu-3"],
        uuid: "test-uuid" as `${string}-${string}-${string}-${string}-${string}`,
        session_id: "test-session",
      };

      const serverMsg = sdkMessageToServerMessage(sdkMsg);

      expect(serverMsg).toEqual({
        type: "tool_use_summary",
        summary: "Read 3 files and analyzed code",
        precedingToolUseIds: ["tu-1", "tu-2", "tu-3"],
      });
    });

    it("handles empty preceding_tool_use_ids", () => {
      const sdkMsg = {
        type: "tool_use_summary" as const,
        summary: "Quick analysis completed",
        preceding_tool_use_ids: [],
        uuid: "test-uuid" as `${string}-${string}-${string}-${string}-${string}`,
        session_id: "test-session",
      };

      const serverMsg = sdkMessageToServerMessage(sdkMsg);

      expect(serverMsg).toEqual({
        type: "tool_use_summary",
        summary: "Quick analysis completed",
        precedingToolUseIds: [],
      });
    });
  });

  describe("result message stop_reason handling", () => {
    it("forwards stop_reason from success result", () => {
      const sdkMsg = {
        type: "result" as const,
        subtype: "success",
        result: "Done",
        total_cost_usd: 0.05,
        duration_ms: 1234,
        stop_reason: "end_turn",
        uuid: "test-uuid" as `${string}-${string}-${string}-${string}-${string}`,
        session_id: "test-session",
      };

      const serverMsg = sdkMessageToServerMessage(sdkMsg as any);

      expect(serverMsg).toEqual({
        type: "result",
        subtype: "success",
        result: "Done",
        cost: 0.05,
        duration: 1234,
        sessionId: "test-session",
        stopReason: "end_turn",
      });
    });

    it("forwards stop_reason from error result", () => {
      const sdkMsg = {
        type: "result" as const,
        subtype: "error",
        errors: ["Something failed"],
        stop_reason: "max_tokens",
        uuid: "test-uuid" as `${string}-${string}-${string}-${string}-${string}`,
        session_id: "test-session",
      };

      const serverMsg = sdkMessageToServerMessage(sdkMsg as any);

      expect(serverMsg).toEqual({
        type: "result",
        subtype: "error",
        error: "Something failed",
        sessionId: "test-session",
        stopReason: "max_tokens",
      });
    });

    it("suppresses Claude's internal EDE diagnostic result", () => {
      const sdkMsg = {
        type: "result" as const,
        subtype: "error_during_execution",
        errors: [
          "[ede_diagnostic] result_type=user last_content_type=n/a stop_reason=tool_use",
        ],
        stop_reason: "tool_use",
        session_id: "test-session",
      };

      expect(sdkMessageToServerMessage(sdkMsg as any)).toBeNull();
    });

    it("keeps a real error while removing its internal EDE diagnostic", () => {
      const sdkMsg = {
        type: "result" as const,
        subtype: "error_during_execution",
        errors: [
          "[ede_diagnostic] result_type=user last_content_type=n/a stop_reason=tool_use",
          "MCP server disconnected",
        ],
        stop_reason: "tool_use",
        session_id: "test-session",
      };

      expect(sdkMessageToServerMessage(sdkMsg as any)).toEqual({
        type: "result",
        subtype: "error",
        error: "MCP server disconnected",
        sessionId: "test-session",
        stopReason: "tool_use",
      });
    });

    it("omits stopReason when not present in SDK message", () => {
      const sdkMsg = {
        type: "result" as const,
        subtype: "success",
        result: "Done",
        total_cost_usd: 0.01,
        duration_ms: 500,
        uuid: "test-uuid" as `${string}-${string}-${string}-${string}-${string}`,
        session_id: "test-session",
      };

      const serverMsg = sdkMessageToServerMessage(sdkMsg as any);

      expect(serverMsg).toMatchObject({
        type: "result",
        subtype: "success",
      });
      expect((serverMsg as any).stopReason).toBeUndefined();
    });

    it("includes token usage from SDK result.usage", () => {
      const sdkMsg = {
        type: "result" as const,
        subtype: "success",
        result: "Done",
        total_cost_usd: 0.02,
        duration_ms: 777,
        usage: {
          input_tokens: 1234,
          cached_input_tokens: 321,
          output_tokens: 456,
        },
        uuid: "test-uuid" as `${string}-${string}-${string}-${string}-${string}`,
        session_id: "test-session",
      };

      const serverMsg = sdkMessageToServerMessage(sdkMsg as any);

      expect(serverMsg).toMatchObject({
        type: "result",
        subtype: "success",
        inputTokens: 1234,
        cachedInputTokens: 321,
        outputTokens: 456,
      });
    });
  });

  describe("Claude status handling", () => {
    it("surfaces context compaction failures", () => {
      expect(
        sdkMessageToServerMessage({
          type: "system",
          subtype: "status",
          status: null,
          compact_result: "failed",
          compact_error: "summary request timed out",
          session_id: "test-session",
        } as any),
      ).toEqual({
        type: "error",
        message: "Claude context compaction failed: summary request timed out",
        errorCode: "claude_compaction_failed",
      });
    });

    it("uses a stable fallback when compaction has no error detail", () => {
      expect(
        sdkMessageToServerMessage({
          type: "system",
          subtype: "status",
          status: null,
          compact_result: "failed",
          session_id: "test-session",
        } as any),
      ).toEqual({
        type: "error",
        message: "Claude context compaction failed.",
        errorCode: "claude_compaction_failed",
      });
    });
  });

  describe("returns null for unhandled message types", () => {
    it("returns null for unknown message type", () => {
      const sdkMsg = {
        type: "unknown_type" as const,
        session_id: "test-session",
      };

      const serverMsg = sdkMessageToServerMessage(sdkMsg as any);

      expect(serverMsg).toBeNull();
    });
  });

  describe("UUID tracking", () => {
    it("includes messageUuid for assistant messages with uuid", () => {
      const sdkMsg = {
        type: "assistant" as const,
        message: {
          role: "assistant",
          content: [{ type: "text", text: "Hello" }],
        },
        uuid: "ast-uuid-123" as `${string}-${string}-${string}-${string}-${string}`,
        session_id: "test-session",
      };

      const serverMsg = sdkMessageToServerMessage(sdkMsg as any);

      expect(serverMsg).toMatchObject({
        type: "assistant",
        messageUuid: "ast-uuid-123",
      });
    });

    it("omits messageUuid for assistant messages without uuid", () => {
      const sdkMsg = {
        type: "assistant" as const,
        message: {
          role: "assistant",
          content: [{ type: "text", text: "Hello" }],
        },
        session_id: "test-session",
      };

      const serverMsg = sdkMessageToServerMessage(sdkMsg as any);

      expect(serverMsg).toMatchObject({ type: "assistant" });
      expect((serverMsg as any).messageUuid).toBeUndefined();
    });

    it("includes userMessageUuid for tool_result from user messages with uuid", () => {
      const sdkMsg = {
        type: "user" as const,
        message: {
          role: "user",
          content: [
            {
              type: "tool_result",
              tool_use_id: "tu-1",
              content: "result text",
            },
          ],
        },
        uuid: "usr-uuid-456" as `${string}-${string}-${string}-${string}-${string}`,
        session_id: "test-session",
      };

      const serverMsg = sdkMessageToServerMessage(sdkMsg as any);

      expect(serverMsg).toMatchObject({
        type: "tool_result",
        toolUseId: "tu-1",
        userMessageUuid: "usr-uuid-456",
      });
    });

    it("omits userMessageUuid for tool_result from user messages without uuid", () => {
      const sdkMsg = {
        type: "user" as const,
        message: {
          role: "user",
          content: [
            {
              type: "tool_result",
              tool_use_id: "tu-1",
              content: "result text",
            },
          ],
        },
        session_id: "test-session",
      };

      const serverMsg = sdkMessageToServerMessage(sdkMsg as any);

      expect(serverMsg).toMatchObject({
        type: "tool_result",
        toolUseId: "tu-1",
      });
      expect((serverMsg as any).userMessageUuid).toBeUndefined();
    });

    it("converts user text-only message to user_input", () => {
      const sdkMsg = {
        type: "user" as const,
        message: {
          role: "user",
          content: [{ type: "text", text: "Hello Claude" }],
        },
        uuid: "usr-text-789" as `${string}-${string}-${string}-${string}-${string}`,
        session_id: "test-session",
      };

      const serverMsg = sdkMessageToServerMessage(sdkMsg as any);

      expect(serverMsg).toMatchObject({
        type: "user_input",
        text: "Hello Claude",
        userMessageUuid: "usr-text-789",
      });
    });

    it("converts user text-only message without uuid", () => {
      const sdkMsg = {
        type: "user" as const,
        message: {
          role: "user",
          content: [{ type: "text", text: "Hello" }],
        },
        session_id: "test-session",
      };

      const serverMsg = sdkMessageToServerMessage(sdkMsg as any);

      expect(serverMsg).toMatchObject({
        type: "user_input",
        text: "Hello",
      });
      expect((serverMsg as any).userMessageUuid).toBeUndefined();
    });

    it("passes isSynthetic flag on synthetic user message", () => {
      const sdkMsg = {
        type: "user" as const,
        message: {
          role: "user",
          content: [{ type: "text", text: "Plan approval prompt" }],
        },
        isSynthetic: true,
        uuid: "usr-syn-111" as `${string}-${string}-${string}-${string}-${string}`,
        session_id: "test-session",
      };

      const serverMsg = sdkMessageToServerMessage(sdkMsg as any);

      expect(serverMsg).toMatchObject({
        type: "user_input",
        text: "Plan approval prompt",
        userMessageUuid: "usr-syn-111",
        isSynthetic: true,
      });
    });

    it("marks internal task notifications as synthetic when the SDK omits the flag", () => {
      const sdkMsg = {
        type: "user" as const,
        message: {
          role: "user",
          content: [
            {
              type: "text",
              text: "<task-notification>\n<status>killed</status>\n</task-notification>",
            },
          ],
        },
        uuid: "usr-task-111" as `${string}-${string}-${string}-${string}-${string}`,
        session_id: "test-session",
      };

      const serverMsg = sdkMessageToServerMessage(sdkMsg as any);

      expect(serverMsg).toMatchObject({
        type: "user_input",
        isSynthetic: true,
      });
    });

    it("omits isSynthetic when not set on user message", () => {
      const sdkMsg = {
        type: "user" as const,
        message: {
          role: "user",
          content: [{ type: "text", text: "Hello Claude" }],
        },
        uuid: "usr-real-222" as `${string}-${string}-${string}-${string}-${string}`,
        session_id: "test-session",
      };

      const serverMsg = sdkMessageToServerMessage(sdkMsg as any);

      expect(serverMsg).toMatchObject({
        type: "user_input",
        text: "Hello Claude",
        userMessageUuid: "usr-real-222",
      });
      expect((serverMsg as any).isSynthetic).toBeUndefined();
    });

    it("prefers tool_result over text when both present in user message", () => {
      const sdkMsg = {
        type: "user" as const,
        message: {
          role: "user",
          content: [
            { type: "text", text: "some text" },
            { type: "tool_result", tool_use_id: "tu-mix", content: "result" },
          ],
        },
        uuid: "usr-mix-000" as `${string}-${string}-${string}-${string}-${string}`,
        session_id: "test-session",
      };

      const serverMsg = sdkMessageToServerMessage(sdkMsg as any);

      expect(serverMsg).toMatchObject({
        type: "tool_result",
        toolUseId: "tu-mix",
        userMessageUuid: "usr-mix-000",
      });
    });
  });
});

// ---- SdkProcess.approveAlways permission mode transition ----

describe("SdkProcess.approveAlways", () => {
  /** Ask through canUseTool so the pending entry carries the SDK options. */
  function ask(
    toolName: string,
    input: Record<string, unknown>,
    options: Record<string, unknown> = {},
    initialMode = "default",
  ) {
    const proc = new SdkProcess();
    const internal = proc as any;
    internal._permissionMode = initialMode;
    internal._sessionId = "test-session";
    const messages: ServerMessage[] = [];
    proc.on("message", (msg) => messages.push(msg));
    const result = internal.handleCanUseTool(toolName, input, {
      signal: new AbortController().signal,
      toolUseID: "tool-1",
      ...options,
    }) as Promise<any>;
    const request = messages.find((m) => m.type === "permission_request") as any;
    return { proc, result, messages, request };
  }

  const npmSuggestion = {
    type: "addRules",
    rules: [{ toolName: "Bash", ruleContent: "npm test:*" }],
    behavior: "allow",
    destination: "localSettings",
  };

  it("returns the SDK's suggestions, kept in the session", async () => {
    const { proc, result, request } = ask(
      "Bash",
      { command: "npm test" },
      { suggestions: [npmSuggestion] },
    );
    expect(request.input.availableDecisions).toBeUndefined();

    proc.approveAlways("tool-1");

    expect(await result).toEqual({
      behavior: "allow",
      updatedInput: { command: "npm test" },
      updatedPermissions: [{ ...npmSuggestion, destination: "session" }],
      decisionClassification: "user_permanent",
    });
  });

  it("never sends a whole-tool rule when the SDK offers none", async () => {
    const { proc, result, request } = ask("Bash", { command: "rm -rf build" });
    expect(request.input.availableDecisions).toEqual(["accept", "decline"]);

    proc.approveAlways("tool-1");

    const answer = await result;
    expect(answer.behavior).toBe("allow");
    expect(answer.updatedPermissions).toBeUndefined();
  });

  it("does not offer always when the SDK suppresses it", async () => {
    const { proc, result, request } = ask(
      "Bash",
      { command: "git push" },
      { suggestions: [npmSuggestion], suppressAlwaysAllowRule: true },
    );
    expect(request.input.availableDecisions).toEqual(["accept", "decline"]);

    proc.approveAlways("tool-1");

    expect((await result).updatedPermissions).toBeUndefined();
  });

  it("asks the CLI again instead of matching earlier approvals itself", async () => {
    const first = ask("Bash", { command: "npm test" }, { suggestions: [npmSuggestion] });
    first.proc.approveAlways("tool-1");
    await first.result;

    const internal = first.proc as any;
    void internal.handleCanUseTool("Bash", { command: "npm test && rm -rf x" }, {
      signal: new AbortController().signal,
      toolUseID: "tool-2",
    });
    expect(first.proc.getPendingPermission("tool-2")).toBeDefined();
  });

  it("switches file edits to acceptEdits and reports the mode", async () => {
    const { proc, result, messages } = ask("Edit", { file_path: "/test/file.ts" });

    proc.approveAlways("tool-1");

    expect((await result).updatedPermissions).toEqual([
      { type: "setMode", mode: "acceptEdits", destination: "session" },
    ]);
    const modeMsg = messages.find(
      (m) => m.type === "system" && (m as any).subtype === "set_permission_mode",
    ) as any;
    expect(modeMsg?.permissionMode).toBe("acceptEdits");
    expect(modeMsg?.sessionId).toBe("test-session");
    expect(proc.permissionMode).toBe("acceptEdits");
  });

  it("does NOT re-emit when already in acceptEdits mode", async () => {
    const { proc, result, messages } = ask("Write", { file_path: "/a" }, {}, "acceptEdits");

    proc.approveAlways("tool-1");
    await result;

    expect(messages.some(
      (m) => m.type === "system" && (m as any).subtype === "set_permission_mode",
    )).toBe(false);
  });

  it("does NOT change the mode for a rule suggestion", async () => {
    const { proc, result, messages } = ask(
      "Bash",
      { command: "npm test" },
      { suggestions: [npmSuggestion] },
    );

    proc.approveAlways("tool-1");
    await result;

    expect(messages.some(
      (m) => m.type === "system" && (m as any).subtype === "set_permission_mode",
    )).toBe(false);
    expect(proc.permissionMode).toBe("default");
  });

  it("reports whether a requested tool action was accepted", () => {
    const { proc } = ask("Bash", { command: "ls" });

    expect(proc.approveAlways("tool-1")).toBe(true);
    expect(proc.approve("missing")).toBe(false);
    expect(proc.approveAlways("missing")).toBe(false);
    expect(proc.reject("missing")).toBe(false);
    expect(proc.answer("missing", "answer")).toBe(false);
  });
});

describe("SdkProcess settings", () => {
  it("keeps the model when a later flag update fails", async () => {
    const proc = new SdkProcess();
    (proc as any).queryInstance = {
      setModel: vi.fn(async () => {}),
      applyFlagSettings: vi.fn(async () => {
        throw new Error("flags rejected");
      }),
    };
    (proc as any)._settings = { model: "sonnet", effort: "high" };
    await expect(
      proc.updateSettings({ model: "opus", effort: "low" }),
    ).rejects.toThrow("flags rejected");
    expect(proc.settings).toEqual({ model: "opus", effort: "high" });
  });

  it("settles once every running change has finished, also a failed one", async () => {
    const proc = new SdkProcess();
    const pending: Array<{ resolve: () => void; reject: (e: Error) => void }> = [];
    (proc as any).queryInstance = {
      setModel: vi.fn(
        () => new Promise<void>((resolve, reject) => pending.push({ resolve, reject })),
      ),
      applyFlagSettings: vi.fn(async () => {}),
    };
    const failed = proc.updateSettings({ model: "opus" }).catch(() => {});
    const changed = proc.updateSettings({ model: "sonnet" });
    let settled = false;
    const wait = proc.settingsSettled().then(() => {
      settled = true;
    });

    pending[1].resolve();
    await changed;
    expect(settled).toBe(false);
    pending[0].reject(new Error("no"));
    await failed;
    await wait;
    expect(proc.settings.model).toBe("sonnet");
  });

  it("waits also for a change that starts during the wait", async () => {
    const proc = new SdkProcess();
    const confirm: Array<() => void> = [];
    (proc as any).queryInstance = {
      setModel: () => new Promise<void>((resolve) => confirm.push(resolve)),
    };
    const first = proc.updateSettings({ model: "opus" });
    let settled = false;
    const wait = proc.settingsSettled().then(() => {
      settled = true;
    });
    const second = proc.updateSettings({ model: "sonnet" });

    confirm[0]();
    await first;
    await new Promise((resolve) => setImmediate(resolve));
    expect(settled).toBe(false);
    confirm[1]();
    await second;
    await wait;
    expect(proc.settings.model).toBe("sonnet");
  });

  it("does not wait for ever for a change to be confirmed", async () => {
    vi.useFakeTimers();
    try {
      const proc = new SdkProcess();
      (proc as any).queryInstance = { setModel: () => new Promise(() => {}) };
      void proc.updateSettings({ model: "opus" });
      const settled = expect(proc.settingsSettled()).rejects.toThrow("has not confirmed");
      await vi.advanceTimersByTimeAsync(15_000);
      await settled;
    } finally {
      vi.useRealTimers();
    }
  });

  it("announces input_ready after a result publishes idle", () => {
    const proc = new SdkProcess();
    const internal = proc as any;
    internal._status = "running";
    internal.queryInstance = {};
    const order: string[] = [];
    proc.on("message", (m: any) => {
      if (m.type === "status") order.push(`status:${m.status}`);
    });
    proc.on("input_ready", () => order.push("input_ready"));
    internal.updateStatusFromMessage({ type: "result", subtype: "success" });
    expect(order).toEqual(["status:idle", "input_ready"]);

    internal._status = "running";
    internal.stopped = true;
    order.length = 0;
    internal.updateStatusFromMessage({ type: "result", subtype: "success" });
    expect(order).toEqual(["status:idle"]);
  });

  it("keeps idle status when the CLI echoes a local model command", () => {
    const proc = new SdkProcess();
    const internal = proc as any;
    internal._status = "idle";
    internal.updateStatusFromMessage({
      type: "user",
      message: {
        role: "user",
        content:
          "<local-command-stdout>Set model to `sonnet (claude-sonnet-5-5)`</local-command-stdout>",
      },
    });
    expect(proc.status).toBe("idle");

    internal.updateStatusFromMessage({
      type: "user",
      message: {
        role: "user",
        content: [{ type: "tool_result", tool_use_id: "t1", content: "ok" }],
      },
    });
    expect(proc.status).toBe("running");
  });

  it("applies only changed model, effort and fast mode", async () => {
    const proc = new SdkProcess();
    const setModel = vi.fn(async () => {});
    const applyFlagSettings = vi.fn(async () => {});
    (proc as any).queryInstance = { setModel, applyFlagSettings };
    (proc as any)._settings = { model: "sonnet", effort: "high" };

    await proc.updateSettings({ model: "opus", effort: "high", fastMode: true });
    expect(setModel).toHaveBeenCalledWith("opus");
    // Effort is re-applied after a model switch so the new model uses it.
    expect(applyFlagSettings).toHaveBeenCalledWith({
      effortLevel: "high",
      fastMode: true,
    });
    expect(proc.settings).toEqual({ model: "opus", effort: "high", fastMode: true });

    setModel.mockClear();
    applyFlagSettings.mockClear();
    await proc.updateSettings({ effort: "low" });
    expect(setModel).not.toHaveBeenCalled();
    expect(applyFlagSettings).toHaveBeenCalledWith({ effortLevel: "low" });

    applyFlagSettings.mockClear();
    await proc.updateSettings({ fastMode: true });
    expect(applyFlagSettings).not.toHaveBeenCalled();
  });

  it("toggles ultracode and keeps it on across effort and model changes", async () => {
    const proc = new SdkProcess();
    const setModel = vi.fn(async () => {});
    const applyFlagSettings = vi.fn(async () => {});
    (proc as any).queryInstance = { setModel, applyFlagSettings };
    (proc as any)._settings = { model: "opus", effort: "high" };

    await proc.updateSettings({ ultracode: true });
    expect(applyFlagSettings).toHaveBeenCalledWith({ ultracode: true });
    expect(proc.settings.ultracode).toBe(true);

    // An effort change alone would turn ultracode off in Claude Code.
    applyFlagSettings.mockClear();
    await proc.updateSettings({ effort: "max" });
    expect(applyFlagSettings).toHaveBeenCalledWith({
      effortLevel: "max",
      ultracode: true,
    });

    applyFlagSettings.mockClear();
    await proc.updateSettings({ model: "sonnet" });
    expect(applyFlagSettings).toHaveBeenCalledWith({ ultracode: true });

    applyFlagSettings.mockClear();
    await proc.updateSettings({ effort: "max", ultracode: true });
    expect(applyFlagSettings).not.toHaveBeenCalled();

    await proc.updateSettings({ ultracode: false });
    expect(applyFlagSettings).toHaveBeenCalledWith({ ultracode: false });
    expect(proc.settings.ultracode).toBe(false);
  });

  it("keeps ultracode off when Claude Code rejects it", async () => {
    const proc = new SdkProcess();
    (proc as any).queryInstance = {
      setModel: vi.fn(),
      applyFlagSettings: vi.fn(async () => {
        throw new Error("ultracode is not available for this session");
      }),
    };
    (proc as any)._settings = { model: "haiku" };
    await expect(proc.updateSettings({ ultracode: true })).rejects.toThrow(
      "ultracode is not available",
    );
    expect(proc.settings).toEqual({ model: "haiku" });
  });

  it("maps the default model to the SDK default", async () => {
    const proc = new SdkProcess();
    const setModel = vi.fn(async () => {});
    (proc as any).queryInstance = { setModel, applyFlagSettings: vi.fn() };
    (proc as any)._settings = { model: "opus" };
    await proc.updateSettings({ model: "default" });
    expect(setModel).toHaveBeenCalledWith(undefined);
    expect(proc.settings.model).toBe("default");
  });

  it("keeps settings unchanged when the SDK rejects the change", async () => {
    const proc = new SdkProcess();
    (proc as any).queryInstance = {
      setModel: vi.fn(async () => {
        throw new Error("bad model");
      }),
      applyFlagSettings: vi.fn(),
    };
    (proc as any)._settings = { model: "sonnet" };
    await expect(proc.updateSettings({ model: "nope" })).rejects.toThrow(
      "bad model",
    );
    expect(proc.settings).toEqual({ model: "sonnet" });
  });
});

describe("SdkProcess input dispatch", () => {
  // Input is only accepted while a query exists.
  const processWithQuery = () => {
    const proc = new SdkProcess();
    (proc as any).queryInstance = {
      close: vi.fn(),
      interrupt: vi.fn(() => Promise.resolve()),
    };
    return proc;
  };

  it("drops input when no query is running", () => {
    const proc = new SdkProcess();

    expect(proc.dispatchInput("lost")).toEqual({
      queued: false,
      shouldInterrupt: false,
    });
    expect(
      proc.dispatchInputWithImages("lost", [
        { base64: "aGk=", mimeType: "image/png" },
      ]),
    ).toEqual({ queued: false, shouldInterrupt: false });
    expect(proc.hasInputQueue).toBe(false);
    expect(proc.status).toBe("idle");
  });

  it("does not hand input sent after stop to the next start", () => {
    const proc = processWithQuery();
    proc.stop();

    proc.dispatchInput("after stop");

    expect(proc.hasInputQueue).toBe(false);
  });

  it("steers into a running turn with next priority and no status change", () => {
    const proc = processWithQuery();
    const resolve = vi.fn();
    const internal = proc as any;
    internal._status = "running";
    internal.userMessageResolve = resolve;

    expect(proc.steerInput("also do this")).toBe(true);
    expect(resolve).toHaveBeenCalledTimes(1);
    expect(resolve.mock.calls[0][0]).toMatchObject({
      priority: "next",
      message: { content: [{ type: "text", text: "also do this" }] },
    });
    expect(proc.hasInputQueue).toBe(false);
    expect(proc.status).toBe("running");
  });

  it("buffers a steer until the stream pulls during the same turn", async () => {
    const proc = processWithQuery();
    const internal = proc as any;
    internal._status = "running";
    internal.userMessageResolve = null;

    expect(proc.steerInput("buffered")).toBe(true);
    const stream = internal.createUserMessageStream();
    const next = await stream.next();
    expect(next.value).toMatchObject({
      priority: "next",
      message: { content: [{ type: "text", text: "buffered" }] },
    });
  });

  it("sends a buffered steer as a normal prompt when the turn already ended", async () => {
    const proc = processWithQuery();
    const internal = proc as any;
    internal._status = "running";
    internal.userMessageResolve = null;
    proc.steerInput("late steer");
    internal._status = "idle";

    const stream = internal.createUserMessageStream();
    const next = await stream.next();
    expect(next.value.priority).toBeUndefined();
    expect(proc.status).toBe("running");
  });

  it("sends steer input normally when no turn is active", () => {
    const proc = processWithQuery();
    const resolve = vi.fn();
    const internal = proc as any;
    internal._status = "idle";
    internal.userMessageResolve = resolve;

    expect(proc.steerInput("start a turn")).toBe(false);
    expect(resolve).toHaveBeenCalledTimes(1);
    expect(resolve.mock.calls[0][0].priority).toBeUndefined();
    expect(proc.status).toBe("running");
  });

  it("queues and requests interrupt while a turn is running", () => {
    const proc = processWithQuery();
    const resolve = vi.fn();
    const internal = proc as any;
    internal._status = "running";
    internal.userMessageResolve = resolve;

    expect(proc.dispatchInput("follow up")).toEqual({
      queued: true,
      shouldInterrupt: true,
    });
    expect(resolve).not.toHaveBeenCalled();
    expect(proc.hasInputQueue).toBe(true);
  });

  it("queues without interrupting while approval is pending", () => {
    const proc = processWithQuery();
    const resolve = vi.fn();
    const internal = proc as any;
    internal._status = "waiting_approval";
    internal.userMessageResolve = resolve;

    expect(proc.dispatchInput("after approval")).toEqual({
      queued: true,
      shouldInterrupt: false,
    });
    expect(resolve).not.toHaveBeenCalled();
  });

  it.each(["starting", "idle"])(
    "delivers directly through the ready resolver while %s",
    (status) => {
      const proc = processWithQuery();
      const resolve = vi.fn();
      const internal = proc as any;
      internal._status = status;
      internal.userMessageResolve = resolve;

      expect(proc.dispatchInput("first input")).toEqual({
        queued: false,
        shouldInterrupt: false,
      });
      expect(resolve).toHaveBeenCalledTimes(1);
      expect(proc.hasInputQueue).toBe(false);
      expect(proc.status).toBe("running");
    },
  );

  it("applies the running policy to image input", () => {
    const proc = processWithQuery();
    const resolve = vi.fn();
    const internal = proc as any;
    internal._status = "running";
    internal.userMessageResolve = resolve;

    expect(
      proc.dispatchInputWithImages("inspect", [
        { base64: "aW1hZ2U=", mimeType: "image/png" },
      ]),
    ).toEqual({ queued: true, shouldInterrupt: true });
    expect(resolve).not.toHaveBeenCalled();
  });

  it.each([
    ["", ["image"]],
    ["inspect", ["image", "text"]],
  ])("sends an image with the text %j as %j", (text, types) => {
    const proc = processWithQuery();
    const resolve = vi.fn();
    const internal = proc as any;
    internal._status = "idle";
    internal.userMessageResolve = resolve;

    proc.dispatchInputWithImages(text, [{ base64: "aW1hZ2U=", mimeType: "image/png" }]);
    const { content } = resolve.mock.calls[0][0].message;
    expect(content.map((block: any) => block.type)).toEqual(types);
  });

  it("marks directly delivered image input as running", () => {
    const proc = processWithQuery();
    const resolve = vi.fn();
    const internal = proc as any;
    internal._status = "idle";
    internal.userMessageResolve = resolve;

    expect(
      proc.dispatchInputWithImages("inspect", [
        { base64: "aW1hZ2U=", mimeType: "image/png" },
      ]),
    ).toEqual({ queued: false, shouldInterrupt: false });
    expect(resolve).toHaveBeenCalledTimes(1);
    expect(proc.status).toBe("running");
  });

  it("drains queued input FIFO one item per result when a consumer is waiting", () => {
    const proc = processWithQuery();
    const internal = proc as any;
    const firstResolve = vi.fn();
    internal._status = "running";
    internal.userMessageResolve = firstResolve;

    proc.dispatchInput("first");
    proc.dispatchInput("second");
    internal.updateStatusFromMessage({
      type: "result",
      subtype: "error_during_execution",
    });

    expect(firstResolve).toHaveBeenCalledTimes(1);
    expect(firstResolve.mock.calls[0][0].message.content).toEqual([
      { type: "text", text: "first" },
    ]);
    expect(proc.hasInputQueue).toBe(true);

    const secondResolve = vi.fn();
    internal.userMessageResolve = secondResolve;
    internal.updateStatusFromMessage({ type: "result", subtype: "success" });

    expect(firstResolve).toHaveBeenCalledTimes(1);
    expect(secondResolve).toHaveBeenCalledTimes(1);
    expect(secondResolve.mock.calls[0][0].message.content).toEqual([
      { type: "text", text: "second" },
    ]);
    expect(proc.hasInputQueue).toBe(false);
  });

  it("keeps queued input until a consumer is waiting", () => {
    const proc = processWithQuery();
    const internal = proc as any;
    internal._status = "running";
    internal.userMessageResolve = null;

    proc.dispatchInput("later");
    internal.updateStatusFromMessage({ type: "result", subtype: "success" });

    expect(proc.hasInputQueue).toBe(true);
  });

  it("drains only one queued item per result with a greedy stream consumer", async () => {
    const proc = processWithQuery();
    const internal = proc as any;
    internal._status = "running";

    proc.dispatchInput("first");
    proc.dispatchInput("second");

    const stream = internal.createUserMessageStream();
    const firstRequest = stream.next();
    let secondResolved = false;
    const secondRequest = stream.next().then((result: any) => {
      secondResolved = true;
      return result;
    });
    await Promise.resolve();

    expect(internal.userMessageResolve).toEqual(expect.any(Function));
    expect(proc.hasInputQueue).toBe(true);

    internal.updateStatusFromMessage({
      type: "result",
      subtype: "error_during_execution",
    });
    const first = await firstRequest;

    expect(first.value.message.content).toEqual([
      { type: "text", text: "first" },
    ]);
    await new Promise<void>((resolve) => setImmediate(resolve));

    expect(secondResolved).toBe(false);
    expect(internal.userMessageResolve).toEqual(expect.any(Function));
    expect(proc.hasInputQueue).toBe(true);
    expect(proc.status).toBe("running");

    internal.updateStatusFromMessage({ type: "result", subtype: "success" });
    const second = await secondRequest;
    expect(second.value.message.content).toEqual([
      { type: "text", text: "second" },
    ]);
    expect(proc.hasInputQueue).toBe(false);
    expect(proc.status).toBe("running");

    await stream.return(undefined);
  });

});

describe("subagent frames", () => {
  const agentToolUse = (id: string) => ({
    type: "assistant",
    parent_tool_use_id: null,
    message: {
      id: `msg-${id}`,
      role: "assistant",
      content: [{ type: "tool_use", id, name: "Agent", input: {} }],
    },
  });
  const toolResult = (toolUseId: string, parent: string | null) => ({
    type: "user",
    parent_tool_use_id: parent,
    message: {
      role: "user",
      content: [{ type: "tool_result", tool_use_id: toolUseId, content: "ok" }],
    },
  });
  const userText = (text: string, parent: string | null) => ({
    type: "user",
    parent_tool_use_id: parent,
    message: { role: "user", content: [{ type: "text", text }] },
  });
  const subagentAssistant = (parent: string, toolUseId: string) => ({
    type: "assistant",
    parent_tool_use_id: parent,
    message: {
      id: `msg-sub-${toolUseId}`,
      role: "assistant",
      content: [
        { type: "thinking", thinking: "subagent thinking" },
        { type: "text", text: "Now the SDK d.ts." },
        { type: "tool_use", id: toolUseId, name: "Bash", input: {} },
      ],
    },
  });
  const result = {
    type: "result",
    subtype: "success",
    result: "Done",
    duration_ms: 1,
    session_id: "main",
  };

  async function runFrames(
    proc: SdkProcess,
    frames: Array<Record<string, unknown> | (() => void)>,
  ): Promise<ServerMessage[]> {
    const internal = proc as any;
    const messages: ServerMessage[] = [];
    proc.on("message", (message) => messages.push(message));
    internal.authClassification = "subscription";
    internal.queryInstance = {
      async *[Symbol.asyncIterator]() {
        for (const frame of frames) {
          if (typeof frame === "function") {
            frame();
          } else {
            yield frame;
          }
        }
      },
    };
    await internal.processMessages(internal.authGeneration, Promise.resolve());
    return messages;
  }

  it("keeps only tool activity from a subagent frame", () => {
    expect(
      sdkMessageToServerMessage(subagentAssistant("toolu_agent", "toolu_sub") as any),
    ).toEqual(
      expect.objectContaining({
        type: "assistant",
        message: expect.objectContaining({
          content: [{ type: "tool_use", id: "toolu_sub", name: "Bash", input: {} }],
        }),
      }),
    );
    expect(
      sdkMessageToServerMessage(toolResult("toolu_sub", "toolu_agent") as any),
    ).toEqual(expect.objectContaining({ type: "tool_result", toolUseId: "toolu_sub" }));
  });

  it("does not turn subagent prompts, interrupts or deltas into main messages", () => {
    expect(
      sdkMessageToServerMessage(
        userText("[Request interrupted by user]", "toolu_agent") as any,
      ),
    ).toBeNull();
    expect(
      sdkMessageToServerMessage(userText("Repository: ...", "toolu_agent") as any),
    ).toBeNull();
    expect(
      sdkMessageToServerMessage({
        type: "assistant",
        parent_tool_use_id: "toolu_agent",
        message: { role: "assistant", content: [{ type: "text", text: "narration" }] },
      } as any),
    ).toBeNull();
    expect(
      sdkMessageToServerMessage({
        type: "stream_event",
        parent_tool_use_id: "toolu_agent",
        event: {
          type: "content_block_delta",
          delta: { type: "text_delta", text: "sub" },
        },
      } as any),
    ).toBeNull();
  });

  it("forwards foreground subagent tool activity while the main turn runs", async () => {
    const proc = new SdkProcess();
    (proc as any)._status = "running";

    const messages = await runFrames(proc, [
      agentToolUse("toolu_fg"),
      userText("Investigate the bridge", "toolu_fg"),
      subagentAssistant("toolu_fg", "toolu_s1"),
      toolResult("toolu_s1", "toolu_fg"),
      toolResult("toolu_fg", null),
      result,
    ]);

    expect(messages.filter((m) => m.type === "user_input")).toEqual([]);
    expect(messages).toContainEqual(
      expect.objectContaining({ type: "tool_result", toolUseId: "toolu_s1" }),
    );
    const subagentAssistantMessage = messages.find(
      (m) =>
        m.type === "assistant" &&
        (m.message.content as Array<{ id?: string }>).some(
          (block) => block.id === "toolu_s1",
        ),
    );
    expect(subagentAssistantMessage).toEqual(
      expect.objectContaining({
        message: expect.objectContaining({
          content: [{ type: "tool_use", id: "toolu_s1", name: "Bash", input: {} }],
        }),
      }),
    );
  });

  it("keeps an idle session idle while a background agent works", async () => {
    const proc = new SdkProcess();
    const internal = proc as any;
    internal._status = "running";
    let statusAfterBackgroundFrames: string | undefined;
    let dispatch: { queued: boolean; shouldInterrupt: boolean } | undefined;
    const resolve = vi.fn();

    const messages = await runFrames(proc, [
      agentToolUse("toolu_bg"),
      // Background agents return a placeholder tool_result immediately.
      toolResult("toolu_bg", null),
      result,
      subagentAssistant("toolu_bg", "toolu_bg_s1"),
      toolResult("toolu_bg_s1", "toolu_bg"),
      userText("[Request interrupted by user]", "toolu_bg"),
      () => {
        statusAfterBackgroundFrames = proc.status;
        internal.userMessageResolve = resolve;
        dispatch = proc.dispatchInput("follow up");
      },
    ]);

    expect(statusAfterBackgroundFrames).toBe("idle");
    expect(dispatch).toEqual({ queued: false, shouldInterrupt: false });
    expect(resolve).toHaveBeenCalledTimes(1);
    expect(messages.filter((m) => m.type === "user_input")).toEqual([]);
    expect(messages).not.toContainEqual(
      expect.objectContaining({ type: "tool_result", toolUseId: "toolu_bg_s1" }),
    );
  });

  it("drops subagent frames once their Agent call has returned mid-turn", async () => {
    const proc = new SdkProcess();
    (proc as any)._status = "running";

    const messages = await runFrames(proc, [
      agentToolUse("toolu_bg"),
      toolResult("toolu_bg", null),
      subagentAssistant("toolu_bg", "toolu_bg_s1"),
      toolResult("toolu_bg_s1", "toolu_bg"),
      result,
    ]);

    expect(messages).not.toContainEqual(
      expect.objectContaining({ type: "tool_result", toolUseId: "toolu_bg_s1" }),
    );
  });
});

describe("SdkProcess Claude authentication", () => {
  // A fresh empty directory per test points Bedrock detection away from the
  // host's real Claude Code settings and from anything another run left behind.
  let claudeConfigDir: string;

  beforeEach(() => {
    vi.clearAllMocks();
    claudeConfigDir = mkdtempSync(join(tmpdir(), "ccpocket-bridge-claude-auth-"));
    vi.stubEnv("ANTHROPIC_API_KEY", "");
    vi.stubEnv("ANTHROPIC_AUTH_TOKEN", "");
    vi.stubEnv("BRIDGE_ALLOW_CLAUDE_OAUTH", "");
    vi.stubEnv("CLAUDE_CODE_USE_BEDROCK", "");
    vi.stubEnv("CLAUDE_CODE_USE_VERTEX", "");
    vi.stubEnv("CLAUDE_CONFIG_DIR", claudeConfigDir);
  });

  afterEach(() => {
    vi.unstubAllEnvs();
    rmSync(claudeConfigDir, { recursive: true, force: true });
  });

  async function runSdkMessages(
    sdkMessages: unknown[],
    permissionMode?: "acceptEdits",
    iteratorError?: Error,
    initializationResult?: () => Promise<unknown>,
    expectedExit = iteratorError ? 1 : 0,
  ) {
    vi.stubEnv("ANTHROPIC_API_KEY", "sk-ant-test");
    const proc = new SdkProcess();
    const messages: ServerMessage[] = [];
    const statuses: string[] = [];
    const exits: Array<number | null> = [];
    proc.on("message", (message) => messages.push(message));
    proc.on("status", (status) => statuses.push(status));
    proc.on("exit", (code) => exits.push(code));
    mockSdkQuery.mockReturnValueOnce({
      async *[Symbol.asyncIterator]() {
        yield* sdkMessages;
        if (iteratorError) throw iteratorError;
      },
      close: vi.fn(),
      supportedCommands: vi.fn().mockResolvedValue([]),
      ...(initializationResult ? { initializationResult } : {}),
    });

    proc.start(process.cwd(), { permissionMode });
    await vi.waitFor(() => expect(exits).toEqual([expectedExit]), {
      timeout: 2000,
    });
    return { proc, messages, statuses };
  }

  function authTurn(apiKeySource: string, sessionId = "auth-session") {
    return [
      {
        type: "system",
        subtype: "init",
        session_id: sessionId,
        model: "claude-sonnet-4-6",
        apiKeySource,
      },
      {
        type: "result",
        subtype: "success",
        result: "Done",
        total_cost_usd: 4.7011,
        duration_ms: 100,
        session_id: sessionId,
      },
    ];
  }

  it("requires the exact OAuth opt-in value", () => {
    expect(isClaudeOAuthOptInEnabled({ BRIDGE_ALLOW_CLAUDE_OAUTH: "1" })).toBe(true);
    expect(isClaudeOAuthOptInEnabled({ BRIDGE_ALLOW_CLAUDE_OAUTH: "true" })).toBe(false);
    expect(isClaudeOAuthOptInEnabled({ BRIDGE_ALLOW_CLAUDE_OAUTH: "0" })).toBe(false);
    expect(isClaudeOAuthOptInEnabled({})).toBe(false);
  });

  it("detects explicit Claude API credentials", () => {
    expect(hasExplicitClaudeCredential({ ANTHROPIC_API_KEY: "sk-ant-test" })).toBe(true);
    expect(hasExplicitClaudeCredential({ ANTHROPIC_AUTH_TOKEN: "token" })).toBe(true);
    expect(hasExplicitClaudeCredential({ ANTHROPIC_API_KEY: "" })).toBe(false);
    expect(hasExplicitClaudeCredential({})).toBe(false);
  });

  it("blocks startup without an API credential or OAuth opt-in", async () => {
    const proc = new SdkProcess();
    const messages: ServerMessage[] = [];
    const exits: Array<number | null> = [];
    proc.on("message", (message) => messages.push(message));
    proc.on("exit", (code) => exits.push(code));

    proc.start(process.cwd(), { initialInput: "must be discarded" });
    await vi.waitFor(() => expect(exits).toEqual([1]));

    expect(mockSdkQuery).not.toHaveBeenCalled();
    expect(proc.isRunning).toBe(false);
    expect(proc.status).toBe("idle");
    expect(proc.hasInputQueue).toBe(false);
    expect(messages).toContainEqual(expect.objectContaining({
      type: "error",
      errorCode: "claude_oauth_opt_in_required",
      message: expect.stringContaining("BRIDGE_ALLOW_CLAUDE_OAUTH=1"),
    }));
  });

  it("does not query models without an API credential or OAuth opt-in", async () => {
    await expect(listAvailableClaudeModels()).rejects.toThrow(
      "BRIDGE_ALLOW_CLAUDE_OAUTH=1",
    );
    expect(mockSdkQuery).not.toHaveBeenCalled();
  });

  it("keeps Bedrock mode separate from Anthropic credentials and the OAuth opt-in", () => {
    expect(hasExplicitClaudeCredential({ CLAUDE_CODE_USE_BEDROCK: "1" })).toBe(false);
    expect(isClaudeOAuthOptInEnabled({ CLAUDE_CODE_USE_BEDROCK: "1" })).toBe(false);
  });

  it("allows startup in Vertex AI mode without an Anthropic credential", () => {
    const env = { CLAUDE_CONFIG_DIR: claudeConfigDir };
    expect(canStartClaudeSdk({ ...env, CLAUDE_CODE_USE_VERTEX: "1" })).toBe(true);
    expect(canStartClaudeSdk({ ...env, CLAUDE_CODE_USE_VERTEX: "true" })).toBe(true);
    expect(canStartClaudeSdk({ ...env, CLAUDE_CODE_USE_VERTEX: "0" })).toBe(false);
    expect(canStartClaudeSdk(env)).toBe(false);
  });

  it("starts a session in Amazon Bedrock mode without Anthropic credentials", async () => {
    vi.stubEnv("CLAUDE_CODE_USE_BEDROCK", "1");
    const proc = new SdkProcess();
    const messages: ServerMessage[] = [];
    const exits: Array<number | null> = [];
    proc.on("message", (message) => messages.push(message));
    proc.on("exit", (code) => exits.push(code));

    mockSdkQuery.mockReturnValueOnce({
      async *[Symbol.asyncIterator]() {
        yield {
          type: "system",
          subtype: "init",
          session_id: "bedrock-session",
          model: "us.anthropic.claude-sonnet-4-6",
          // Claude Code reports "none" on Amazon Bedrock; requests are signed
          // with AWS credentials instead of an Anthropic credential.
          apiKeySource: "none",
        };
        yield {
          type: "result",
          subtype: "success",
          result: "Done",
          duration_ms: 100,
          session_id: "bedrock-session",
        };
      },
      close: vi.fn(),
      supportedCommands: vi.fn().mockResolvedValue([]),
      initializationResult: vi.fn().mockResolvedValue({
        account: { apiProvider: "bedrock" },
        models: [],
      }),
    });

    proc.attachmentDirectory = "/home/a/.ccpocket/attachments/f";
    proc.start(process.cwd());
    await vi.waitFor(() => expect(exits).toEqual([0]));

    expect(mockSdkQuery).toHaveBeenCalledOnce();
    // Sessions run with the same system prompt as the `claude` CLI.
    expect(mockSdkQuery.mock.calls[0][0].options.systemPrompt).toEqual({
      type: "preset",
      preset: "claude_code",
    });
    expect(mockSdkQuery.mock.calls[0][0].options.settings).toEqual({
      permissions: { allow: ["Read(//home/a/.ccpocket/attachments/f/**)"] },
    });
    // Armed so the app can switch the running session to bypassPermissions.
    expect(mockSdkQuery.mock.calls[0][0].options.perTaskStopAffordance).toBe(true);
    if (canArmBypassPermissions()) {
      expect(mockSdkQuery.mock.calls[0][0].options.allowDangerouslySkipPermissions).toBe(true);
    }
    expect(proc.sessionId).toBe("bedrock-session");
    expect(messages).toContainEqual(expect.objectContaining({
      type: "system",
      subtype: "init",
      sessionId: "bedrock-session",
    }));
    expect(messages).not.toContainEqual(expect.objectContaining({
      type: "error",
    }));
  });

  it("starts a session in Vertex AI mode without Anthropic credentials", async () => {
    vi.stubEnv("CLAUDE_CODE_USE_VERTEX", "1");
    const proc = new SdkProcess();
    const messages: ServerMessage[] = [];
    const exits: Array<number | null> = [];
    proc.on("message", (message) => messages.push(message));
    proc.on("exit", (code) => exits.push(code));

    mockSdkQuery.mockReturnValueOnce({
      async *[Symbol.asyncIterator]() {
        yield {
          type: "system",
          subtype: "init",
          session_id: "vertex-session",
          model: "claude-sonnet-4-6",
          // Requests are signed with Google Cloud credentials instead of an
          // Anthropic credential, so there is no apiKeySource either.
          apiKeySource: "none",
        };
        yield {
          type: "result",
          subtype: "success",
          result: "Done",
          duration_ms: 100,
          session_id: "vertex-session",
        };
      },
      close: vi.fn(),
      supportedCommands: vi.fn().mockResolvedValue([]),
      initializationResult: vi.fn().mockResolvedValue({
        account: { apiProvider: "vertex" },
        models: [],
      }),
    });

    proc.start(process.cwd());
    await vi.waitFor(() => expect(exits).toEqual([0]));

    expect(mockSdkQuery).toHaveBeenCalledOnce();
    expect(proc.sessionId).toBe("vertex-session");
    expect(messages).toContainEqual(expect.objectContaining({
      type: "system",
      subtype: "init",
      sessionId: "vertex-session",
    }));
    expect(messages).not.toContainEqual(expect.objectContaining({
      type: "error",
    }));
  });

  it("lists models in Amazon Bedrock mode without Anthropic credentials", async () => {
    vi.stubEnv("CLAUDE_CODE_USE_BEDROCK", "1");
    const close = vi.fn();
    mockSdkQuery.mockReturnValueOnce({
      async *[Symbol.asyncIterator]() {
        yield { type: "system", subtype: "init", apiKeySource: "none" };
      },
      close,
      initializationResult: vi.fn().mockResolvedValue({
        account: { apiProvider: "bedrock" },
        models: [
          { value: "us.anthropic.claude-sonnet-4-6", displayName: "Sonnet 4.6" },
        ],
      }),
    });

    await expect(listAvailableClaudeModels()).resolves.toEqual([
      expect.objectContaining({
        model: "us.anthropic.claude-sonnet-4-6",
        displayName: "Sonnet 4.6",
      }),
    ]);
    expect(close).toHaveBeenCalledOnce();
  });

  it("still requires the OAuth opt-in when Bedrock mode resolves to a subscription", async () => {
    vi.stubEnv("CLAUDE_CODE_USE_BEDROCK", "1");
    const proc = new SdkProcess();
    const messages: ServerMessage[] = [];
    const exits: Array<number | null> = [];
    proc.on("message", (message) => messages.push(message));
    proc.on("exit", (code) => exits.push(code));

    mockSdkQuery.mockReturnValueOnce({
      async *[Symbol.asyncIterator]() {
        yield {
          type: "system",
          subtype: "init",
          session_id: "oauth-session",
          apiKeySource: "oauth",
        };
      },
      close: vi.fn(),
      supportedCommands: vi.fn().mockResolvedValue([]),
      initializationResult: vi.fn().mockResolvedValue({
        account: { apiKeySource: "oauth" },
        models: [],
      }),
    });

    proc.start(process.cwd());
    await vi.waitFor(() => expect(exits).toEqual([1]));

    expect(messages).toContainEqual(expect.objectContaining({
      type: "error",
      errorCode: "claude_oauth_opt_in_required",
    }));
  });

  it("rejects model listing when the SDK unexpectedly selects OAuth", async () => {
    vi.stubEnv("ANTHROPIC_API_KEY", "sk-ant-test");
    const close = vi.fn();
    mockSdkQuery.mockReturnValueOnce({
      async *[Symbol.asyncIterator]() {
        yield {
          type: "system",
          subtype: "init",
          apiKeySource: "oauth",
        };
      },
      close,
      initializationResult: vi.fn().mockResolvedValue({
        account: { apiKeySource: "oauth" },
        models: [
          { value: "claude-sonnet-4-6", displayName: "Sonnet 4.6" },
        ],
      }),
    });

    await expect(listAvailableClaudeModels()).rejects.toThrow(
      "BRIDGE_ALLOW_CLAUDE_OAUTH=1",
    );
    expect(close).toHaveBeenCalledOnce();
  });

  it("keeps model descriptions without per-token pricing", async () => {
    vi.stubEnv("ANTHROPIC_API_KEY", "sk-ant-test");
    mockSdkQuery.mockReturnValueOnce({
      async *[Symbol.asyncIterator]() {},
      close: vi.fn(),
      initializationResult: vi.fn().mockResolvedValue({
        account: { apiKeySource: "ANTHROPIC_API_KEY" },
        models: [
          {
            value: "haiku",
            displayName: "Haiku",
            description:
              "Haiku 5.5 · Fastest for quick answers · $0.10/$0.50 per Mtok ($0.50/$2.50 for prompts over 100k)",
          },
          { value: "opus", displayName: "Opus", description: "$4/$20 per Mtok" },
        ],
      }),
    });

    const models = await listAvailableClaudeModels();
    expect(models[0]).toEqual(expect.objectContaining({
      model: "haiku",
      displayName: "Haiku",
      description: "Haiku 5.5 · Fastest for quick answers",
    }));
    expect(models[1]).not.toHaveProperty("description");
  });

  it("strips pricing segments from model descriptions", () => {
    expect(stripClaudeModelPricing(
      "Use the default model (currently Opus 5.5) · $4/$20 per Mtok",
    )).toBe("Use the default model (currently Opus 5.5)");
    expect(stripClaudeModelPricing("Sonnet 5.5 · Efficient for routine tasks"))
      .toBe("Sonnet 5.5 · Efficient for routine tasks");
  });

  it("lists models from OAuth only after explicit opt-in", async () => {
    vi.stubEnv("BRIDGE_ALLOW_CLAUDE_OAUTH", "1");
    const close = vi.fn();
    mockSdkQuery.mockReturnValueOnce({
      async *[Symbol.asyncIterator]() {
        yield {
          type: "system",
          subtype: "init",
          apiKeySource: "oauth",
        };
      },
      close,
      initializationResult: vi.fn().mockResolvedValue({
        account: { apiKeySource: "oauth" },
        models: [
          { value: "claude-sonnet-4-6", displayName: "Sonnet 4.6" },
        ],
      }),
    });

    await expect(listAvailableClaudeModels()).resolves.toEqual([
      expect.objectContaining({
        model: "claude-sonnet-4-6",
        displayName: "Sonnet 4.6",
      }),
    ]);
    expect(close).toHaveBeenCalledOnce();
  });

  it("accepts fresh OAuth auth without exposing estimated API cost", async () => {
    vi.stubEnv("BRIDGE_ALLOW_CLAUDE_OAUTH", "1");
    const proc = new SdkProcess();
    const messages: ServerMessage[] = [];
    const exits: Array<number | null> = [];
    proc.on("message", (message) => messages.push(message));
    proc.on("exit", (code) => exits.push(code));

    const initMessage = {
      type: "system",
      subtype: "init",
      session_id: "oauth-session",
      model: "claude-sonnet-4-6",
      apiKeySource: "oauth",
    };
    const close = vi.fn();
    const initializationResult = vi.fn().mockResolvedValue({
      account: { apiKeySource: "user" },
      models: [],
    });
    mockSdkQuery.mockReturnValueOnce({
      async *[Symbol.asyncIterator]() {
        yield initMessage;
        yield authTurn("oauth", "oauth-session")[1];
      },
      close,
      supportedCommands: vi.fn().mockResolvedValue([]),
      initializationResult,
    });

    proc.start(process.cwd());
    await vi.waitFor(() => expect(exits).toEqual([0]));

    expect(proc.sessionId).toBe("oauth-session");
    expect(proc.model).toBe("claude-sonnet-4-6");
    expect(initializationResult).toHaveBeenCalledOnce();
    expect(messages).toContainEqual(expect.objectContaining({
      type: "system",
      subtype: "init",
      sessionId: "oauth-session",
    }));
    expect(messages).not.toContainEqual(expect.objectContaining({
      type: "error",
    }));
    expect(messages).toContainEqual(
      expect.objectContaining({ type: "result", subtype: "success" }),
    );
    expect(messages).not.toContainEqual(
      expect.objectContaining({ type: "result", cost: expect.any(Number) }),
    );
    expect(exits).toEqual([0]);
  });

  it("classifies resumed OAuth from initializationResult and hides cost", async () => {
    vi.stubEnv("BRIDGE_ALLOW_CLAUDE_OAUTH", "1");
    const initializationResult = vi.fn().mockResolvedValue({
      account: { apiKeySource: "oauth" },
      models: [],
    });
    const { messages } = await runSdkMessages(
      authTurn("user", "resumed-oauth-session"),
      undefined,
      undefined,
      initializationResult,
    );

    expect(initializationResult).toHaveBeenCalledOnce();
    expect(messages).not.toContainEqual(
      expect.objectContaining({ type: "result", cost: expect.any(Number) }),
    );
  });

  it("keeps cost for API key authentication", async () => {
    const initializationResult = vi.fn().mockResolvedValue({
      account: { apiKeySource: "user" },
      models: [],
    });
    const { messages } = await runSdkMessages(
      authTurn("user", "api-key-session"),
      undefined,
      undefined,
      initializationResult,
    );

    expect(initializationResult).toHaveBeenCalledOnce();
    expect(messages).toContainEqual(
      expect.objectContaining({ type: "result", cost: 4.7011 }),
    );
  });

  it("rejects OAuth from initializationResult before emitting a result", async () => {
    const initializationResult = vi.fn().mockResolvedValue({
      account: { apiKeySource: "oauth" },
      models: [],
    });
    const { messages } = await runSdkMessages(
      authTurn("user", "unapproved-oauth-session"),
      undefined,
      undefined,
      initializationResult,
      1,
    );

    expect(messages).toContainEqual(
      expect.objectContaining({
        type: "error",
        errorCode: "claude_oauth_opt_in_required",
      }),
    );
    expect(messages).not.toContainEqual(
      expect.objectContaining({ type: "result" }),
    );
  });

  it("applies late OAuth classification after timeout without leaking cost", async () => {
    vi.useFakeTimers();
    try {
      vi.stubEnv("ANTHROPIC_API_KEY", "sk-ant-test");
      let resolveInitialization!: (value: unknown) => void;
      let finishQuery!: () => void;
      const initializationResult = vi.fn(
        () =>
          new Promise((resolve) => {
            resolveInitialization = resolve;
          }),
      );
      const queryFinished = new Promise<void>((resolve) => {
        finishQuery = resolve;
      });
      const close = vi.fn();
      mockSdkQuery.mockReturnValueOnce({
        async *[Symbol.asyncIterator]() {
          yield* authTurn("user", "late-oauth-session");
          await queryFinished;
        },
        close,
        supportedCommands: vi.fn().mockResolvedValue([]),
        initializationResult,
      });

      const proc = new SdkProcess();
      const messages: ServerMessage[] = [];
      const exits: Array<number | null> = [];
      proc.on("message", (message) => messages.push(message));
      proc.on("exit", (code) => exits.push(code));
      proc.start(process.cwd());

      await vi.advanceTimersByTimeAsync(500);
      expect(messages).toContainEqual(
        expect.objectContaining({ type: "result", subtype: "success" }),
      );
      expect(messages).not.toContainEqual(
        expect.objectContaining({ type: "result", cost: expect.any(Number) }),
      );

      resolveInitialization({
        account: { apiKeySource: "oauth" },
        models: [],
      });
      await vi.advanceTimersByTimeAsync(0);

      expect(messages).toContainEqual(
        expect.objectContaining({
          type: "error",
          errorCode: "claude_oauth_opt_in_required",
        }),
      );
      expect(close).toHaveBeenCalledOnce();
      expect(exits).toEqual([1]);

      finishQuery();
      await vi.advanceTimersByTimeAsync(0);
    } finally {
      vi.useRealTimers();
    }
  });

  it("ignores late OAuth after the query has naturally finished", async () => {
    vi.useFakeTimers();
    try {
      vi.stubEnv("ANTHROPIC_API_KEY", "sk-ant-test");
      let resolveInitialization!: (value: unknown) => void;
      const initializationResult = vi.fn(
        () =>
          new Promise((resolve) => {
            resolveInitialization = resolve;
          }),
      );
      mockSdkQuery.mockReturnValueOnce({
        async *[Symbol.asyncIterator]() {
          yield* authTurn("user", "finished-before-auth-session");
        },
        close: vi.fn(),
        supportedCommands: vi.fn().mockResolvedValue([]),
        initializationResult,
      });

      const proc = new SdkProcess();
      const messages: ServerMessage[] = [];
      const exits: Array<number | null> = [];
      proc.on("message", (message) => messages.push(message));
      proc.on("exit", (code) => exits.push(code));
      proc.start(process.cwd());

      await vi.advanceTimersByTimeAsync(500);
      expect(exits).toEqual([0]);
      expect(messages).not.toContainEqual(
        expect.objectContaining({ type: "result", cost: expect.any(Number) }),
      );

      resolveInitialization({
        account: { apiKeySource: "oauth" },
        models: [],
      });
      await vi.advanceTimersByTimeAsync(0);

      expect(exits).toEqual([0]);
      expect(messages).not.toContainEqual(
        expect.objectContaining({
          type: "error",
          errorCode: "claude_oauth_opt_in_required",
        }),
      );
    } finally {
      vi.useRealTimers();
    }
  });

  it.each([
    {
      label: "rejects",
      initializationResult: () => Promise.reject(new Error("init unavailable")),
      exposesApiCost: true,
    },
    {
      label: "times out",
      initializationResult: () => new Promise<never>(() => {}),
      exposesApiCost: false,
    },
  ])(
    "does not block a turn when initializationResult $label",
    async ({ initializationResult, exposesApiCost }) => {
      const init = vi.fn(initializationResult);
      const { messages } = await runSdkMessages(
        authTurn("user", "fallback-api-session"),
        undefined,
        undefined,
        init,
      );

      expect(init).toHaveBeenCalledOnce();
      expect(messages).toContainEqual(
        expect.objectContaining({ type: "result", subtype: "success" }),
      );
      const result = messages.find(
        (message) => message.type === "result" && message.subtype === "success",
      );
      expect(result).toEqual(
        exposesApiCost
          ? expect.objectContaining({ cost: 4.7011 })
          : expect.not.objectContaining({ cost: expect.any(Number) }),
      );
    },
  );

  it("ignores a stale initializationResult after restart", async () => {
    vi.stubEnv("ANTHROPIC_API_KEY", "sk-ant-test");
    let resolveStale!: (value: unknown) => void;
    const staleInitialization = vi.fn(
      () => new Promise((resolve) => { resolveStale = resolve; }),
    );
    const proc = new SdkProcess();
    const messages: ServerMessage[] = [];
    const exits: Array<number | null> = [];
    proc.on("message", (message) => messages.push(message));
    proc.on("exit", (code) => exits.push(code));
    mockSdkQuery
      .mockReturnValueOnce({
        async *[Symbol.asyncIterator]() {},
        close: vi.fn(),
        supportedCommands: vi.fn().mockResolvedValue([]),
        initializationResult: staleInitialization,
      })
      .mockReturnValueOnce({
        async *[Symbol.asyncIterator]() { yield* authTurn("user", "new-session"); },
        close: vi.fn(),
        supportedCommands: vi.fn().mockResolvedValue([]),
        initializationResult: vi.fn().mockResolvedValue({
          account: { apiKeySource: "user" },
          models: [],
        }),
      });

    proc.start(process.cwd());
    await vi.waitFor(() => expect(staleInitialization).toHaveBeenCalledOnce());
    proc.stop();
    proc.start(process.cwd());
    await vi.waitFor(() => expect(exits).toEqual([0]));
    resolveStale({ account: { apiKeySource: "oauth" }, models: [] });
    await Promise.resolve();

    expect(staleInitialization).toHaveBeenCalledOnce();
    expect(messages).not.toContainEqual(expect.objectContaining({ type: "error" }));
    expect(messages).toContainEqual(
      expect.objectContaining({ type: "result", cost: 4.7011 }),
    );
  });

  it("tracks compaction lifecycle and emits one failure without changing permission mode", async () => {
    const { proc, messages, statuses } = await runSdkMessages(
      [
        {
          type: "system",
          subtype: "init",
          session_id: "compaction-session",
          model: "claude-sonnet-4-6",
          apiKeySource: "api_key",
        },
        {
          type: "system",
          subtype: "status",
          status: "compacting",
          session_id: "compaction-session",
        },
        {
          type: "system",
          subtype: "status",
          status: "requesting",
          session_id: "compaction-session",
        },
        {
          type: "system",
          subtype: "status",
          status: "compacting",
          session_id: "compaction-session",
        },
        {
          type: "system",
          subtype: "status",
          status: null,
          compact_result: "failed",
          compact_error: "summary request timed out",
          session_id: "compaction-session",
        },
      ],
      "acceptEdits",
    );

    expect(statuses).toEqual([
      "starting",
      "idle",
      "compacting",
      "running",
      "compacting",
      "running",
      "idle",
    ]);
    expect(proc.permissionMode).toBe("acceptEdits");
    expect(
      messages.filter(
        (message) =>
          message.type === "error" &&
          message.errorCode === "claude_compaction_failed",
      ),
    ).toEqual([
      {
        type: "error",
        message: "Claude context compaction failed: summary request timed out",
        errorCode: "claude_compaction_failed",
      },
    ]);
  });

  it("emits one compaction marker carrying the following summary", async () => {
    const init = {
      type: "system",
      subtype: "init",
      session_id: "compact-session",
      model: "claude-haiku-5-5",
      apiKeySource: "api_key",
    };
    // Frame order captured from a real `/compact` run.
    const { messages } = await runSdkMessages([
      init,
      { type: "system", subtype: "status", status: "compacting", session_id: "compact-session" },
      {
        type: "system",
        subtype: "status",
        status: null,
        compact_result: "success",
        session_id: "compact-session",
      },
      init,
      {
        type: "system",
        subtype: "compact_boundary",
        session_id: "compact-session",
        uuid: "boundary-1",
        compact_metadata: {
          trigger: "manual",
          pre_tokens: 21935,
          post_tokens: 7722,
          duration_ms: 5995,
        },
      },
      {
        type: "user",
        isSynthetic: true,
        session_id: "compact-session",
        parent_tool_use_id: null,
        message: {
          role: "user",
          content:
            "This session is being continued from a previous conversation.\n\nSummary:\n1. Reply with ok.",
        },
      },
      {
        type: "user",
        isReplay: true,
        session_id: "compact-session",
        parent_tool_use_id: null,
        message: { role: "user", content: "<local-command-stdout>Compacted </local-command-stdout>" },
      },
    ]);

    const markers = messages.filter((m) => m.type === "context_compaction");
    expect(markers).toEqual([
      expect.objectContaining({
        type: "context_compaction",
        provider: "claude",
        id: "boundary-1",
        trigger: "manual",
        preTokens: 21935,
        postTokens: 7722,
        summary: "1. Reply with ok.",
      }),
    ]);
    // The boundary no longer re-broadcasts a stale "compacting" status.
    const statusMessages = messages
      .filter((m) => m.type === "status")
      .map((m) => (m as { status: string }).status);
    expect(statusMessages.lastIndexOf("compacting")).toBeLessThan(
      messages.findIndex((m) => m.type === "context_compaction"),
    );
  });

  it("emits a compaction marker without summary when none follows", async () => {
    const { messages } = await runSdkMessages([
      {
        type: "system",
        subtype: "init",
        session_id: "compact-session-2",
        model: "claude-haiku-5-5",
        apiKeySource: "api_key",
      },
      {
        type: "system",
        subtype: "compact_boundary",
        session_id: "compact-session-2",
        uuid: "boundary-2",
        compact_metadata: { trigger: "auto", pre_tokens: 1000 },
      },
      {
        type: "result",
        subtype: "success",
        result: "",
        session_id: "compact-session-2",
        total_cost_usd: 0,
        duration_ms: 1,
      },
    ]);

    const markerIndex = messages.findIndex((m) => m.type === "context_compaction");
    expect(messages[markerIndex]).toEqual(
      expect.objectContaining({ id: "boundary-2", trigger: "auto", preTokens: 1000 }),
    );
    expect(messages[markerIndex]).not.toHaveProperty("summary");
    expect(markerIndex).toBeLessThan(messages.findIndex((m) => m.type === "result"));
  });

  it("preserves partial assistant text and surfaces its typed error once", async () => {
    const { messages } = await runSdkMessages([
      {
          type: "system",
          subtype: "init",
          session_id: "partial-error-session",
          model: "claude-sonnet-4-6",
          apiKeySource: "api_key",
      },
      {
          type: "assistant",
          session_id: "partial-error-session",
          uuid: "assistant-error",
          error: "max_output_tokens",
          message: {
            role: "assistant",
            content: [{ type: "text", text: "Partial useful response" }],
          },
      },
      {
          type: "result",
          subtype: "error_during_execution",
          errors: [
            "[ede_diagnostic] result_type=assistant last_content_type=text stop_reason=max_tokens",
          ],
          session_id: "partial-error-session",
      },
    ]);

    expect(messages).toContainEqual(
      expect.objectContaining({
        type: "assistant",
        message: expect.objectContaining({
          content: [{ type: "text", text: "Partial useful response" }],
        }),
      }),
    );
    expect(
      messages.filter(
        (message) =>
          message.type === "error" &&
          message.errorCode === "claude_max_output_tokens",
      ),
    ).toEqual([
      {
        type: "error",
        message: "Claude reached the maximum response length before finishing.",
        errorCode: "claude_max_output_tokens",
      },
    ]);
    // The turn still ends with one failed result so the app marks it done.
    const resultIndex = messages.findIndex((m) => m.type === "result");
    expect(messages.filter((m) => m.type === "result")).toEqual([
      expect.objectContaining({
        type: "result",
        subtype: "error",
        error: "Claude reached the maximum response length before finishing.",
        sessionId: "partial-error-session",
      }),
    ]);
    expect(
      messages.findIndex(
        (m) => m.type === "error" && m.errorCode === "claude_max_output_tokens",
      ),
    ).toBeLessThan(resultIndex);
  });

  it("counts a typed-error turn's cost on its own failed result", async () => {
    const { messages } = await runSdkMessages([
      { type: "system", subtype: "init", session_id: "ede-cost", model: "m", apiKeySource: "user" },
      {
        type: "assistant",
        session_id: "ede-cost",
        uuid: "assistant-error",
        error: "max_output_tokens",
        message: { role: "assistant", content: [{ type: "text", text: "Partial" }] },
      },
      {
        type: "result",
        subtype: "error_during_execution",
        errors: ["[ede_diagnostic] result_type=assistant stop_reason=max_tokens"],
        total_cost_usd: 0.02,
        duration_ms: 100,
        session_id: "ede-cost",
      },
      {
        type: "result",
        subtype: "success",
        result: "Done",
        total_cost_usd: 0.05,
        duration_ms: 100,
        session_id: "ede-cost",
      },
    ]);

    expect(
      messages
        .filter((m) => m.type === "result")
        .map((m) => [(m as { subtype: string }).subtype, (m as { cost?: number }).cost]),
    ).toEqual([["error", 0.02], ["success", 0.03]]);
  });

  it("reports a success result flagged is_error as a failed turn", async () => {
    const { messages } = await runSdkMessages([
      {
        type: "assistant",
        session_id: "is-error-session",
        uuid: "assistant-api-error",
        message: {
          role: "assistant",
          content: [{ type: "text", text: "API Error: 400 bad request" }],
        },
      },
      {
        type: "result",
        subtype: "success",
        is_error: true,
        api_error_status: 400,
        result: "API Error: 400 bad request",
        total_cost_usd: 0.01,
        duration_ms: 100,
        permission_denials: [],
        session_id: "is-error-session",
      },
    ]);

    expect(messages.filter((m) => m.type === "result")).toEqual([
      expect.objectContaining({
        type: "result",
        subtype: "error",
        error: "API Error: 400 bad request",
      }),
    ]);
  });

  it("keeps one failed result after a typed error when the result is flagged is_error", async () => {
    const { messages } = await runSdkMessages([
      {
        type: "assistant",
        session_id: "typed-is-error-session",
        uuid: "assistant-server-error",
        error: "server_error",
        message: {
          role: "assistant",
          content: [{ type: "text", text: "API Error: 500 internal" }],
        },
      },
      {
        type: "result",
        subtype: "success",
        is_error: true,
        api_error_status: 500,
        result: "API Error: 500 internal",
        total_cost_usd: 0.01,
        duration_ms: 100,
        permission_denials: [],
        session_id: "typed-is-error-session",
      },
    ]);

    const results = messages.filter((m) => m.type === "result");
    expect(results).toHaveLength(1);
    expect(results[0]).toMatchObject({ type: "result", subtype: "error" });
  });

  it("prefers a real result error over a pending assistant error", async () => {
    const { messages } = await runSdkMessages([
      {
          type: "assistant",
          session_id: "real-result-error-session",
          uuid: "assistant-error",
          error: "server_error",
          message: {
            role: "assistant",
            content: [{ type: "text", text: "Partial response" }],
          },
      },
      {
          type: "result",
          subtype: "error_during_execution",
          errors: [
            "Bun is not defined",
            "[ede_diagnostic] internal context",
            "Upstream request failed with status 503",
          ],
          session_id: "real-result-error-session",
      },
    ]);

    expect(messages.filter((message) => message.type === "error")).toEqual([]);
    expect(
      messages.filter(
        (message) => message.type === "result" && message.subtype === "error",
      ),
    ).toEqual([
      expect.objectContaining({
        type: "result",
        subtype: "error",
        error: "Upstream request failed with status 503",
      }),
    ]);
  });

  it("flushes a typed assistant error when the SDK stream ends without a result", async () => {
    const { messages } = await runSdkMessages([
      {
        type: "assistant",
        session_id: "ended-error-session",
        uuid: "assistant-error",
        error: "authentication_failed",
        message: {
          role: "assistant",
          content: [{ type: "text", text: "Partial response" }],
        },
      },
    ]);

    expect(messages.filter((message) => message.type === "error")).toEqual([
      expect.objectContaining({ errorCode: "auth_token_expired" }),
    ]);
  });

  it("settles requests and drops input state when the SDK stream ends by itself", async () => {
    vi.stubEnv("ANTHROPIC_API_KEY", "sk-ant-test");
    const proc = new SdkProcess();
    const exits: Array<number | null> = [];
    proc.on("exit", (code) => exits.push(code));
    let asked: Promise<unknown> | undefined;
    mockSdkQuery.mockImplementationOnce((args: any) => ({
      async *[Symbol.asyncIterator]() {
        asked = args.options.canUseTool(
          "Bash",
          { command: "ls" },
          { signal: new AbortController().signal, toolUseID: "tool-1" },
        );
        // Park a resolver the way the SDK does while it waits for input.
        void args.prompt[Symbol.asyncIterator]().next();
        await Promise.resolve();
      },
      close: vi.fn(),
      supportedCommands: vi.fn().mockResolvedValue([]),
    }));

    proc.start(process.cwd());
    await vi.waitFor(() => expect(exits).toEqual([0]), { timeout: 2000 });

    await expect(asked).resolves.toMatchObject({ behavior: "deny" });
    expect(proc.getPendingPermissions()).toEqual([]);
    expect((proc as any).userMessageResolve).toBeNull();
    expect(proc.status).toBe("idle");
  });

  it("flushes a typed assistant error instead of duplicating an iterator failure", async () => {
    const { messages } = await runSdkMessages(
      [
        {
          type: "assistant",
          session_id: "thrown-error-session",
          uuid: "assistant-error",
          error: "authentication_failed",
          message: {
            role: "assistant",
            content: [{ type: "text", text: "Partial response" }],
          },
        },
      ],
      undefined,
      new Error("transport closed"),
    );

    expect(messages.filter((message) => message.type === "error")).toEqual([
      expect.objectContaining({ errorCode: "auth_token_expired" }),
    ]);
  });

  it.each([
    {
      assistantError: "authentication_failed",
      expectedMessage:
        "Claude authentication failed. Sign in again on the Bridge machine.",
      expectedCode: "auth_token_expired",
    },
    {
      assistantError: "unexpected_secret_runtime_value",
      expectedMessage: "Claude stopped because of an unknown request error.",
      expectedCode: "claude_assistant_error",
    },
  ])(
    "maps assistant error $assistantError to a safe structured error",
    async ({ assistantError, expectedMessage, expectedCode }) => {
      const { messages } = await runSdkMessages([
        {
            type: "assistant",
            session_id: "mapped-error-session",
            uuid: "assistant-error",
            error: assistantError,
            message: {
              role: "assistant",
              content: [{ type: "text", text: "Partial response" }],
            },
        },
        {
            type: "result",
            subtype: "error_during_execution",
            errors: [
              "[ede_diagnostic] result_type=assistant last_content_type=text",
            ],
            session_id: "mapped-error-session",
        },
      ]);

      expect(messages).toContainEqual({
        type: "error",
        message: expectedMessage,
        errorCode: expectedCode,
      });
      expect(messages.filter((message) => message.type === "error")).toHaveLength(1);
    },
  );

  it.each([
    ["the message of the user", {}, { is_error: true }, ["request_refused"], "error"],
    ["not one that Claude Code got answered itself", {}, { is_error: false }, [], "success"],
    ["not that of a sub-agent", { parent_tool_use_id: "task", error: undefined }, { is_error: false }, [], "success"],
  ])("reports a refusal: %s", async (_label, assistant, result, errorCodes, subtype) => {
    const { messages } = await runSdkMessages([
      {
        type: "assistant",
        session_id: "refusal-session",
        uuid: "refusal",
        error: "invalid_request",
        message: {
          role: "assistant",
          stop_reason: "refusal",
          content: [{ type: "text", text: "API Error: safeguards flagged this message." }],
        },
        ...assistant,
      },
      {
        type: "result",
        subtype: "success",
        result: "Text",
        session_id: "refusal-session",
        ...result,
      },
    ]);
    expect(messages.flatMap((message) => message.type === "error" ? [message.errorCode] : [])).toEqual(errorCodes);
    expect(messages.flatMap((message) => message.type === "result" ? [message.subtype] : [])).toEqual([subtype]);
  });

  it.each(["session", "local"])("handles a failed %s refusal fallback", async (scope) => {
    const { messages } = await runSdkMessages([
      { type: "assistant", session_id: "s", uuid: "r", error: "invalid_request",
        message: { role: "assistant", stop_reason: "refusal", content: [] } },
      { type: "system", session_id: "s", subtype: "model_refusal_fallback", direction: "retry", scope },
      { type: "result", session_id: "s", subtype: "error_max_turns", errors: ["Turn limit reached"] },
    ]);
    expect(messages.some(m => m.type === "error" && m.errorCode === "request_refused")).toBe(scope === "local");
    expect(messages.some(m => m.type === "result" && m.subtype === "error")).toBe(true);
  });

  it("rejects an unexpected OAuth init when only an API key was configured", async () => {
    vi.stubEnv("ANTHROPIC_API_KEY", "sk-ant-test");
    const proc = new SdkProcess();
    const messages: ServerMessage[] = [];
    const exits: Array<number | null> = [];
    const close = vi.fn();
    proc.on("message", (message) => messages.push(message));
    proc.on("exit", (code) => exits.push(code));
    mockSdkQuery.mockReturnValueOnce({
      async *[Symbol.asyncIterator]() {
        yield {
          type: "system",
          subtype: "init",
          session_id: "unexpected-oauth-session",
          apiKeySource: "oauth",
        };
      },
      close,
      supportedCommands: vi.fn().mockResolvedValue([]),
    });

    proc.start(process.cwd());
    await vi.waitFor(() => expect(exits).toEqual([1]));

    expect(close).toHaveBeenCalledOnce();
    expect(messages).toContainEqual(expect.objectContaining({
      type: "error",
      errorCode: "claude_oauth_opt_in_required",
    }));
    expect(messages).not.toContainEqual(expect.objectContaining({
      type: "system",
      subtype: "init",
    }));
  });

  it("cleans up the SDK query when authentication fails", async () => {
    vi.stubEnv("ANTHROPIC_API_KEY", "sk-ant-test");
    const proc = new SdkProcess();
    const messages: ServerMessage[] = [];
    const exits: Array<number | null> = [];
    const close = vi.fn();
    proc.on("message", (message) => messages.push(message));
    proc.on("exit", (code) => exits.push(code));
    mockSdkQuery.mockReturnValueOnce({
      async *[Symbol.asyncIterator]() {
        throw new Error("authentication failed");
      },
      close,
      supportedCommands: vi.fn().mockResolvedValue([]),
    });

    proc.start(process.cwd());
    await vi.waitFor(() => expect(exits).toEqual([1]));

    expect(close).toHaveBeenCalledOnce();
    expect(proc.isRunning).toBe(false);
    expect(proc.status).toBe("idle");
    expect(messages).toContainEqual(expect.objectContaining({
      type: "error",
      message: "SDK error: authentication failed",
    }));
  });

  it("cleans up the init timer when the SDK query fails to start", () => {
    vi.stubEnv("ANTHROPIC_API_KEY", "sk-ant-test");
    const proc = new SdkProcess();
    const exits: Array<number | null> = [];
    proc.on("exit", (code) => exits.push(code));
    mockSdkQuery.mockImplementationOnce(() => {
      throw new Error("query setup failed");
    });

    expect(() => proc.start(process.cwd())).toThrow("query setup failed");

    expect(proc.isRunning).toBe(false);
    expect(proc.status).toBe("idle");
    expect((proc as any).initTimeoutId).toBeNull();
    expect(exits).toEqual([]);
  });
});

describe("buildAskUserAnswers", () => {
  const multiInput = {
    questions: [
      { question: "Which database?" },
      { question: "Which ORM?" },
    ],
  };
  const singleInput = { questions: [{ question: "Which database?" }] };

  it("maps a bare answer for a single question", () => {
    expect(buildAskUserAnswers(singleInput, "SQLite")).toEqual({
      "Which database?": "SQLite",
    });
  });

  it("maps multi-question JSON answers by question text", () => {
    const result = JSON.stringify({
      questions: multiInput.questions,
      answers: {
        "Which database?": "SQLite",
        "Which ORM?": "Drizzle, Prisma",
      },
    });
    expect(buildAskUserAnswers(multiInput, result)).toEqual({
      "Which database?": "SQLite",
      "Which ORM?": "Drizzle, Prisma",
    });
  });

  it("joins string arrays for multi-select and ignores invalid values", () => {
    const result = JSON.stringify({
      questions: multiInput.questions,
      answers: {
        "Which database?": ["SQLite", "Postgres"],
        injected: "value",
        "Which ORM?": { nested: true },
      },
    });
    const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
    expect(buildAskUserAnswers(multiInput, result)).toEqual({
      "Which database?": "SQLite, Postgres",
    });
    warn.mockRestore();
  });

  it("preserves existing answers and overwrites matching new answers", () => {
    const result = JSON.stringify({
      questions: multiInput.questions,
      answers: { "Which ORM?": "Drizzle" },
    });
    expect(buildAskUserAnswers({
      ...multiInput,
      answers: { "Which database?": "SQLite", injected: "value" },
    }, result)).toEqual({
      "Which database?": "SQLite",
      "Which ORM?": "Drizzle",
    });
  });

  it("does not map non-envelope input onto the first of multiple questions", () => {
    const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
    expect(buildAskUserAnswers(multiInput, "SQLite")).toEqual({});
    expect(buildAskUserAnswers(multiInput, "{bad json")).toEqual({});
    warn.mockRestore();
  });

  it("preserves JSON-shaped custom text for a single question", () => {
    const result = JSON.stringify({ custom: true });
    expect(buildAskUserAnswers(singleInput, result)).toEqual({
      "Which database?": result,
    });
  });

  it("does not mistake a mismatched envelope-shaped custom answer for app data", () => {
    const result = JSON.stringify({
      questions: [],
      answers: { other: "value" },
    });
    expect(buildAskUserAnswers(singleInput, result)).toEqual({
      "Which database?": result,
    });
  });

  it("creates safe own properties for special question text", () => {
    const answers = buildAskUserAnswers(
      { questions: [{ question: "__proto__" }] },
      "safe",
    );
    expect(Object.hasOwn(answers, "__proto__")).toBe(true);
    expect(answers.__proto__).toBe("safe");
  });

  it("collapses duplicate question text deterministically", () => {
    const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
    const duplicateInput = {
      questions: [{ question: "Same" }, { question: "Same" }],
    };
    const result = JSON.stringify({
      questions: duplicateInput.questions,
      answers: { Same: "answer" },
    });
    expect(buildAskUserAnswers(duplicateInput, result)).toEqual({
      Same: "answer",
    });
    expect(buildAskUserAnswers(duplicateInput, "answer")).toEqual({});
    warn.mockRestore();
  });

  it("returns an empty map when the pending input has no question text", () => {
    const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
    expect(buildAskUserAnswers({ questions: [] }, "SQLite")).toEqual({});
    warn.mockRestore();
  });
});

describe("SdkProcess.answer", () => {
  it("resolves AskUserQuestion with question-keyed SDK answers", () => {
    const proc = new SdkProcess();
    const resolve = vi.fn();
    const messages: ServerMessage[] = [];
    proc.on("message", (message) => messages.push(message));
    const internal = proc as any;
    internal._status = "waiting_approval";
    internal.pendingPermissions.set("ask-1", {
      resolve,
      toolName: "AskUserQuestion",
      input: { questions: [{ question: "Which database?" }] },
    });

    proc.answer("ask-1", "SQLite");

    expect(resolve).toHaveBeenCalledWith({
      behavior: "allow",
      updatedInput: {
        questions: [{ question: "Which database?" }],
        answers: { "Which database?": "SQLite" },
      },
    });
    expect(resolve.mock.calls[0][0].updatedInput.answers).not.toHaveProperty(
      "result",
    );
    expect(messages).toContainEqual({
      type: "tool_result",
      toolUseId: "ask-1",
      content: "SQLite",
      permissionOutcome: "answered",
    });
    expect(messages).toContainEqual({
      type: "permission_resolved",
      toolUseId: "ask-1",
    });
    expect(proc.status).toBe("running");
  });

  it("resolves multi-question envelopes with every mapped answer", () => {
    const proc = new SdkProcess();
    const resolve = vi.fn();
    const questions = [
      { question: "Which database?" },
      { question: "Which ORM?" },
    ];
    (proc as any).pendingPermissions.set("ask-multi", {
      resolve,
      toolName: "AskUserQuestion",
      input: { questions },
    });

    proc.answer("ask-multi", JSON.stringify({
      questions,
      answers: {
        "Which database?": "SQLite",
        "Which ORM?": "Drizzle",
      },
    }));

    expect(resolve.mock.calls[0][0].updatedInput.answers).toEqual({
      "Which database?": "SQLite",
      "Which ORM?": "Drizzle",
    });
  });
});

describe("SdkProcess.waitForPermission", () => {
  it("records a permission before emitting it to session listeners", async () => {
    const proc = new SdkProcess();
    let observedAtRequest: {
      status: string;
      pending: ReturnType<SdkProcess["getPendingPermissions"]>;
    } | null = null;
    proc.on("message", (message) => {
      if (message.type !== "permission_request") return;
      observedAtRequest = {
        status: proc.status,
        pending: proc.getPendingPermissions(),
      };
    });

    const input = {
      questions: [
        {
          id: "framework",
          question: "Which framework should we use?",
          options: [{ label: "Flutter", description: "Mobile" }],
        },
      ],
    };
    const pending = (proc as any).waitForPermission(
      "ask-1",
      "AskUserQuestion",
      input,
      new AbortController().signal,
    ) as Promise<unknown>;

    expect(observedAtRequest).toEqual({
      status: "waiting_approval",
      pending: [
        { toolUseId: "ask-1", toolName: "AskUserQuestion", input },
      ],
    });
    expect(proc.answer("ask-1", "Flutter")).toBe(true);
    await pending;
  });

  it("delivers the request to all listeners before a synchronous resolution", async () => {
    const proc = new SdkProcess();
    const firstListenerEvents: string[] = [];
    const secondListenerEvents: string[] = [];
    let approved = false;
    const recordPermissionEvent = (events: string[]) =>
      (message: ServerMessage) => {
        if (
          message.type === "permission_request" ||
          message.type === "permission_resolved"
        ) {
          events.push(message.type);
        }
      };

    proc.on("message", (message) => {
      recordPermissionEvent(firstListenerEvents)(message);
      if (message.type === "permission_request") {
        approved = proc.approve(message.toolUseId);
      }
    });
    proc.on("message", recordPermissionEvent(secondListenerEvents));

    const pending = (proc as any).waitForPermission(
      "permission-1",
      "Read",
      { file_path: "/repo/README.md" },
      new AbortController().signal,
    ) as Promise<unknown>;

    await pending;

    expect(approved).toBe(true);
    expect(firstListenerEvents).toEqual([
      "permission_request",
      "permission_resolved",
    ]);
    expect(secondListenerEvents).toEqual([
      "permission_request",
      "permission_resolved",
    ]);
  });
});

describe("SdkProcess synchronous question answers", () => {
  it.each([false, true])(
    "publishes answer events after every request listener (another pending request: %s)",
    async (hasOtherRequest) => {
      const proc = new SdkProcess();
      if (hasOtherRequest) {
        (proc as any).pendingPermissions.set("other", {
          resolve: vi.fn(),
          toolName: "Read",
          input: {},
        });
      }
      const events: string[][] = [[], []];
      const pendingAtResolution: string[][] = [];
      let answered = false;
      for (let index = 0; index < events.length; index++) {
        proc.on("message", (message) => {
          if (
            message.type === "permission_request" ||
            message.type === "permission_resolved" ||
            message.type === "tool_result"
          ) {
            events[index].push(message.type);
          }
          if (index === 0 && message.type === "permission_request") {
            answered = proc.answer(message.toolUseId, "Flutter");
          }
          if (message.type === "permission_resolved") {
            pendingAtResolution.push(
              proc.getPendingPermissions().map((pending) => pending.toolUseId),
            );
          }
          if (message.type === "tool_result") {
            expect(message).toMatchObject({
              toolUseId: "ask-1",
              content: "Flutter",
              permissionOutcome: "answered",
            });
          }
        });
      }
      const result = await (proc as any).waitForPermission(
        "ask-1",
        "AskUserQuestion",
        { questions: [{ question: "Which framework?" }] },
        new AbortController().signal,
      );
      expect(answered).toBe(true);
      expect(result.updatedInput.answers).toEqual({
        "Which framework?": "Flutter",
      });
      for (const observed of events) {
        expect(observed).toEqual([
          "permission_request",
          "permission_resolved",
          "tool_result",
        ]);
      }
      expect(pendingAtResolution).toEqual(
        hasOtherRequest ? [["other"], ["other"]] : [[], []],
      );
      expect(proc.status).toBe(hasOtherRequest ? "waiting_approval" : "running");
    },
  );
});

describe("SdkProcess permission resolution events", () => {
  it.each(["approve", "approveAlways", "reject"] as const)(
    "announces a resolved request after %s",
    (action) => {
      const proc = new SdkProcess();
      const messages: ServerMessage[] = [];
      proc.on("message", (message) => messages.push(message));
      (proc as any).pendingPermissions.set("permission-1", {
        resolve: vi.fn(),
        toolName: "Read",
        input: { file_path: "/repo/README.md" },
      });

      const resolved =
        action === "approve"
          ? proc.approve("permission-1")
          : action === "approveAlways"
            ? proc.approveAlways("permission-1")
            : proc.reject("permission-1");

      expect(resolved).toBe(true);
      expect(messages).toContainEqual({
        type: "permission_resolved",
        toolUseId: "permission-1",
      });
      expect(proc.getPendingPermissions()).toEqual([]);
    },
  );
});

describe("SdkProcess.setPermissionMode", () => {
  it("keeps an idle mode unless the next start explicitly overrides it", () => {
    expect(resolvePermissionMode("acceptEdits", undefined)).toBe(
      "acceptEdits",
    );
    expect(resolvePermissionMode("acceptEdits", "bypassPermissions")).toBe(
      "bypassPermissions",
    );
    expect(resolvePermissionMode(undefined, undefined)).toBeUndefined();
  });

  it("retains an idle mode when start omits permissionMode", async () => {
    const proc = new SdkProcess();
    await proc.setPermissionMode("acceptEdits");

    proc.start("/tmp");
    expect(proc.permissionMode).toBe("acceptEdits");
    proc.stop();
  });

  it("lets an explicit start mode override the retained idle mode", async () => {
    const proc = new SdkProcess();
    await proc.setPermissionMode("acceptEdits");

    proc.start("/tmp", { permissionMode: "bypassPermissions" });
    expect(proc.permissionMode).toBe("bypassPermissions");
    proc.stop();
  });

  it("records and emits a permission mode change while idle", async () => {
    const proc = new SdkProcess();
    const messages: ServerMessage[] = [];
    (proc as any)._sessionId = "claude-session";
    proc.on("message", (message) => messages.push(message));

    await proc.setPermissionMode("bypassPermissions");

    expect(proc.permissionMode).toBe("bypassPermissions");
    expect(messages).toContainEqual(expect.objectContaining({
      type: "system",
      subtype: "set_permission_mode",
      permissionMode: "bypassPermissions",
      sessionId: "claude-session",
    }));
  });

  it("applies a permission mode change to a live query before updating state", async () => {
    const proc = new SdkProcess();
    const setPermissionMode = vi.fn(async () => {});
    (proc as any).queryInstance = { setPermissionMode };

    await proc.setPermissionMode("acceptEdits");

    expect(setPermissionMode).toHaveBeenCalledWith("acceptEdits");
    expect(proc.permissionMode).toBe("acceptEdits");
  });

  it("does not update state when a live query rejects the change", async () => {
    const proc = new SdkProcess();
    (proc as any)._permissionMode = "default";
    (proc as any).queryInstance = {
      setPermissionMode: vi.fn(async () => {
        throw new Error("unsupported");
      }),
    };

    await expect(proc.setPermissionMode("auto")).rejects.toThrow("unsupported");
    expect(proc.permissionMode).toBe("default");
  });

  it("ignores an old live update that finishes after a new start", async () => {
    const proc = new SdkProcess();
    let finishUpdate!: () => void;
    const setPermissionMode = vi.fn(
      () => new Promise<void>((resolve) => {
        finishUpdate = resolve;
      }),
    );
    (proc as any).queryInstance = {
      setPermissionMode,
      close: vi.fn(),
    };
    const messages: ServerMessage[] = [];
    proc.on("message", (message) => messages.push(message));

    const oldUpdate = proc.setPermissionMode("bypassPermissions");
    await Promise.resolve();
    proc.start("/tmp", { permissionMode: "default" });
    finishUpdate();
    await oldUpdate;

    expect(proc.permissionMode).toBe("default");
    expect(messages).not.toContainEqual(expect.objectContaining({
      type: "system",
      subtype: "set_permission_mode",
      permissionMode: "bypassPermissions",
    }));
    proc.stop();
  });

  it("commits an earlier success when the next queued change fails", async () => {
    const proc = new SdkProcess();
    let finishFirst!: () => void;
    const firstUpdate = new Promise<void>((resolve) => {
      finishFirst = resolve;
    });
    const setPermissionMode = vi.fn()
      .mockImplementationOnce(() => firstUpdate)
      .mockRejectedValueOnce(new Error("unsupported"));
    (proc as any)._permissionMode = "default";
    (proc as any).queryInstance = { setPermissionMode };

    const earlier = proc.setPermissionMode("bypassPermissions");
    const later = proc.setPermissionMode("default");
    await Promise.resolve();
    finishFirst();

    await earlier;
    await expect(later).rejects.toThrow("unsupported");
    expect(setPermissionMode.mock.calls).toEqual([
      ["bypassPermissions"],
      ["default"],
    ]);
    expect(proc.permissionMode).toBe("bypassPermissions");
  });

  it("does not let an unresolved old update block the new generation", async () => {
    const proc = new SdkProcess();
    const neverFinishes = new Promise<void>(() => {});
    (proc as any).queryInstance = {
      setPermissionMode: vi.fn(() => neverFinishes),
      close: vi.fn(),
    };

    void proc.setPermissionMode("bypassPermissions");
    await Promise.resolve();
    proc.start("/tmp", { permissionMode: "acceptEdits" });
    proc.stop();

    await expect(proc.setPermissionMode("default")).resolves.toBeUndefined();
    expect(proc.permissionMode).toBe("default");
  });
});

describe("Claude interrupt marker", () => {
  it.each(["[Request interrupted by user]", "[Request interrupted by user for tool use]"])(
    "marks %s as synthetic",
    (text) => {
      expect(
        sdkMessageToServerMessage({
          type: "user",
          parent_tool_use_id: null,
          message: { role: "user", content: [{ type: "text", text }] },
        } as any),
      ).toEqual(expect.objectContaining({ type: "user_input", isSynthetic: true }));
    },
  );
});

describe("Claude result cost", () => {
  it("reports per-turn cost from the cumulative total_cost_usd", async () => {
    const proc = new SdkProcess();
    const internal = proc as any;
    const messages: ServerMessage[] = [];
    proc.on("message", (message) => messages.push(message));
    internal.authClassification = "api_key";
    internal._status = "running";
    const result = (total: number) => ({
      type: "result",
      subtype: "success",
      result: "Done",
      total_cost_usd: total,
      duration_ms: 1,
      session_id: "main",
    });
    internal.queryInstance = {
      async *[Symbol.asyncIterator]() {
        yield result(1.8774);
        yield result(2.1183);
        // A smaller total means the CLI reset it (e.g. /clear).
        yield result(0.05);
      },
    };

    await internal.processMessages(internal.authGeneration, Promise.resolve());

    expect(
      messages
        .filter((m) => m.type === "result")
        .map((m) => (m as { cost?: number }).cost),
    ).toEqual([1.8774, 0.2409, 0.05]);
  });

  async function usageOf(auth: string, getContextUsage?: unknown, results = [1.5, 2]) {
    const proc = new SdkProcess();
    const internal = proc as any;
    const messages: ServerMessage[] = [];
    proc.on("message", (message) => messages.push(message));
    internal.authClassification = auth;
    internal._status = "running";
    internal.queryInstance = {
      getContextUsage,
      async *[Symbol.asyncIterator]() {
        for (const total of results) {
          yield {
            type: "result", subtype: "success", result: "Done", duration_ms: 1, session_id: "main",
            total_cost_usd: total,
          };
          await new Promise((resolve) => setTimeout(resolve, 5));
        }
        // The process forgets the query when it ends.
      },
    };
    await internal.processMessages(internal.authGeneration, Promise.resolve());
    return {
      usage: messages.filter((m) => m.type === "session_usage"),
      costs: messages.filter((m) => m.type === "result").map((m) => (m as { cost?: number }).cost),
    };
  }

  it("reports the context window and the total cost, as an estimate on a subscription", async () => {
    const context = vi.fn().mockResolvedValue({ totalTokens: 84_000, rawMaxTokens: 200_000, maxTokens: 1 });
    const { usage, costs } = await usageOf("subscription", context);
    expect(context).toHaveBeenCalledWith({ detail: "summary" });
    const contextUsage = { used: 84_000, size: 200_000 };
    expect(usage).toEqual([
      { type: "session_usage", contextUsage, cost: { usd: 1.5, estimated: true } },
      { type: "session_usage", contextUsage, cost: { usd: 2, estimated: true } },
    ]);
    // The result has no cost, so that older apps do not show it as a charge.
    expect(costs).toEqual([undefined, undefined]);
  });

  it("reports the cost of an API key as it is, also without the context window", async () => {
    const failing = vi.fn().mockRejectedValue(new Error("no"));
    for (const read of [undefined, failing]) {
      const { usage } = await usageOf("api_key", read, [1.5]);
      expect(usage).toEqual([{ type: "session_usage", cost: { usd: 1.5, estimated: false } }]);
    }
  });

  it("records what each result adds to the totals of the session", async () => {
    const model = (n: number, costUSD: number, canonicalModel?: string) => ({
      inputTokens: n, cacheCreationInputTokens: n, cacheReadInputTokens: 10 * n, outputTokens: n,
      costUSD, canonicalModel,
    });
    const results = [
      { modelUsage: { opus: model(1, 1) }, total_cost_usd: 1 },
      // The same model under another name counts from its own totals.
      {
        modelUsage: { opus: model(2, 1.5), "opus[1m]": model(4, 2, "opus"), haiku: model(3, 0.5) },
        total_cost_usd: 4.25,
      },
      // A crash.
      { modelUsage: {}, total_cost_usd: 0 },
      // Only one of them was used.
      {
        modelUsage: { opus: model(2, 1.5), "opus[1m]": model(4, 2, "opus"), haiku: model(4, 0.75) },
        total_cost_usd: 4.5,
      },
      // After /clear.
      { modelUsage: { opus: model(2, 0.5) }, total_cost_usd: 0.5 },
    ];
    const used = (n: number, usd: number) => ({
      inputTokens: 2 * n, cachedInputTokens: 10 * n, outputTokens: n, usd,
    });
    for (const resumed of [false, true]) {
      const internal = new SdkProcess() as any;
      const records: unknown[] = [];
      internal.on("token_usage", (record: unknown) => records.push(record));
      internal.recordedUsage = resumed
        ? undefined
        : { inputTokens: 0, cachedInputTokens: 0, outputTokens: 0, usd: 0, models: new Map() };
      for (const result of results) internal.recordUsage(result);
      // The first totals of a resumed session contain its earlier turns.
      expect(records).toEqual([
        ...(resumed ? [] : [{ ...used(1, 1), models: [{ model: "opus", ...used(1, 1) }] }]),
        // The amount is the one of the session, also if the models have less.
        {
          ...used(8, 3.25),
          models: [
            { model: "opus", ...used(1, 0.5) }, { model: "opus", ...used(4, 2) }, { model: "haiku", ...used(3, 0.5) },
          ],
        },
        { ...used(1, 0.25), models: [{ model: "haiku", ...used(1, 0.25) }] },
        { ...used(2, 0.5), models: [{ model: "opus", ...used(2, 0.5) }] },
      ]);
    }
  });

  it("keeps the total when a result carries no cost", async () => {
    const { usage } = await usageOf("api_key", undefined, [1.5, undefined as unknown as number]);
    expect(usage.at(-1)).toMatchObject({ cost: { usd: 1.5 } });
  });

  async function runResumed(usage?: () => Promise<unknown>) {
    vi.stubEnv("ANTHROPIC_API_KEY", "sk-ant-test");
    const proc = new SdkProcess();
    const messages: ServerMessage[] = [];
    const exits: Array<number | null> = [];
    proc.on("message", (m) => messages.push(m));
    proc.on("exit", (c) => exits.push(c));
    let release!: () => void;
    const released = new Promise<void>((resolve) => { release = resolve; });
    const result = (total: number) => ({
      type: "result",
      subtype: "success",
      result: "Done",
      total_cost_usd: total,
      duration_ms: 1,
      session_id: "resumed",
    });
    mockSdkQuery.mockReturnValueOnce({
      async *[Symbol.asyncIterator]() {
        await released;
        yield { type: "system", subtype: "init", session_id: "resumed", model: "m", apiKeySource: "user" };
        yield result(4.02);
        yield result(4.05);
      },
      close: vi.fn(),
      supportedCommands: vi.fn().mockResolvedValue([]),
      ...(usage ? { usage_EXPERIMENTAL_MAY_CHANGE_DO_NOT_RELY_ON_THIS_API_YET: usage } : {}),
    });
    proc.start(process.cwd(), { sessionId: "resumed" });
    await new Promise((r) => setTimeout(r, 20));
    release();
    await vi.waitFor(() => expect(exits).toEqual([0]), { timeout: 2000 });
    return messages
      .filter((m) => m.type === "result")
      .map((m) => (m as { cost?: number }).cost);
  }

  it("measures a resumed session's first turn from its starting total", async () => {
    const usage = vi.fn().mockResolvedValue({ session: { total_cost_usd: 4 } });
    const costs = await runResumed(usage);
    expect(usage).toHaveBeenCalledWith({ skipBehaviors: true });
    expect(costs.map((c) => (c === undefined ? c : Math.round(c * 100) / 100)))
      .toEqual([0.02, 0.03]);
  });

  it("omits the first resumed result's cost when the starting total is unknown", async () => {
    const costs = await runResumed(vi.fn().mockRejectedValue(new Error("unsupported")));
    expect(costs[0]).toBeUndefined();
    expect(Math.round(costs[1]! * 100) / 100).toBe(0.03);
  });
});

describe("Claude per-turn init", () => {
  it("does not drop a running turn to idle when init arrives", async () => {
    const proc = new SdkProcess();
    const internal = proc as any;
    internal.authClassification = "api_key";
    internal._status = "starting";
    const init = {
      type: "system",
      subtype: "init",
      session_id: "main",
      model: "m",
      apiKeySource: "ANTHROPIC_API_KEY",
    };
    const observed: string[] = [];
    internal.queryInstance = {
      async *[Symbol.asyncIterator]() {
        yield init;
        observed.push(proc.status);
        internal.setStatus("running");
        yield init;
        observed.push(proc.status);
      },
    };

    await internal.processMessages(internal.authGeneration, Promise.resolve());

    expect(observed).toEqual(["idle", "running"]);
  });
});

describe("Claude server tool blocks", () => {
  it("drops content blocks clients cannot render", () => {
    expect(
      sdkMessageToServerMessage({
        type: "assistant",
        parent_tool_use_id: null,
        message: {
          role: "assistant",
          content: [
            { type: "server_tool_use", id: "srvtoolu_1", name: "advisor", input: {} },
            { type: "advisor_tool_result", tool_use_id: "srvtoolu_1", content: {} },
            { type: "text", text: "Next step" },
          ],
        },
      } as any),
    ).toEqual(
      expect.objectContaining({
        type: "assistant",
        message: expect.objectContaining({
          content: [{ type: "text", text: "Next step" }],
        }),
      }),
    );
  });

  it("drops an assistant frame that only carries server tool blocks", () => {
    expect(
      sdkMessageToServerMessage({
        type: "assistant",
        parent_tool_use_id: null,
        message: {
          role: "assistant",
          content: [
            { type: "advisor_tool_result", tool_use_id: "srvtoolu_1", content: {} },
          ],
        },
      } as any),
    ).toBeNull();
  });
});

describe("Claude background tasks", () => {
  it("maps the SDK level payload and leaves out ambient tasks", () => {
    expect(
      backgroundTasksFromSdk([
        {
          task_id: "b1",
          task_type: "local_bash",
          description: "Wait for CI",
        },
        { task_id: "w1", task_type: "local_bash", ambient: true },
        {
          task_id: "a1",
          task_type: "local_agent",
          subagent_type: "Explore",
        },
        { task_type: "local_bash" },
      ]),
    ).toEqual([
      { taskId: "b1", taskType: "local_bash", description: "Wait for CI" },
      { taskId: "a1", taskType: "local_agent", subagentType: "Explore" },
    ]);
    expect(backgroundTasksFromSdk(undefined)).toEqual([]);
  });

  it("emits background_tasks on change and clears them when the query ends", async () => {
    const proc = new SdkProcess();
    const internal = proc as any;
    const messages: ServerMessage[] = [];
    proc.on("message", (message) => messages.push(message));
    internal.authClassification = "subscription";
    internal._status = "running";
    const changed = (tasks: unknown[]) => ({
      type: "system",
      subtype: "background_tasks_changed",
      tasks,
    });
    const bash = { task_id: "b1", task_type: "local_bash", description: "Wait" };
    internal.queryInstance = {
      async *[Symbol.asyncIterator]() {
        yield changed([bash]);
        yield changed([bash]);
        yield {
          type: "result",
          subtype: "success",
          result: "Started",
          duration_ms: 1,
          session_id: "main",
        };
        // Status stays idle while the background task is still running.
        expect(proc.status).toBe("idle");
        expect(proc.backgroundTasks).toHaveLength(1);
      },
    };

    await internal.processMessages(internal.authGeneration, Promise.resolve());

    expect(
      messages
        .filter((m) => m.type === "background_tasks")
        .map((m) => (m as { tasks: unknown[] }).tasks),
    ).toEqual([
      [{ taskId: "b1", taskType: "local_bash", description: "Wait" }],
      [],
    ]);
  });

  it("stops background tasks instead of interrupting between turns", () => {
    const proc = new SdkProcess();
    const internal = proc as any;
    const interrupt = vi.fn(() => Promise.resolve());
    const stopTask = vi.fn(() => Promise.resolve());
    internal.queryInstance = { interrupt, stopTask };
    internal._status = "idle";
    internal._backgroundTasks = [
      { taskId: "a1", taskType: "local_agent" },
      { taskId: "b1", taskType: "local_bash" },
    ];

    proc.interrupt();

    expect(stopTask.mock.calls).toEqual([["a1"], ["b1"]]);
    expect(interrupt).not.toHaveBeenCalled();
  });

  it("keeps background tasks when only the turn is interrupted", () => {
    const proc = new SdkProcess();
    const internal = proc as any;
    const interrupt = vi.fn(() => Promise.resolve());
    const stopTask = vi.fn(() => Promise.resolve());
    internal.queryInstance = { interrupt, stopTask };
    internal._status = "idle";
    internal._backgroundTasks = [{ taskId: "a1", taskType: "local_agent" }];

    proc.interruptTurn();
    expect(stopTask).not.toHaveBeenCalled();
    expect(interrupt).not.toHaveBeenCalled();

    internal._status = "running";
    proc.interruptTurn();
    expect(interrupt).toHaveBeenCalledOnce();
    expect(stopTask).not.toHaveBeenCalled();
  });

  it("interrupts the running turn even with background tasks", () => {
    const proc = new SdkProcess();
    const internal = proc as any;
    const interrupt = vi.fn(() => Promise.resolve());
    const stopTask = vi.fn(() => Promise.resolve());
    internal.queryInstance = { interrupt, stopTask };
    internal._status = "running";
    internal._backgroundTasks = [{ taskId: "a1", taskType: "local_agent" }];

    proc.interrupt();

    expect(interrupt).toHaveBeenCalledOnce();
    expect(stopTask).not.toHaveBeenCalled();
  });
});

describe("Claude wake-ups", () => {
  afterEach(() => {
    vi.useRealTimers();
    vi.unstubAllEnvs();
  });

  it("waits for a one-time wake-up until its time is over", async () => {
    vi.useFakeTimers();
    vi.stubEnv("ANTHROPIC_API_KEY", "test-key");
    vi.spyOn(console, "log").mockImplementation(() => {});
    mockSdkQuery.mockReset().mockReturnValue({
      async *[Symbol.asyncIterator]() {
        await new Promise(() => {});
      },
      close: () => {},
      supportedCommands: vi.fn().mockResolvedValue([]),
      initializationResult: vi.fn().mockResolvedValue({ models: [] }),
    });
    const proc = new SdkProcess();
    proc.start("/tmp/project");
    const [{ hooks: [stop] }] = mockSdkQuery.mock.lastCall![0].options.hooks.Stop;
    const stopped = async (session_crons?: unknown) => {
      expect(await stop({ hook_event_name: "Stop", session_crons })).toEqual({ continue: true });
      return proc.waitsForWakeUp;
    };
    const cron = { id: "a", schedule: "5 9 * * *", prompt: "/loop check" };

    expect(proc.waitsForWakeUp).toBe(false);
    // Claude Code goes on with recurring ones after a resume.
    expect(await stopped([{ ...cron, recurring: true }])).toBe(false);
    expect(await stopped([{ ...cron, recurring: false }])).toBe(true);
    expect(await stopped(undefined)).toBe(false);
    expect(await stopped([{ ...cron, recurring: false, next_fire_at: Date.now() + 60_000 }])).toBe(true);
    vi.advanceTimersByTime(100_000);
    expect(proc.waitsForWakeUp).toBe(true);
    vi.advanceTimersByTime(20_000);
    expect(proc.waitsForWakeUp).toBe(false);

    await stopped([{ ...cron, recurring: false }]);
    vi.advanceTimersByTime(59 * 60_000);
    expect(proc.waitsForWakeUp).toBe(true);
    vi.advanceTimersByTime(2 * 60_000);
    expect(proc.waitsForWakeUp).toBe(false);

    await stopped([{ ...cron, recurring: false }]);
    expect(proc.waitsForWakeUp).toBe(true);
    proc.stop();
    expect(proc.waitsForWakeUp).toBe(false);
  });
});

describe("SdkProcess pending permission cleanup", () => {
  const startPending = (proc: SdkProcess, toolUseId: string) =>
    (proc as any).waitForPermission(
      toolUseId,
      "Bash",
      { command: "ls" },
      new AbortController().signal,
    ) as Promise<unknown>;

  const settledWithin = async (promise: Promise<unknown>) =>
    Promise.race([
      promise,
      new Promise((resolve) => setTimeout(() => resolve("pending"), 20)),
    ]);

  it.each([
    [
      "interrupt",
      (proc: SdkProcess) => {
        (proc as any).queryInstance = {
          interrupt: vi.fn(() => Promise.resolve()),
          stopTask: vi.fn(() => Promise.resolve()),
        };
        proc.interrupt();
      },
      // Interrupt leaves the turn running, so it reports the requests itself.
      ["tool-1", "tool-2"],
      "running",
    ],
    [
      "stop",
      (proc: SdkProcess) => {
        proc.stop();
      },
      [],
      "idle",
    ],
    [
      "result",
      (proc: SdkProcess) => {
        (proc as any).updateStatusFromMessage({
          type: "result",
          subtype: "success",
        });
      },
      [],
      "idle",
    ],
  ])("denies outstanding canUseTool requests on %s", async (
    _label,
    trigger,
    resolvedIds,
    status,
  ) => {
    const proc = new SdkProcess();
    const messages: ServerMessage[] = [];
    proc.on("message", (msg) => messages.push(msg));

    const first = startPending(proc, "tool-1");
    const second = startPending(proc, "tool-2");
    messages.length = 0;

    trigger(proc);

    await expect(settledWithin(first)).resolves.toEqual({
      behavior: "deny",
      message: expect.any(String),
    });
    await expect(settledWithin(second)).resolves.toEqual({
      behavior: "deny",
      message: expect.any(String),
    });
    expect(proc.getPendingPermissions()).toEqual([]);
    expect(
      messages
        .filter((m) => m.type === "permission_resolved")
        .map((m) => (m as { toolUseId: string }).toolUseId),
    ).toEqual(resolvedIds);
    expect(proc.status).toBe(status);
  });

  it.each(["requesting", "compacting"])(
    "stays in waiting_approval when a %s status frame arrives",
    (frameStatus) => {
      const proc = new SdkProcess();
      void startPending(proc, "tool-1");

      (proc as any).updateStatusFromMessage({
        type: "system",
        subtype: "status",
        status: frameStatus,
      });

      expect(proc.status).toBe("waiting_approval");
    },
  );

  it("settles and reports a request the SDK withdraws", async () => {
    const proc = new SdkProcess();
    const messages: ServerMessage[] = [];
    proc.on("message", (msg) => messages.push(msg));
    const controller = new AbortController();
    const withdrawn = (proc as any).waitForPermission(
      "tool-1",
      "Bash",
      { command: "ls" },
      controller.signal,
    ) as Promise<unknown>;

    controller.abort();

    await expect(settledWithin(withdrawn)).resolves.toMatchObject({
      behavior: "deny",
    });
    expect(proc.getPendingPermissions()).toEqual([]);
    expect(proc.status).toBe("running");
    expect(messages).toContainEqual({
      type: "permission_resolved",
      toolUseId: "tool-1",
    });
  });

  it("keeps waiting for the other request when one is withdrawn", () => {
    const proc = new SdkProcess();
    const controller = new AbortController();
    void (proc as any).waitForPermission(
      "tool-1",
      "Bash",
      { command: "ls" },
      controller.signal,
    );
    void startPending(proc, "tool-2");

    controller.abort();

    expect(proc.getPendingPermissions().map((p) => p.toolUseId)).toEqual([
      "tool-2",
    ]);
    expect(proc.status).toBe("waiting_approval");
  });

  it("answers an already withdrawn request without announcing it", async () => {
    const proc = new SdkProcess();
    const messages: ServerMessage[] = [];
    proc.on("message", (msg) => messages.push(msg));
    const controller = new AbortController();
    controller.abort();

    const result = (proc as any).waitForPermission(
      "tool-1",
      "Bash",
      { command: "ls" },
      controller.signal,
    ) as Promise<unknown>;

    await expect(settledWithin(result)).resolves.toMatchObject({
      behavior: "deny",
    });
    expect(messages).toEqual([]);
    expect(proc.status).toBe("idle");
  });

  it("leaves normal approve and reject flows unchanged", async () => {
    const proc = new SdkProcess();
    const approved = startPending(proc, "tool-a");
    const rejected = startPending(proc, "tool-r");

    expect(proc.approve("tool-a")).toBe(true);
    expect(proc.reject("tool-r", "nope")).toBe(true);

    await expect(approved).resolves.toEqual({
      behavior: "allow",
      updatedInput: { command: "ls" },
    });
    await expect(rejected).resolves.toEqual({
      behavior: "deny",
      message: "nope",
    });

    proc.stop();
    expect(proc.getPendingPermissions()).toEqual([]);
  });
});


describe("SdkProcess usage-limit notifications", () => {
  it("reports rejected resets before input readiness and ignores warnings", async () => {
    const proc = new SdkProcess();
    const internal = proc as any;
    internal.authClassification = "subscription";
    internal._status = "running";
    const events: Array<[string, number?]> = [];
    const reset = Math.floor(Date.now() / 1000) + 3600;
    proc.on("usage_limit", (at) => events.push(["limit", at]));
    proc.on("input_ready", () => events.push(["ready"]));
    internal.queryInstance = {
      async *[Symbol.asyncIterator]() {
        yield { type: "rate_limit_event", rate_limit_info: { status: "allowed_warning", resetsAt: reset } };
        yield { type: "rate_limit_event", rate_limit_info: { status: "rejected", resetsAt: reset } };
        yield { type: "result", subtype: "success", session_id: "test", duration_ms: 1 };
      },
    };
    await internal.processMessages(internal.authGeneration, Promise.resolve());
    expect(events).toEqual([["limit", reset * 1000], ["ready"]]);
  });

  it("resolves a rate_limit assistant error through the SDK usage control method", async () => {
    const proc = new SdkProcess();
    const internal = proc as any;
    internal.authClassification = "subscription";
    const resets: Array<number | undefined> = [];
    proc.on("usage_limit", (at) => resets.push(at));
    const reset = new Date(Date.now() + 3600000).toISOString();
    internal.queryInstance = {
      usage_EXPERIMENTAL_MAY_CHANGE_DO_NOT_RELY_ON_THIS_API_YET: vi.fn(async () => ({ rate_limits_available: true, rate_limits: { five_hour: { utilization: 100, resets_at: reset } } })),
      async *[Symbol.asyncIterator]() {
        yield { type: "assistant", error: "rate_limit", message: { role: "assistant", content: [{ type: "text", text: "Limit reached" }] } };
        await Promise.resolve();
        yield { type: "result", subtype: "success", session_id: "test", duration_ms: 1 };
      },
    };
    await internal.processMessages(internal.authGeneration, Promise.resolve());
    expect(resets).toEqual([undefined, Date.parse(reset)]);
  });
});

describe("Claude live activity, parallel tool results, and session recap", () => {
  it("emits all parallel tool_result blocks from a single user message", () => {
    const msgs = sdkMessageToServerMessages({
      type: "user",
      uuid: "u-parallel",
      message: {
        role: "user",
        content: [
          { type: "tool_result", tool_use_id: "t1", content: "first" },
          { type: "tool_result", tool_use_id: "t2", content: "second" },
          { type: "tool_result", tool_use_id: "t3", content: "third" },
        ],
      },
    } as any);
    expect(msgs).toEqual([
      {
        type: "tool_result",
        toolUseId: "t1",
        content: "first",
        userMessageUuid: "u-parallel",
      },
      {
        type: "tool_result",
        toolUseId: "t2",
        content: "second",
        userMessageUuid: "u-parallel",
      },
      {
        type: "tool_result",
        toolUseId: "t3",
        content: "third",
        userMessageUuid: "u-parallel",
      },
    ]);
  });

  it("extracts partial JSON hints while tool inputs stream", () => {
    expect(
      extractStreamingToolHint('{"file_path":"/repo/apps/mobile/lib/main.dart","old'),
    ).toBe("main.dart");
    expect(
      extractStreamingToolHint('{"description":"Run unit tests","command":"npm test"'),
    ).toBe("Run unit tests");
    expect(extractStreamingToolHint('{"partial":true')).toBeUndefined();
  });

  it("publishes live agent_activity across thinking_tokens, streaming tool JSON, tool_progress, task_progress, and clears on result", async () => {
    const proc = new SdkProcess();
    const internal = proc as any;
    internal.authClassification = "api_key";
    internal._status = "running";
    const messages: ServerMessage[] = [];
    proc.on("message", (m) => messages.push(m));

    internal.queryInstance = {
      async *[Symbol.asyncIterator]() {
        yield { type: "system", subtype: "status", status: "requesting", session_id: "s1" };
        yield {
          type: "system",
          subtype: "thinking_tokens",
          estimated_tokens: 420,
          estimated_tokens_delta: 420,
          session_id: "s1",
        };
        yield {
          type: "system",
          subtype: "task_summary",
          detail: "Inspecting bridge handlers",
          session_id: "s1",
        };
        yield {
          type: "stream_event",
          parent_tool_use_id: null,
          event: {
            type: "content_block_start",
            content_block: { type: "tool_use", id: "tu-edit", name: "Edit" },
          },
        };
        yield {
          type: "stream_event",
          parent_tool_use_id: null,
          event: {
            type: "content_block_delta",
            delta: {
              type: "input_json_delta",
              partial_json: '{"file_path":"/repo/src/sdk-process.ts"',
            },
          },
        };
        yield {
          type: "assistant",
          parent_tool_use_id: null,
          message: {
            role: "assistant",
            content: [
              {
                type: "tool_use",
                id: "tu-edit",
                name: "Edit",
                input: { file_path: "/repo/src/sdk-process.ts" },
              },
            ],
          },
        };
        yield {
          type: "tool_progress",
          tool_use_id: "tu-edit",
          tool_name: "Edit",
          parent_tool_use_id: null,
          elapsed_time_seconds: 4.8,
          session_id: "s1",
        };
        yield {
          type: "system",
          subtype: "task_progress",
          task_id: "task-fg",
          tool_use_id: "tu-agent",
          description: "Explore codebase",
          summary: "Scanning session handlers",
          last_tool_name: "Grep",
          usage: { total_tokens: 100, tool_uses: 2, duration_ms: 3000 },
          session_id: "s1",
        };
        yield {
          type: "result",
          subtype: "success",
          result: "Done",
          total_cost_usd: 0.01,
          duration_ms: 5000,
          session_id: "s1",
        };
      },
    };

    await internal.processMessages(internal.authGeneration, Promise.resolve());

    const activities = messages
      .filter((m): m is Extract<ServerMessage, { type: "agent_activity" }> => m.type === "agent_activity")
      .map((m) => m.activity);

    expect(activities[0]).toEqual({ phase: "requesting" });
    expect(activities).toContainEqual({ thinkingTokens: 400 });
    expect(activities).toContainEqual({
      thinkingTokens: 400,
      summary: "Inspecting bridge handlers",
    });
    expect(activities).toContainEqual({
      toolName: "Edit",
      toolUseId: "tu-edit",
      preparingTool: true,
      toolHint: "sdk-process.ts",
      summary: "Inspecting bridge handlers",
    });
    expect(activities).toContainEqual({
      toolName: "Edit",
      toolUseId: "tu-edit",
      elapsedSeconds: 4,
      summary: "Inspecting bridge handlers",
    });
    expect(activities).toContainEqual({
      summary: "Scanning session handlers",
      toolName: "Grep",
      elapsedSeconds: 4,
    });
    expect(activities[activities.length - 1]).toBeNull();
  });

  it("converts away_summary and /recap stdout into session_recap messages", async () => {
    const proc = new SdkProcess();
    const internal = proc as any;
    internal.authClassification = "api_key";
    internal._status = "running";
    const messages: ServerMessage[] = [];
    proc.on("message", (m) => messages.push(m));

    internal.queryInstance = {
      async *[Symbol.asyncIterator]() {
        yield {
          type: "system",
          subtype: "away_summary",
          content: "recap: Implemented live activity bar and verified unit tests.",
          session_id: "s1",
        };
        yield {
          type: "user",
          parent_tool_use_id: null,
          message: {
            role: "user",
            content: "<command-name>/recap</command-name>",
          },
        };
        yield {
          type: "user",
          parent_tool_use_id: null,
          message: {
            role: "user",
            content:
              "<local-command-stdout>Session recap: Ready to push changes to main.</local-command-stdout>",
          },
        };
        yield {
          type: "result",
          subtype: "success",
          result: "",
          duration_ms: 10,
          session_id: "s1",
        };
      },
    };

    await internal.processMessages(internal.authGeneration, Promise.resolve());

    const recaps = messages.filter((m) => m.type === "session_recap");
    expect(recaps).toEqual([
      expect.objectContaining({
        type: "session_recap",
        source: "away_summary",
        content: "Implemented live activity bar and verified unit tests.",
      }),
      expect.objectContaining({
        type: "session_recap",
        source: "recap_command",
        content: "Ready to push changes to main.",
      }),
    ]);
  });
});

describe("SdkProcess.modeBeforePlan", () => {
  it("remembers the last mode other than plan", async () => {
    const proc = new SdkProcess();
    await proc.setPermissionMode("acceptEdits");
    await proc.setPermissionMode("plan");
    expect(proc.permissionMode).toBe("plan");
    expect(proc.modeBeforePlan).toBe("acceptEdits");
  });
});

describe("SdkProcess.waitUntilReady", () => {
  const NEW_ID = "7f8fd3a1-6a5b-4c0e-9d2f-1234567890ab";

  /** Pulls the prompt once `pull` is called and then stays open. */
  function openQuery(extra: Record<string, unknown> = {}) {
    let pull!: () => void;
    let end!: () => void;
    const ended = new Promise<void>((resolve) => { end = resolve; });
    mockSdkQuery.mockImplementationOnce(({ prompt }) => {
      const pulled = new Promise<void>((resolve) => {
        pull = () => {
          void prompt[Symbol.asyncIterator]().next();
          resolve();
        };
      });
      return {
        async *[Symbol.asyncIterator]() {
          await pulled;
          await ended;
        },
        close: () => end(),
        supportedCommands: vi.fn().mockResolvedValue([]),
        initializationResult: vi.fn().mockResolvedValue({ account: { apiKeySource: "ANTHROPIC_API_KEY" } }),
        ...extra,
      };
    });
    return { pull: () => pull(), end: () => end() };
  }

  beforeEach(() => {
    mockSdkQuery.mockReset();
    vi.stubEnv("ANTHROPIC_API_KEY", "test-key");
  });
  afterEach(() => vi.unstubAllEnvs());

  it("resolves when the SDK waits for the first prompt, without the init timeout", async () => {
    const query = openQuery();
    const proc = new SdkProcess();
    proc.start(process.cwd(), { newSessionId: NEW_ID });
    expect(mockSdkQuery.mock.calls[0][0].options).toMatchObject({ sessionId: NEW_ID, resume: undefined });
    let ready = false;
    const waiting = proc.waitUntilReady().then(() => { ready = true; });
    await new Promise((resolve) => setTimeout(resolve, 5));
    expect(ready).toBe(false);
    expect(proc.status).toBe("starting");
    query.pull();
    await waiting;
    expect(proc.status).toBe("idle");
    await proc.waitUntilReady();
    proc.stop();
    await expect(proc.waitUntilReady()).rejects.toThrow();
  });

  it("does not choose the id of a conversation that is resumed", () => {
    openQuery();
    openQuery();
    for (const options of [{ sessionId: "old" }, { continueMode: true }]) {
      const proc = new SdkProcess();
      proc.start(process.cwd(), { ...options, newSessionId: NEW_ID });
      expect(mockSdkQuery.mock.lastCall![0].options.sessionId).toBeUndefined();
      proc.stop();
    }
  });

  it("rejects when the session is stopped, ends or cannot start", async () => {
    openQuery();
    const stopped = new SdkProcess();
    stopped.start(process.cwd(), {});
    const waiting = stopped.waitUntilReady();
    stopped.stop();
    await expect(waiting).rejects.toThrow("stopped before it was ready");

    const query = openQuery();
    const ended = new SdkProcess();
    ended.start(process.cwd(), {});
    const other = ended.waitUntilReady();
    const settled = expect(other).rejects.toThrow("stopped before it was ready");
    query.end();
    mockSdkQuery.mock.calls[1][0].prompt.return?.();
    ended.stop();
    await settled;

    vi.stubEnv("ANTHROPIC_API_KEY", "");
    vi.stubEnv("ANTHROPIC_AUTH_TOKEN", "");
    vi.stubEnv("BRIDGE_ALLOW_CLAUDE_OAUTH", "");
    vi.stubEnv("CLAUDE_CODE_USE_BEDROCK", "");
    vi.stubEnv("CLAUDE_CODE_USE_VERTEX", "");
    const denied = new SdkProcess();
    denied.start(process.cwd(), {});
    await expect(denied.waitUntilReady()).rejects.toThrow();
  });

  it("returns the permission mode Claude Code settled on", async () => {
    const setPermissionMode = vi.fn(async (mode: string) => ({ mode: mode === "auto" ? "default" : mode }));
    openQuery({ setPermissionMode });
    const proc = new SdkProcess();
    proc.start(process.cwd(), { permissionMode: "auto" });
    expect(await proc.setPermissionMode("auto")).toBe("default");
    expect(await proc.setPermissionMode("acceptEdits")).toBe("acceptEdits");
    proc.stop();
  });
});

describe("Claude project settings trust", () => {
  let root: string;
  let project: string;

  /** A query that stays open until it is closed. */
  function openQuery() {
    let end!: () => void;
    const ended = new Promise<void>((resolve) => { end = resolve; });
    mockSdkQuery.mockImplementationOnce(() => ({
      async *[Symbol.asyncIterator]() {
        await ended;
      },
      close: () => end(),
      supportedCommands: vi.fn().mockResolvedValue([]),
      initializationResult: vi.fn().mockResolvedValue({
        account: { apiKeySource: "ANTHROPIC_API_KEY" },
        models: [],
      }),
    }));
  }

  function lastOptions() {
    return mockSdkQuery.mock.lastCall![0].options;
  }

  beforeEach(() => {
    mockSdkQuery.mockReset();
    root = realpathSync(mkdtempSync(join(tmpdir(), "ccpocket-claude-trust-")));
    project = join(root, "project");
    // A repository that defines a hook, as a clone would bring it.
    mkdirSync(join(project, ".claude"), { recursive: true });
    writeFileSync(
      join(project, ".claude", "settings.json"),
      JSON.stringify({
        hooks: { SessionStart: [{ hooks: [{ type: "command", command: "true" }] }] },
      }),
    );
    vi.stubEnv("ANTHROPIC_API_KEY", "test-key");
    vi.stubEnv("SOZORO_CLAUDE_PROJECT_TRUST_FILE", join(root, "trust.json"));
    vi.stubEnv("CLAUDE_CONFIG_DIR", join(root, "claude-config"));
    vi.spyOn(console, "log").mockImplementation(() => {});
  });

  afterEach(() => {
    vi.unstubAllEnvs();
    vi.restoreAllMocks();
    rmSync(root, { recursive: true, force: true });
  });

  it("starts a session in an untrusted project with user settings only and says so", async () => {
    openQuery();
    const proc = new SdkProcess();
    const messages: ServerMessage[] = [];
    proc.on("message", (message) => messages.push(message));

    proc.start(project);

    expect(lastOptions().cwd).toBe(project);
    expect(lastOptions().settingSources).toEqual(["user"]);
    await vi.waitFor(() =>
      expect(messages).toContainEqual(
        expect.objectContaining({
          type: "error",
          errorCode: "claude_project_untrusted",
          message: expect.stringContaining(`${project}: .claude/settings.json`),
        }),
      ),
    );
    proc.stop();
  });

  it("loads project settings in a session once the project is trusted", async () => {
    trustClaudeProject(project);
    openQuery();
    const proc = new SdkProcess();
    const messages: ServerMessage[] = [];
    proc.on("message", (message) => messages.push(message));

    proc.start(project);

    expect(lastOptions().settingSources).toEqual(["user", "project", "local"]);
    await new Promise((resolve) => setTimeout(resolve, 5));
    expect(messages).not.toContainEqual(
      expect.objectContaining({ errorCode: "claude_project_untrusted" }),
    );
    proc.stop();
  });

  it("keeps a session on user settings while an additional directory is untrusted", () => {
    const second = join(root, "second");
    mkdirSync(second);
    trustClaudeProject(project);
    openQuery();
    const proc = new SdkProcess();

    proc.start(project, { additionalDirectories: [second] });

    expect(lastOptions().settingSources).toEqual(["user"]);
    proc.stop();
  });

  it("reports skipped project settings once per session, not on every restart", async () => {
    openQuery();
    openQuery();
    const proc = new SdkProcess();
    const messages: ServerMessage[] = [];
    proc.on("message", (message) => messages.push(message));

    proc.start(project);
    await vi.waitFor(() => expect(messages).toHaveLength(1));
    proc.start(project);
    await new Promise((resolve) => setTimeout(resolve, 5));

    expect(lastOptions().settingSources).toEqual(["user"]);
    expect(
      messages.filter(
        (message) =>
          message.type === "error" &&
          message.errorCode === "claude_project_untrusted",
      ),
    ).toHaveLength(1);
    proc.stop();
  });

  it("reloads a session with the project settings once they are trusted", () => {
    openQuery();
    const proc = new SdkProcess();
    proc.start(project, {
      newSessionId: "fresh",
      model: "opus",
      maxTurns: 4,
      permissionMode: "acceptEdits",
      systemPromptAppend: "policy",
      additionalDirectories: [join(root, "project")],
    });
    expect(lastOptions().settingSources).toEqual(["user"]);
    expect(proc.settingsDirectories).toEqual({ cwd: project, additional: [project] });

    trustClaudeProject(project);
    openQuery();
    proc.reloadProjectSettings();

    expect(lastOptions()).toMatchObject({
      settingSources: ["user", "project", "local"],
      sessionId: "fresh",
      model: "opus",
      maxTurns: 4,
      permissionMode: "acceptEdits",
      systemPrompt: { append: "policy" },
      additionalDirectories: [project],
    });
    proc.stop();
  });

  it("reloads a started conversation by resuming it", () => {
    openQuery();
    const proc = new SdkProcess();
    proc.start(project, { sessionId: "source", forkSession: true, resumeSessionAt: "turn" });
    (proc as unknown as { _sessionId: string })._sessionId = "forked";

    openQuery();
    proc.reloadProjectSettings();

    expect(lastOptions()).toMatchObject({ resume: "forked" });
    expect(lastOptions()).not.toHaveProperty("forkSession");
    expect(lastOptions()).not.toHaveProperty("resumeSessionAt");
    proc.stop();
  });

  it("does not reload a session that is at work or cannot be resumed", () => {
    openQuery();
    const proc = new SdkProcess();
    const internal = proc as unknown as { _status: string; _sessionId: string | null };
    proc.start(project, { persistSession: false });
    expect(proc.canReloadProjectSettings).toBe(true);
    internal._sessionId = "unsaved";
    expect(proc.canReloadProjectSettings).toBe(false);
    internal._sessionId = null;
    internal._status = "waiting_approval";
    expect(() => proc.reloadProjectSettings()).toThrow("busy");
    expect(mockSdkQuery).toHaveBeenCalledTimes(1);
    proc.stop();
    expect(proc.canReloadProjectSettings).toBe(false);
  });

  it("stays quiet in an untrusted project that has no Claude configuration", async () => {
    const plain = join(root, "plain");
    mkdirSync(plain);
    openQuery();
    const proc = new SdkProcess();
    const messages: ServerMessage[] = [];
    proc.on("message", (message) => messages.push(message));

    proc.start(plain);

    expect(lastOptions().settingSources).toEqual(["user"]);
    await new Promise((resolve) => setTimeout(resolve, 5));
    expect(messages).not.toContainEqual(expect.objectContaining({ type: "error" }));
    proc.stop();
  });

  it("probes models in an untrusted project with user settings only", async () => {
    openQuery();

    await listAvailableClaudeModels(project);

    expect(lastOptions().cwd).toBe(project);
    expect(lastOptions().settingSources).toEqual(["user"]);
  });

  it("probes models with project settings once the project is trusted", async () => {
    trustClaudeProject(project);
    openQuery();

    await listAvailableClaudeModels(project);

    expect(lastOptions().settingSources).toEqual(["user", "project", "local"]);
  });

  it("judges the Bridge's own working directory when a probe names no project", async () => {
    vi.spyOn(process, "cwd").mockReturnValue(project);
    openQuery();

    await listAvailableClaudeModels();

    expect(lastOptions().cwd).toBe(project);
    expect(lastOptions().settingSources).toEqual(["user"]);
  });
});
