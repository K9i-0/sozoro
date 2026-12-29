---
title: Workers, Session Messaging & Bots
description: Coordinate running sessions with @mentions, spawn parallel Claude/Codex/Antigravity/Copilot workers, and delegate across projects with personal Bots.
---

Sozoro lets your local coding agents collaborate instead of working in isolated silos—while keeping every process, repository, and credential self-hosted on your own Mac or PC.

## Session messaging (`@` mentions & inbox steering)

Session messaging is enabled on the Bridge Server by default (`BRIDGE_SESSION_MESSAGING=1`). Running sessions can coordinate directly without copy-pasting between rooms:

- **Same-project awareness**: Sessions that share a project root can automatically list running teammates (`list_sessions`), read recent replies without waking them (`read_session`), and send requests or postponed replies (`send_message`, `reply_later`).
- **Cross-project `@` linking**: Type `@` in the chat composer to mention any running session—highlighted in its agent's color (Codex, Claude, Antigravity, or Copilot). Mentioning a session from another project links that pair bidirectionally for the rest of their run; agents cannot browse or message other projects on their own until you name one.
- **Live inbox & steering**: Incoming messages steer straight into an active turn when supported, or wait in the **session inbox bar** above the composer. Tap **Send now** on an individual message or the entire inbox to deliver it immediately, or discard messages you do not need.

To turn session messaging off across the Bridge, toggle it under **Bridge on this Mac > Agents** or start the Bridge with `BRIDGE_SESSION_MESSAGING=0`.

---

## Parallel worker sessions (`start_worker` / `stop_worker`)

Any regular (non-worker) session—or a personal Bot—can spawn parallel **worker sessions** on **Claude**, **Codex**, **Antigravity**, or **GitHub Copilot** (experimental):

- **GitHub Copilot**: To pick it in the app, turn it on in **Settings > Agents > Enabled agents**. That switch alone does not keep sessions and Bots from starting Copilot workers. For that, tell a session or Bot to block Copilot in your worker policy.
- **Git worktree isolation**: Workers can spin up a fresh git worktree (`use_worktree: true`) or run in another allowed project directory so parallel tasks never collide on the same working tree.
- **Single-level hierarchy**: Workers cannot spawn nested workers, preventing runaway recursion. Up to 20 active workers can run concurrently across the Bridge (`BRIDGE_MAX_WORKERS`).
- **Grouped worker cards**: In the **Running** list, workers are tucked neatly inside their parent session's (or Bot's) card as a single status-colored pill summary bar. Tap a pill to jump straight into that worker, or tap the bar to expand all worker cards. Any worker waiting for an approval, question, or error surfaces automatically even while collapsed.
- **Shared worker defaults & auto-close**: Open **Settings > Agents > Shared worker defaults** to set the default model, reasoning effort, and permission mode for Claude, Codex, Antigravity, and Copilot workers—plus **automatically close completed workers** one minute after they mark their assignment complete (`mark_worker_complete`).
- **Per-device notification filter**: Choose **All**, **Needs attention**, or **Off** under **Settings > Notifications > Worker notifications** on each phone or computer so background workers only buzz you when your decision is needed.

---

## Personal Bots & schedules

Personal **Bots** are persistent project coordinators powered by **Codex**, **Antigravity**, or **GitHub Copilot** (experimental). You can create separate Bots for different roles—such as a release manager, an OSS triager, or a multi-repo lead.

### Enabling Bot display

Bots are enabled on the Bridge by default (`BRIDGE_BOTS=1`), and stay hidden on each device until you turn them on:

1. Open **Settings > Bot > Bot display**.
2. Choose **Stories** (a horizontal avatar row above Running sessions; used automatically in multi-pane desktop/iPad layouts) or **Bottom tabs** (a floating **Sessions / Bots** switcher on phones).
3. Tap **+** to create a Bot, pick **Codex**, **Antigravity**, or **GitHub Copilot** (listed once it is on in **Settings > Agents > Enabled agents**), assign one or more projects (or multi-folder projects), and optionally customize its persona and icon (including animated **Codex Pets** or custom images).

### What Bots can do

- **Cross-session status reports**: Ask *"Where did we leave off on the checkout refactor?"* and the Bot reads active and recent sessions in its assigned projects—including Claude, Codex, Antigravity, and Copilot sessions—returning a concise summary with tappable source links.
- **Delegate to Claude, Codex, Antigravity, or Copilot workers**: Ask the Bot to implement a fix, run tests in a new worktree, or follow up with an existing worker. Attach photos or freehand sketches in Bot chat and forward selected images to workers.
- **Approve in place**: Answer permission requests from a Bot's workers directly inside Bot chat or from the main approval queue, and tap linked filenames in Bot summaries to preview files in the worker's worktree.
- **Schedules (recurring & one-shot)**: Switch the Bot composer into **Schedule** mode (or open the Schedules menu) to set up recurring checks and automated prompts scoped to assigned projects.
- **Experimental voice calls**: Talk to Codex Bots live over voice when the Bridge is started with `BRIDGE_BOT_CALLS=1` on a supported Codex account.
