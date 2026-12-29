---
title: Workflow & Features
description: One-tap approvals, parallel workers & personal Bots, session messaging, Git diff line comments, worktrees, GitHub Issues/PRs, and offline queueing.
---

Key workflows that make Sozoro a complete mobile-first, self-hosted ADE across your phone, iPad, and Mac.

## Parallel workers, session messaging, and personal Bots

Let your local agents coordinate and divide work across Codex, Claude, Antigravity, and GitHub Copilot:

- **Session messaging (`@` mentions)**: Mention any running session with `@name`—even in another project—so agents can inspect progress (`read_session`), exchange messages (`send_message`), or steer waiting inbox items into a live turn.
- **Parallel worker sessions**: Sessions and Bots can launch Claude, Codex, Antigravity, or Copilot workers in isolated git worktrees (`start_worker`). Workers group cleanly inside their parent card as status-colored pills, automatically surfacing any worker waiting on your approval.
- **Personal Bots & schedules**: Enable **Stories** or **Bottom tabs** under **Settings > Bot** to keep persistent Codex, Antigravity, or Copilot Bots that summarize multi-session progress, delegate work to Claude/Codex/Antigravity/Copilot workers, run recurring schedules, and support optional voice calls (Codex Bots only).

See the dedicated [Workers, Session Messaging & Bots guide](/docs/bots-and-workers/) for setup and configuration details.

## One-tap approvals & live activity

Whenever an agent waits to run a shell command, edit a file, invoke an MCP tool, or confirm an implementation plan, an **approval card** surfaces at the top of your session list.

- Process pending approvals across multiple concurrent sessions in a single tap without switching rooms.
- Watch live thinking previews, active tool calls, and background tasks in the **live activity bar** at the bottom of chat.
- Review **Session Recap** cards for concise summaries after longer runs.

## Git diff review, line comments, and worktrees

Inspect everything your agents changed before committing—right from your phone or desktop.

- **Code & image diffs**: Syntax-highlighted code diffs and pinch-to-zoom visual image diffs.
- **Line-level AI review comments**: Annotate multiple lines across changed files and send them together as a single review prompt.
- **Git actions**: Stage, commit, push, and revert directly from the app.
- **Git worktree isolation**: Spin up a dedicated worktree per session so parallel agents never collide on the same working tree.

## GitHub Issues & PRs

Browse open **GitHub Issues and Pull Requests** for your repository (including CI check status and Draft indicators) and launch a pre-contextualized agent session in one tap.

## Offline & usage-limit queueing

- **Offline queue**: Prompts sent while offline stay queued locally and send automatically when your connection returns.
- **Usage-limit queue**: Queue follow-up prompts when hitting a 5-hour or weekly quota so they fire once limits reset.
- **Delta catch-up**: Missed streaming tokens recover cleanly after reconnecting.

## Multi-pane workspace, media, and fast input

- **Three-pane layout (Mac / iPad / Linux / Windows)**: Keep sessions, chat, file explorer, and Git diffs open side by side.
- **Built-in media**: Inspect Codex Imagegen and Antigravity images in chat or the unified gallery, scrub MP4/MOV videos, and listen to WAV/MP3 audio in-app.
- **Mobile input boosters**: Voice dictation, freehand sketch attachments, `@` file-path completions, Markdown helpers, and LaTeX math preview.
