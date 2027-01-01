import { describe, expect, it, vi } from "vitest";
import {
  SESSION_MESSAGE_HEADER,
  READ_SESSION_ENTRY_MAX_LENGTH,
  READ_SESSION_MAX_LENGTH,
  SESSION_MESSAGE_MAX_LENGTH,
  SESSION_TOOL_DEFINITIONS,
  SessionMessenger,
  formatSessionMessage,
  isAsyncQuestionToolDisplayName,
  isSessionToolDisplayName,
  sessionMessageName,
  sessionToolInputSchema,
  type SessionMessengerHost,
  type SessionRef,
  type SessionReplyOutcome,
  type SessionTranscriptEntry,
  type SessionWorkerHost,
} from "./session-messaging.js";

interface FakeSession extends SessionRef {
  free: boolean;
  delivered: string[];
  reply: SessionReplyOutcome;
  transcript: SessionTranscriptEntry[];
  /** In a turn that takes steered input. */
  steerable: boolean;
  steered: string[];
  rejectSteer?: () => void;
}

function setup(options?: { maxInbox?: number }) {
  const sessions = new Map<string, FakeSession>();
  let seq = 0;
  const host: SessionMessengerHost = {
    get: (id) => sessions.get(id),
    peers: (id) => {
      const self = sessions.get(id);
      return self
        ? [...sessions.values()].filter((other) => other !== self)
        : [];
    },
    canDeliver: (id) => sessions.get(id)?.free === true,
    deliver: (id, text) => {
      const session = sessions.get(id);
      if (!session?.free) return undefined;
      session.delivered.push(text);
      // A delivered prompt starts a turn.
      session.free = false;
      session.status = "running";
      seq += 1;
      return seq;
    },
    steer: (id, text, onRejected) => {
      const session = sessions.get(id);
      if (!session?.steerable) return false;
      session.steered.push(text);
      session.rejectSteer = onRejected;
      return true;
    },
    replySince: (id) => sessions.get(id)?.reply ?? { kind: "empty" },
    recent: (id, limit) => (sessions.get(id)?.transcript ?? []).slice(-limit),
  };
  const messenger = new SessionMessenger(host, options);
  const add = (
    id: string,
    extra: Partial<FakeSession> = {},
  ): FakeSession => {
    const session: FakeSession = {
      sessionId: id,
      name: id,
      provider: "claude",
      status: "idle",
      projectRoots: ["/p"],
      free: true,
      delivered: [],
      reply: { kind: "text", text: `answer from ${id}` },
      transcript: [],
      steerable: false,
      steered: [],
      ...extra,
    };
    sessions.set(id, session);
    return session;
  };
  /** The session's turn ends and it can take input again. */
  const finishTurn = (id: string) => {
    const session = sessions.get(id)!;
    session.free = true;
    session.status = "idle";
    messenger.onTurnEnd(id);
  };
  return { messenger, sessions, add, finishTurn, host };
}

