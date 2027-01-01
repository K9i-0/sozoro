# Context compaction and older messages in the chat

## Goal

Show context compaction in both the normal and performance chat modes:

- while the provider compacts, a trailing "Compacting context…" row
- after it, a boundary card between the messages before and after it, with
  the trigger, the token counts and the summary when available
- the chat opens with the newest messages and loads older ones while the user
  scrolls up, across compactions and across messages dropped from the live
  history window (Bridge keeps 100 live messages, the app cache 200)
- the app holds a limited number of messages, however long the conversation is

The model's context, the provider's saved conversation and the live chat
window have different boundaries. A short live window tells us nothing about
which older messages the provider can still return.

## Provider sources

### Claude

Frame order of a `/compact` run (Agent SDK 0.3.316, verified live):

1. `system/status` `status: "compacting"` → process status `compacting`
2. `system/status` `status: null`, `compact_result` → back to running
3. `system/init`
4. `system/compact_boundary` with `compact_metadata`
   (`trigger`, `pre_tokens`, `post_tokens`, `duration_ms`)
5. `user` with `isSynthetic: true` and string content: the summary prompt

`SdkProcess` holds the boundary and attaches the summary from the next frame,
then emits one `context_compaction`. Any other next frame or the end of the
stream emits it without a summary. The boundary previously re-broadcast a
stale `status: "compacting"` after compaction had finished; that mapping was
removed.

The JSONL transcript stores the boundary as `type: "system"`,
`subtype: "compact_boundary"`, `compactMetadata` (camelCase), followed by a
`user` entry with `isCompactSummary: true`. `getSessionHistory` turns them
into a `role: "compaction"` history message. The boundary links to the
previous turn through `logicalParentUuid`, so rewind-branch detection is
unchanged.

`context-compaction.ts` normalizes both casings and strips the summary
preamble (`Summary:` heading) and `<system-reminder>` blocks.

In the compacted sessions checked with Agent SDK 0.3.341,
`getSessionMessages(id, {includeSystemMessages: true})` could omit earlier turns
from the active branch. The transcript therefore continues to use the
provider's JSONL with the same rewind filtering as resume.

### Codex

`item/started` with a `contextCompaction` item sets status `compacting`;
`item/completed` emits `context_compaction` (id = item id, no tokens or
summary — Codex summaries are encrypted) and restores `running`/`idle`.
Thread history (`thread/read`, item pagination) contains the same item, so
`codexThreadToSessionHistory` and the rollout fallback (`context_compacted`
event) produce `role: "compaction"`. The canonical-history merge keys the
marker by item id (`compaction:<id>`) so reconnects do not duplicate it.

The Bridge assigns `codex:user-turn:N` using the largest recorded ordinal
and the number of known user turns. It keeps the latest ordinal even when
the live window contains only tools. Local input and remote Codex items
use the same counter, with a slot reserved for a queued input when mapping
a remote item. If the app cannot infer the next number from a trimmed
snapshot, it waits for the Bridge to supply it via the client message id.
When canonical ordering moves a steered input, the Bridge carries over the
send id only if the turn UUID and text agree. Rejected local prompts never
reserve a turn. They can be reconciled only by their original send id.

### Antigravity

