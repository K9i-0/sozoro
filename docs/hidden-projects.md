# Hidden projects in the recent-session history

AI agents create many short-lived projects while they verify their work
(`/tmp/...`, `*-e2e`, scratch worktrees). The user can hide those projects
so their sessions stay out of the history list.

## Where the setting lives

The setting belongs to the Bridge machine, because the paths do. So it is
stored in shared state ([shared-state.md](shared-state.md)) under
`hidden_projects`, and every device connected to that Bridge sees the same
list.

```json
{ "patterns": ["/Users/me/Workspace/sozoro-e2e", "**/*-e2e"], "tempDirs": true }
```

- A missing key, a malformed value or a missing `tempDirs` mean
  `{ "patterns": [], "tempDirs": true }`. In other words, the temp
  directories are hidden from the start, and the user can turn that off.
- `tempDirs` covers `/tmp` and `os.tmpdir()`. On macOS it also covers
  `/private/tmp` and both the `/var/folders/...` and
  `/private/var/folders/...` forms. On Windows it covers only `%TEMP%`.
  The Bridge resolves these paths, so the app never needs to know them.
- Unlike the other shared keys, the Bridge reads this value
  (`packages/bridge/src/hidden-projects.ts`). Invalid entries are dropped.
  At most 200 patterns are used, each at most 1024 characters.
- The app does not seed this key. The paths belong to one machine and must
  not be carried to another Bridge (`HiddenProjectsStore.seedable` is
  false). A Bridge snapshot without the key resets what the app shows.

## Pattern syntax

| Pattern | Matches |
| --- | --- |
| `/a/b` | exactly `/a/b` |
| `/a/**` | `/a` and everything below it |
| `/a/*-e2e` | any direct child of `/a` whose name ends in `-e2e` |
| `**/*-e2e` | any folder named `*-e2e`, at any depth |
| `*-e2e` (no `/`) | compared with the last path segment only |
| `?` | one character other than `/` |
| `~/...` | under the Bridge user's home directory |

`\` is treated as `/`. Windows comparisons ignore case. A trailing `/` is
ignored.

## Protocol (additive)

The Bridge advertises `hidden_projects_v1`. The production entry point turns
it on with `hiddenProjects: true`. `BridgeWebSocketServer` leaves it off by
default, so tests do not read the developer's own list.

The client sends `list_recent_sessions.excludeHiddenProjects: true`. The
Bridge then:

- looks up the patterns in effect (synchronously, so identical requests still
  share one listing; until the store has loaded, the default applies) and adds them to the request as
  `hiddenProjectPatterns`. A value a client sends for that field is always
  dropped.
- leaves out sessions whose `projectPath` matches, or whose workspace
  Project's primary root matches. A hidden Project therefore also hides its
  worktree sessions.
- keeps sessions listed in `pinnedSessions`, because pins win.
- filters before paging. The request goes through the predicate path
  (`recentSessionsFiltersRequested`), and the patterns are part of the
  coalescing key.
- ignores the flag for `requestScope: "project"`, because an explicitly
  opened project shows everything, and for `pinnedOnly`.

Old Bridges ignore the flag, and old apps do not send it. In both cases the
history is unchanged.

## App

- **Long-press** a recent session and choose "Hide this project from
  history". This adds the session's Project primary root, or its path when it
  has no Project. It is offered only when the Bridge has the capability.
- **Display settings** has "Show hidden projects", a temporary switch that
  is kept in memory only. While it is on, the filter bar shows a "Showing
  hidden" chip that turns it off. The sheet also has a "Hidden projects" row
  that opens the editor, with the temp-directory switch, the pattern list,
  and a field to add patterns.
- **Changes on any device** arrive as `shared_state_changed`.
  `SessionListCubit` then requests the list again.

## Not covered

- The project picker and the new-session project candidates still list
  hidden projects.
- Running sessions are always shown.
