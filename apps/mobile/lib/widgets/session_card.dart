import 'package:material_ui/material_ui.dart';

import '../features/bots/bot_list.dart';
import '../l10n/app_localizations.dart';
import '../models/messages.dart';
import '../theme/app_theme.dart';
import '../theme/provider_style.dart';
import '../utils/command_parser.dart';
import 'adaptive_context_menu.dart';
import 'codex_environment_summary.dart';
import 'plan_detail_sheet.dart';
import 'pin_toggle_button.dart';
import 'session_visual_status.dart';
import 'session_card/status_accent.dart';
import 'session_card/status_dot.dart';
import 'session_card/header_widgets.dart';
import 'session_card/approval_areas.dart';
import 'session_card/ask_user_area.dart';
import 'session_card/settings_summary.dart';
export 'session_card/recent_session_card.dart';

/// Card for a currently running session
class RunningSessionCard extends StatefulWidget {
  final SessionInfo session;

  /// Embedded lists supply their own status and actions. Keep the session
  /// appearance without pin, navigation links or standalone approval controls.
  final ({Widget status, Widget? footer})? embedded;
  final String? projectNameOverride;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final ValueChanged<Offset?>? onShowActions;
  final void Function(String toolUseId, {bool clearContext})? onApprove;
  final ValueChanged<String>? onApproveAlways;
  final void Function(String toolUseId, {String? message})? onReject;
  final void Function(String toolUseId, String result)? onAnswer;
  final VoidCallback? onStop;
  final bool isUnseen;
  final bool isSelected;
  final bool isPinned;

  /// Fills the top of the frame it shares with the workers of the session,
  /// instead of being a card of its own.
  final bool isGroupParent;
  final VoidCallback? onTogglePinned;
  final VoidCallback? onRename;

  const RunningSessionCard({
    super.key,
    required this.session,
    this.embedded,
    this.projectNameOverride,
    required this.onTap,
    this.onLongPress,
    this.onShowActions,
    this.onApprove,
    this.onApproveAlways,
    this.onReject,
    this.onAnswer,
    this.onStop,
    this.isUnseen = false,
    this.isSelected = false,
    this.isPinned = false,
    this.isGroupParent = false,
    this.onTogglePinned,
    this.onRename,
  });

  @override
  State<RunningSessionCard> createState() => _RunningSessionCardState();
}

class _RunningSessionCardState extends State<RunningSessionCard> {
  late final TextEditingController _planFeedbackController;
  String? _activePlanToolUseId;

  @override
  void initState() {
    super.initState();
    _planFeedbackController = TextEditingController();
  }

  @override
  void dispose() {
    _planFeedbackController.dispose();
    super.dispose();
  }

  void _syncPlanApprovalState(PermissionRequestMessage? permission) {
    final toolUseId = permission?.toolUseId;
    if (_activePlanToolUseId == toolUseId) return;
    _activePlanToolUseId = toolUseId;
    _planFeedbackController.clear();
  }

  String? _extractPlanText(PermissionRequestMessage permission) {
    final raw = permission.input['plan'];
    if (raw is String && raw.trim().isNotEmpty) {
      return raw;
    }
    return null;
  }

  Future<void> _openPlanSheet(PermissionRequestMessage permission) async {
    final originalText = _extractPlanText(permission);
    if (originalText == null || !mounted) return;
    await showPlanDetailSheet(context, originalText);
  }

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    final appColors = Theme.of(context).extension<AppColors>()!;
    final isCodexSession = session.provider == Provider.codex.value;
    final visualStatus = session.visualStatus;
    final statusDetail = visualStatus.detail;
    // The status follows the main turn only; background work (agents, shells,
    // monitors, Codex terminals/subagents) gets its own counts, drawn in the
    // running color so a Ready or Working session shows live background work.
    final subagentBadgeCount = session.backgroundAgentCount;
    final backgroundBadgeCount =
        session.backgroundTaskCount - session.backgroundAgentCount;
    final backgroundWorkColor = appColors.statusRunning;
    final isReadyUnseen =
        visualStatus.primary == SessionPrimaryStatus.ready && widget.isUnseen;
    final statusColor = switch (visualStatus.primary) {
      SessionPrimaryStatus.working => appColors.statusRunning,
      SessionPrimaryStatus.waiting => appColors.statusIdle,
      SessionPrimaryStatus.needsYou => appColors.statusApproval,
      SessionPrimaryStatus.ready =>
        isReadyUnseen
            ? Theme.of(context).colorScheme.onSurface
            : appColors.statusIdle,
    };

