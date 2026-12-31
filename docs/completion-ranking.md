# Ranking of composer completions by use

Commands, skills, Codex apps and plugins that are chosen often come first in
the composer's completion list. The Bridge counts, so every device connected
to it sees the same order. File mentions (`@path`) are not part of this; they
keep their own per-device ranking (`FileIndexCacheService`).

## Counting

- A use is counted when a completion is chosen from the list. A name typed in
  full by hand is not counted, and neither is a use made while disconnected.
- The app sends `{ type: "record_completion_use", kind, name }`. `kind` is
  `command` (commands and skills), `app` or `plugin`. `name` has no trigger,
  so `/review` and `$review` count together, across agents and projects.
- The Bridge adds the use itself. If apps wrote totals with
  `set_shared_state`, two devices could overwrite each other's use.
- The count is a [shared state](shared-state.md) entry,
  `completion_use/<kind>:<name>` = `{ score, usedAt }`. `score` is the number
  of uses decayed to `usedAt` (ms) with a half-life of 30 days. The usual
  limit applies: 500 entries, the least recently used one is evicted.
- The change is broadcast as `shared_state_changed`; the snapshot on connect
  contains all counts. The app keeps them in memory (`CompletionUsageStore`).

The half-life is defined on both sides (`completion-usage.ts`,
`completion_usage_store.dart`); change them together.

## Ranking (`rankCommandCompletions`)

- **Only the trigger typed:** by decayed uses. Unused entries follow in their
  original order. A score below 0.05 counts as unused.
- **With a query:** match score (lower is better) minus
  `min(25, 8 * log2(1 + uses))`. A prefix match scores 10, a match at the start
  of a later segment 30, one in the middle of a word 40. So about five uses let
  `/self-review` pass an unused `/review` for `/rev`, while a mid-word match
  never passes a prefix match.
- **An exact match** is always first.

The list is ranked when the text changes. A count that arrives while the list
is open does not move its rows.

## Compatibility

The Bridge announces `completion_usage_v1`. Without it the app sends nothing
and keeps the previous order. An older app ignores the new shared keys.
