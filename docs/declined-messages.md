# Declined messages

When a model declines a message, the app shows the error with three buttons:

- **Edit** opens the message, and sends the new text in place of the declined one.
- **Switch model** asks for a model and sends the message again to it.
- **Hand off** passes the session to another agent, with the message filled in as the instruction.

## How the Bridge knows

The Bridge sends the existing `error` message with the `errorCode` `request_refused`. It relies on
what each agent reports, never on the text of the answer:

| Agent | Signal |
| --- | --- |
| Claude | an assistant message with `error` and the `stop_reason` `refusal` |
| Codex | `codexErrorInfo` of `cyberPolicy`, `bioPolicy` or `misalignmentPolicyViolation` |
| Copilot, Antigravity | the ACP `stopReason` `refusal` |

ACP defines `refusal`, but neither Copilot nor Antigravity has been seen to send it. Their part is
tested with simulated answers only.

## Sending again

Claude and Codex go back to before the declined message (`edit_message`, see
[interrupt-retract.md](interrupt-retract.md)), so it is not part of the conversation any more. ACP
agents cannot go back, so there the message is sent as a new one.

`edit_message` restarts Claude. This has two effects:

- Commands in the background end. The app says so and lets the user decide first.
- The restart takes over the settings in use. It waits up to 15 seconds for a change that Claude has
  not confirmed yet, or the message would go to the old model again.

Switch model sends the message only after the Bridge has confirmed the new model. If the user has to
agree to stopping work, the model changes only after that.

The buttons go away with the next message of the user, because sending the declined one again would
remove it. The app checks this once more right before it sends. An edited text that could not be sent
goes to the composer.

## Limits

- The provider's history does not say that a message was declined. After a restart of the Bridge the
  buttons are gone; the message can still be edited with the pencil.
- A message with images cannot be sent again. Hand off passes on its text only.

## Compatibility

- An older app shows `request_refused` like any other error.
- An older Bridge sends the error without this code, and the app shows it without buttons.
- Edit and Switch model appear only if the Bridge supports `edit_message` or runs an ACP agent, and
  Hand off only if it supports handing over.