    final permission = widget.embedded == null
        ? session.pendingPermission
        : null;
    final hasPermission = permission != null;
    final queuedInput = session.queuedInput;
    final isPlanApproval =
        hasPermission && permission.toolName == 'ExitPlanMode';
    final isToolSuggestion = hasPermission && permission.isToolSuggestion;
    final hasQuestionPrompt = hasPermission && permission.usesAskUserUi;
    if (isPlanApproval) {
      _syncPlanApprovalState(permission);
    } else {
      _syncPlanApprovalState(null);
    }
    final projectName = widget.projectNameOverride ?? session.projectName;
    final provider = providerFromRaw(session.provider);
    final providerStyle = providerStyleFor(context, provider);
    final agentLabel = formatSessionAgentLabel(
      session.agentNickname,
      session.agentRole,
    );
    final sessionName = session.name?.trim();
    final hasName = sessionName != null && sessionName.isNotEmpty;
    final displayMessage = formatCommandText(
      session.lastMessage.replaceAll(RegExp(r'\s+'), ' ').trim(),
    );
    final showSecondaryMessage = displayMessage.isNotEmpty;
    final colorScheme = Theme.of(context).colorScheme;
    final isWorktree = session.worktreePath != null;
    final isCompacting = session.status == 'compacting';
    final isGroupParent = widget.isGroupParent;
    final cardMargin = isGroupParent
        ? EdgeInsets.zero
        : const EdgeInsets.symmetric(vertical: 3);
    final borderRadius = isGroupParent
        ? const BorderRadius.vertical(
            top: Radius.circular(sessionGroupBorderRadius),
          )
        : BorderRadius.circular(sessionCardBorderRadius);
    final card = Stack(
      children: [
        Card(
          margin: cardMargin,
          elevation: 0,
          color: colorScheme.surfaceContainerHigh,
          shape: RoundedRectangleBorder(
            borderRadius: borderRadius,
            side: widget.isSelected
                ? BorderSide(
                    color: statusColor.withValues(alpha: 0.95),
                    width: 2.2,
                  )
                : isGroupParent
                ? BorderSide.none
                : BorderSide(
                    color: colorScheme.outlineVariant.withValues(alpha: 0.45),
                  ),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: widget.onTap,
            onLongPress: widget.onShowActions == null
                ? widget.onLongPress
                : null,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _RunningSessionCardHeader(
                  sessionId: session.id,
                  trailing: widget.embedded?.status,
                  sessionName: hasName ? sessionName : null,
                  visualStatus: visualStatus,
                  statusDetail: statusDetail,
                  statusColor: statusColor,
                  isReadyUnseen: isReadyUnseen,
                  isPinned: widget.isPinned,
                  onTogglePinned: widget.onTogglePinned,
                  onRename: widget.onRename,
                  onStop: widget.onStop,
                  hasBottomSection: hasPermission,
                ),
                // Approval area (shown when waiting for permission)
                if (hasPermission)
                  isCodexSession
                      ? (isPlanApproval
                            ? SessionCardCodexPlanApprovalArea(
                                statusColor: statusColor,
                                canOpenPlan:
                                    _extractPlanText(permission) != null,
                                onOpenPlan: () => _openPlanSheet(permission),
                                onApprove: () => widget.onApprove?.call(
                                  permission.toolUseId,
                                  clearContext: false,
                                ),
                                onReject: () =>
                                    widget.onReject?.call(permission.toolUseId),
                              )
                            : isToolSuggestion
                            ? SessionCardToolSuggestionArea(
                                permission: permission,
                                statusColor: statusColor,
                                onTap: widget.onTap,
                              )
                            : hasQuestionPrompt
                            ? SessionCardAskUserArea(
                                permission: permission,
                                statusColor: statusColor,
                                preferQuestionIds: isCodexSession,
                                onAnswer: (result) => widget.onAnswer?.call(
                                  permission.toolUseId,
                                  result,
                                ),
                                onTap: widget.onTap,
                              )
                            : SessionCardToolApprovalArea(
                                permission: permission,
                                statusColor: statusColor,
                                isCodex: isCodexSession,
                                onApprove: () => widget.onApprove?.call(
                                  permission.toolUseId,
                                  clearContext: false,
                                ),
                                onApproveAlways: widget.onApproveAlways == null
                                    ? null
                                    : () => widget.onApproveAlways!(
                                        permission.toolUseId,
                                      ),
                                onReject: () =>
                                    widget.onReject?.call(permission.toolUseId),
                              ))
                      : switch (permission.toolName) {
                          'AskUserQuestion' || 'McpElicitation'
                              when hasQuestionPrompt =>
                            SessionCardAskUserArea(
                              permission: permission,
                              statusColor: statusColor,
                              preferQuestionIds: isCodexSession,
                              onAnswer: (result) => widget.onAnswer?.call(
                                permission.toolUseId,
                                result,
                              ),
                              onTap: widget.onTap,
                            ),
                          'ExitPlanMode' => SessionCardPlanApprovalArea(
                            statusColor: statusColor,
                            planFeedbackController: _planFeedbackController,
                            canOpenPlan: _extractPlanText(permission) != null,
                            onOpenPlan: () => _openPlanSheet(permission),
                            onApprove: () => widget.onApprove?.call(
                              permission.toolUseId,
                              clearContext: false,
                            ),
                            onApproveClearContext: () => widget.onApprove?.call(
                              permission.toolUseId,
                              clearContext: true,
                            ),
                            onKeepPlanning: () {
                              final feedback = _planFeedbackController.text
                                  .trim();
                              widget.onReject?.call(
                                permission.toolUseId,
                                message: feedback.isNotEmpty ? feedback : null,
                              );
                              _planFeedbackController.clear();
                            },
                          ),
                          _ => SessionCardToolApprovalArea(
                            permission: permission,
                            statusColor: statusColor,
                            isCodex: isCodexSession,
                            onApprove: () => widget.onApprove?.call(
                              permission.toolUseId,
                              clearContext: false,
                            ),
                            onApproveAlways: () => widget.onApproveAlways?.call(
                              permission.toolUseId,
                            ),
                            onReject: () =>
                                widget.onReject?.call(permission.toolUseId),
                          ),
                        },
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    12,
                    hasPermission ? 7 : 1,
                    12,
                    8,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (agentLabel != null) ...[
                        SessionAgentLabel(label: agentLabel),
                        const SizedBox(height: 3),
                      ],
                      if (showSecondaryMessage) ...[
                        Text(
                          displayMessage,
                          style: TextStyle(
                            fontSize: 12.5,
                            height: 1.32,
                            color: colorScheme.onSurfaceVariant,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 5),
                      ] else if (!hasPermission) ...[
                        const SizedBox(height: 2),
                      ],
                      _RunningSessionCardMetaRow(
                        session: session,
                        embedded: widget.embedded != null,
                        projectName: projectName,
                        provider: provider,
                        providerStyle: providerStyle,
                        isCodexSession: isCodexSession,
                        inboxCount: session.sessionInbox?.items.length,
                        queuedInput: queuedInput,
                        subagentBadgeCount: subagentBadgeCount,
                        backgroundBadgeCount: backgroundBadgeCount,
                        terminalCount: session.terminalCount,
                        backgroundWorkColor: backgroundWorkColor,
                        isCompacting: isCompacting,
                        isWorktree: isWorktree,
                      ),
                      if (widget.embedded?.footer case final footer?) ...[
                        const SizedBox(height: 4),
                        footer,
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        if (isGroupParent && !widget.isSelected)
          Positioned.fill(
            child: _GroupParentEdges(
              borderRadius: borderRadius,
              color: colorScheme.outlineVariant,
            ),
          ),
        Positioned(
          left: cardMargin.left,
          top: cardMargin.top,
          bottom: cardMargin.bottom,
          width: isGroupParent
              ? sessionGroupBorderRadius
              : sessionCardAccentWidth,
          child: SessionCardStatusAccentLayer(
            topRadius: isGroupParent
                ? sessionGroupBorderRadius
                : sessionCardBorderRadius,
            bottomRadius: isGroupParent ? 0 : sessionCardBorderRadius,
            color: statusColor,
            animate: visualStatus.animate,
            visible:
                visualStatus.primary != SessionPrimaryStatus.ready ||
                isReadyUnseen,
          ),
        ),
      ],
    );

    final onShowActions = widget.onShowActions;
    if (onShowActions == null) return card;
    return AdaptiveContextMenuRegion(onOpen: onShowActions, child: card);
  }
}

/// The frame of the group where the parent covers it, and the line between
/// the parent and its workers. Below the status accent, as on a single card.
class _GroupParentEdges extends StatelessWidget {
  const _GroupParentEdges({required this.borderRadius, required this.color});

  final BorderRadius borderRadius;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final frame = BorderSide(color: color.withValues(alpha: .6));
    return IgnorePointer(
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: borderRadius,
          border: Border(top: frame, left: frame, right: frame),
        ),
        child: Align(
          alignment: Alignment.bottomCenter,
          child: Divider(
            height: 1,
            thickness: 1,
            color: color.withValues(alpha: .4),
          ),
        ),
      ),
    );
  }
}

