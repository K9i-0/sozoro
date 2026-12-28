# Session environment from the login shell

Since Bridge 1.138.0, each agent session starts with the environment the
user's shell produces **now, in the project directory**, instead of the one the
Bridge process got when it started.

## Why

The Bridge is long-lived. On macOS the launcher starts it through
`zsh -lic`, on Linux through `bash -lc`, and every session inherited that
environment as it was at that moment. Version managers such as mise put
versioned install paths on `PATH`, so:

- After a tool upgrade that removes the old version, `PATH` points at a
  directory that is gone. On 2026-12-11 a Flutter upgrade from 3.50.2 to
  3.50.3 left every session without `dart`, and the Dart MCP server failed to
  start, until the Bridge was restarted.
- The Bridge starts outside the project, so a version pinned by the project
  (`.mise.toml`, `.nvmrc`, direnv) was never applied. The session got the
  global one.

The rule the owner set: tools the Bridge does not depend on itself must not
need a Bridge restart.

## What happens at session start

`packages/bridge/src/session-shell-env.ts`. For a Claude, Codex or Antigravity
session, the Bridge runs the user's shell once, synchronously:

```
$SHELL -lic "printf '%s' <marker>; /usr/bin/env -0; printf '%s' <marker>"
```

- Working directory: the session's (the project, or its worktree).
- Environment: the Bridge's own. The rc files run on top of it, as they would
  in a terminal opened from the Bridge.
- stdin is closed and stderr is dropped. Only the bytes between the two
  random markers are read, so output from rc files does not matter.
- Timeout: 3 seconds, then `SIGKILL`. Output that is complete by then is still
  used: an rc file can leave a background process holding stdout open.

The result is the session's environment, with the exceptions below. It is
never written back into the Bridge's `process.env`.

| Case | Behaviour |
|------|-----------|
| Shell is zsh, bash or fish | Environment read from the shell |
| Any other `$SHELL` | Bridge environment, as before |
| Windows | Bridge environment, as before |
| `BRIDGE_SESSION_SHELL_ENV=0` (`false`, `off`) | Bridge environment, as before |
| The shell fails, times out or prints no environment | Bridge environment, as before; a warning is logged and the directory is not retried for 60 seconds |

A successful result is reused for 5 seconds per directory, so a burst of
starts in one project runs the shell once.

## Variables that keep the Bridge's value

For these, the session gets what the Bridge process has, set or unset,
whatever the rc files export now:

- `BRIDGE_*`, `SOZORO_*`, `CCPOCKET_*`: the Bridge read its settings at startup
  and acts on them.
- `ANTHROPIC_*`, `CLAUDE_*`, `CLAUDECODE`, `OPENAI_*`, `CODEX_*`, `GEMINI_*`,
  `ANTIGRAVITY_*`, `COPILOT_*`, `AWS_REGION`: credentials and provider switches. The Bridge
  checks them before it starts a session (`canStartClaudeSdk`,
  `claude-provider.ts`), and they decide which account pays. A key added to an
  rc file must not reach a session the Bridge started under a different
  check, and a key the Bridge was started without must not come back. Changing
  them still needs a Bridge restart.
- `SHLVL`, `OLDPWD`, `_`: they describe the capturing shell only.

The scrubs at the spawn sites run after this. `buildAntigravitySpawnSpec`
still removes `GEMINI_API_KEY` and the Antigravity key from the child
environment. `copilotEnv` gives Copilot the Bridge's `GH_TOKEN`, `GITHUB_TOKEN`
and `GH_HOST`, which it would use as its login, and removes `COPILOT_ALLOW_ALL`.

## Agent CLIs stay on the Bridge's PATH

Spawning a bare command with a custom environment makes Node look it up on
that environment's `PATH`. `codex` and `agy` are the Bridge's own
dependencies, so with a session environment the Bridge resolves them to an
absolute path on its own `PATH` first (`resolveBridgeCommand`) and spawns
that. Claude runs the binary bundled with the Agent SDK. The session tool
relay runs on the Bridge's own Node (`process.execPath`).

A reinstalled or moved agent CLI therefore still needs a Bridge restart. A CLI
that is a script (`#!/usr/bin/env node`) runs on the interpreter of the
session environment.

## Not covered

- **Running sessions.** The environment is read at start. A tool upgraded
  while a session runs is seen by the next session, not by that one. A shim
  directory on `PATH` (for mise, `~/.local/share/mise/shims`) covers that gap.
- **Codex in `managed` or `external` app-server mode.** One app-server serves
  every project, so it keeps the Bridge environment. The default mode,
  `private`, starts one app-server per session and is covered.
- **Probes**: model lists, usage, Antigravity session listing, CLI detection.
  They run on the Bridge environment and start no shell.
- **Terminals.** They already start a login shell of their own.

## Cost

One shell start per session start, on the Bridge's event loop. On the
development Mac (zsh with mise): 70 to 80 ms in repeated runs, 172 ms for the
first start inside a test Bridge. While it runs, the Bridge handles nothing
else, so a slow rc file delays every session's stream by that long. The
duration is logged as `[session-env]`, and as a warning from 500 ms.

`start()` of the three processes stays synchronous; that is why the read is
synchronous too. No protocol message changed.

## Verification (2026-12-11)

- Test Bridge started with a `PATH` holding the removed
  `flutter/3.50.2-stable/bin` and no shim directory. Claude, Codex and
  Antigravity sessions started in this repository all got
  `flutter/3.50.3-stable/bin` and Node 22 (the version `.mise.toml` pins;
  the Bridge itself ran on 24), and each started its `dart mcp-server`.
- The Codex metadata probe of the same Bridge kept the stale `PATH`, as
  intended.
- With the Bridge attached to a terminal (the capture run inside a pty, as the
  foreground process and as a background job of an interactive shell), zsh
  and bash both returned the environment in 10 to 120 ms and the calling
  process was not stopped by job control.
- fish is accepted but was not run: it is not installed on the development
  Mac.
- With an rc file holding only `eval "$(mise activate zsh)"`, the same stale
  `PATH` resolves `dart` and Node 22 as well: the shim directory is not
  required for the session start case.
