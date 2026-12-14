import { describe, expect, it } from "vitest";
import type { ServerMessage } from "../parser.js";
import type { HistoryEntry, SessionInfo } from "../session.js";
import { BridgeWebSocketServer } from "../websocket.js";
import { applyCodexCanonicalHistoryBaseline } from "./session-history.js";

const user = (text: string, ordinal: number): ServerMessage =>
  ({
    type: "user_input",
    text,
    userMessageUuid: `codex:user-turn:${ordinal}`,
  }) as ServerMessage;
const tool = (id: string): ServerMessage =>
  ({
    type: "assistant",
    message: {
      id,
      role: "assistant",
      model: "x",
      content: [{ type: "tool_use", id, name: "Bash", input: {} }],
    },
  }) as ServerMessage;
const result = (id: string): ServerMessage =>
  ({ type: "tool_result", toolUseId: id, toolName: "Bash", content: "ok" }) as ServerMessage;
const textAssistant = (id: string, text: string, withUuid = false): ServerMessage =>
  ({
    type: "assistant",
    ...(withUuid ? { messageUuid: id } : {}),
    message: {
      id,
      role: "assistant",
      model: "x",
      content: [{ type: "text", text }],
    },
  }) as ServerMessage;

describe("applyCodexCanonicalHistoryBaseline", () => {
  it("keeps one copy of input steered in while a tool call was running", () => {
    const server = {
      codexHistoryMessageIdentityKeys:
        BridgeWebSocketServer.prototype.codexHistoryMessageIdentityKeys,
    } as unknown as BridgeWebSocketServer;
    // Live order: the tool call started, then the steered input arrived.
    const live = [
      user("run it", 1),
      tool("t1"),
      { ...user("a notice", 2), clientMessageId: "local-id" },
      result("t1"),
    ];
    const session = {
      provider: "codex",
      history: [...live],
      historyEntries: live.map((message, index) => ({ seq: index + 1, message })),
      historyRevision: live.length,
    } as unknown as SessionInfo;
    // Codex lists the steered input ahead of the tool call.
    const canonical: HistoryEntry[] = [
      user("run it", 1),
      user("a notice", 2),
      tool("t1"),
      result("t1"),
    ].map((message, index) => ({ seq: index + 1, message }));

    applyCodexCanonicalHistoryBaseline(server, session, [], canonical);

    const texts = canonical.map((entry) =>
      entry.message.type === "user_input" ? entry.message.text : entry.message.type,
    );
    expect(texts).toEqual(["run it", "a notice", "assistant", "tool_result"]);
    expect(canonical[1].message).toMatchObject({ clientMessageId: "local-id" });
    expect(session.history).toHaveLength(0);
  });

  it("does not duplicate earlier-turn messages when codexLatestUserInput falls out of the trimmed live window", () => {
    const server = {
      codexHistoryMessageIdentityKeys:
        BridgeWebSocketServer.prototype.codexHistoryMessageIdentityKeys,
    } as unknown as BridgeWebSocketServer;

    const turn1User = user("first prompt", 1);
    const turn1Reply = textAssistant("msg-turn1", "OK", true);
    const turn2User = user("long prompt", 2);
    (turn2User as Record<string, unknown>).historySeq = 3;

    // First snapshot captured turn 1 in codexOrderedHistoryEntries.
    const orderedTurn1: HistoryEntry[] = [
      { seq: 1, message: turn1User },
      { seq: 2, message: turn1Reply },
    ];

    // Turn 2 produced >100 live items so turn2User was trimmed out of historyEntries,
    // leaving only the tail (e.g. seq 110..113).
    const tailTool = tool("exec-tail");
    const tailResult = result("exec-tail");
    const tailReply = textAssistant("msg-tail", "Progress note");
    const liveTail: HistoryEntry[] = [
      { seq: 110, message: tailTool },
      { seq: 111, message: tailResult },
      { seq: 112, message: tailReply },
    ];

    const session = {
      provider: "codex",
      codexOrderedHistoryEntries: orderedTurn1,
      codexOrderedHistoryRevision: 2,
      codexLatestUserInput: turn2User,
      history: liveTail.map((e) => e.message),
      historyEntries: liveTail,
      historyRevision: 112,
    } as unknown as SessionInfo;

    const canonical: HistoryEntry[] = [
      turn1User,
      turn1Reply,
      user("long prompt", 2),
      tool("exec-early"),
      result("exec-early"),
      tool("exec-tail"),
      result("exec-tail"),
      textAssistant("msg-tail", "Progress note", true),
    ].map((message, index) => ({ seq: index + 1, message }));

    applyCodexCanonicalHistoryBaseline(server, session, [], canonical);

    const assistantTexts = canonical
      .filter((entry) => entry.message.type === "assistant")
      .flatMap((entry) =>
        entry.message.type === "assistant"
          ? entry.message.message.content
              .filter((c) => c.type === "text")
              .map((c) => c.text)
          : [],
      );
    expect(assistantTexts).toEqual(["OK", "Progress note"]);
    expect(session.history).toHaveLength(0);
  });

  it("does not re-insert assistant or tool_result entries already emitted behind canonicalCursor", () => {
    const server = {
      codexHistoryMessageIdentityKeys:
        BridgeWebSocketServer.prototype.codexHistoryMessageIdentityKeys,
    } as unknown as BridgeWebSocketServer;

    const live = [
      user("go", 1),
      tool("t2"),
      result("t2"),
      textAssistant("msg-a", "Already seen"),
      tool("t1"),
      result("t1"),
    ];
    const session = {
      provider: "codex",
      history: [...live],
      historyEntries: live.map((message, index) => ({ seq: index + 1, message })),
      historyRevision: live.length,
    } as unknown as SessionInfo;

    const canonical: HistoryEntry[] = [
      user("go", 1),
      textAssistant("msg-a", "Already seen", true),
      tool("t1"),
      result("t1"),
      tool("t2"),
      result("t2"),
    ].map((message, index) => ({ seq: index + 1, message }));

    applyCodexCanonicalHistoryBaseline(server, session, [], canonical);

    const ids = canonical.map((entry) => {
      if (entry.message.type === "assistant") return `a:${entry.message.message.id}`;
      if (entry.message.type === "tool_result") return `r:${entry.message.toolUseId}`;
      if (entry.message.type === "user_input") return `u:${entry.message.text}`;
      return entry.message.type;
    });
    expect(ids).toEqual(["u:go", "a:msg-a", "a:t1", "r:t1", "a:t2", "r:t2"]);
    expect(session.history).toHaveLength(0);
  });
});