class _RunningSessionCardHeader extends StatelessWidget {
  final String sessionId;
  final Widget? trailing;
  final String? sessionName;
  final SessionVisualStatus visualStatus;
  final String? statusDetail;
  final Color statusColor;
  final bool isReadyUnseen;
  final bool isPinned;
  final VoidCallback? onTogglePinned;
  final VoidCallback? onRename;
  final VoidCallback? onStop;
  final bool hasBottomSection;

  const _RunningSessionCardHeader({
    required this.sessionId,
    required this.trailing,
    required this.sessionName,
    required this.visualStatus,
    required this.statusDetail,
    required this.statusColor,
    required this.isReadyUnseen,
    required this.isPinned,
    required this.onTogglePinned,
    required this.onRename,
    required this.onStop,
    required this.hasBottomSection,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final l = AppLocalizations.of(context);
    final bottomPad = hasBottomSection ? 7.0 : 4.0;
    final statusTooltip = statusDetail != null
        ? '${visualStatus.label}: $statusDetail'
        : visualStatus.label;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Padding(
            padding: EdgeInsets.fromLTRB(12, 8, 4, bottomPad),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 22),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Tooltip(
                    message: statusTooltip,
                    child: Semantics(
                      label: statusTooltip,
                      child: SessionStatusDot(
                        key: ValueKey('session_card_status_dot_$sessionId'),
                        color: statusColor,
                        animate: visualStatus.animate,
                        glow: isReadyUnseen,
                        inPlanMode:
                            visualStatus.showPlanBadge && visualStatus.animate,
                      ),
                    ),
                  ),
                  const SizedBox(width: 7),
                  if (sessionName != null)
                    Flexible(
                      child: Text(
                        sessionName!,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          height: 1.25,
                          color: colorScheme.onSurface,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    )
                  else
                    Flexible(
                      child: UnnamedSessionTitle(
                        buttonKey: ValueKey(
                          'running_session_unnamed_${sessionId}_button',
                        ),
                        onTap: onRename,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        if (trailing != null)
          Padding(
            padding: EdgeInsets.fromLTRB(4, 8, 10, bottomPad),
            child: trailing!,
          )
        else
          SessionCardHeaderTapRegion(
            key: ValueKey('running_session_pin_${sessionId}_hit'),
            onTap: onTogglePinned,
            padding: EdgeInsets.fromLTRB(
              6,
              6,
              onStop != null ? 3 : 10,
              bottomPad,
            ),
            child: SizedBox(
              height: 24,
              child: Center(
                child: PinToggleButton(
                  key: ValueKey('running_session_pin_${sessionId}_button'),
                  isPinned: isPinned,
                  onPressed: onTogglePinned,
                  pinTooltip: l.pin,
                  unpinTooltip: l.unpin,
                ),
              ),
            ),
          ),
        if (onStop != null)
          SessionCardHeaderTapRegion(
            key: const ValueKey('running_session_stop_hit'),
            onTap: onStop,
            padding: EdgeInsets.fromLTRB(3, 6, 10, bottomPad),
            child: RunningSessionStopButton(onPressed: onStop!),
          ),
      ],
    );
  }
}

class _RunningSessionCardMetaRow extends StatelessWidget {
  final SessionInfo session;
  final bool embedded;
  final String projectName;
  final Provider provider;
  final ProviderStyle providerStyle;
  final bool isCodexSession;
  final int? inboxCount;
  final QueuedInputItem? queuedInput;
  final int subagentBadgeCount;
  final int backgroundBadgeCount;
  final int terminalCount;
  final Color backgroundWorkColor;
  final bool isCompacting;
  final bool isWorktree;

  const _RunningSessionCardMetaRow({
    required this.session,
    required this.embedded,
    required this.projectName,
    required this.provider,
    required this.providerStyle,
    required this.isCodexSession,
    required this.inboxCount,
    required this.queuedInput,
    required this.subagentBadgeCount,
    required this.backgroundBadgeCount,
    required this.terminalCount,
    required this.backgroundWorkColor,
    required this.isCompacting,
    required this.isWorktree,
  });

  @override
  Widget build(BuildContext context) {
    final appColors = Theme.of(context).extension<AppColors>()!;
    final l = AppLocalizations.of(context);
    final codexLeadingLabel =
        (session.status == 'running' || session.status == 'starting') &&
            session.resolvedPlanMode
        ? 'Planning'
        : null;
    final claudeOrAgModel =
        session.antigravitySettings?.modelSummary ?? session.model;
    final hasSettings = isCodexSession
        ? CodexEnvironmentSummary.hasCompactContent(
            leadingLabel: codexLeadingLabel,
            model: session.codexModel,
            serviceTier: session.codexServiceTier,
            approvalPolicy: session.codexApprovalPolicy,
            approvalsReviewer: session.codexApprovalsReviewer,
            sandboxMode: session.codexSandboxMode,
            showApprovalMode: false,
          )
        : SessionSettingsCompactSummary.hasVisibleContent(
            model: claudeOrAgModel,
            effort: session.claudeEffort,
            fastMode: session.claudeFastMode,
            ultracode: session.claudeUltracode,
          );

    return Row(
      children: [
        if (session.botOrigin case final origin? when !embedded)
          BotOriginBadge(origin: origin),
        Flexible(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 148),
            child: SessionProjectBadge(
              projectName: projectName,
              provider: provider,
              providerStyle: providerStyle,
              heroTag: embedded ? null : 'project_name_${session.id}',
            ),
          ),
        ),
        if (hasSettings) ...[
          const SizedBox(width: 6),
          Flexible(
            child: isCodexSession
                ? CodexEnvironmentSummary(
                    leadingLabel: codexLeadingLabel,
                    model: session.codexModel,
                    reasoningEffort: session.codexModelReasoningEffort,
                    serviceTier: session.codexServiceTier,
                    approvalPolicy: session.codexApprovalPolicy,
                    approvalsReviewer: session.codexApprovalsReviewer,
                    sandboxMode: session.codexSandboxMode,
                    showDefaultReasoning: false,
                    showApprovalMode: false,
                    compact: true,
                    iconOnlyMeta: true,
                    singleLine: true,
                  )
                : SessionSettingsCompactSummary(
                    model: claudeOrAgModel,
                    effort: session.claudeEffort,
                    fastMode: session.claudeFastMode,
                    ultracode: session.claudeUltracode,
                  ),
          ),
        ],
        if (isWorktree) ...[
          const SizedBox(width: 6),
          Tooltip(
            message: session.gitBranch.isNotEmpty
                ? 'Worktree: ${session.gitBranch}'
                : 'Worktree',
            child: Semantics(
              label: 'Worktree',
              child: Icon(
                Icons.account_tree_outlined,
                key: const ValueKey('session_card_worktree_icon'),
                size: 13,
                color: appColors.subtleText,
              ),
            ),
          ),
        ],
        if (inboxCount != null) ...[
          const SizedBox(width: 6),
          SessionInboxBadge(count: inboxCount!),
        ],
        if (queuedInput != null) ...[
          const SizedBox(width: 6),
          SessionQueuedInputBadge(item: queuedInput!),
        ],
        if (isCompacting) ...[
          const SizedBox(width: 6),
          Tooltip(
            message: 'Cleaning up context',
            child: Semantics(
              label: 'Cleaning up context',
              child: Icon(
                Icons.compress,
                key: const ValueKey('session_card_compacting_icon'),
                size: 13,
                color: backgroundWorkColor,
              ),
            ),
          ),
        ],
        if (subagentBadgeCount > 0) ...[
          const SizedBox(width: 6),
          SessionCountBadge(
            key: const ValueKey('session_card_subagent_badge'),
            icon: Icons.hub_outlined,
            count: subagentBadgeCount,
            label: l.sessionCardBackgroundAgents(subagentBadgeCount),
            color: backgroundWorkColor,
          ),
        ],
        if (backgroundBadgeCount > 0) ...[
          const SizedBox(width: 5),
          SessionCountBadge(
            key: const ValueKey('session_card_background_badge'),
            icon: Icons.layers_outlined,
            count: backgroundBadgeCount,
            label: l.sessionCardBackgroundTasks(backgroundBadgeCount),
            color: backgroundWorkColor,
          ),
        ],
        if (terminalCount > 0) ...[
          const SizedBox(width: 5),
          SessionTerminalBadge(
            key: const ValueKey('session_card_terminal_badge'),
            count: terminalCount,
            label: l.sessionCardTerminals(terminalCount),
            color: appColors.subtleText,
          ),
        ],
      ],
    );
  }
}
