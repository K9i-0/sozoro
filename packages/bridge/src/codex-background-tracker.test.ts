import { describe, expect, it } from "vitest";
import { CodexBackgroundTracker } from "./codex-background-tracker.js";

const OWN = "thread-main";

function tracker(): CodexBackgroundTracker {
  return new CodexBackgroundTracker(() => OWN);
}

function terminalItem(id: string, source = "unifiedExecStartup") {
  return {
    type: "commandExecution",
    id,
    command: "npm run dev",
    cwd: "/tmp",
    processId: "pty-1",
    source,
    status: "inProgress",
  };
}

describe("CodexBackgroundTracker", () => {
  it("reports a unified exec terminal only after its turn completes", () => {
    const t = tracker();
    t.observe("turn/started", { threadId: OWN, turn: { id: "turn-1" } });
    t.observe("item/started", {
      threadId: OWN,
      turnId: "turn-1",
      item: terminalItem("cmd-1"),
    });
    expect(t.tasks()).toEqual([]);

    t.observe("turn/completed", { threadId: OWN, turn: { id: "turn-1" } });
    expect(t.tasks()).toEqual([
      { taskId: "cmd-1", taskType: "codex_terminal", description: "npm run dev" },
    ]);

    // Still background while a later turn runs.
    t.observe("turn/started", { threadId: OWN, turn: { id: "turn-2" } });
    expect(t.tasks()).toHaveLength(1);

    t.observe("item/completed", {
      threadId: OWN,
      turnId: "turn-1",
      item: { ...terminalItem("cmd-1"), status: "completed" },
    });
    expect(t.tasks()).toEqual([]);
  });

  it("ignores synchronous commands and commands without a process", () => {
    const t = tracker();
    t.observe("turn/started", { threadId: OWN, turn: { id: "turn-1" } });
    t.observe("item/started", {
      threadId: OWN,
      turnId: "turn-1",
      item: terminalItem("cmd-1", "agent"),
    });
    t.observe("item/started", {
      threadId: OWN,
      turnId: "turn-1",
      item: { ...terminalItem("cmd-2"), processId: null },
    });
    t.observe("turn/completed", { threadId: OWN, turn: { id: "turn-1" } });

    expect(t.tasks()).toEqual([]);
  });

  it("tracks child agent threads immediately during the turn and consumes their notifications", () => {
    const t = tracker();
    t.observe("turn/started", { threadId: OWN, turn: { id: "turn-1" } });
    expect(
      t.observe("thread/started", {
        thread: {
          id: "child-1",
          parentThreadId: OWN,
          agentNickname: "Scout",
          agentRole: "explorer",
        },
      }),
    ).toBe(true);
    // Child agents run asynchronously alongside the parent turn.
    expect(t.tasks()).toEqual([
      {
        taskId: "child-1",
        taskType: "codex_agent",
        description: "Scout",
        subagentType: "explorer",
      },
    ]);

    t.observe("turn/completed", { threadId: OWN, turn: { id: "turn-1" } });
    expect(t.tasks()).toEqual([
      {
        taskId: "child-1",
        taskType: "codex_agent",
        description: "Scout",
        subagentType: "explorer",
      },
    ]);

    expect(
      t.observe("turn/completed", { threadId: "child-1", turn: { id: "c-1" } }),
    ).toBe(true);
    expect(t.tasks()).toEqual([]);

    t.observe("thread/status/changed", {
      threadId: "child-1",
      status: { type: "active", activeFlags: [] },
    });
    expect(t.tasks()).toHaveLength(1);

    t.observe("thread/status/changed", {
      threadId: "child-1",
      status: { type: "idle" },
    });
    expect(t.tasks()).toEqual([]);
  });

  it("leaves unrelated threads to the caller", () => {
    const t = tracker();
    expect(
      t.observe("thread/started", {
        thread: { id: "other", parentThreadId: "someone-else" },
      }),
    ).toBe(false);
    expect(t.observe("turn/started", { threadId: "other", turn: {} })).toBe(
      false,
    );
    expect(t.tasks()).toEqual([]);
  });

  it("does nothing before its own thread is known", () => {
    const t = new CodexBackgroundTracker(() => null);
    expect(
      t.observe("thread/started", {
        thread: { id: "child-1", parentThreadId: OWN },
      }),
    ).toBe(false);
    expect(t.tasks()).toEqual([]);
  });

  it("clears everything on reset", () => {
    const t = tracker();
    t.observe("item/started", { threadId: OWN, item: terminalItem("cmd-1") });
    t.observe("thread/started", {
      thread: { id: "child-1", parentThreadId: OWN },
    });
    expect(t.tasks()).toHaveLength(2);
    t.reset();
    expect(t.tasks()).toEqual([]);
    // A forgotten child is no longer consumed.
    expect(t.observe("turn/started", { threadId: "child-1", turn: {} })).toBe(
      false,
    );
  });

  it("resets the active turn so later work is not treated as foreground", () => {
    const t = tracker();
    t.observe("turn/started", { threadId: OWN, turn: { id: "turn-1" } });
    t.reset();
    t.observe("item/started", {
      threadId: OWN,
      turnId: "turn-1",
      item: terminalItem("cmd-1"),
    });
    expect(t.tasks()).toHaveLength(1);
  });

  it("does not observe own-thread notifications before its thread is known", () => {
    let own: string | null = null;
    const t = new CodexBackgroundTracker(() => own);
    expect(t.observe("item/started", { item: terminalItem("cmd-1") })).toBe(
      false,
    );
    own = OWN;
    expect(t.tasks()).toEqual([]);
  });

  describe("thread/started", () => {
    it.each([
      ["its own thread", { thread: { id: OWN, parentThreadId: OWN } }],
      ["a thread without an id", { thread: { parentThreadId: OWN } }],
      ["an empty id", { thread: { id: "", parentThreadId: OWN } }],
      ["a non-string id", { thread: { id: 7, parentThreadId: OWN } }],
      ["a missing thread", {}],
      ["an array in place of the thread", { thread: [{ id: "x" }] }],
      ["a string in place of the thread", { thread: "child-1" }],
    ])("does not track %s as a child", (_label, params) => {
      const t = tracker();
      expect(t.observe("thread/started", params)).toBe(false);
      expect(t.tasks()).toEqual([]);
    });

    it("keeps consuming a known child that is announced again without a parent", () => {
      const t = tracker();
      t.observe("thread/started", {
        thread: { id: "child-1", parentThreadId: OWN },
      });
      expect(t.observe("thread/started", { thread: { id: "child-1" } })).toBe(
        true,
      );
    });

    it("omits the description and type when the child has no nickname or role", () => {
      const t = tracker();
      t.observe("thread/started", {
        thread: {
          id: "child-1",
          parentThreadId: OWN,
          agentNickname: "",
          agentRole: 3,
        },
      });
      expect(t.tasks()).toEqual([{ taskId: "child-1", taskType: "codex_agent" }]);
    });

    it("describes a child by its role when it has no nickname", () => {
      const t = tracker();
      t.observe("thread/started", {
        thread: { id: "child-1", parentThreadId: OWN, agentRole: "explorer" },
      });
      expect(t.tasks()).toEqual([
        {
          taskId: "child-1",
          taskType: "codex_agent",
          description: "explorer",
          subagentType: "explorer",
        },
      ]);
    });
  });

  describe("child agent notifications", () => {
    function withIdleChild(): CodexBackgroundTracker {
      const t = tracker();
      t.observe("thread/started", {
        thread: { id: "child-1", parentThreadId: OWN },
      });
      t.observe("turn/completed", { threadId: "child-1", turn: { id: "c-1" } });
      expect(t.tasks()).toEqual([]);
      return t;
    }

    it("marks the child active again when it starts a turn", () => {
      const t = withIdleChild();
      expect(
        t.observe("turn/started", { threadId: "child-1", turn: { id: "c-2" } }),
      ).toBe(true);
      expect(t.tasks()).toHaveLength(1);
    });

    it("does not let a child's turn change the parent's active turn", () => {
      const t = tracker();
      t.observe("thread/started", {
        thread: { id: "child-1", parentThreadId: OWN },
      });
      t.observe("turn/started", { threadId: "child-1", turn: { id: "c-1" } });
      t.observe("item/started", {
        threadId: OWN,
        turnId: "c-1",
        item: terminalItem("cmd-1"),
      });
      // No own turn is running, so the terminal is background.
      expect(t.tasks().map((task) => task.taskId)).toEqual(["cmd-1", "child-1"]);
    });

    it("forgets a closed child and stops consuming its notifications", () => {
      const t = tracker();
      t.observe("thread/started", {
        thread: { id: "child-1", parentThreadId: OWN },
      });
      expect(t.observe("thread/closed", { threadId: "child-1" })).toBe(true);
      expect(t.tasks()).toEqual([]);
      expect(
        t.observe("turn/started", { threadId: "child-1", turn: { id: "c-2" } }),
      ).toBe(false);
      expect(t.tasks()).toEqual([]);
    });

    it("ignores other notifications of a child", () => {
      const t = withIdleChild();
      expect(
        t.observe("item/started", {
          threadId: "child-1",
          item: terminalItem("cmd-1"),
        }),
      ).toBe(true);
      expect(t.observe("", { threadId: "child-1" })).toBe(true);
      expect(t.tasks()).toEqual([]);
    });

    it.each([
      ["a missing status", {}],
      ["a status without a type", { status: {} }],
      ["a non-string type", { status: { type: 1 } }],
      ["an array status", { status: ["active"] }],
    ])("treats %s as not active", (_label, extra) => {
      const t = tracker();
      t.observe("thread/started", {
        thread: { id: "child-1", parentThreadId: OWN },
      });
      t.observe("thread/status/changed", { threadId: "child-1", ...extra });
      expect(t.tasks()).toEqual([]);
    });

    it.each([
      ["thread.id", { thread: { id: "child-1" } }],
      ["turn.threadId", { turn: { id: "c-1", threadId: "child-1" } }],
      [
        "threadId over thread.id",
        { threadId: "child-1", thread: { id: OWN } },
      ],
      [
        "thread.id over turn.threadId",
        { thread: { id: "child-1" }, turn: { threadId: OWN } },
      ],
    ])("finds the child thread in %s", (_label, params) => {
      const t = tracker();
      t.observe("thread/started", {
        thread: { id: "child-1", parentThreadId: OWN },
      });
      expect(t.observe("turn/completed", params)).toBe(true);
      expect(t.tasks()).toEqual([]);
    });
  });

  describe("terminals", () => {
    it("treats notifications without a thread id as its own", () => {
      const t = tracker();
      expect(t.observe("item/started", { item: terminalItem("cmd-1") })).toBe(
        false,
      );
      expect(t.tasks()).toHaveLength(1);
    });

    it("accepts differently cased and separated type and source names", () => {
      const t = tracker();
      t.observe("item/started", {
        item: {
          ...terminalItem("cmd-1"),
          type: "command_execution",
          source: "unified-exec startup",
        },
      });
      expect(t.tasks()).toHaveLength(1);
      t.observe("item/completed", {
        item: { type: "Command Execution", id: "cmd-1" },
      });
      expect(t.tasks()).toEqual([]);
    });

    it.each([
      ["another item type", { ...terminalItem("cmd-1"), type: "fileChange" }],
      ["a non-string type", { ...terminalItem("cmd-1"), type: 5 }],
      ["an item without an id", { ...terminalItem(""), id: undefined }],
      ["an empty id", terminalItem("")],
      ["a non-string source", { ...terminalItem("cmd-1"), source: 1 }],
      ["an empty process id", { ...terminalItem("cmd-1"), processId: "" }],
    ])("does not track %s", (_label, item) => {
      const t = tracker();
      t.observe("item/started", { item });
      expect(t.tasks()).toEqual([]);
    });

    it.each([
      ["a missing item", {}],
      ["an array item", { item: [terminalItem("cmd-1")] }],
      ["a null item", { item: null }],
    ])("ignores %s on start and completion", (_label, params) => {
      const t = tracker();
      expect(t.observe("item/started", params)).toBe(false);
      expect(t.observe("item/completed", params)).toBe(false);
      expect(t.tasks()).toEqual([]);
    });

    it("keeps the terminal when a different item completes", () => {
      const t = tracker();
      t.observe("item/started", { item: terminalItem("cmd-1") });
      t.observe("item/completed", {
        item: { type: "fileChange", id: "cmd-1" },
      });
      t.observe("item/completed", { item: { type: "commandExecution" } });
      t.observe("item/completed", {
        item: { type: "commandExecution", id: "cmd-2" },
      });
      expect(t.tasks().map((task) => task.taskId)).toEqual(["cmd-1"]);
    });

    it("omits the description when the command is missing", () => {
      const t = tracker();
      t.observe("item/started", {
        item: { ...terminalItem("cmd-1"), command: undefined },
      });
      expect(t.tasks()).toEqual([{ taskId: "cmd-1", taskType: "codex_terminal" }]);
    });

    it("attributes a terminal to the notification's turn over the active turn", () => {
      const t = tracker();
      t.observe("turn/started", { threadId: OWN, turn: { id: "turn-2" } });
      // A late notification from an earlier turn is already background.
      t.observe("item/started", {
        turnId: "turn-1",
        item: terminalItem("cmd-1"),
      });
      // Without a turn id it belongs to the turn in progress.
      t.observe("item/started", { item: terminalItem("cmd-2") });
      expect(t.tasks().map((task) => task.taskId)).toEqual(["cmd-1"]);
    });

    it("treats work as foreground during a turn that has no id", () => {
      const t = tracker();
      t.observe("turn/started", { threadId: OWN });
      t.observe("item/started", { item: terminalItem("cmd-1") });
      t.observe("item/started", {
        turnId: "turn-9",
        item: terminalItem("cmd-2"),
      });
      expect(t.tasks().map((task) => task.taskId)).toEqual(["cmd-2"]);

      t.observe("turn/completed", { threadId: OWN });
      expect(t.tasks().map((task) => task.taskId)).toEqual(["cmd-1", "cmd-2"]);
    });

    it("truncates descriptions longer than 200 characters", () => {
      const t = tracker();
      t.observe("item/started", {
        item: { ...terminalItem("exact"), command: "x".repeat(200) },
      });
      t.observe("item/started", {
        item: { ...terminalItem("long"), command: "y".repeat(201) },
      });
      const [exact, long] = t.tasks();
      expect(exact.description).toBe("x".repeat(200));
      expect(long.description).toBe(`${"y".repeat(199)}…`);
    });

    it("promotes an in-flight terminal to background mid-turn when the model moves on", () => {
      const t = tracker();
      t.observe("turn/started", { threadId: OWN, turn: { id: "turn-1" } });
      t.observe("item/started", {
        threadId: OWN,
        turnId: "turn-1",
        item: terminalItem("cmd-bg"),
      });
      // Still potentially synchronous until another item starts.
      expect(t.tasks()).toEqual([]);

      // User input echo (e.g. steer) must not detach a synchronous command.
      t.observe("item/started", {
        threadId: OWN,
        turnId: "turn-1",
        item: { type: "userMessage", id: "u-1" },
      });
      expect(t.tasks()).toEqual([]);

      // Starting another command detaches the earlier in-flight one.
      t.observe("item/started", {
        threadId: OWN,
        turnId: "turn-1",
        item: { ...terminalItem("cmd-fg"), command: "echo hi" },
      });
      expect(t.tasks()).toEqual([
        { taskId: "cmd-bg", taskType: "codex_terminal", description: "npm run dev" },
      ]);

      // Completing the foreground command leaves the background one visible.
      t.observe("item/completed", {
        threadId: OWN,
        turnId: "turn-1",
        item: { ...terminalItem("cmd-fg"), status: "completed" },
      });
      expect(t.tasks()).toEqual([
        { taskId: "cmd-bg", taskType: "codex_terminal", description: "npm run dev" },
      ]);

      t.observe("item/completed", {
        threadId: OWN,
        turnId: "turn-1",
        item: { ...terminalItem("cmd-bg"), status: "completed" },
      });
      expect(t.tasks()).toEqual([]);
    });

    it("promotes an in-flight terminal on terminalInteraction", () => {
      const t = tracker();
      t.observe("turn/started", { threadId: OWN, turn: { id: "turn-1" } });
      t.observe("item/started", {
        threadId: OWN,
        turnId: "turn-1",
        item: terminalItem("cmd-1"),
      });
      expect(t.tasks()).toEqual([]);

      t.observe("item/commandExecution/terminalInteraction", {
        threadId: OWN,
        turnId: "turn-1",
        itemId: "cmd-1",
        processId: "pty-1",
        stdin: "",
      });
      expect(t.tasks()).toEqual([
        { taskId: "cmd-1", taskType: "codex_terminal", description: "npm run dev" },
      ]);
    });

    it("unwraps shell wrapper commands using commandActions or quotes", () => {
      const t = tracker();
      t.observe("item/started", {
        item: {
          ...terminalItem("cmd-actions"),
          command: "/bin/zsh -lc 'sleep 6 && echo done_bg'",
          commandActions: [{ type: "unknown", command: "sleep 6 && echo done_bg" }],
        },
      });
      t.observe("item/started", {
        item: {
          ...terminalItem("cmd-quoted"),
          command: "/bin/bash -lc 'npm run dev'",
        },
      });
      expect(t.tasks()).toEqual([
        {
          taskId: "cmd-actions",
          taskType: "codex_terminal",
          description: "sleep 6 && echo done_bg",
        },
        {
          taskId: "cmd-quoted",
          taskType: "codex_terminal",
          description: "npm run dev",
        },
      ]);
    });

    it("seeds existing background terminals without overwriting tracked ones", () => {
      const t = tracker();
      t.observe("item/started", {
        item: { ...terminalItem("cmd-1"), command: "live command" },
      });
      t.seedTerminals([
        { itemId: "cmd-1", command: "stale command" },
        { itemId: "cmd-2", command: "npm run watch" },
        { itemId: "", command: "ignored" },
      ]);
      expect(t.tasks()).toEqual([
        { taskId: "cmd-1", taskType: "codex_terminal", description: "live command" },
        { taskId: "cmd-2", taskType: "codex_terminal", description: "npm run watch" },
      ]);
    });
  });

  describe("multi-agent v2 (subAgentActivity)", () => {
    it("tracks child agents from subAgentActivity even without thread/started and reports live activity", () => {
      const t = tracker();
      t.observe("turn/started", { threadId: OWN, turn: { id: "turn-1" } });

      // Parent receives subAgentActivity(started); tracker does not consume parent items.
      expect(
        t.observe("item/started", {
          threadId: OWN,
          turnId: "turn-1",
          item: {
            type: "subAgentActivity",
            id: "call_1",
            kind: "started",
            agentThreadId: "child-v2",
            agentPath: "/root/sleep_sub",
          },
        }),
      ).toBe(false);
      expect(t.tasks()).toEqual([
        { taskId: "child-v2", taskType: "codex_agent", description: "sleep_sub" },
      ]);

      // Initial idle status emitted right after spawn before child turn starts does not hide it.
      expect(
        t.observe("thread/status/changed", {
          threadId: "child-v2",
          status: { type: "idle" },
        }),
      ).toBe(true);
      expect(t.tasks()).toHaveLength(1);

      expect(
        t.observe("thread/status/changed", {
          threadId: "child-v2",
          status: { type: "active", activeFlags: [] },
        }),
      ).toBe(true);
      expect(
        t.observe("turn/started", {
          threadId: "child-v2",
          turn: { id: "child-turn-1" },
        }),
      ).toBe(true);

      // Child commentary and tool activity populate summary and lastToolName.
      expect(
        t.observe("item/completed", {
          threadId: "child-v2",
          item: {
            type: "agentMessage",
            phase: "commentary",
            text: "Checking repository files.",
          },
        }),
      ).toBe(true);
      expect(t.tasks()).toEqual([
        {
          taskId: "child-v2",
          taskType: "codex_agent",
          description: "sleep_sub",
          summary: "Checking repository files.",
        },
      ]);

      expect(
        t.observe("item/started", {
          threadId: "child-v2",
          item: {
            type: "commandExecution",
            id: "exec-child",
            command: "/bin/zsh -lc 'sleep 6 && echo done_sub'",
            commandActions: [{ type: "unknown", command: "sleep 6 && echo done_sub" }],
          },
        }),
      ).toBe(true);
      expect(t.tasks()).toEqual([
        {
          taskId: "child-v2",
          taskType: "codex_agent",
          description: "sleep_sub",
          summary: "sleep 6 && echo done_sub",
          lastToolName: "Bash",
        },
      ]);

      // Parent turn ends while child is still working: child stays visible.
      t.observe("turn/completed", { threadId: OWN, turn: { id: "turn-1" } });
      expect(t.tasks()).toHaveLength(1);

      // Child finishes -> cleared.
      expect(
        t.observe("turn/completed", {
          threadId: "child-v2",
          turn: { id: "child-turn-1" },
        }),
      ).toBe(true);
      expect(t.tasks()).toEqual([]);

      // Parent receives subAgentActivity(completed) too (idempotent).
      expect(
        t.observe("item/completed", {
          threadId: OWN,
          item: {
            type: "subAgentActivity",
            id: "subagent-completed-1",
            kind: "completed",
            agentThreadId: "child-v2",
            agentPath: "/root/sleep_sub",
          },
        }),
      ).toBe(false);
      expect(t.tasks()).toEqual([]);
    });

    it("reactivates a child on subAgentActivity(interacted) and clears on interrupted", () => {
      const t = tracker();
      t.observe("item/completed", {
        threadId: OWN,
        item: {
          type: "subAgentActivity",
          id: "call_1",
          kind: "started",
          agentThreadId: "child-v2",
          agentPath: "/root/reviewer",
        },
      });
      t.observe("item/completed", {
        threadId: OWN,
        item: {
          type: "subAgentActivity",
          id: "call_2",
          kind: "interrupted",
          agentThreadId: "child-v2",
          agentPath: "/root/reviewer",
        },
      });
      expect(t.tasks()).toEqual([]);

      t.observe("item/started", {
        threadId: OWN,
        item: {
          type: "subAgentActivity",
          id: "call_3",
          kind: "interacted",
          agentThreadId: "child-v2",
          agentPath: "/root/reviewer",
        },
      });
      expect(t.tasks()).toEqual([
        { taskId: "child-v2", taskType: "codex_agent", description: "reviewer" },
      ]);
    });
  });

  describe("multi-agent v1 (collabAgentToolCall)", () => {
    it("tracks children from collabAgentToolCall receiverThreadIds and agentsStates", () => {
      const t = tracker();
      t.observe("turn/started", { threadId: OWN, turn: { id: "turn-1" } });
      expect(
        t.observe("item/completed", {
          threadId: OWN,
          turnId: "turn-1",
          item: {
            type: "collabAgentToolCall",
            id: "call_spawn",
            tool: "spawnAgent",
            status: "completed",
            receiverThreadIds: ["child-a"],
            agentsStates: {
              "child-a": { status: "running", message: null },
            },
          },
        }),
      ).toBe(false);
      expect(t.tasks()).toEqual([
        { taskId: "child-a", taskType: "codex_agent" },
      ]);

      t.observe("item/completed", {
        threadId: OWN,
        turnId: "turn-1",
        item: {
          type: "collabAgentToolCall",
          id: "call_wait",
          tool: "wait",
          status: "completed",
          receiverThreadIds: ["child-a"],
          agentsStates: {
            "child-a": { status: "completed", message: "done" },
          },
        },
      });
      expect(t.tasks()).toEqual([]);
    });
  });
});
