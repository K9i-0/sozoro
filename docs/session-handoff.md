# Session handoff

## Goal

Stop a session and continue its task in a session of another agent: Claude
Code, Codex and Antigravity, in every direction. Typical uses are switching
when another agent suits the task better, and letting another agent do the
finishing work.

The chat's overflow menu has one entry, "Hand off to another AI tool". Its
dialog asks for the agent, the way to hand over, and an optional instruction:

- **Write a handoff note** (default): the source writes a note and is stopped.
  It stays in the recent sessions and can be resumed later.
- **Hand off the conversation as is** (`keepSource`): no note, and the source
  stays open. Chosen at first while the source is at its usage limit. See
  [Keeping the source](#keeping-the-source).

## Why a prompt and not native history

Every agent can be read: `sessionTranscriptMessages` returns the
conversation of any running session as `SessionHistoryMessage[]`, for GitHub
Copilot from what it reports over ACP
([details](copilot-acp-integration.md#transcript)). Writing is what differs.

| Target | Way to give it earlier history | Used |
| --- | --- | --- |
| Antigravity | none; `agy` only has `session/new` and `session/prompt` | first prompt |
| Codex | `thread/inject_items` appends raw Responses items | first prompt |
| Claude | a fabricated JSONL transcript to resume | first prompt |

Antigravity only accepts a prompt, so a prompt is the one mechanism that
covers all pairs. `thread/inject_items` could later make Codex targets more
natural; a fabricated Claude transcript is fragile and was not tried. Thinking
blocks and encrypted Codex compaction summaries cannot be moved in any case.

## Flow

`handoff_session { sessionId, targetProvider, instruction?, keepSource? }`, handled in
`packages/bridge/src/websocket/handlers/session-handoff.ts`:

1. A running turn is interrupted and the Bridge waits for the session to go
   idle. The note has to be a turn of its own, and Antigravity would steer
   the running turn with the request instead.
2. The conversation is read while the source is alive (Codex history comes
   from its app-server). Reading before the next step keeps the note request
   and its reply out of what the target is given.
3. The source agent is asked for a handoff note in one last turn, through the
   normal input path, so it shows in the chat like any other turn. The Bridge
   waits up to three minutes.
4. The conversation is saved as Markdown under `~/.ccpocket/handoffs/`
   (tool calls and results included, long items shortened, files older than
   30 days removed).
5. The target is started through `handleStart` in the same project, worktree
   and workspace, with the handoff prompt as its `initialPrompt`. An ACP agent
   gets the prompt after step 6 instead, so that it has not begun when the
   handoff is called off.
6. The source is stopped, after the target was created and, for an ACP agent,
   is ready. When the target cannot be started, because its CLI is signed out
   for example, the source keeps running. When the source was sent a message
   meanwhile, which the target does not know, the user presses Stop in a
   starting Copilot target, or the target is not ready after two minutes, the
   target is stopped and the source goes on.

Extra folders go along, whether they belong to the project or only to the
session. A Bridge without `copilot_folders_v1` starts GitHub Copilot in one
folder, so the app does not offer it there for a session that uses several.

The note step is skipped, and the target starts from the Bridge-built context
alone, when the source cannot write it: the usage limit is reached, the
process is gone, the turn fails, the reply is empty
or the three minutes pass. When the user interrupts the note turn, the handoff
is cancelled and the source keeps running.

A second `handoff_session` for the same session is rejected while one is
under way. Failures are reported as `error` with `errorCode: "handoff_failed"`.

A message queued in the source is never lost: it is held for the time of the
handoff and becomes part of the handoff prompt. Its images and media are saved
next to the transcript, because the first prompt of a target is text only, and
so is a text of more than 12,000 characters. When the user edits or withdraws
the message before the target has it, the handoff is called off.

### Keeping the source

With `keepSource` step 3 is skipped and step 6 does not stop the source. The
handoff then needs no turn of the source, so it works at the usage limit and
is quick otherwise.

The prompt stays the way the context is moved. The
[session tools](session-messaging.md) only add to it: the prompt names the id
of the source, and the target can look at it with `read_session`, which starts
no turn. `read_session` alone would not do: it returns 12 messages and 8,000
characters at most, without tool calls, and is missing when session messaging
is off. At the usage limit the prompt also says not to message the source,
because it could not answer.

Two agents must not edit the same files, so what would start the source again
by itself is taken away once the target runs:

- a running turn is interrupted before the handoff, which fails when the turn
  does not stop
- the queued message moves to the target; when the target cannot be started,
  it stays in the source
- the automatic recovery of Codex, which continues a turn after the limit
  resets, is called off

Background tasks and wake-ups of a Claude source are left alone. The user can
go on in the source at any time.

### Usage limit in the app

A listed session has `usageLimit: { resetAt? }` while its limit is reached.
The Bridge checks a limit again only when input waits for it or its reset time
is unknown, so the app treats
a `resetAt` that has passed as the end. Above the composer, `UsageLimitPanel`
shows the limit with a button that opens the handoff dialog.

## The handoff prompt

Built by `buildHandoffPrompt` in `packages/bridge/src/session-handoff.ts`:

- the marker line `[sozoro handoff: <source> → <target>]` (parsers also accept legacy `[ccpocket handoff…]` from older transcripts)
- what to do now: the user's `instruction`, or "continue the task"
- a reminder to check the working tree (`git status`, `git diff`), because an
  interrupted source can leave half-finished edits the note does not mention
- the message that was queued in the source, with the paths of its files
- the handoff note, up to 12,000 characters
- the original request, when it is not among the recent messages
- the recent conversation: text of user and assistant messages only, newest
  first up to 12,000 characters, 2,000 per message
- the path of the saved transcript
- with `keepSource`, the id of the source for `read_session`

A task can be handed over more than once. The conversation of the second
source then starts with the first handoff prompt. With a note, that prompt is
replaced by one line in the recent conversation, because the note covers it
and repeating it would nest prompts; without a note it is kept as context. It
is never used as the original request or as the session name.

The prompt has to be enough without the transcript file: whether a target can
read a path outside the project depends on its sandbox and approval mode.

The prompt is sent as written. `prepareInitialPrompt` is skipped
(`rawInitialPrompt`), because quoted user turns may contain skill triggers of
the other agent that must not be rewritten or attached.

## What carries over

| Item | Behaviour |
| --- | --- |
| Files | Same directory or worktree, so every change is already on disk |
| Workspace | Same project, or the same additional roots |
| Permission mode | Follows the source where the target has a counterpart; otherwise the mode remembered for the target. See below |
| Model, effort and other options | The start settings the app remembers for the target agent (`handoff_session.start`); the target's defaults when nothing is remembered |
| Name | The source's name; without one, the first line of the first request (60 characters). It is written to the target's own storage; the attempt is repeated for up to two minutes, because the provider id exists before the provider accepts a name |
| Rewind points | Not carried over; the target cannot rewind past the handoff |

### Permission mode and model

The app sends, as `start`, the `start` message it would send for a new
session of the target agent with the settings it remembers for that agent
(`session_start_defaults.<provider>`). The Bridge drops everything in it that
belongs to the source (project, worktree, prompt, Codex profile) and passes
the result through the same check as a real `start`.

The permission mode follows the source when the target has a counterpart:

| Source | Claude | Codex | Antigravity |
| --- | --- | --- | --- |
| default | `default` | `default` | `default` |
| accept edits | `acceptEdits` | none | `acceptEdits` |
| auto / auto review | `auto` | `autoReview` | `auto` |
| full access / bypass | `bypassPermissions` | `fullAccess` | `bypassPermissions` |

There is no counterpart for plan mode (Antigravity uses the mode plan mode
replaced), for custom Codex permissions, for Codex auto review when it is
switched off, and for an Antigravity mode the account does not offer (`auto`
with an API key). The target then starts in the remembered mode, which is the
mode a new session of that agent would start in. An app that sends no `start`
gets the counterpart, or the source's execution mode without one.

## Protocol

All additions stay within protocol v1.

| Item | Direction | Compatibility |
| --- | --- | --- |
| `handoff_session` | App → Bridge | Older Bridges answer `unsupported_message`; the chat shows the update hint (`_unsupportedActions`) |
| `handoff_session.start` | App → Bridge | Optional, from Bridge 1.119.0. Bridge 1.118.0 ignores it and maps the execution mode only |
| `handoff_session.keepSource` | App → Bridge | Optional. Older Bridges ignore it **and stop the source**, so the app offers it only with `session_handoff_keep_source_v1` |
| `session_list.sessions[].usageLimit` | Bridge → App | Optional; older apps ignore it |
| `session_created.handoff` with `sourceSessionId` | Bridge → App | Optional field. Only sent in answer to `handoff_session`, which older apps do not send |
| `session_handoff_v1` | `protocolCapabilities` | The app shows the menu entry only with it |
| `session_handoff_keep_source_v1` | `protocolCapabilities` | The app offers to keep the source only with it |

`session_created` goes to the requesting client only, like a fork. The stopped
source and the new session reach other clients through the session list.

## App

- `features/chat_session/session_handoff.dart`: the menu entry, the dialog, and
  `openHandoffSession`. The card of a declined message and the usage limit
  panel open the same dialog.
- The offered targets are the agents of the new session sheet other than the
  current one (`visibleNewSessionTabs`), so an agent switched off in settings
  or missing on the Bridge machine is not offered.
- On `session_created` with `handoff`, the chat screen is replaced instead of
  switched in place: the provider differs, and Claude and Antigravity share a
  screen that takes the provider as an argument. A workspace pane selects the
  new session; a routed screen replaces its route.
- `widgets/bubbles/handoff_bubble.dart`: the note request and the handoff
  prompt are shown as a compact card that expands on tap. The card keys on the
  marker at the start of the text, because history reloaded from the agent's
  own transcript carries no other field.

## Antigravity

Antigravity gets a Bridge-written prompt in both roles: the handoff prompt as
a target, and the note request as a source. Both are sent only after the user
chose the handoff in the app. The user decided on 2026-11-22 that a handoff
to Antigravity counts as user input and is allowed with Google sign-in; the
note request to an Antigravity source is treated the same way. Agent-driven
verification still follows the API-key rule in
[antigravity-acp-integration.md](antigravity-acp-integration.md).

## Verification

- Unit tests: `session-handoff.test.ts` (prompt, transcript, title),
  `session-handoff-handler.test.ts` (note step, fallbacks, cancellation,
  start options), `test/session_handoff_test.dart` (message, targets, card,
  dialog).
- Real agents on the test Bridge, driven over WebSocket (2026-11-22):
  Claude → Codex, Codex → Antigravity (API key) and Antigravity → Claude,
  each from an idle source and again from a source that was interrupted in
  the middle of a turn. Each target received the note and acted on it.
  Claude → Antigravity, Codex → Claude and Antigravity → Codex were run from
  an idle source. In one of them the target asked before continuing, because
  the note said the next step came later; the handoff itself completed.
- With the requesting socket closed right after `handoff_session`
  (Claude → Codex), the handoff still finished: after reconnecting, the
  target was running under the carried-over name and the source was gone.
- The name of a Codex target was missing from the recent sessions at first,
  because Codex refuses to name a thread whose rollout is still empty. The
  retry in `persistSessionName` fixed it.
- No target was seen opening the transcript file; the prompt was enough for
  these short tasks.
- App on the iOS simulator: Claude → Codex from the menu, with an
  instruction; the card after reopening the session; the menu and dialog of
  the Codex chat. The chat was a workspace pane; replacing a routed screen
  (`context.router.replace`) was not exercised.
- Modes on the test Bridge with real agents (2026-11-22): Claude auto →
  Codex auto review, Codex auto review → Claude auto, Claude bypass →
  Antigravity bypass, Claude auto → Antigravity with an API key (no `auto`
  there, so the remembered accept-edits mode was used) and Claude accept
  edits → Codex (no counterpart, remembered full access was used). Auto to
  Antigravity auto needs the Google sign-in and was not run; the remembered
  model was only covered by unit tests.
- Keeping the source, on the test Bridge and the iOS simulator with real agents
  (2027-01-01): a Claude session whose usage limit was set by a test hook, with
  a queued message, was handed to Codex from the menu. Codex read the source
  with `read_session` and did the queued message; the source stayed open with
  an empty queue. Claude → Antigravity (API key) kept the source as well, and
  Codex → Claude with a note still stopped it. A limit reported by a provider
  was not waited for; that part is covered by unit tests.
