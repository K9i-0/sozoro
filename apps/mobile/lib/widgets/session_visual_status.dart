import '../models/messages.dart';

enum SessionPrimaryStatus { working, waiting, needsYou, ready }

class SessionVisualStatus {
  final SessionPrimaryStatus primary;
  final String label;
  final String? detail;
  final bool showPlanBadge;
  final bool animate;

  const SessionVisualStatus({
    required this.primary,
    required this.label,
    this.detail,
    required this.showPlanBadge,
    required this.animate,
  });
}

extension SessionVisualStatusInfo on SessionInfo {
  SessionVisualStatus get visualStatus => sessionVisualStatusFor(
    rawStatus: status,
    waitingForBackground: waitingForBackground,
    permissionMode: effectivePermissionMode,
    planMode: resolvedPlanMode,
    pendingPermission: pendingPermission,
  );
}

SessionVisualStatus sessionVisualStatusFor({
  bool waitingForBackground = false,
  required String rawStatus,
  String? permissionMode,
  bool planMode = false,
  PermissionRequestMessage? pendingPermission,
}) {
  final showPlanBadge = planMode || permissionMode == PermissionMode.plan.value;

  if (pendingPermission != null) {
    final detail = switch (pendingPermission.toolName) {
      'ExitPlanMode' => 'Review plan',
      'AskUserQuestion' =>
        pendingPermission.isQuestionApproval
            ? 'Approve tool call'
            : 'Answer question',
      'McpElicitation' =>
        pendingPermission.isQuestionApproval
            ? 'Approve tool call'
            : pendingPermission.isQuestionPrompt
            ? 'Answer question'
            : 'Answer MCP request',
      'Permissions' => 'Grant permissions',
      _ => 'Approve ${pendingPermission.toolName}',
    };
    return SessionVisualStatus(
      primary: SessionPrimaryStatus.needsYou,
      label: 'Needs You',
      detail: detail,
      showPlanBadge: showPlanBadge,
      animate: true,
    );
  }

  return switch (rawStatus) {
    'running' when waitingForBackground => SessionVisualStatus(
      primary: SessionPrimaryStatus.waiting,
      label: 'Waiting',
      showPlanBadge: showPlanBadge,
      animate: false,
    ),
    'starting' || 'running' => SessionVisualStatus(
      primary: SessionPrimaryStatus.working,
      label: 'Working',
      showPlanBadge: showPlanBadge,
      animate: true,
    ),
    'compacting' => SessionVisualStatus(
      primary: SessionPrimaryStatus.working,
      label: 'Working',
      detail: 'Cleaning up context',
      showPlanBadge: showPlanBadge,
      animate: true,
    ),
    'waiting_approval' => SessionVisualStatus(
      primary: SessionPrimaryStatus.needsYou,
      label: 'Needs You',
      showPlanBadge: showPlanBadge,
      animate: true,
    ),
    _ => SessionVisualStatus(
      primary: SessionPrimaryStatus.ready,
      label: 'Ready',
      showPlanBadge: showPlanBadge,
      animate: false,
    ),
  };
}