[agy ACP](https://antigravity.google/docs/cli/acp/) replays messages via
[`session/load`](https://agentclientprotocol.com/protocol/session-setup).
In agy 1.5.30 the replay of a compacted conversation kept the user/assistant
text but omitted earlier tools, thoughts and the checkpoint itself, even
when a probe advertised
[`session.compaction`](https://agentclientprotocol.com/protocol/v1/prompt-turn).
The Bridge separates adjacent replies by ACP `messageId`, including during
replay. Chunks with the same id remain a single reply.

The optional supplement is scoped to the selected agy profile and session.
A contiguous log prefix ending at the last `CHECKPOINT` is used only after
matching the ordered user and assistant text and known step ids against ACP.
This places the marker inside a long turn and keeps the richer ACP tail.
An unavailable or mismatched prefix leaves the ACP replay and recorded
turn-level markers intact. Image resolution must retain each event's replay
status while queued. See [Antigravity history](antigravity-acp-integration.md#過去の会話の記録ファイルtranscript_fulljsonl)
for tool and image handling.

The 5,000-entry transcript cache is separate from the 100-message chat
window. On eviction the Bridge keeps a rolling SHA-256 digest of the ordered
user/assistant text. It prefers to start the retained tail at a user turn.
A transcript request can prepend the matching disk prefix while preserving
live rows, including unflushed input. A divergent log leaves the cache
untouched. A cut inside a long tool batch may leave a gap in tool details
where the log and ACP group calls differently. No new transcript file is
written.

## Protocol

All additions stay within protocol v1.

| Item | Direction | Compatibility |
| --- | --- | --- |
| `context_compaction` | Bridge → App | Opt-in via `supportedServerMessages`; filtered from live, `history`, `history_delta`, `history_snapshot` for other clients |
| `past_history` `role: "compaction"` | Bridge → App | Removed for clients that do not list `context_compaction` |
| `olderHistoryAvailable` on `history` / `history_snapshot` / `past_history` | Bridge → App | Optional field, ignored by older apps |
| `historyWindow` on `client_capabilities` | App → Bridge | Optional field, ignored by older Bridges, which send the whole restored history |
| `get_session_transcript` → `session_transcript` | App → Bridge | Older Bridges answer `unsupported_message` |
| `context_compaction_v1` | `protocolCapabilities` | Advertises the above |

Older apps parse unknown server messages as `ErrorMessage`, so sending
`context_compaction` unconditionally would show error bubbles; hence the
opt-in.

`get_session_transcript { sessionId, requestId, beforeIndex?,
untilLatestCompaction?, limit? }` reads the full provider transcript
for the selected provider. The response contains `startIndex`, `endIndex`,
`total`, and `messages` in past-history format including compaction markers
and optional media attachment summaries. Ranges are half-open. The default
page size is 200, with a maximum of 1,000. Errors carry the `requestId`
(`session_transcript_failed`, `session_not_found`).

`historyWindow` is the number of newest rows a client wants of a restored
conversation: `past_history`, and the `history` / `history_snapshot` of a
Codex thread, which is otherwise sent whole. The Bridge adds
`olderHistoryAvailable` when it left rows out. A client that does not send
the field gets everything, as before. The app sends 200. A Codex thread
starts at its latest compaction at the earliest, because the thread has only
the beginning of tool output from before it, while a page has all of it
([codex-large-history.md](codex-large-history.md)).

| Request | Range | Reason |
| --- | --- | --- |
| First older page of a chat | End of the transcript, as many rows as the chat holds plus 200 (at most 1,000) | The chat does not know where its messages are in the transcript, so it looks for them in the answer. If it has messages from before these rows, it continues with the rows before. |
| Next older page | `beforeIndex: startIndex + 1`, one extra row | Verify that the final row is the first already loaded row, then omit the overlap. |
| Page that was dropped again | The range it had | Its first and last row must be the ones it had. |
| Transcript screen | End of the transcript, then as above | Without a known position nothing else is safe. |

`untilLatestCompaction` is only sent by apps released before the chat could
load older messages.

Ranges come from the provider, never from the number of rendered bubbles.
The client checks the request and session ids, range length and the raw
overlapping row before applying any display filters. The overlap detects
index shifts when a provider regroups tool rows during an active session.
For tool results without a provider id the Bridge uses the absolute row
index, so the same row has the same fallback id on both pages.
An inconsistent page leaves loaded messages visible. Retry starts a fresh
read if the overlap changed or the transcript shrank.

Queued inputs can include optional `attachmentSummaries` (name, MIME type,
size) alongside `imageCount`. The queue never sends file data back to the
app. Earlier clients ignore the new field. A restored user message carries
the same summaries in the existing `attachments` field. On a compatible
Bridge, editing a queued caption uses `update_queued_input` and keeps the
original attachments in the queue. This is also how the app updates text
in its offline outbox. A delivery already in flight cannot be edited until
the queue is confirmed.

### Input receipts and reconnects

An automatic retry after a socket replacement keeps its `clientMessageId`.
The Bridge checks the session's queue, retained user history and in-memory
receipts before dispatch. Concurrent copies with the same ID wait for the
first dispatch. It replays the original queue state or `user_input` when
available, followed by `input_ack` with the original delivery sequence for
a committed turn. The session keeps just the ID and sequence or queue state
after the 100-row window moves. A cancelled queue item or a rewound turn
cannot be restarted by a transport retry. Receipts end with the session.
Identical text sent with a fresh ID remains a separate turn.

Legacy gallery image lookups and earlier history writes complete before
the busy and conflict checks. This lets a second Codex input see that the
first has consumed the input slot. An unavailable gallery image or session
produces an error and a rejection for the identified input.

On Bridges advertising `input_delivery_v1`, another assistant reply cannot
confirm an in-flight input. A matching echo, queue item, history row or
receipt can. Legacy servers retain the reply fallback. A media ack alone
lacks image URLs and validated attachment metadata, so the app keeps the
history gap open for a delta. A rejected local input is shown as failed
even before its delayed queue panel appears. Explicit retry uses a new ID
and the original payload, including its delivery mode and attachments.
Rejected inputs never go into the automatic resend queue. To cover a chat
screen closing before a rejection arrives, the app keeps recent failures
in the current Bridge's memory. The cache holds at most 32 inputs and
evicts older ones above 40 MiB of text and encoded media, always keeping
the newest. It is cleared with the runtime cache and is not written to
disk. These paths use existing protocol messages.

## App display

- `chatTimeline` builds the rows of the chat list: a marker while older
  messages exist, the loaded older pages (`OlderHistory`), then the messages
  of the session state (`entries`). The boundary card is an ordinary row.
- Older pages are kept apart from `entries`. Everything that compares,
  merges or adds live messages works on `entries` alone, as before. What looks
  at the whole chat (rewind, edit, fork, message history, tool cards) uses
  `loadedEntries`, which is both.
- The display filter is applied to each page, so a filter that hides most
  messages makes the chat load further pages until the screen is filled.
- A checkpoint closes a group of generated images, even within a turn.
  The transcript therefore keeps earlier previews above the boundary.
- Acknowledgements match the client message id. Restoring local attachments
  and timestamps uses the client id or provider UUID. Text is a fallback
  only when unique on both sides and consistent with the known ids.
- With an older Bridge, a trimmed snapshot can have no user in common with
  the current chat. Confirmed rows from the previous turn stay ahead of the
  new tail. The app does not match replies by content alone across that gap.
  Pending local inputs stay at the end until acknowledged.
- `session_transcript` and transcript-request errors (`requestId` prefix
  `transcript-`) are kept out of the chat and the runtime cache.
- The transcript screen (`features/session_transcript`) opens at the newest
  loaded message and loads older pages on demand. The chat links to it only
  when it cannot load older messages itself: with an older Bridge, where the
  screen shows the update notice, or when none of its messages is in the
  transcript. Sub-agents use the same screen.

### Opening a chat

- The runtime cache keeps the newest 200 messages of `past_history` (the part
  from before the session was resumed) next to the live messages, so a chat
  that was opened before shows both at once. The Bridge still sends both, and
  its answer replaces what was cached; a history without `past_history` means
  that nothing comes before it. A rewind, an edit or a changed delivery mode
  clears both.
- The cache lives in memory and belongs to a session id. After a restart of
  the app or the Bridge, the first opening loads the chat again.
- When the last observer leaves, the history enters an in-memory LRU cache
  (50 sessions, an estimated 64 MiB total and 8 MiB per session). Background
  traffic does not refresh recency. Estimates cover major payloads such as
  text and tool inputs, not actual heap usage. Open timelines are separate
  because delta delivery needs their contents. There is no time limit.
- Memory pressure drops all unobserved histories. Eviction clears both parts
  and the sync cursor, preserving session metadata and explorer state. Live
  updates cannot repopulate a partial history before a full reload.
- `historyLoaded` tells an empty chat from one whose messages are on their
  way. Until it is set, an empty chat shows a loading indicator (after 250 ms)
  and does not offer to start from an issue or PR.

### Loading older messages

`OlderHistoryPager` (`features/chat_session/state/older_history.dart`) owns
the older pages.

- **Finding the place.** The chat and the transcript are two records of one
  conversation. The first transcript row that the chat also holds (provider
  message id, tool call id, tool result id) is where the older part ends. A
  provider that restores messages without ids is matched by three texts in a
  row, which must occur once. Without a match nothing is joined.
- **No holes.** `entries` is always one uninterrupted piece of the
  conversation. After a reconnect the live window is joined where it overlaps
  the chat, and the messages before that stay. If messages are missing in
  between, the chat starts anew with the window, and scrolling up loads the
  missing ones in order.
- **Limits.** At most five pages of 200 rows are kept. Beyond that, the page
  farthest from the one being added is dropped. It leaves an empty row for
  each of its rows: a list that suddenly has 200 rows less below the reader
  has to lay out everything again and loses the reading position. These rows
  load their page again shortly before they are on screen. Back at the newest
  message, all pages but one are let go.
- **The newest part** is cut to about 200 messages when it has grown beyond
  400 and nobody is reading above. The cut is at a user message where
  possible. An input that was not sent is kept, as only the app has it. It needs
  `session_usage_v1`, because an older Bridge leaves the cost of the session
  to be summed up from the loaded messages.
- **What comes back.** An older page has what the provider's transcript has,
  the same as a resumed conversation. For Claude that is without tool
  results and without the answers given to its questions.
- **Gaps.** `loadedEntries` has one row for each dropped page. Code that looks
  for the question before a reply, or for the latest Codex turn, stops there.
- **Reading position.** The list is reversed, so rows added at the top do not
  move anything. For rows added below the reader, the list's existing anchor
  correction applies.

## Fallback removal

The `past_history` compaction-role filter and the `context_compaction`
opt-in exist for apps released before `context_compaction_v1`. Remove them
when protocol v2 makes `context_compaction` a required server message. The
app's handling of a missing `olderHistoryAvailable`/`unsupported_message`
for the transcript can be removed when the minimum supported Bridge
advertises `context_compaction_v1`. `historyWindow` can become the default
when every supported app sends it.

## Verification

- Bridge unit tests: metadata casing, summary cleanup, page ranges, SDK frame
  pairing (with and without summary), JSONL and Codex thread conversion,
  Codex item lifecycle, opt-in filtering for live/history/past_history,
  transcript paging and errors, Codex marker dedup key, history window for
  restored conversations and Codex threads.
- App tests: parsing, timeline projection with performance mode, handler
  restoration, runtime-store flag, transcript cubit paging/errors/old Bridge,
  card widget. `older_history_test.dart` scrolls a conversation of 2,600
  messages to its start and back and checks that no message is missing, that
  the text being read does not move when a page arrives or is dropped, and
  that the number of messages in memory stays limited.
- Runtime (iOS simulator, test Bridge on 8766): real Claude `/compact` in a
  live session (compacting row, live fold, summary, transcript), the same
  session restored from JSONL, and a second live compaction in performance
  mode (transcript shows both boundaries).
- On restore, Claude Code's JSONL places the `/compact` command echo after
  the boundary, so the echo appears below the card, in the live view above it.

### Restoring existing conversations

On 2026-12-14 we checked the following histories without sending prompts to
the source sessions.

- In seven **Claude** histories the Bridge's active-branch JSONL reader
  retained messages before automatic compaction. The SDK's
  `getSessionMessages` could omit that portion even with
  `includeSystemMessages` enabled.
- A read-only `thread/read` through **Codex** app-server 0.177.3 returned
  four user inputs, 73 agent messages and two compaction markers. This
  checked restoration only. The `Context Compaction` and `Codex Compacting`
  mock scenarios cover the live display for manual checks.
- The **Antigravity** database (read-only) and the session log agreed on
  786 consecutive steps. An isolated agy 1.5.30 replay omitted the checkpoint
  inside the sixth turn and 247 earlier tool calls. After reconciliation the
  test Bridge returned 901 rows across five overlapping pages. The 11 user
  inputs and 44 assistant texts matched the source in order. All 478 tool
  calls had matching results, and 20 image previews matched the generated
  files byte for byte.
- The last 100 rows of the Antigravity session contained no user inputs.
  On the **iOS simulator**, the earlier-history card opened a transcript
  that paged back across the checkpoint to the first input. Both display
  modes retained all 55 utterances and 20 previews in the transcript tests.
