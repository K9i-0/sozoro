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

1. It was approved on the Bridge machine:
   `sozoro-bridge trust-claude-project <directory>` (`--revoke` removes it,
   `--list` shows the record). The record is
   `~/.ccpocket/claude-project-trust.json` (directory `0700`, file `0600`;
   `SOZORO_CLAUDE_PROJECT_TRUST_FILE` overrides the path).
2. The user accepted Claude Code's own trust dialog for exactly that
   directory: `projects["<real path>"].hasTrustDialogAccepted` is `true` in
   `~/.claude.json` (`$CLAUDE_CONFIG_DIR/.claude.json` when that is set).
   Claude Code documents this record and checks it itself; SDK and
   `claude -p` runs do not write it.
3. It is a worktree directly under `<project>-worktrees/` that
   `git worktree list` reports for a directory trusted by 1 or 2. The project
   is derived from the worktree's location, never from its content, and git
   runs in the trusted project.

Rules that keep this sound:

- The record is outside every project, and the running Bridge only reads it.
  It has no client message, session tool (`start_worker` included) or bot
  operation that records an approval. By default it is next to the
  `.gtrconfig` hook approvals in `~/.ccpocket`, which no session may use as
  its directory and which a directory named in `start_worker` may not
  contain.
- Paths are compared after resolving symlinks. Trust is per directory: a
  subdirectory or a parent of a trusted directory is not trusted. Claude Code
  lets a repository root's record cover its subdirectories; the Bridge does
  not follow that, because finding the root means running git in a directory
  that is not trusted yet.
- A missing or malformed record trusts nothing.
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

When an untrusted session directory contains Claude configuration
(`.claude/settings.json`, `.claude/settings.local.json`, `.mcp.json`,
`CLAUDE.md`, `.claude/CLAUDE.md`, `CLAUDE.local.md`, `.claude/rules`,
`.claude/skills`, `.claude/commands`, `.claude/agents`), the session's first
message is an `error` envelope with `errorCode: "claude_project_untrusted"`.
It lists what was not loaded and the command that trusts the directory (for
a worktree, its project).
Existing apps show it as an error bubble. It is not a turn outcome and does
not fail a worker. Configuration that only exists in parent directories is
left out without a notice.

Without the `project` source Claude Code also skips the project's
`CLAUDE.md`, rules, skills, commands and subagents. Claude can still read
those files when asked.

## Compatibility

- No protocol message or field changed.
- After the update, a project keeps loading its settings if its trust dialog
  was accepted in Claude Code (terminal or VS Code) for the same directory.
  Other projects show the notice until they are approved with
  `trust-claude-project`.
- Worktree sessions follow the project they were created from.

## Follow-up

- App: give `claude_project_untrusted` a title, the warning style and a
  "Trust this project in Claude" action, like the existing Codex action. The
  action needs a client message; `trust_project` could carry a
  `provider: "claude"` field, with the `unsupported_message` handling for old
  Bridges. A paired client is the Bridge's operator, so the Bridge may accept
  that message, but it must stay a client message: session tools and bots get
  no way to send it.
- `Options.projectConfigRoot` would let a worktree session take its settings
  from the trusted main checkout instead of the branch checked out in the
  worktree.