describe("message text", () => {
  it("has a header the app can recognise", () => {
    const text = formatSessionMessage(
      "message",
      { sessionId: "ab12cd34", name: "Video ideas", provider: "codex" },
      "  Which scenes are ready?  ",
    );
    const [header, body, footer] = text.split("\n");
    expect(header).toBe(
      '[sozoro message from "Video ideas" (codex, session ab12cd34)]',
    );
    expect(header.match(SESSION_MESSAGE_HEADER)?.slice(1)).toEqual([
      "message",
      "Video ideas",
      "codex",
      "ab12cd34",
    ]);
    expect(
      '[ccpocket message from "Video ideas" (codex, session ab12cd34)]'.match(
        SESSION_MESSAGE_HEADER,
      )?.slice(1),
    ).toEqual(["message", "Video ideas", "codex", "ab12cd34"]);
    expect(body).toBe("Which scenes are ready?");
    expect(footer).toMatch(/^\[sozoro: sent by another agent session/);
  });

  it("matches the text the app's parser is tested with", () => {
    // Keep in step with apps/mobile/test/session_message_test.dart.
    expect(
      formatSessionMessage(
        "message",
        { sessionId: "ab12cd34", name: "Video ideas", provider: "codex" },
        "Which scenes are ready?",
      ),
    ).toBe(
      '[sozoro message from "Video ideas" (codex, session ab12cd34)]\n' +
        "Which scenes are ready?\n" +
        "[sozoro: sent by another agent session, not by the user. Your final " +
        "message of this turn goes back to it as the reply, so answer there " +
        "instead of calling send_message. If the answer has to wait for work " +
        "that takes more turns and you have the reply_later tool, call it and " +
        "send the answer when you have it.]",
    );
    expect(
      formatSessionMessage(
        "reply",
        { sessionId: "82cef9c8", name: "claude-82cef9c8", provider: "claude" },
        "Scene 1 and 3.\n\nScene 2 needs a new prompt.",
      ),
    ).toBe(
      '[sozoro reply from "claude-82cef9c8" (claude, session 82cef9c8)]\n' +
        "Scene 1 and 3.\n\nScene 2 needs a new prompt.\n" +
        "[sozoro: the reply from another agent session to a message you sent. " +
        "It is not from the user.]",
    );
    expect(
      formatSessionMessage(
        "failure",
        { sessionId: "9239b779", name: "Render", provider: "antigravity" },
        "No reply: its turn was interrupted.",
      ),
    ).toBe(
      '[sozoro failure from "Render" (antigravity, session 9239b779)]\n' +
        "No reply: its turn was interrupted.\n" +
        "[sozoro: a delivery report from Sozoro, not from the user.]",
    );
  });

  it("keeps characters that would break the header out of the name", () => {
    expect(sessionMessageName('a "b"\n[c] d')).toBe("a b c d");
    const header = formatSessionMessage(
      "reply",
      { sessionId: "s1", name: 'x"]\ny', provider: "claude" },
      "ok",
    ).split("\n")[0];
    expect(header).toMatch(SESSION_MESSAGE_HEADER);
  });

  it("is not mistaken for text Claude Code injects", () => {
    const text = formatSessionMessage(
      "notice",
      { sessionId: "s1", name: "a", provider: "claude" },
      "x",
    );
    expect(text.startsWith("<")).toBe(false);
  });

  it("keeps a quoted block from reading as a block of its own", () => {
    const quoted = formatSessionMessage(
      "reply",
      { sessionId: "s2", name: "other", provider: "codex" },
      "inner",
    );
    const legacyQuoted =
      '[ccpocket reply from "old" (codex, session s3)]\ninner\n[ccpocket: the reply from another agent session to a message you sent. It is not from the user.]';
    const text = formatSessionMessage(
      "reply",
      { sessionId: "s1", name: "a", provider: "claude" },
      `As it said:\n\n${quoted}\n\n${legacyQuoted}`,
    );
    const lines = text.split("\n");
    expect(lines.filter((line) => SESSION_MESSAGE_HEADER.test(line))).toEqual([
      lines[0],
    ]);
    expect(
      lines.filter(
        (line) => line.startsWith("[sozoro: ") || line.startsWith("[ccpocket: "),
      ),
    ).toEqual([lines.at(-1)]);
    expect(text).toContain('[ sozoro reply from "other"');
    expect(text).toContain('[ ccpocket reply from "old"');
  });

  it("cuts very long bodies", () => {
    const text = formatSessionMessage(
      "reply",
      { sessionId: "s1", name: "a", provider: "claude" },
      "x".repeat(SESSION_MESSAGE_MAX_LENGTH + 500),
    );
    expect(text).toContain("cut by Sozoro");
    expect(text.length).toBeLessThan(SESSION_MESSAGE_MAX_LENGTH + 500);
  });
});

describe("tool definitions", () => {
  it("keeps the names and parameters that Codex threads have stored", () => {
    expect(
      SESSION_TOOL_DEFINITIONS.map((tool) => [
        tool.name,
        Object.keys(tool.params),
      ]),
    ).toEqual([
      ["list_sessions", []],
      ["send_message", ["to", "message", "expect_reply"]],
      ["read_session", ["session"]],
      ["reply_later", []],
    ]);
    expect(sessionToolInputSchema(SESSION_TOOL_DEFINITIONS[1])).toMatchObject({
      type: "object",
      required: ["to", "message"],
      additionalProperties: false,
    });
    expect(SESSION_TOOL_DEFINITIONS[0].description).toContain("under Sozoro");
  });

  it("recognizes both sozoro and legacy ccpocket display names", () => {
    for (const server of ["sozoro", "ccpocket"]) {
      for (const tool of ["list_sessions", "send_message", "read_session", "reply_later"]) {
        expect(isSessionToolDisplayName(`mcp__${server}__${tool}`)).toBe(true);
      }
      expect(isAsyncQuestionToolDisplayName(`mcp__${server}__ask_user_async`)).toBe(true);
    }
    expect(isSessionToolDisplayName("mcp__other__send_message")).toBe(false);
    expect(isAsyncQuestionToolDisplayName("mcp__other__ask_user_async")).toBe(false);
  });
});

describe("SessionMessenger", () => {
  it("describes an open prompt paused on background tasks in peer listings and reads", () => {
    const { messenger, add } = setup();
    add("a");
    add("b", {
      provider: "antigravity", status: "running", waitingForBackground: true, free: false,
      transcript: [{ role: "assistant", text: "Scheduled." }],
    });
    expect(messenger.listSessions("a").text).toContain("antigravity, waiting for background tasks");
    expect(messenger.callTool("a", "read_session", { session: "b" }).text)
      .toContain("antigravity, waiting for background tasks");
  });

  it("lists the sessions of its own project, and others once the user mentions them", () => {
    const { messenger, add } = setup();
    add("a");
    add("c", { name: "Site", projectRoots: ["/other"] });
    add("b", { name: "Render", provider: "codex", status: "running" });
    add("d", { projectRoots: ["/lib", "/p"] });
    const before = messenger.listSessions("a").text ?? "";
    expect(before).toMatch(/^2 other session\(s\)/);
    expect(before).toContain(
      '"Render" (id b; codex, working)\n  project: /p (the same as this session)',
    );
    expect(before).toContain(
      "(id d; claude, idle)\n  project: /lib, /p (the same as this session)",
    );
    expect(before).not.toContain("id c");
    // The agent is told how the others open up.
    expect(before).toContain("after the user names it with @name");
    expect(messenger.listSessions("c").text).toMatch(
      /^No other agent session is running in this project/,
    );

    messenger.onUserInput("a", "Ask @site how the deploy went");
    const after = messenger.listSessions("a").text ?? "";
    expect(after).toMatch(/^3 other session\(s\)/);
    expect(after).toContain('"Site" (id c; claude, idle)\n  project: /other\n');
    // Sessions of this project come first.
    expect(after.indexOf("id d")).toBeLessThan(after.indexOf("id c"));
    // The mentioned session can answer and write back.
    expect(messenger.listSessions("c").text).toContain("id a");
    expect(messenger.listSessions("c").text).not.toContain("id b");
    // Another session of the project was not opened by it.
    expect(messenger.listSessions("b").text).not.toContain("id c");
  });

  it("delivers to a session of another project only after a mention", () => {
    const { messenger, add, finishTurn } = setup();
    const a = add("a");
    const far = add("far", { name: "Far side", projectRoots: ["/elsewhere"] });
    const refused = messenger.send("a", "far", "hello", true);
    expect(refused.isError).toBe(true);
    expect(refused.text).toContain("after the user names it with @name");
    expect(messenger.readSession("a", "far").isError).toBe(true);
    expect(far.delivered).toHaveLength(0);

    messenger.onUserInput("a", "@Far side, please");
    expect(messenger.send("a", "Far side", "hello", true).text).toContain(
      "Delivered to",
    );
    expect(far.delivered[0]).toContain("hello");
    finishTurn("far");
    expect(a.delivered[0]).toContain("answer from far");
    expect(messenger.readSession("far", "a").isError).not.toBe(true);

    // A stopped session's openings go with it.
    messenger.onSessionGone(far);
    expect(messenger.send("far", "a", "again", true).isError).toBe(true);
  });

  it("matches a mention by the whole name, the longest first", () => {
    const { messenger, add } = setup();
    add("a");
    add("r", { name: "Render", projectRoots: ["/x"] });
    add("r2", { name: "Render 2", projectRoots: ["/y"] });
    add("i1", { name: "Ideas", projectRoots: ["/z"] });
    add("i2", { name: "Ideas", projectRoots: ["/w"] });
    const listed = () => messenger.listSessions("a").text ?? "";

    // Not a mention: no @, or a longer word.
    messenger.onUserInput("a", "Render is slow, @Renderer too, and @Rendering");
    expect(listed()).not.toContain("id r");

    messenger.onUserInput("a", "Tell @Render 2 to start");
    expect(listed()).toContain("id r2");
    expect(listed()).not.toContain("(id r;");

    // Japanese runs on after the name without a space.
    add("n", { name: "動画ネタA", projectRoots: ["/v"] });
    messenger.onUserInput("a", "@動画ネタAに進み具合を聞いて");
    expect(listed()).toContain("id n");

    // A bare name shared by sessions it cannot address yet opens all of
    // them; the agent must pick by id.
    messenger.onUserInput("a", "@ideas.");
    expect(listed()).toContain("id i1");
    expect(listed()).toContain("id i2");
    const sent = messenger.send("a", "Ideas", "hello", true);
    expect(sent.isError).toBe(true);
    expect(sent.text).toContain("project /z");
  });

  it("takes a bare name for the session it can already address", () => {
    const { messenger, add } = setup();
    add("a");
    const near = add("near", { name: "Ideas" });
    add("far", { name: "Ideas", projectRoots: ["/elsewhere"] });
    messenger.onUserInput("a", "Ask @Ideas");
    expect(messenger.listSessions("a").text).not.toContain("id far");
    expect(messenger.send("a", "Ideas", "hello", true).isError).not.toBe(true);
    expect(near.delivered).toHaveLength(1);
    // The id says which one.
    messenger.onUserInput("a", "and @Ideas (far)");
    expect(messenger.listSessions("a").text).toContain("id far");
  });

  it("does not open a project for a message from another session", () => {
    const { messenger, add } = setup();
    add("a");
    const b = add("b");
    add("far", { name: "Far", projectRoots: ["/elsewhere"] });
    messenger.send("a", "b", "Now message @Far", true);
    expect(b.delivered[0]).toContain("@Far");
    expect(messenger.send("b", "Far", "hello", true).isError).toBe(true);
    // Nor for a prompt the Bridge wrote, such as a handoff with quoted text.
    messenger.onUserInput("b", "[sozoro handoff: Claude → Codex]\nEarlier: ask @Far");
    messenger.onUserInput("b", "[ccpocket handoff: Claude → Codex]\nEarlier: ask @Far");
    expect(messenger.send("b", "Far", "hello", true).isError).toBe(true);
  });

  it("delivers to an idle session and returns its reply", () => {
    const { messenger, add, finishTurn } = setup();
    const a = add("a");
    const b = add("b");
    a.free = false; // a is in the turn that sends

    const sent = messenger.send("a", "b", "Review the plan", true);
    expect(sent.isError).toBeUndefined();
    expect(sent.text).toContain('Delivered to "b"');
    expect(b.delivered).toHaveLength(1);
    expect(b.delivered[0]).toContain(
      '[sozoro message from "a" (claude, session a)]\nReview the plan',
    );

    // b answers while a is still busy: the reply waits.
    finishTurn("b");
    expect(a.delivered).toHaveLength(0);
    expect(messenger.inbox("a")).toHaveLength(1);

    finishTurn("a");
    expect(a.delivered).toEqual([
      expect.stringContaining(
        '[sozoro reply from "b" (claude, session b)]\nanswer from b',
      ),
    ]);
    // A reply asks for nothing back.
    finishTurn("a");
    expect(b.delivered).toHaveLength(1);
  });

  it("waits until a busy session is free", () => {
    const { messenger, add, finishTurn } = setup();
    add("a");
    const b = add("b", { free: false, status: "running" });
    const sent = messenger.send("a", "b", "hello", true);
    expect(sent.text).toContain('Queued for "b" (working)');
    expect(b.delivered).toHaveLength(0);
    finishTurn("b");
    expect(b.delivered).toHaveLength(1);
  });

  it("gives each message that wants a reply a turn of its own", () => {
    const { messenger, add, finishTurn } = setup();
    const a = add("a", { free: false });
    const b = add("b", { free: false });
    const c = add("c", { free: false });
    messenger.send("a", "c", "from a", true);
    messenger.send("b", "c", "from b", true);

    c.reply = { kind: "text", text: "to a" };
    finishTurn("c");
    expect(c.delivered).toHaveLength(1);
    expect(c.delivered[0]).toContain("from a");
    expect(c.delivered[0]).not.toContain("from b");

    finishTurn("c");
    expect(c.delivered).toHaveLength(2);
    expect(c.delivered[1]).toContain("from b");

    c.reply = { kind: "text", text: "to b" };
    finishTurn("c");
    finishTurn("a");
    finishTurn("b");
    expect(a.delivered[0]).toContain("to a");
    expect(b.delivered[0]).toContain("to b");
  });

  it("reads notices and replies together", () => {
    const { messenger, add, finishTurn } = setup();
    add("a", { free: false });
    add("b", { free: false });
    const c = add("c", { free: false });
    messenger.send("a", "c", "note one", false);
    messenger.send("b", "c", "note two", false);
    finishTurn("c");
    expect(c.delivered).toHaveLength(1);
    expect(c.delivered[0]).toContain("note one");
    expect(c.delivered[0]).toContain("note two");
    expect(c.delivered[0]).toContain("No reply is expected");
    // Nothing goes back for a notice.
    finishTurn("c");
    expect(messenger.inbox("a")).toHaveLength(0);
  });

  it("has no address for every session at once", () => {
    const { messenger, add } = setup();
    add("a", { free: false });
    const b = add("b");
    const sent = messenger.send("a", "all", "GPU is ready", true);
    expect(sent.isError).toBe(true);
    expect(sent.text).toContain('No session "all"');
    expect(b.delivered).toHaveLength(0);
  });

  it("resolves a name, and reports unknown and ambiguous ones", () => {
    const { messenger, add } = setup();
    add("a", { free: false });
    const b = add("b1", { name: "Render" });
    add("b2", { name: "Ideas" });
    const b3 = add("b3", { name: "ideas" });

    expect(messenger.send("a", "@render", "x", false).isError).toBeUndefined();
    expect(b.delivered).toHaveLength(1);

    const unknown = messenger.send("a", "nobody", "x", false);
    expect(unknown.isError).toBe(true);
    expect(unknown.text).toContain('No session "nobody"');
    expect(unknown.text).toContain("id b1");

    const ambiguous = messenger.send("a", "Ideas", "x", false);
    expect(ambiguous.isError).toBe(true);
    expect(ambiguous.text).toContain("Several sessions are named");
    expect(ambiguous.text).toContain("id b2");
    expect(ambiguous.text).toContain("id b3");

    // The id in brackets, as the app writes it for same-named sessions.
    expect(messenger.send("a", "@ideas (b3)", "x", false).isError).toBeUndefined();
    expect(b3.delivered).toHaveLength(1);

    expect(messenger.send("a", "a", "x", false).isError).toBe(true);
    expect(messenger.send("a", "b1", "  ", false).isError).toBe(true);
  });

  it("keeps starting turns however many other sessions started", () => {
    const { messenger, add, finishTurn } = setup();
    add("a", { free: false });
    const b = add("b");
    for (let i = 1; i <= 60; i++) {
      expect(messenger.send("a", "b", `turn ${i}`, false).text).toContain(
        'Delivered to "b"',
      );
      expect(b.delivered).toHaveLength(i);
      finishTurn("b");
    }
    expect(messenger.inboxState("b")).toBeUndefined();
  });

  it("reports a turn that produced no reply", () => {
    const { messenger, add, finishTurn } = setup();
    const a = add("a");
    const b = add("b");
    a.free = false;
    messenger.send("a", "b", "do it", true);
    b.reply = { kind: "interrupted" };
    finishTurn("b");
    finishTurn("a");
    expect(a.delivered[0]).toContain('[sozoro failure from "b"');
    expect(a.delivered[0]).toContain("its turn was interrupted");
  });

  it("reports a turn the user stopped, whatever it had written", () => {
    const { messenger, add, finishTurn } = setup();
    const a = add("a", { free: false });
    const b = add("b");
    messenger.send("a", "b", "do it", true);
    b.reply = { kind: "text", text: "half an answ" };
    messenger.onInterrupted("b");
    finishTurn("b");
    finishTurn("a");
    expect(a.delivered[0]).toContain("its turn was interrupted");
    expect(a.delivered[0]).not.toContain("half an answ");

    // The mark belongs to that turn only.
    a.free = false;
    messenger.send("a", "b", "again", true);
    b.reply = { kind: "text", text: "whole answer" };
    finishTurn("b");
    finishTurn("a");
    expect(a.delivered[1]).toContain("whole answer");
  });

  it("tells the senders when a session stops", () => {
    const { messenger, sessions, add, finishTurn } = setup();
    const a = add("a", { free: false });
    const c = add("c", { free: false });
    const b = add("b");
    messenger.send("a", "b", "working on it?", true); // delivered, active
    messenger.send("c", "b", "and me?", true); // waiting
    sessions.delete("b");
    messenger.onSessionGone({
      sessionId: "b",
      name: "b",
      provider: "claude",
    });
    finishTurn("a");
    finishTurn("c");
    expect(a.delivered[0]).toContain("the session stopped");
    expect(c.delivered[0]).toContain("the session stopped");
    expect(b.delivered).toHaveLength(1);
  });

  it("allows follow-up messages from the same sender without blocking", () => {
    const { messenger, add, finishTurn } = setup();
    const a = add("a", { free: false });
    add("c", { free: false });
    const b = add("b");
    expect(messenger.send("a", "b", "first", true).isError).toBeUndefined();
    expect(b.delivered).toHaveLength(1);

    // While b works on the first message (not steerable here), a can still send
    // follow-ups without being blocked.
    const again = messenger.send("a", "b", "second", true);
    expect(again.isError).toBeUndefined();
    expect(again.text).toContain("Queued for");
    expect(messenger.inbox("b")).toHaveLength(1);

    expect(messenger.send("a", "b", "fyi", false).isError).toBeUndefined();
    expect(messenger.send("c", "b", "from c", true).isError).toBeUndefined();

    finishTurn("b"); // answers a's first; a's second starts next
    expect(b.delivered).toHaveLength(2);
    expect(b.delivered[1]).toContain("second");
    finishTurn("b"); // answers a's second; fyi starts next
    finishTurn("b"); // then c's message
    expect(b.delivered).toHaveLength(4);
    a.free = true;
    expect(messenger.send("a", "b", "third", true).isError).toBeUndefined();
  });

  it("shows what waits", () => {
    const { messenger, add, finishTurn } = setup();
    add("a", { free: false });
    const b = add("b", { free: false });
    expect(messenger.inboxState("b")).toBeUndefined();

    messenger.send("a", "b", "Draw the title card", true);
    expect(messenger.inboxState("b")).toMatchObject({
      heldByLimit: false,
      items: [
        {
          kind: "message",
          from: { sessionId: "a", name: "a", provider: "claude" },
          preview: "Draw the title card",
        },
      ],
    });

    finishTurn("b");
    expect(b.delivered).toHaveLength(1);
    expect(messenger.inboxState("b")).toBeUndefined();
  });

  it("refuses more messages than the inbox holds", () => {
    const { messenger, add } = setup({ maxInbox: 1 });
    add("a", { free: false });
    add("b", { free: false });
    expect(messenger.send("a", "b", "one", false).isError).toBeUndefined();
    const full = messenger.send("a", "b", "two", false);
    expect(full.isError).toBe(true);
    expect(full.text).toContain("Not sent");
  });

  it("lets the user discard waiting messages", () => {
    const { messenger, add, finishTurn } = setup();
    const a = add("a", { free: false });
    add("b", { free: false });
    messenger.send("a", "b", "please", true);
    expect(messenger.discard("b")).toBe(1);
    expect(messenger.inbox("b")).toHaveLength(0);
    finishTurn("a");
    expect(a.delivered[0]).toContain("discarded your message");
  });

  it("reads the latest messages of a peer without starting a turn there", () => {
    const { messenger, add } = setup();
    add("a");
    const b = add("b", {
      name: "Render",
      provider: "codex",
      status: "running",
      free: false,
      transcript: [
        { role: "user", text: "Render scene 3" },
        {
          role: "session",
          text: formatSessionMessage(
            "message",
            { sessionId: "c", name: "Ideas", provider: "claude" },
            "Is scene 3 ready?",
          ),
        },
        { role: "assistant", text: "Scene 3 is at frame 120 of 400." },
      ],
    });
    const read = messenger.callTool("a", "read_session", { session: "@Render" });
    expect(read.isError).toBeUndefined();
    expect(read.text).toContain(
      'The latest 3 message(s) of "Render" (id b; codex, working), oldest first.',
    );
    expect(read.text).toContain("[its user]\nRender scene 3");
    // Who wrote it stays; the instruction to its receiver does not.
    expect(read.text).toContain(
      '[another session]\n[sozoro message from "Ideas" (claude, session c)]\nIs scene 3 ready?\n\n',
    );
    expect(read.text).not.toContain("goes back to it as the reply");
    expect(read.text).toMatch(/\[the agent\]\nScene 3 is at frame 120 of 400\.$/);
    expect(b.delivered).toHaveLength(0);
    expect(messenger.inbox("b")).toHaveLength(0);
  });

  it("cuts what it reads to the newest messages that fit", () => {
    const { messenger, add } = setup();
    add("a");
    add("b", {
      transcript: [
        { role: "assistant", text: "oldest" },
        ...Array.from({ length: 6 }, (_, i) => ({
          role: "assistant" as const,
          text: `${i}`.repeat(READ_SESSION_ENTRY_MAX_LENGTH + 50),
        })),
        { role: "assistant", text: "newest" },
      ],
    });
    const text = messenger.readSession("a", "b").text;
    expect(text.length).toBeLessThan(READ_SESSION_MAX_LENGTH + 400);
    // A long message keeps its end.
    expect(text).toContain(`… (cut)\n${"5".repeat(40)}`);
    expect(text).toMatch(/newest$/);
    expect(text).not.toContain("oldest\n");
  });

  it("reads the sessions it can address", () => {
    const { messenger, add } = setup();
    add("a");
    add("b");
    add("far", {
      projectRoots: ["/elsewhere"],
      transcript: [{ role: "user", text: "from another project" }],
    });
    const closed = messenger.readSession("a", "far");
    expect(closed.isError).toBe(true);
    expect(closed.text).not.toContain("from another project");
    messenger.onUserInput("a", "see @far");
    expect(messenger.readSession("a", "far").text).toContain(
      "from another project",
    );
    const unknown = messenger.readSession("a", "nobody");
    expect(unknown.isError).toBe(true);
    expect(unknown.text).toContain('No session "nobody"');
    expect(messenger.readSession("a", "").text).toContain('as "session"');
    expect(messenger.readSession("a", "b").text).toContain("has no messages yet");
    expect(messenger.readSession("gone", "b").isError).toBe(true);
  });

  it("postpones a reply until the session sends it", () => {
    const { messenger, add, finishTurn } = setup();
    const a = add("a", { name: "Planner" });
    const b = add("b", { name: "Render" });
    messenger.send("a", "b", "Tell me when the render is done", true);
    expect(b.delivered).toHaveLength(1);

    const later = messenger.callTool("b", "reply_later", {});
    expect(later.isError).toBeUndefined();
    expect(later.text).toContain('Your reply to "Planner" is postponed');
    expect(later.text).toContain('"a" as "to"');
    // Asked again, it is told where it stands instead of an error.
    expect(messenger.replyLater("b").text).toContain("already postponed");

    // The turn's final text is not sent back, and no turn starts for it.
    finishTurn("b");
    expect(a.delivered).toHaveLength(0);
    expect(messenger.inbox("a")).toHaveLength(0);
    expect(messenger.listSessions("a").text).toContain(
      "postponed its reply to you",
    );
    expect(messenger.listSessions("b").text).toContain(
      "waits for the reply you postponed",
    );

    expect(messenger.hasPendingExchange("a")).toBe(true);
    expect(messenger.hasPendingExchange("b")).toBe(true);
    // Its next message to the sender is the reply, whatever it asks for.
    const sent = messenger.send("b", "a", "Rendered to out/scene.mp4", true);
    expect(sent.text).toBe(
      'Delivered to "Planner" as the reply you postponed; it is reading it now.',
    );
    expect(a.delivered[0]).toMatch(/^\[sozoro reply from "Render" /);
    expect(a.delivered[0]).toContain("Rendered to out/scene.mp4");
    expect(messenger.listSessions("a").text).not.toContain("postponed");

    // The debt is paid: the next one is an ordinary message again.
    finishTurn("a");
    finishTurn("b");
    messenger.send("b", "a", "And a question", true);
    expect(a.delivered[1]).toMatch(/^\[sozoro message from /);
  });

  it("lets the sender write again while a reply is postponed", () => {
    const { messenger, add, finishTurn } = setup();
    const a = add("a");
    const b = add("b");
    messenger.send("a", "b", "first", true);
    messenger.replyLater("b");
    finishTurn("b");
    expect(messenger.send("a", "b", "second", true).isError).toBeUndefined();
    expect(b.delivered).toHaveLength(2);
    messenger.replyLater("b");
    finishTurn("b");
    // One reply answers both.
    messenger.send("b", "a", "both done", false);
    expect(a.delivered).toHaveLength(1);
    expect(a.delivered[0]).toMatch(/^\[sozoro reply from /);
    expect(messenger.listSessions("a").text).not.toContain("postponed");
  });

  it("refuses to postpone when the turn owes no reply", () => {
    const { messenger, add } = setup();
    add("a");
    const b = add("b");
    expect(messenger.replyLater("b").isError).toBe(true);
    messenger.send("a", "b", "fyi", false);
    expect(b.delivered).toHaveLength(1);
    expect(messenger.replyLater("b").isError).toBe(true);
    expect(messenger.replyLater("gone").isError).toBe(true);
  });

  it("tells the sender when a session stops with a postponed reply", () => {
    const { messenger, sessions, add, finishTurn } = setup();
    const a = add("a");
    const b = add("b");
    messenger.send("a", "b", "please", true);
    messenger.replyLater("b");
    finishTurn("b");
    sessions.delete("b");
    messenger.onSessionGone({ sessionId: "b", name: "b", provider: b.provider });
    expect(a.delivered).toHaveLength(1);
    expect(a.delivered[0]).toMatch(/^\[sozoro failure from /);
    expect(a.delivered[0]).toContain("stopped before it answered");
  });

  it("reports a stopped session once to a sender with several open messages", () => {
    const { messenger, sessions, add, finishTurn } = setup();
    const a = add("a");
    const b = add("b");
    messenger.send("a", "b", "first", true);
    messenger.replyLater("b");
    finishTurn("b");
    messenger.send("a", "b", "second", true);
    sessions.delete("b");
    messenger.onSessionGone({ sessionId: "b", name: "b", provider: b.provider });
    expect(a.delivered).toHaveLength(1);
    expect(a.delivered[0].match(/sozoro failure from/g)).toHaveLength(1);
  });

  it("drops a postponed reply when its sender stops", () => {
    const { messenger, sessions, add, finishTurn } = setup();
    const a = add("a");
    add("b");
    add("c");
    messenger.send("a", "b", "please", true);
    messenger.replyLater("b");
    finishTurn("b");
    sessions.delete("a");
    messenger.onSessionGone({ sessionId: "a", name: "a", provider: a.provider });
    expect(messenger.listSessions("b").text).not.toContain("postponed");
    expect(messenger.replyLater("b").isError).toBe(true);
  });

  it("puts a notice into the running turn of a busy session", () => {
    const { messenger, add } = setup();
    add("a", { name: "Planner" });
    const b = add("b", { name: "Render", free: false, status: "running", steerable: true });
    const sent = messenger.send("a", "b", "Scene 2 changed", false);
    expect(sent.text).toBe(
      'Delivered to "Render", which is working: it reads it without waiting for its turn to end.',
    );
    expect(b.steered).toHaveLength(1);
    expect(b.steered[0]).toMatch(/^\[sozoro notice from "Planner" /);
    expect(b.steered[0]).toContain("No reply is expected");
    expect(messenger.inbox("b")).toHaveLength(0);
    expect(b.delivered).toHaveLength(0);
  });

  it("steers a message into the running turn without automatic reply", () => {
    const { messenger, sessions, add, finishTurn } = setup();
    const a = add("a", { name: "Planner" });
    const b = add("b", {
      name: "Render",
      free: false,
      status: "running",
      steerable: true,
    });
    const sent = messenger.send("a", "b", "a question", true);
    expect(sent.isError).toBeUndefined();
    expect(sent.text).toContain('Delivered to "Render", which is working');
    expect(sent.text).toContain("will not be returned automatically");
    expect(sent.text).not.toContain("Each reply arrives here");
    expect(b.steered).toHaveLength(1);
    expect(b.steered[0]).toMatch(/^\[sozoro message from "Planner" /);
    expect(b.steered[0]).toContain("into your running turn");
    expect(b.steered[0]).toContain('call send_message with "a" as "to"');
    expect(messenger.inbox("b")).toHaveLength(0);
    // Not listed as an explicit reply_later postponement.
    expect(messenger.listSessions("a").text).not.toContain("postponed");

    // When the turn finishes, nothing is auto-returned.
    finishTurn("b");
    expect(a.delivered).toHaveLength(0);

    // If b later replies with send_message, it arrives as a reply (no loop).
    const replyRes = messenger.send("b", "a", "here is the answer", true);
    expect(replyRes.isError).toBeUndefined();
    expect(a.delivered).toHaveLength(1);
    expect(a.delivered[0]).toMatch(/^\[sozoro reply from "Render" /);

    // If b instead stops without replying to a steered message, no failure is sent.
    a.free = true;
    b.free = false;
    b.status = "running";
    b.steerable = true;
    messenger.send("a", "b", "another steered ask", true);
    sessions.delete("b");
    messenger.onSessionGone({ sessionId: "b", name: "Render", provider: b.provider });
    expect(a.delivered).toHaveLength(1);
  });

  it("steers replies and failures into a running turn", () => {
    const { messenger, add, finishTurn } = setup();
    const a = add("a", { free: false, status: "running", steerable: true });
    const b = add("b");
    messenger.send("a", "b", "check it", true);
    expect(b.delivered).toHaveLength(1);
    // b finishes while a is still working: the reply is steered into a's turn.
    finishTurn("b");
    expect(a.steered).toHaveLength(1);
    expect(a.steered[0]).toMatch(/^\[sozoro reply from "b" /);
    expect(a.steered[0]).toContain("answer from b");
    expect(messenger.inbox("a")).toHaveLength(0);
  });

  it("queues a notice the session cannot take into its turn", () => {
    const { messenger, add } = setup();
    add("a");
    const b = add("b", { free: false, status: "waiting_approval" });
    expect(messenger.send("a", "b", "fyi", false).text).toContain("Queued for");
    expect(b.steered).toHaveLength(0);
    expect(messenger.inbox("b")).toHaveLength(1);
  });

  it("steers waiting messages together in order when the session becomes steerable", () => {
    const { messenger, add } = setup();
    add("a");
    const b = add("b", { free: false, status: "waiting_approval" });
    messenger.send("a", "b", "first", false);
    expect(messenger.inbox("b")).toHaveLength(1);
    // The session works again; a new message steers both in order.
    b.status = "running";
    b.steerable = true;
    expect(messenger.send("a", "b", "second", false).text).toContain(
      "which is working",
    );
    expect(b.steered).toHaveLength(1);
    expect(b.steered[0].indexOf("first")).toBeLessThan(
      b.steered[0].indexOf("second"),
    );
    expect(messenger.inbox("b")).toHaveLength(0);
  });

  it("keeps steering however many messages other sessions sent", () => {
    const { messenger, add } = setup();
    add("a");
    const b = add("b", { free: false, status: "running", steerable: true });
    for (let i = 1; i <= 60; i++) {
      expect(messenger.send("a", "b", `note ${i}`, false).text).toContain(
        "which is working",
      );
      expect(b.steered).toHaveLength(i);
    }
    expect(messenger.inboxState("b")).toBeUndefined();
  });

  it("lets the user steer or deliver waiting messages immediately", async () => {
    const { messenger, add } = setup();
    add("a", { name: "Planner" });
    const b = add("b", { free: false, status: "waiting_approval" });
    messenger.send("a", "b", "two", true);
    messenger.send("a", "b", "three", false);
    expect(messenger.inbox("b")).toHaveLength(2);
    // It takes input again, before the Bridge pokes the mailbox.
    b.status = "running";
    b.steerable = true;

    // Steer a single waiting item by id.
    const firstId = messenger.inbox("b")[0].id;
    const single = await messenger.deliverNow("b", firstId);
    expect(single).toEqual({ ok: true });
    expect(b.steered).toHaveLength(1);
    expect(b.steered[0]).toContain("two");
    expect(b.steered[0]).toContain("into your running turn");
    expect(messenger.inbox("b")).toHaveLength(1);

    // Steer the remaining item with no itemId.
    const all = await messenger.deliverNow("b");
    expect(all).toEqual({ ok: true });
    expect(b.steered).toHaveLength(2);
    expect(b.steered[1]).toContain("three");
    expect(messenger.inbox("b")).toHaveLength(0);

    // When idle, deliverNow starts a turn.
    b.status = "compacting";
    b.steerable = false;
    messenger.send("a", "b", "waits", true);
    expect(messenger.inbox("b")).toHaveLength(1);
    b.free = true;
    b.status = "idle";
    const idleResult = await messenger.deliverNow("b");
    expect(idleResult).toEqual({ ok: true });
    expect(b.delivered).toHaveLength(1);
    expect(b.delivered[0]).toContain("waits");
    expect(messenger.inbox("b")).toHaveLength(0);

    // Missing item returns an error.
    expect(await messenger.deliverNow("b", "missing")).toEqual({
      ok: false,
      error: "Waiting message not found.",
    });
  });

  it("restores waiting messages if user-initiated steer fails", async () => {
    const { messenger, add } = setup();
    add("a");
    add("b", { free: false, status: "waiting_approval", steerable: false });
    messenger.send("a", "b", "wait", true);
    expect(messenger.inbox("b")).toHaveLength(1);

    const failed = await messenger.deliverNow("b");
    expect(failed.ok).toBe(false);
    expect(messenger.inbox("b")).toHaveLength(1);
  });

  it("tells the sender when the session stops during a failed user steer", async () => {
    const { messenger, sessions, add, host } = setup();
    const a = add("a");
    const b = add("b", { free: false, status: "waiting_approval" });
    messenger.send("a", "b", "question", true);
    expect(messenger.inbox("b")).toHaveLength(1);

    let finish!: (result: { ok: false; error: string }) => void;
    host.steerNow = () => new Promise((resolve) => (finish = resolve));
    const pending = messenger.deliverNow("b");
    // The message is out of the inbox while the agent decides, so the stop
    // finds nothing to report.
    sessions.delete("b");
    messenger.onSessionGone(b);
    expect(a.delivered).toHaveLength(0);

    finish({ ok: false, error: "turn ended" });
    expect((await pending).ok).toBe(false);
    expect(a.delivered).toHaveLength(1);
    expect(a.delivered[0]).toContain("[sozoro failure from");
    expect(a.delivered[0]).toContain("the session stopped");
  });

  it("starts a turn when the session became free during a failed user steer", async () => {
    const { messenger, add, finishTurn, host } = setup();
    add("a");
    const b = add("b", { free: false, status: "waiting_approval" });
    messenger.send("a", "b", "first", false);
    let finish!: (result: { ok: false; error: string }) => void;
    host.steerNow = () => new Promise((resolve) => (finish = resolve));
    const pending = messenger.deliverNow("b");
    // Meanwhile the session is free again and takes other messages.
    b.free = true;
    b.status = "idle";
    messenger.send("a", "b", "second", false);
    b.steerable = true;
    messenger.send("a", "b", "third", false);
    b.steerable = false;
    finishTurn("b");

    finish({ ok: false, error: "waiting for approval" });
    expect(await pending).toEqual({ ok: true });
    expect(b.delivered).toHaveLength(2);
    expect(b.delivered[1]).toContain("first");
    expect(messenger.inboxState("b")).toBeUndefined();
  });

  it("delivers a refused steer as a turn of its own", () => {
    const { messenger, add, finishTurn } = setup();
    add("a");
    const b = add("b", { free: false, status: "running", steerable: true });
    messenger.send("a", "b", "late", false);
    expect(b.steered).toHaveLength(1);
    // The agent's turn had just ended: it refuses, and the notice waits.
    b.steerable = false;
    b.rejectSteer!();
    expect(messenger.inbox("b")).toHaveLength(1);
    finishTurn("b");
    expect(b.delivered).toHaveLength(1);
    expect(b.delivered[0]).toContain("late");
  });

  it("answers tool calls by name", () => {
    const { messenger, add } = setup();
    add("a");
    const b = add("b");
    const tools = messenger.toolsFor("a");
    expect(tools.definitions).toBe(SESSION_TOOL_DEFINITIONS);
    expect(messenger.callTool("a", "list_sessions", {}).text).toContain("id b");
    messenger.callTool("a", "send_message", { to: "b", message: "hi" });
    expect(b.delivered[0]).toContain("goes back to it as the reply");
    expect(messenger.callTool("a", "nope", {}).isError).toBe(true);
    expect(messenger.callTool("gone", "list_sessions", {}).isError).toBe(true);
  });
});

describe("workers of a session", () => {
  function workerSetup(closesCompleted = true) {
    const env = setup();
    const parent = env.add("parent", { free: false, status: "running", steerable: true });
    const worker = env.add("worker", { provider: "codex", projectRoots: ["/other"] });
    const host = {
      isWorker: (id: string) => id === "worker",
      parentOnly: () => false,
      owns: (id: string, workerId: string) => id === "parent" && workerId === "worker",
      closesCompleted,
      start: vi.fn(async () => ({ text: "started" })),
      stop: vi.fn(() => ({ text: "stopped" })),
      completed: vi.fn(),
      projects: () => "Projects: x",
    } satisfies SessionWorkerHost;
    env.messenger.setWorkerHost(host);
    return { ...env, parent, worker, host };
  }
  const names = (tools: { definitions: readonly { name: string }[] }) =>
    tools.definitions.map(({ name }) => name);
  const base = SESSION_TOOL_DEFINITIONS.map(({ name }) => name);

  it("gives the control tools to ordinary sessions and the completion tool to workers", () => {
    const { messenger } = workerSetup();
    expect(names(messenger.toolsFor("parent"))).toEqual([
      ...base,
      "start_worker",
      "stop_worker",
      "get_worker_context", "update_worker_policy",
    ]);
    expect(names(messenger.toolsFor("worker", { worker: true }))).toEqual([...base, "mark_worker_complete"]);
    expect(names(messenger.toolsFor("worker", { worker: true, replyOnly: true }))).toEqual([
      "send_message", "reply_later", "mark_worker_complete",
    ]);
    // Without a host nothing changes.
    expect(names(setup().messenger.toolsFor("a"))).toEqual(base);
    for (const name of ["start_worker", "stop_worker", "get_worker_context", "mark_worker_complete"]) {
      expect(isSessionToolDisplayName(`mcp__sozoro__${name}`)).toBe(true);
    }
  });

  it("refuses nested workers when the tool is called anyway", async () => {
    const { messenger, host } = workerSetup();
    const refused = { text: "Workers cannot start nested workers.", isError: true };
    // As a Codex thread with the tools of an ordinary session would do.
    const tools = messenger.toolsFor("worker");
    expect(await tools.call("start_worker", {})).toEqual(refused);
    expect(await tools.call("stop_worker", { session: "x" })).toEqual(refused);
    expect(host.start).not.toHaveBeenCalled();
    expect(host.stop).not.toHaveBeenCalled();
    expect(await messenger.toolsFor("parent").call("start_worker", { a: 1 })).toEqual({ text: "started" });
    expect(host.start).toHaveBeenCalledWith("parent", { a: 1 });
  });

  it("keeps peer provenance after reply_later and settlement until turn end", async () => {
    const { messenger, host, parent, worker, finishTurn } = workerSetup();
    const update = vi.fn(async () => ({text: "proposed"}));
    messenger.setWorkerHost({...host, updateWorkerPolicy: update});
    const propose = () => messenger.toolsFor("parent").call("update_worker_policy", {scope: "global"});
    parent.free = true;
    parent.status = "idle";
    messenger.onUserInput("parent", `@${worker.name}`);
    messenger.send("worker", "parent", "question", true);
    expect(messenger.replyLater("parent").isError).toBeFalsy();
    expect((await propose()).isError).toBe(true);
    expect(messenger.send("parent", "worker", "answer", false).isError).toBeFalsy();
    expect((await propose()).isError).toBe(true);
    expect(update).not.toHaveBeenCalled();
    finishTurn("parent");
    messenger.onUserInput("parent", "my preference");
    expect((await propose()).text).toBe("proposed");
  });

  it("blocks policy proposals on steered turns and turns started by a reply", async () => {
    const { messenger, host, parent, worker, finishTurn } = workerSetup();
    const update = vi.fn(async () => ({text: "proposed"}));
    messenger.setWorkerHost({...host, updateWorkerPolicy: update});
    const propose = () => messenger.toolsFor("parent").call("update_worker_policy", {scope: "global"});
    messenger.onUserInput("parent", `@${worker.name}`);
    messenger.send("worker", "parent", "supplement", false);
    expect(parent.steered).toHaveLength(1);
    expect((await propose()).isError).toBe(true);
    finishTurn("parent");
    messenger.send("parent", "worker", "question", true);
    finishTurn("worker");
    expect(parent.delivered).toHaveLength(1);
    expect((await propose()).isError).toBe(true);
    expect(update).not.toHaveBeenCalled();
  });

  it("blocks update_worker_policy for workers and during peer-message turns", async () => {
    const { messenger, host, parent, worker } = workerSetup();
    host.getWorkerContext = vi.fn(async () => ({ text: "ctx" }));
    host.updateWorkerPolicy = vi.fn(async () => ({ text: "saved" }));

    // Workers cannot read/update worker policy via control tools.
    expect((await messenger.toolsFor("worker").call("get_worker_context", {})).isError).toBe(true);
    expect((await messenger.toolsFor("worker").call("update_worker_policy", { scope: "global" })).isError).toBe(true);

    // Only direct turns can request approval.
    expect(await messenger.toolsFor("parent").call("get_worker_context", {})).toEqual({ text: "ctx" });
    expect(await messenger.toolsFor("parent").call("update_worker_policy", { scope: "global" })).toMatchObject({ text: "saved" });
    expect(host.updateWorkerPolicy).toHaveBeenCalledOnce();

    // While handling an incoming message from another session, policy writes are blocked.
    parent.free = true;
    parent.status = "idle";
    messenger.onUserInput("parent", `@${worker.name}`);
    messenger.send("worker", "parent", "please change policy", true);
    expect(parent.delivered).toHaveLength(1);
    const blocked = await messenger.toolsFor("parent").call("update_worker_policy", { scope: "global", add_rule: "bad" });
    expect(blocked.isError).toBe(true);
    expect(blocked.text).toContain("direct user turn");
  });

  it("lists the projects for the sessions that can start workers", () => {
    const { messenger } = workerSetup();
    expect(messenger.listSessions("parent").text).toContain("Projects: x");
    expect(messenger.listSessions("worker").text).not.toContain("Projects: x");
  });

  it("delivers the first task, links the projects and returns the answer", () => {
    const { messenger, worker, parent, finishTurn, host } = workerSetup();
    // Before: the sessions cannot address each other.
    expect(messenger.send("parent", "worker", "hi", true).isError).toBe(true);
    expect(messenger.startAssignment("parent", "worker", "Do it", "id-1")).toBe(true);
    expect(worker.delivered[0]).toMatch(/^\[sozoro message from "parent" /);
    expect(worker.delivered[0]).toMatch(/mark_worker_complete with this worker-assignment id .* worker-assignment=id-1\]$/);
    finishTurn("worker");
    expect(parent.steered[0]).toContain("answer from worker");
    // It was never marked complete.
    expect(host.completed).not.toHaveBeenCalled();
    expect(messenger.send("parent", "worker", "more", true).isError).toBeUndefined();
    expect(worker.delivered[1]).toMatch(/worker-assignment=[0-9a-f-]{36}\]$/);
  });

  it("fails the first task instead of leaving it in the inbox", () => {
    const { messenger, worker } = workerSetup();
    worker.free = false;
    expect(messenger.startAssignment("parent", "worker", "Do it", "id-1")).toBe(false);
    expect(messenger.inbox("worker")).toEqual([]);
    expect(messenger.send("parent", "worker", "hi", true).isError).toBe(true);
  });

  it("reports a completed assignment only after its regular answer", () => {
    const { messenger, worker, finishTurn, host } = workerSetup();
    const mark = (operationId: string) =>
      messenger.callTool("worker", "mark_worker_complete", { operationId });
    expect(mark("id-1").isError).toBe(true);
    messenger.startAssignment("parent", "worker", "Do it", "id-1");
    expect(mark("other").isError).toBe(true);
    expect(mark("id-1").isError).toBeUndefined();
    finishTurn("worker");
    expect(host.completed).toHaveBeenCalledExactlyOnceWith("worker", 1, "id-1");

    // An interrupted, a failed and a postponed turn leave it open.
    const next = () => {
      messenger.send("parent", "worker", "more", true);
      return worker.delivered.at(-1)!.match(/worker-assignment=([^\]]+)\]$/)![1];
    };
    mark(next());
    messenger.onInterrupted("worker");
    finishTurn("worker");
    mark(next());
    worker.reply = { kind: "error" };
    finishTurn("worker");
    mark(next());
    messenger.replyLater("worker");
    finishTurn("worker");
    expect(host.completed).toHaveBeenCalledTimes(1);
  });

  it("does not ask for the completion mark when workers stay open", () => {
    const { messenger, worker } = workerSetup(false);
    messenger.startAssignment("parent", "worker", "Do it", "id-1");
    expect(worker.delivered[0]).not.toContain("mark_worker_complete");
    expect(worker.delivered[0]).toMatch(/ worker-assignment=id-1\]$/);
  });
});
