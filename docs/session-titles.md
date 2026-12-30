# Session titles

How a session gets the name shown in the session list, per agent.

| Agent | Source of the title | Who writes it |
| --- | --- | --- |
| Claude | `ai-title` lines in the session transcript | Claude Code itself |
| Antigravity | the conversation title `agy` reports | Antigravity itself |
| Codex | a name the Bridge asks Codex for after the first turn (`auto-rename.ts`), if the app's "Auto Rename" switch is on | the Bridge |
| Copilot | the same, asked of Copilot | the Bridge |

A name the user gives a session always wins over these.

## Copilot

Copilot has titles of its own, but over ACP (CLI 1.0.129) it hardly ever makes one: it
reports the start of the first prompt instead, which the Bridge does not take for a title.
So the Bridge asks for a name after the first answer, like for Codex; a first turn that
fails or is stopped before Copilot answers does not lead to a request. It uses a `copilot`
process of its own, as for [commit messages](copilot-acp-integration.md#commit-messages),
and `gpt-6-luna` with low effort. An account without that model uses the model of the
session with a light effort. The request has a wording of its own, because the small model
often answered the one for Codex in Japanese, or did what the user had asked. A name takes about 5 seconds and 0.04 AI credits.

The Bridge stores this name, and every name the user gives, with Copilot's own `/rename`
([how](copilot-acp-integration.md#names)). It then also shows in Copilot's terminal, and
in the list after the session has ended.

The switch is the one for Codex, with the shared-state key `auto_rename.codex`. Its text
names the agents that are turned on. A resumed session gets no generated name.

- **Old app, new Bridge.** The app does not ask for names of Copilot sessions, so none
  are generated. Names the user gives are stored.
- **New app, old Bridge.** The Bridge ignores `autoRename` for Copilot. Without
  `copilot_rename_v1` the app does not offer to rename a session that is not running, and
  the new name of a running one lasts until it ends.

## Claude

Claude Code titles every session on its own, a few seconds after the first
prompt, and writes the title into the transcript
(`~/.claude/projects/<slug>/<sessionId>.jsonl`) as

```json
{"type":"ai-title","aiTitle":"…","sessionId":"…"}
```

It repeats the line through the transcript, so one sits near the end of the
file. The Agent SDK documents the behaviour on `Options.title` ("instead of
auto-generating one from the first user message") and returns the title from
`getSessionInfo()`. The stream does not announce it.

The Bridge reads these lines:

- **Session lists** (`sessions-index.ts`). `name` is the user's name
  (`custom-title`), or else Claude's title. The list reads the first 16KB
  and last 8KB of each transcript. When that tail has no `custom-title` line,
  no timestamped message, or no title, the Bridge reads the last 128KB once
  and takes the newest user's name, Claude's title and activity time from it.
  The activity time is the last user or assistant row, or else the newest
  timestamped row. The file's mtime is not used: renames and metadata appends
  change it.
- **Running sessions** (`session.ts`). While a session has no name, the Bridge
  looks the title up after assistant messages and at the end of a turn, and
  sets it as the session's name. `nameIsClaudeTitle` marks such a name.
- **Resumed sessions** (`loadAndSetSessionName`). The user's name, or else
  Claude's title.

Rules that follow from "Claude's title is not a name the user gave":

- It is never written back as a `custom-title`. `session_end` skips a name
  marked `nameIsClaudeTitle`.
- The "named only" filter of past-session lists counts only `custom-title`.
  A running session carries the title in `name`, as Antigravity sessions do.
- Clearing a name (`custom-title` `""`) shows Claude's title again.

`getSessionInfo()` is not used for this because its `customTitle` does not
tell a user's name from Claude's title, and the list code already reads the
transcript in bulk. The cost is a dependency on the `ai-title` line format. If
Claude Code changes it, sessions fall back to showing the first prompt.

A session has no title when Claude Code writes none: sessions started with a
slash command, sessions with `persistSession: false`, and some very short
prompts. These show the first prompt.

### What this replaced

Until Bridge 1.129.0 the Bridge named Claude sessions itself when the app's
"Auto Rename (Claude)" switch (default off) was on: after the first turn it
ran `claude -p` with a naming prompt and saved the answer as a `custom-title`.
That was removed because

- the name appeared only when the first turn ended, often minutes later;
- one attempt was made, and a failure (missing working directory, time-out,
  Bridge restart before the turn ended) left the session unnamed;
- every name cost an extra request on the session's own model, in a helper
  session that then had to be hidden from the lists;
- Claude Code already writes a title for every session.

### Compatibility

- **Old app, new Bridge.** `start` may still carry `autoRename: true` for a
  Claude session. The Bridge accepts and ignores it. The app's Claude switch
  has no effect.
- **New app, old Bridge.** The app sends `autoRename: false` for Claude, so an
  old Bridge names no Claude session. Claude's title appears after the Bridge
  is updated.
- **Old transcripts.** Names the old feature saved are `custom-title` lines
  and stay as they are. Its helper sessions are still hidden
  (`isAutoRenamePromptText`).
- The shared-state key `auto_rename.claude` is no longer read.
