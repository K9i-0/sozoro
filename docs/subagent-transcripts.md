# Viewing the conversation of a sub-agent

A chat shows that a sub-agent was started, and Claude and Codex list the running
ones. What a sub-agent does and writes stays out of the chat on purpose: several
work at once, and their text is meant for the agent that started them. Tapping a
sub-agent opens its conversation on a read-only screen of its own.

The app opens it from two places:

- the card of the tool call that started it (`Agent`, `Task`, `SubAgent`),
  which also works after the sub-agent has finished, and for sub-agents that
  another one started. A Codex card with a later message to a sub-agent still
  unfolds, to show that message;
- its row in the list of background tasks.

## Protocol

`get_subagent_transcript` asks for one page:

| Key | |
| --- | --- |
| `sessionId`, `requestId` | As in `get_session_transcript` |
| `agentId` or `toolUseId` | The sub-agent's own id (the `taskId` of its background task), or the tool call that started it. Exactly one of the two |
| `beforeIndex`, `limit` | As in `get_session_transcript` |

The answer is a `session_transcript`, so the app reuses the transcript screen
and its paging. A failure is an `error` with the `requestId`:
`subagent_not_found` when the session has no such sub-agent, or does not know it
yet, and `session_transcript_failed` for everything else.

It is a message of its own and not a new key of `get_session_transcript`,
because an older Bridge would ignore the key and answer with the main
conversation.

Compatibility: the Bridge advertises `subagent_transcript_v1`. Without it the
app offers nothing new, and a tap on the card unfolds it as before. An older app
never sends the request.

## Where the conversation comes from

| Provider | Source |
| --- | --- |
| Claude | `getSubagentMessages()` of the Agent SDK. The SDK does not say which tool call started which sub-agent, so for a `toolUseId` the Bridge reads the `toolUseId` in `subagents/agent-<id>.meta.json`, next to the transcripts of Claude Code |
| Codex | A sub-agent is a thread, read with `thread/read` and `thread/items/list`. The Bridge first follows `parentThreadId` up to the thread of the session; any other thread is refused. The task itself is not part of the thread, so the app adds it when the card has it |
| Copilot | The Bridge keeps what arrives marked with `_meta["github.com/copilot"].agentId`, live and when a resumed session is replayed: the last 100 sub-agents, with their tasks and their last 1,000 rows |
| Antigravity | Not supported: over ACP `invoke_subagent` reports neither the id nor the text of a sub-agent |

Copilot names the id of a sub-agent only when it starts it in the background.
For one it waits for, the Bridge takes the only one that is left: a sub-agent
belongs to a call that was running when it first wrote and that has no other one.
The answer confirms or corrects that at the end. While more than one fits, the
Bridge does not guess and answers `subagent_not_found`; the app then also drops
what it showed before.

## Following a running sub-agent

The app asks for the end of the conversation every 3 seconds while the session
or one of its background agents works, and twice more after that, because Claude
Code writes the last rows a moment later. It stops while the reader has scrolled
up, since new rows would move the text; an answer that arrives after that is
dropped and asked for again later. The refresh button works at any time. These
reads are never queued while offline. A push from the Bridge would be faster,
but only Copilot and Codex report the conversation live, and polling costs
nothing while no such screen is open.
