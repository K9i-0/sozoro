# GitHub Copilot over ACP

Experimental, best effort. The Bridge runs the user's own GitHub Copilot CLI as
`copilot --acp` and talks to it over the
[Agent Client Protocol](acp-provider-foundation.md). It does not use
`@github/copilot-sdk`. The behavior below was checked against Copilot CLI 1.0.129
on macOS.

In the app, Copilot is off until it is turned on in Settings > Agents > Enabled agents. It
is listed there only while the connected Bridge detects the CLI. While it is off, the app
does not list Copilot sessions and does not ask the Bridge for its models. A Copilot
session that is already running stays in the list of running sessions.

## Setup

1. Install the [GitHub Copilot CLI](https://docs.github.com/en/copilot/how-tos/copilot-cli/set-up-copilot-cli/install-copilot-cli)
   on the Bridge machine, so that `copilot` is on the `PATH` the Bridge runs with.
   `SOZORO_COPILOT_BIN` can name another executable.
2. Sign in with `copilot login`.
3. Restart the Bridge. `npx sozoro-bridge@latest doctor` lists
   `GitHub Copilot CLI` when it is found.

The Bridge announces `copilot_v1` only when `copilot --help` lists `--acp`. AWS ships
an unrelated CLI that is also called `copilot`.

Sessions use the user's Copilot plan. The model list and the recent sessions are read
without a prompt, and opening extra folders or storing a name does not use the model. The
Bridge itself makes three requests to the model: for a handoff note and for a commit
message, both when the user asks for them, and for the name of a new session, which a
setting turns off. A Copilot bot also uses the plan without a new message: for its
scheduled reports, and to report what its workers answered.

The account is the one the Bridge sees. `COPILOT_*`, `GH_TOKEN`, `GITHUB_TOKEN` and
`GH_HOST` keep the Bridge's values in every session, whatever a project sets.
`COPILOT_ALLOW_ALL` is never passed on: with it, Copilot 1.0.129 runs every tool without
asking while it reports `allow_all` as `off`.

## What works

Start, resume with history, stop, interrupt, streaming, images, approvals, questions,
model and reasoning effort, permission modes, slash commands, context usage, recent
sessions including those started in a terminal, and folders outside the project.

| Permission mode | Copilot `mode` | Copilot `allow_all` |
| --- | --- | --- |
| `default` | agent | off |
| `plan` | plan | off |
| `auto` | agent | auto |
| `bypassPermissions` | agent | on |

A session that Copilot itself puts in autopilot is reported as `bypassPermissions`,
because it asks for nothing. When the mode changes, `allow_all` is set to `off` first, so
that a failure in between never leaves more allowed than both the previous and the
requested mode (switching out of `plan` can stop at `default` if turning `allow_all` on
fails), and the Bridge checks what Copilot reports afterwards. A message that arrives during a mode change waits for it.
When the change fails and leaves the session looser than the mode chosen, the Bridge
rejects the message before recording it, so the client can send it again. The same goes
for editing a queued message or sending it at once: it stays as it was, and is not sent
while such a change waits. Once the failure has been reported, messages run in the mode
the session still has.

Copilot restores the mode of a resumed session, `bypassPermissions` included, unless the
client asks for another one. If Copilot cannot switch to that mode, the session starts
only in one that is at least as strict. Resuming a session that is still running can make
it stricter but never looser, since that would approve what it is waiting for. If it
cannot be made that strict, the resume fails and the session goes on in the mode it had,
or in a stricter one if only part of the change went through.

"Always allow" is Copilot's own. It covers the command name (every `touch`, say)
until the session ends.

### Slash commands

The command list has what Copilot announces over ACP: 36 commands with 1.0.129, plus skills.
ACP leaves out the other names of these commands, so the Bridge adds them, each only while its
command is announced and nothing else has that name: `/goal` (`/autopilot`), `/loop`
(`/every`), `/yolo` (`/allow-all`), `/cd` (`/cwd`), `/models` (`/model`) and `/sessions`
(`/session`). The Bridge sends the announced name, and the chat shows what was typed.

The remaining commands of `copilot help commands`, such as `/diff`, `/fork`, `/rewind` or
`/clear`, belong to the terminal. Copilot does not refuse them over ACP: their text goes to
the model. An announced name is the only reliable sign that a command will run, so the
Bridge offers no others.

- `/goal` and `/autopilot` set `allow_all` to `on` without asking, and it stays on when the
  objective is reached. The app shows `bypassPermissions`. `/goal off`, or another permission
  mode, turns the approvals back on.
- A schedule (`/loop`, `/every`, `/after`) lasts until the Copilot process ends. ACP can
  neither list nor stop one. Its runs belong to no prompt, so the Bridge does not show them as
  a turn and the stop button does not reach them. Stop the session to end them.

### Commit messages

A Bridge that advertises `copilot_commit_messages_v1` writes the message of a commit in a
Copilot session (`git_commit` with `autoGenerate`). It starts a `copilot` process of its
own, with the staged diff on standard input (`-p` ignores standard input, and an argument
has a size limit). It uses the model of the session with the lightest effort that model
has out of `none`, `minimal` and `low`. The process gets no tools and no custom
instructions, and runs in an empty temporary folder, so that nothing in the diff or in the
project can make it act.

The CLI stores every conversation, this one too, and has no option against it. The Bridge
therefore picks the session ID and deletes that session afterwards, also when no message
came back. ACP cannot delete a session. `session.delete` is a method of the CLI's server
mode (`copilot --headless --stdio`), the interface of GitHub's
[Copilot SDK](https://docs.github.com/en/copilot/how-tos/copilot-sdk); the Bridge speaks
it directly, without the SDK. If it fails, the conversation stays in the list of recent
sessions, and the commit goes on.

### Names

New sessions get a generated name; see [session-titles.md](session-titles.md#copilot).

ACP cannot rename a session. The Bridge sends Copilot's own `/rename <name>` as a prompt,
which Copilot runs without calling a model and leaves out of the conversation. The answer
is not shown. The prompt would cancel a running turn, so the name is stored once no turn
runs and no message waits; until then only the Bridge knows it. For a session that is not
running, and for one that ends before its name is stored, the Bridge opens the
conversation in a process of its own, renames it and closes it again, one at a time. `copilot_rename_v1`
announces that `rename_session` works for sessions that are not running.

Copilot refuses double quotes, control characters and more than 100 characters, so the
Bridge replaces the quotes and shortens the name. A `/rename` the user types in the chat
changes the name in the session list too.

### Plan usage

While Copilot is turned on in the app, the usage display shows how much of the plan's
monthly budget is used and when it resets, in AI credits or premium requests, whichever
the plan is billed in. A plan without a limit shows nothing.

ACP has no method for this: `/usage` sent over ACP answers with the current session only,
and the documented REST API reports what was used but not what the plan includes. The
Bridge asks the CLI's server mode (see above) for `account.getQuota`, which GitHub
[documents for its SDK](https://docs.github.com/en/copilot/how-tos/copilot-sdk/features/usage-and-billing#account-quota-and-premium-interactions)
and takes `premium_interactions` from the answer. The types of SDK 1.0.34 mark the method
as experimental, so an answer the Bridge does not know shows nothing. No prompt is sent,
no session is stored, and the Bridge never handles the sign-in: the CLI uses its own.

The app names Copilot in `get_usage.includeProviders` only while it is turned on, because
a reading starts the CLI. A reading is reused for 15 minutes, or for one minute after a
tap on refresh, and nothing runs on a timer in the Bridge. The result is the `month`
window of a `usage_result` entry. An older Bridge ignores `includeProviders`, and an older
app never sends it, so neither needs a capability.

### Cost of a conversation

The bar above the chat shows what the conversation has cost so far, in AI credits and in
dollars. GitHub's price is
[0.01 USD for one credit](https://docs.github.com/en/copilot/concepts/billing-and-usage/individuals/billing).
Credits come first because a plan includes a number of them, so the amount is not
necessarily an extra charge.

ACP does not report it. When a turn has ended and no message waits, and once after a
resume, the Bridge sends Copilot's own `/usage` as a prompt and takes the total from the
line `Requests: 0.12 AI Credits (9s)`. Copilot answers within milliseconds, calls no model
and stores nothing, and the answer is not shown. It includes sub-agents and everything
from before a resume. The total goes into `aiCredits` of the settings snapshot; an older
app ignores it. The line is text and not an interface, so any other wording shows no cost:
a plan billed in premium requests, a total that Copilot marks as partial, or a later
format. If no answer comes within 15 seconds, the session shows no cost and does not ask
again, because a message would have to wait each time. Checked with CLI 1.0.129.

The CLI's server mode has `session.usage.getMetrics`, which gives the same total as a
number. It has to open the conversation in a second process first, and doing that while
the session was running added entries to its stored history. So it is not used here; for
conversations that are not running it would work.

## Limitations

- Autopilot is not offered as a permission mode (see [slash commands](#slash-commands) for
  `/goal`), `acceptEdits` does not exist, and there is no rewind, fork
  or sandbox setting.
- Only images are sent inside the message. Other files are
  [kept on the Bridge](chat-file-attachments.md) and opened by path.
- Bots cannot make voice calls on Copilot; that takes Codex.
- The session and weekly rate limits that the terminal's `/usage` lists are not shown:
  `account.getQuota` does not report them.
- The cost of a conversation is only known while its session runs, and is not split by turn.
- A name can be replaced but not removed: `/rename` needs one. The app takes no empty
  name for a Copilot session. Naming a session that is not running makes it the most
  recent one in the list.
- A resumed session shows the last 100 history entries, and no images the user had sent.
- The transcript of a resumed session has no images and no slash commands, because Copilot
  does not replay them, and compactions are not marked. An objective comes back as a message
  "Autopilot objective: …".
- `namedOnly` lists no Copilot sessions: ACP does not say which titles a user chose.
- Not verified on Windows or Linux.

## Working with other agents

While the Bridge announces `copilot_sozoro_tools_v1`, Copilot takes part wherever
Antigravity does:

- A session has the Bridge's own tools: it lists, reads and messages other sessions, starts
  workers, and asks the user without waiting. See [session messaging](session-messaging.md).
- A session or a bot can start it as a worker, in `auto` unless the
  [worker settings](bot.md#ワーカーの共通設定と個別指定) say otherwise.
- A bot can run on it, with Copilot's own tools in `auto`, or without approvals when the bot
  is set to that. What Copilot does not approve itself is refused: a bot has nobody to ask.
  A temporary conversation (a summary, a shared or scheduled report) has nothing but the
  tools the Bridge gives it. Copilot is then started with `--available-tools`,
  `--disable-builtin-mcps` and `--no-custom-instructions`, so it has no shell and reads no
  files.

The [worker policy](worker-policy.md) applies to Copilot too: it can be blocked as a worker,
and a session gets the policy after its first message. The Bridge removes it from the history
and the title, but Copilot's own terminal shows it. An ACP resource would stay out of both,
but Copilot stores it as a file and the model may not read it. `get_worker_context` lists the usage of the plan only if an
app has asked for it.

A message from another session, or an addition to a worker's request, joins the running turn
only if the model reads it there. Copilot confirms it earlier and drops it when the turn ends
or is stopped first. The Bridge therefore waits for the next model call and otherwise puts
the message back in the inbox, or reports the addition as refused. If the session is closed
first, the sender is told.

The tools are an MCP server passed to `session/new`, and again to `session/load`. The Bridge
approves a call by itself only if it came to that server, names a tool the Bridge offered,
and was not made by a sub-agent. Everything else follows the permission mode, except that
the tools a bot needs a decision for are never approved this way. `BRIDGE_SESSION_MESSAGING_EXCLUDE_ANTIGRAVITY` does not concern Copilot.

An app without this support shows a Copilot bot, and leaves its Copilot settings as they are.
An older Bridge can still read `workers.json`, where Copilot has a key of its own, but it
forgets the Copilot workers when it saves the file. It would run a Copilot bot on
Antigravity, so the registry has these bots under a key of their own, with a copy in
`copilot-bots.json` because it drops that key: they rest while it runs, and come back with
the next update.

## Transcript

The transcript view and a handoff from Copilot use what the CLI reports over ACP. The Bridge
keeps every message of a running session, up to 5,000 (`SessionInfo.acpTranscript`). A
resumed session starts with the whole stored conversation, because `session/load` replays
all of it, also the part before a compaction.

`readCopilotTranscript` reads a stored conversation without resuming it: a second CLI process
loads the session, and is stopped once the replay is complete. The Bridge uses it for the older
messages of a session that has more than 5,000. If the two parts do not fit together, which
slash commands can cause, only the messages the Bridge holds are shown. With Copilot 1.0.129
this takes about two seconds, costs no AI credits, and changes nothing in the stored session,
even while another process has it open.

Copilot also writes `session-state/<id>/events.jsonl`. The Bridge does not read it: the format
is not documented, and ACP gives the same conversation.

## Behavior the adapter works around

| Copilot CLI | Bridge |
| --- | --- |
| A second `session/prompt` cancels the running turn | A message sent during a turn uses Copilot's `_session/steering` extension, or waits for the end of the turn when it cannot be added. Messages go out one at a time, in order |
| A slash command added to a running turn is not run, its text goes to the model | It waits for the end of the turn |
| A turn that ends before the model has read a steered message loses it, although it was confirmed as `injected`. A denial ends the turn at once, so this is easy to run into | They are sent as the next prompt. `usage_update`, which starts every model call, shows what has been read |
| A message steered right after a denial can keep the turn from ever ending | Nothing is steered after a denial; the reason typed for it becomes the next prompt |
| Sub-agents write into the session of the agent that started them, several at a time, marked with `_meta["github.com/copilot"].agentId` | Their text is left out; the agent reads it with a tool, and that result is shown. Their conversations can be opened from the card of the call that started them ([subagent-transcripts.md](subagent-transcripts.md)). Their tool calls are shown, and their approvals asked, like any other |
| One tool call can ask several times in a row, for a path and then for the command, under the same id | Later requests get an id of their own, because clients ignore one they have answered |
| Denying one of several parallel calls ends them all, without closing their requests | The Bridge closes the remaining approvals |
| `--add-dir` and the `additionalDirectories` of `session/new` have no effect in ACP mode | Before the first message the Bridge sends `/add-dir "<folder>"` as a prompt for each folder outside the project. Copilot runs it without calling a model and leaves it out of the conversation; the answer is not shown. Reading there then needs no approval, like in the project, while edits and commands still ask. If the CLI does not announce the command or refuses a folder, a new session does not start, and a resumed one starts and says so |
| The added folders are not stored with the session | Every resume adds the folders of the session's project again. Folders chosen for one session only are not remembered: unless the client sends them with the resume, Copilot asks before it reads there |
| Effort levels are reported for the current model only | An empty session is switched through all models once, and again when a client asks more than 10 minutes later. This does not change the user's defaults |
| A new session reports the user's default model, and moves to `auto` on the first prompt unless a model was set | A model the client asks for is always set, even when it is the one reported. Without one, Copilot's choice stands |
| Token counts are totals since the CLI process started, and a cancelled turn repeats the last ones | The Bridge reports the difference for each turn, and none for a cancelled one. Tokens that Copilot adds to its totals only later count for the turn that reports them |
| The input count includes the tokens read from the cache | The Bridge reports the two apart, as for Claude |
| An MCP server in the user's own settings replaces one of the same name from the client | The Bridge's server is called `sozoro-` and eight random hex digits, different in every process. The chat shows its tools as `mcp__sozoro__<tool>` |
| The approval request for an MCP tool names the tool but not its server | The server is taken from the title of the tool call with the same id |
| `Info: …` status lines arrive as agent messages | The two that repeat what the chat already shows are dropped |
| The `cwd` filter of `session/list` compares strings, so symlinked folders are missed | The Bridge lists everything and compares resolved paths |

`_session/steering` is an extension announced in `_meta.steering` of the `initialize`
response, not part of ACP. Recheck this table when the CLI changes.

## Code

- `apps/mobile/lib/models/provider_descriptor.dart`: what the app offers for Copilot
- `packages/bridge/src/copilot-cli.ts`: executable, detection and environment
- `packages/bridge/src/copilot-config.ts`: settings and permission modes
- `packages/bridge/src/copilot-process.ts`: one session
- `packages/bridge/src/copilot-sessions.ts`: models, recent sessions and stored conversations
- `packages/bridge/src/copilot-assist.ts`: one answer without tools, for commit messages
- `packages/bridge/src/copilot-server.ts`: requests to the CLI's server mode
- `packages/bridge/src/copilot-usage.ts`: the plan's usage
- `packages/bridge/src/copilot.test.ts`, `copilot-bridge.test.ts`,
  `workers/copilot-workers.test.ts`: tests against stand-ins for the CLI
