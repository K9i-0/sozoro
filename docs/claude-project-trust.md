# Trust before loading a project's Claude settings

## Problem

Claude Code asks "do you trust this folder?" only in an interactive terminal.
A session started through the Agent SDK, or with `claude -p`, counts as
accepted. With the `project` or `local` setting source it runs the
`SessionStart` hooks of `<cwd>/.claude/settings.json` and
`.claude/settings.local.json` and starts the MCP servers of `.mcp.json` before
the first prompt, in every permission mode. The SDK documentation leaves the
decision to the application that picks the working directory and tells it to
pass `settingSources: ["user"]` for a directory it does not trust
([Working directories you don't trust](https://code.claude.com/docs/en/agent-sdk/secure-deployment#working-directories-you-dont-trust)).

The Bridge passed `["user", "project", "local"]` for every directory, so a
repository could run commands on the Bridge machine as soon as a Claude
session was started in it, with nothing shown in the app.

## Decision

Project settings load only for a directory the user trusts. Everything else
runs with user-level settings.

A directory is trusted when one of these holds:

1. The user approved it, in the app (below) or on the Bridge machine with
   `sozoro-bridge trust-claude-project <directory>` (`--revoke` removes it,
   `--list` shows the record), and it can run nothing that was not approved.
   The record is `~/.ccpocket/claude-project-trust.json` (directory `0700`,
   file `0600`; `SOZORO_CLAUDE_PROJECT_TRUST_FILE` overrides the path).
2. The user accepted Claude Code's own trust dialog for exactly that
   directory: `projects["<real path>"].hasTrustDialogAccepted` is `true` in
   `~/.claude.json` (`$CLAUDE_CONFIG_DIR/.claude.json` when that is set).
   Claude Code documents this record and checks it itself; SDK and
   `claude -p` runs do not write it. The Bridge respects it without asking,
   and notes in its own record what the directory can run when it first sees
   it. Something added later needs an approval, as with 1. The note is marked
   `claudeCode` and counts only while Claude Code still trusts the directory.
3. It is a worktree directly under `<project>-worktrees/` that
   `git worktree list` reports for a directory trusted by 1 or 2, and it can
   run nothing that was not approved for the project or the worktree. The
   project is derived from the worktree's location, never from its content,
   and git runs in the trusted project. Before anything is trusted, the
   project named to the user comes from the files in the project's
   `.git/worktrees`; another repository in that folder is named, and
   approved, by itself.

### What an approval covers

An approval stores hashes of the configuration that can run commands or widen
permissions (`claude-project-config.ts`), not only the directory's name:

- `.claude/settings.json`, except keys that do neither (`model`, `language`,
  ...). Unknown keys count.
- `.claude/settings.local.json`, in the same way but without `permissions`:
  "Always allow" in Claude Code writes its rules there, which would ask again
  after almost every session.
- `.mcp.json`, also of the directories above, and `settings.local.json` of
  the repository root (for a worktree: of its project).

A hash does not depend on key order or on the directory, so a worktree shares
the approvals of its project. An approval given for a worktree in the app is
recorded for the project, and the other branches with the same content do not
ask. Removing a hook or server does not ask. Earlier approvals stay (the last
200 per project), so that switching branches does not ask again.

Not covered: the content of scripts that a hook or server starts, `CLAUDE.md`
and rules, and hooks in the frontmatter of skills, commands and subagents.
Trusting a directory accepts changes to those.

A file cannot be approved, and nothing is loaded, when it cannot be shown:
larger than 128 KiB, not a regular file, or a link out of its directory. The
last one also keeps a repository from showing any file of the Bridge's user
in the app.

Rules that keep this sound:

- The record is outside every project. One client message,
  `trust_claude_project`, adds an approval, and only a paired client can send
  it. No session tool (`start_worker` included) or bot operation does. By
  default the record is next to the `.gtrconfig` hook approvals in
  `~/.ccpocket`, which no session may use as its directory and which a
  directory named in `start_worker` may not contain.
- The message names the `fingerprint` of the review the user saw: the
  directories with the hashes of their files. When something changed since,
  nothing is recorded and the answer has the new review.
- The Bridge judges the directories again at every launch of Claude Code. What
  the app does or remembers cannot load a project's settings.
- Paths are compared after resolving symlinks. Trust is per directory: a
  subdirectory or a parent of a trusted directory is not trusted. Claude Code
  lets a repository root's record cover its subdirectories; the Bridge does
  not follow that, because finding the root means running git in a directory
  that is not trusted yet.
- A malformed record trusts nothing, also not what Claude Code trusts: without
  a baseline a change would go unnoticed.
- With the project sources Claude Code also reads `.mcp.json`, `CLAUDE.md`
  and rules from the directories above the working directory, and local
  settings from the repository root. Trusting a directory accepts those too;
  an untrusted directory gets none of them.
- A session with additional directories (a multi-project) loads project
  settings only when all of its directories are trusted, because the
  `project` source also reads skills, commands and subagents from each of
  them.

All places that start Claude Code for a directory use
`claudeProjectSettings()` in `claude-project-trust.ts`:

| Place | Untrusted directory |
|---|---|
| Session start, resume, rewind, restart (`SdkProcess.startSdkQuery`) | `settingSources: ["user"]` and a notice in the chat |
| Model-list probe (`listAvailableClaudeModels`), also for the Bridge's own working directory | `settingSources: ["user"]` |
| Commit message for Claude and Antigravity sessions (`git-assist.ts`, `claude -p` in an empty directory with tools disabled, regardless of project trust) | `--setting-sources user` |

The usage probe (`claude-usage.ts`) already ran in the home directory with
user settings only.

## What users see

Before the app starts or resumes a Claude session it asks the Bridge
(`confirmClaudeProjectTrust` in `features/claude_trust`). A trusted project,
or one without configuration, starts right away. Otherwise a sheet shows each
hook, MCP server and setting with its command, the whole files on request, and
what else is loaded, and offers:

- **Trust and start**: records the approval, then starts.
- **Start restricted**: starts with user-level settings. The device remembers
  the fingerprint and does not ask again for the same content.
- **Cancel**: does not start.

After a change the sheet says so and marks what is new.

A session that runs without project settings although there are some has an
`error` envelope with `errorCode: "claude_project_untrusted"` as its first
message. The app shows it as a "Started restricted" card whose button opens
the same review. After the approval an idle session is restarted in place, in
the same conversation (`SdkProcess.reloadProjectSettings`); a busy one loads
the settings at its next start. This card also covers starts without a sheet:
workers, session links, handoffs, restarts on the Bridge, a worktree whose
branch has other settings than the project, and starts that were queued
offline.

The text of the message lists what was not loaded and the command that trusts
the directory. For a worktree the command names its project, unless the
worktree has something that approving the project would not cover. The message
is not a turn outcome and does not fail a worker.

Without the `project` source Claude Code also skips the project's
`CLAUDE.md`, rules, skills, commands and subagents. Claude can still read
those files when asked.

## Protocol and compatibility

Capability `claude_project_trust_v1`:

- `get_claude_project_trust`: `projectPath`, `requestId`, and optionally
  `sessionId` (a running session; the Bridge then uses its directories),
  `claudeSessionId` (the conversation to resume, for its worktree and
  project), `projectId`, `worktreePath`, `additionalDirectories`.
- `trust_claude_project`: the same with the required `fingerprint`.
- `claude_project_trust` answers both: `requestId` with `review`
  (`state`: `trusted` | `unconfirmed` | `changed`, `empty`, `fingerprint`,
  `canTrust`, `directories`) and `reloaded`, or with `error`.

Values of environment variables and headers are not in the summary, only in the
file content. Of files above the allowed directories the client gets names
only (`withheld`).

- A new app with an older Bridge does not see the capability, asks nothing and
  shows the notice with its command, if that Bridge sends one.
- An older app with a new Bridge shows the notice as an error bubble. The
  session runs with user-level settings until the command is used.
- If the Bridge does not answer the check within five seconds the app starts
  the session; the Bridge still decides what it loads.
- An approval goes out only on the connection its review came over
  (`BridgeService.sendOnConnection` with the `connectionEpoch`), and is never
  queued. After a reconnect the sheet says so and the user opens it again. A
  start confirmed for one Bridge is dropped when the app is connected to
  another one by then.

## Follow-up

- An approval can be withdrawn only on the Bridge machine (`--revoke`). For a
  directory that Claude Code trusts, that has to be withdrawn there as well;
  otherwise the next start takes its present settings as the new baseline.
- `Options.projectConfigRoot` would let a worktree session take its settings
  from the trusted main checkout instead of the branch checked out in the
  worktree.
