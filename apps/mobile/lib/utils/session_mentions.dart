import 'package:material_ui/material_ui.dart';

import '../models/messages.dart';
import '../theme/provider_style.dart';
import '../widgets/slash_command_sheet.dart';

/// `@` completions for the other running agent sessions, for naming one in
/// a prompt. Sessions of the same project as [currentSessionId] come first;
/// the others show their project in the description. Mentioning a session
/// of another project is what lets the agent address it: the Bridge reads
/// the `@name` in the prompt.
///
/// With [anyProject] false (a Bridge that only delivers within a project),
/// only the sessions of the same project are offered.
///
/// A mention is plain text: the agent reads it and addresses the session
/// with its own `send_message` tool, which resolves names and ids on the
/// Bridge. See docs/session-messaging.md.
///
/// Right after a new or resumed session opens, [sessions] may not contain
/// [currentSessionId] yet until the follow-up `session_list` arrives. Passing
/// [currentProjectPath] / [currentWorkspace] lets peer candidates resolve
/// immediately from the session metadata the screen already has.
List<SlashCommand> sessionMentionCandidates({
  required List<SessionInfo> sessions,
  required String currentSessionId,
  String? currentProjectPath,
  SessionWorkspaceInfo? currentWorkspace,
  bool anyProject = true,
}) {
  SessionInfo? current;
  for (final session in sessions) {
    if (session.id == currentSessionId) current = session;
  }
  final roots = current != null
      ? _projectRoots(current).toSet()
      : _fallbackProjectRoots(
          projectPath: currentProjectPath,
          workspace: currentWorkspace,
        ).toSet();
  if (roots.isEmpty && !anyProject) return const [];
  final others = [
    for (final session in sessions)
      if (session.id != currentSessionId) session,
  ];
  bool sameProject(SessionInfo session) =>
      _projectRoots(session).any(roots.contains);
  final peers = [
    ...others.where(sameProject),
    if (anyProject) ...others.where((session) => !sameProject(session)),
  ];
  if (peers.isEmpty) return const [];

  final labelCounts = <String, int>{};
  for (final peer in peers) {
    final label = sessionMentionLabel(peer).toLowerCase();
    labelCounts[label] = (labelCounts[label] ?? 0) + 1;
  }
  return [
    for (final peer in peers)
      SlashCommand(
        // Two sessions with one name are told apart by the id the Bridge
        // also accepts.
        command: labelCounts[sessionMentionLabel(peer).toLowerCase()]! > 1
            ? '@${sessionMentionLabel(peer)} (${peer.id})'
            : '@${sessionMentionLabel(peer)}',
        description: [
          providerFromRaw(peer.provider).label,
          if (!sameProject(peer)) _projectName(peer),
          if (peer.lastMessage.trim().isNotEmpty)
            peer.lastMessage.trim().replaceAll('\n', ' '),
        ].join(' · '),
        icon: Icons.forum_outlined,
        sessionProvider: providerFromRaw(peer.provider),
      ),
  ];
}

/// The candidates as [ComposerTokenConfig.sessionMentions].
Map<String, Provider?> sessionMentionProviders(List<SlashCommand> candidates) =>
    {for (final c in candidates) c.command: c.sessionProvider};

/// Name a session is addressed by. The Bridge uses the same fallback for
/// sessions without a name.
String sessionMentionLabel(SessionInfo session) {
  final name = session.name?.trim() ?? '';
  if (name.isNotEmpty) return name;
  return '${providerFromRaw(session.provider).value}-${session.id}';
}

/// Candidates whose name contains [query] (the text typed after `@`).
List<SlashCommand> filterSessionMentions(
  List<SlashCommand> candidates,
  String query,
) {
  final q = query.toLowerCase().trim();
  if (q.isEmpty) return candidates;
  return [
    for (final candidate in candidates)
      if (candidate.command.toLowerCase().contains(q)) candidate,
  ];
}

/// Short name of the project a session of another project runs in.
String _projectName(SessionInfo session) {
  final name = session.workspace?.projectName?.trim() ?? '';
  if (name.isNotEmpty) return name;
  final segments = [
    for (final segment in session.projectPath.split(RegExp(r'[/\\]')))
      if (segment.isNotEmpty) segment,
  ];
  return segments.isEmpty ? session.projectPath : segments.last;
}

List<String> _projectRoots(SessionInfo session) {
  final roots = session.workspace?.rootPaths ?? const <String>[];
  return roots.isNotEmpty ? roots : [session.projectPath];
}

List<String> _fallbackProjectRoots({
  String? projectPath,
  SessionWorkspaceInfo? workspace,
}) {
  final workspaceRoots = [
    for (final root in workspace?.rootPaths ?? const <String>[])
      if (root.trim().isNotEmpty) root.trim(),
  ];
  if (workspaceRoots.isNotEmpty) return workspaceRoots;
  final trimmedPath = projectPath?.trim() ?? '';
  return trimmedPath.isNotEmpty ? [trimmedPath] : const [];
}
