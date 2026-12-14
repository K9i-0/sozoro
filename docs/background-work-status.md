# Background work status

How Sozoro shows sessions whose turn has ended while background work keeps
running, and when it sends the "completed" notification.

## Claude

Claude Code ends a turn with a `result` even while background tasks (subagents,
`run_in_background` shells, monitors, workflows) are live. When a task reports
back, the CLI starts a follow-up turn by itself and emits another `result`.

Observed with Agent SDK 0.3.316 (`CLAUDE_CODE_EMIT_SESSION_STATE_EVENTS=1`, one
background subagent that runs `sleep 25` in a background shell):

```
4.0  background_tasks_changed [local_agent]
5.6  result "launched"
12.8 subagent ends, its shell keeps running → follow-up turn
16.5 result "…still waiting"
16.5 session_state_changed idle      (shell still live)
34.7 background_tasks_changed []  → [local_agent]   (subagent resumes)
36.0 session_state_changed running   → follow-up turn
37.7 result "bg complete"
37.7 session_state_changed idle
```

- Every `result` before 37.7 used to show the session as Ready and push Done.
- `session_state_changed: idle` is not enough: it fires while a subagent's
  shell is still running, and the subagent resumes later.
- The task set can empty for a moment before a task resumes or a follow-up
  turn starts.
- User input sent while only background work runs starts a turn immediately,
  so the process `status` must stay `idle`. Marking it `running` would route
  input through the interrupt-and-queue path.

### Decisions

- **Display.** The status follows the main turn only. A Claude session whose
  raw status is idle shows Ready even while background tasks run; the card
  shows their counts next to the status in the running color (blue), agents
  (`hub`) and shells/monitors (`layers`) separately. This replaced an earlier
  rule that kept the session Working while any task was live: a session with
  only a leftover shell (a dev server, a forgotten `sleep`) looked busy
  forever, and the user could not tell that the main agent had finished.
- **Completion push.** The Bridge (`BackgroundCompletionGate`) holds a
  successful Claude `result` only while background *agents* (`local_agent`,
  `remote_agent`, `local_workflow`) are live, because an agent's report starts
  a follow-up turn that would push again. Shells and monitors do not hold it,
  so a long-lived dev server no longer suppresses the push. Once the session
  stays idle without agents for 2 s, it pushes the latest held result. A later
  result with no agents replaces the held one and is pushed directly. Error
  results are pushed immediately. Stopped results discard the held one.
- **Local notification fallback.** The app's `ChatSessionCubit` applies the
  same rule to `notifySessionComplete`.
- **Chat completion chips.** In Claude chats, a successful result chip is
  hidden when a later result follows without user input in between (a
  follow-up turn Claude started itself), or when it is the latest result and
  background agents are still live. A result whose text is shown nowhere else
  stays visible. Codex chats are unchanged, because goal mode runs
  consecutive turns on purpose.
- **Stop.** The Bridge declares `perTaskStopAffordance`, so interrupting a
  turn ends only the turn and the CLI spares running background agents and
  workflows (without it the CLI kills them on interrupt). They stay in the
  background set. The client says what a Stop is for with the optional
  `interrupt.target`:
  - `"turn"` (the input bar's stop button, desktop Stop Generation):
    interrupts the running turn. Between turns it does nothing, so a Stop
    that lands just after the turn ended no longer stops the background
    tasks.
  - `"background_tasks"` (the chat screen's background bar): calls the SDK's
    `stopTask` for each task, and leaves a running turn alone.
  - Absent (older apps): between turns with background tasks, `stopTask` for
    each; otherwise the turn is interrupted.

  The Bridge advertises `interrupt_target_v1`. With it, the background bar
  shows its stop button during a turn too; without it (an older Bridge
  ignores `target` and would interrupt the turn), only between turns.

## Codex

app-server v2 has no dedicated background-task notification. A thread becomes
`Idle` when its turn completes, even while a unified-exec terminal or a child
agent thread is still running, and during a turn a yielded terminal or spawned
subagent runs alongside the main turn. A finished child does not start a parent
turn (except a parent in durable sleep), so Codex never repeats completions the
way Claude does.

`CodexBackgroundTracker` derives the live set from item, child-thread, and
resume-time RPC signals:

- `commandExecution` items with `source: unifiedExecStartup` and a `processId`
  are tracked from `item/started` until `item/completed`. They stay foreground
  while they may still be a normal synchronous command, and are promoted to
  `codex_terminal` once the model moves on to another item, sends a
  `terminalInteraction`, or completes the turn while the command is still open.
  On `thread/resume` of an idle thread, `thread/backgroundTerminals/list` seeds
  already-running terminals.
- Child agents are registered from `subAgentActivity` (`started`/`interacted`,
  multi-agent v2 — where app-server does not emit `thread/started` for the
  child), `collabAgentToolCall` (multi-agent v1), and child `thread/started`
  (`parentThreadId`). They are reported as `codex_agent` while active —
  including during the parent turn that spawned them — and cleared on
  `subAgentActivity` (`completed`/`interrupted`), `turn/completed`, idle
  `thread/status/changed` (after starting), or `thread/closed`. Child-thread
  notifications are consumed so they never drive the parent's status, while
  child tool/commentary items update `lastToolName` and `summary`.

Codex sessions follow the same display rules as Claude: main-turn status stays
Ready/Working, the card shows agent (`hub`) and terminal (`layers`) counts
separately in the running color, and the chat screen's background bar lists
active tasks. Completion pushes are not held.

## Protocol

- `background_tasks` (`{ tasks: BackgroundTaskInfo[] }`, REPLACE semantics) is
  now also sent for Codex sessions, with `taskType` `codex_terminal` or
  `codex_agent`. Clients opt in through `supportedServerMessages`, as before.
- The session list adds `backgroundAgentCount`, which counts the agents among
  `backgroundTaskCount`. Agent task types are `local_agent`, `remote_agent`,
  `local_workflow` and `codex_agent`.
- No new client message. `interrupt` gains the optional `target` field
  (`interrupt_target_v1`); older Bridges ignore it and decide from the turn
  state. Older Bridges ignore an idle `interrupt`, and older apps keep
  showing such sessions as Ready.

## Card display

- Status label: Working / Needs You / Ready, from the main turn only.
- Agents and shells/monitors/Codex work each get a small icon with a count in
  the running color, so a Ready session still shows that work is live. The
  former `Background N` pill was wide enough to overlap the status label.
