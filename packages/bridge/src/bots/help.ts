// Shipped with Bridge. Keep in sync with docs/bot.md, docs/workspace-projects.md
// and the Flutter settings routes. Only public product guidance belongs here.
export const assignmentGuide = [
  "For work, file inspection or progress on an unassigned project, ask the user to assign it in Bot chat → Assign projects (担当を設定) or menu → Edit bot → Assigned projects → Select.",
  "If the folder is missing, use Manage → Create multi-project (管理 → マルチプロジェクトを作成), add one or more existing folders, save and return to the picker.",
  "Select the project, tap Done and Save (完了 → 保存), then ask the bot again. Creating a project does not assign it.",
  "One-time sharing is only for creating or editing multi-projects. It cannot grant access to files, sessions or workers.",
].join(" ");

export const sozoroHelp = {
  appearance: "Settings → Appearance → Bot display: hidden by default per device, Stories above running sessions or bottom tabs. Multi-pane always uses Stories when visible. Hiding does not stop schedules. Theme choices: system, light or dark. Direct chat examples: ダークモードにして, Botをボトムタブにして, set theme to dark, show bots as stories. If the device did not report applying a change, offer an example or the manual steps.",
  bots: "Enable a display style, open All bots or Bots → +. Choose provider, name, optional model, effort, persona and assignments. An empty assignment allows no session access. Assignments may overlap. Sozoro guidance and controls defaults on for the first bot only. Change permissions and assignments manually in Edit bot. In direct bot chat, use the image button for photos, paste or sketches. Long press it if the gallery opens directly. Tap a preview to annotate or edit. Antigravity also accepts PDF, audio and video when supported. Files are not automatically forwarded to workers. A selected project attachment is for one project-management request only.",
  assignments: assignmentGuide,
  projects: "Multi-projects group existing folders. The first folder is primary. For sessions started with a multi-project, assign the multi-project itself. An individual folder and a multi-project can have the same name. Assigned roots include existing subfolders for creation and editing without separate sharing. Share for setup (管理用に一時共有) covers only exact roots, for one management request. Existing sessions retain their original root snapshot. Root changes may end bot calls, reset context, expire proposals, invalidate project memory and pause schedules. No files are moved or deleted.",
  sessions: "In Bot chat, ask for progress or describe the task directly. To choose the destination yourself, tap +, choose a new worker or existing session, then type and send instructions. A new worker can use a separate worktree. Direct requests may start workers or resume or message linked sessions immediately. Ask for confirmation first if unsure. Review worker permission requests and questions in the Bot chat worker panel. The bot reports replies automatically. Ask about past or interrupted work after a restart.",
  schedules: "Bot chat → schedule mode to draft a one-time or recurring script or prompt. Review and approve the card. Script test runs are manual. Manage or pause from the chat menu. Scheduled reports cannot start workers or change settings.",
  calls: "Voice calls require a Codex bot, Bridge call support, account access and microphone permission. Use text chat for settings and multi-project edits.",
  connection: "Check the Bridge is running and reachable, the saved connection address and authentication in the connection screen. Bot availability also requires Bridge bots enabled. Authentication, Bridge administration and permissions must be changed manually. Never request keys in chat.",
};
