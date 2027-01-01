import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../../../models/messages.dart';
import '../../../theme/app_theme.dart';
import '../../../utils/platform_helper.dart';
import '../../../widgets/approval_bar.dart';
import '../../../widgets/approval_review.dart';
import '../../../widgets/bubbles/ask_user_question_widget.dart';
import '../../../widgets/collapsible_approval_overlay.dart';
import '../../codex_session/widgets/tool_suggestion_card.dart';
import 'chat_message_list.dart' show isEditableTextFocused;

/// Default maximum fraction of viewport height an expanded approval sheet may
/// occupy when the soft keyboard is closed and enough vertical room exists.
const double kApprovalOverlayMaxHeightFraction = 0.65;

/// Shared collapsible bottom overlay for chat session approval prompts
/// (tool permission, plan approval, AskUserQuestion, and tool suggestions).
class SessionApprovalOverlay extends StatelessWidget {
  final bool isCollapsed;
  final VoidCallback onCollapse;
  final VoidCallback onExpand;
  final AppColors appColors;
  final String agentName;
  final String? askToolUseId;
  final Map<String, dynamic>? askInput;
  final void Function(String toolUseId, String result) onAnswerQuestion;
  final String? pendingToolUseId;
  final PermissionRequestMessage? pendingPermission;
  final bool isPlanApproval;
  final bool isToolSuggestion;
  final PlanApprovalUiMode planApprovalUiMode;
  final bool useSessionApprovalLabel;
  final TextEditingController planFeedbackController;
  final VoidCallback onApprove;
  final VoidCallback onReject;
  final VoidCallback onApproveAlways;
  final VoidCallback? onApproveClearContext;
  final VoidCallback? onViewPlan;
  final VoidCallback? onInstallSuggestedTool;
  final ValueChanged<String>? onOpenToolSuggestionUrl;
  final ApprovalReviewController? reviewController;

  const SessionApprovalOverlay({
    super.key,
    required this.isCollapsed,
    required this.onCollapse,
    required this.onExpand,
    required this.appColors,
    required this.agentName,
    required this.askToolUseId,
    required this.askInput,
    required this.onAnswerQuestion,
    required this.pendingToolUseId,
    required this.pendingPermission,
    required this.isPlanApproval,
    this.isToolSuggestion = false,
    this.planApprovalUiMode = PlanApprovalUiMode.claude,
    this.useSessionApprovalLabel = false,
    required this.planFeedbackController,
    required this.onApprove,
    required this.onReject,
    required this.onApproveAlways,
    this.onApproveClearContext,
    this.onViewPlan,
    this.onInstallSuggestedTool,
    this.onOpenToolSuggestionUrl,
    this.reviewController,
  });

  @override
  Widget build(BuildContext context) {
    final askId = askToolUseId;
    final askData = askInput;
    final pendingId = pendingToolUseId;
    final permission = pendingPermission;

    final expandedChild = NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        // Scrolling dismisses the keyboard; a desktop has none,
        // and would only lose the field's focus.
        if (notification is UserScrollNotification &&
            notification.direction != ScrollDirection.idle &&
            !isDesktopPlatform &&
            isEditableTextFocused()) {
          FocusScope.of(context).unfocus();
        }
        return false;
      },
      child: LayoutBuilder(
        builder: (context, constraints) {
          final boundedHeight = constraints.hasBoundedHeight
              ? constraints.maxHeight
              : null;
          return SingleChildScrollView(
            reverse: true,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (askId != null && askData != null)
                  AskUserQuestionWidget(
                    toolUseId: askId,
                    input: askData,
                    agentName: agentName,
                    maxHeight: boundedHeight,
                    onAnswer: onAnswerQuestion,
                    onCollapse: onCollapse,
                  ),
                if (pendingId != null && isToolSuggestion && permission != null)
                  ToolSuggestionCard(
                    key: ValueKey('tool_suggestion_$pendingId'),
                    appColors: appColors,
                    permission: permission,
                    onInstall: onInstallSuggestedTool ?? () {},
                    onComplete: onApprove,
                    onReject: onReject,
                    onOpenUrl: onOpenToolSuggestionUrl ?? (_) {},
                    onCollapse: onCollapse,
                  ),
                if (pendingId != null && !isToolSuggestion)
                  ApprovalBar(
                    key: ValueKey('approval_$pendingId'),
                    toolUseId: pendingId,
                    reviewController: reviewController,
                    appColors: appColors,
                    pendingPermission: permission,
                    isPlanApproval: isPlanApproval,
                    planApprovalUiMode: planApprovalUiMode,
                    useSessionApprovalLabel: useSessionApprovalLabel,
                    planFeedbackController: planFeedbackController,
                    onApprove: onApprove,
                    onReject: onReject,
                    onApproveAlways: onApproveAlways,
                    onApproveClearContext: onApproveClearContext,
                    onViewPlan: onViewPlan,
                    onCollapse: onCollapse,
                  ),
              ],
            ),
          );
        },
      ),
    );

    final collapsedBar = _SessionCollapsedApprovalBar(
      appColors: appColors,
      agentName: agentName,
      askToolUseId: askId,
      askInput: askData,
      pendingPermission: permission,
      isPlanApproval: isPlanApproval,
      isToolSuggestion: isToolSuggestion,
      onExpand: onExpand,
    );

    return CollapsibleApprovalOverlay(
      isCollapsed: isCollapsed,
      expandedChild: expandedChild,
      collapsedBar: collapsedBar,
    );
  }
}

class _SessionCollapsedApprovalBar extends StatelessWidget {
  final AppColors appColors;
  final String agentName;
  final String? askToolUseId;
  final Map<String, dynamic>? askInput;
  final PermissionRequestMessage? pendingPermission;
  final bool isPlanApproval;
  final bool isToolSuggestion;
  final VoidCallback onExpand;

  const _SessionCollapsedApprovalBar({
    required this.appColors,
    required this.agentName,
    required this.askToolUseId,
    required this.askInput,
    required this.pendingPermission,
    required this.isPlanApproval,
    required this.isToolSuggestion,
    required this.onExpand,
  });

  @override
  Widget build(BuildContext context) {
    final askId = askToolUseId;
    final askData = askInput;
    if (askId != null && askData != null) {
      return AskUserCollapsedApprovalBar(
        toolUseId: askId,
        input: askData,
        agentName: agentName,
        onExpand: onExpand,
      );
    }

    final l = AppLocalizations.of(context);
    final cs = Theme.of(context).colorScheme;
    final permission = pendingPermission;

    if (isToolSuggestion && permission != null) {
      return CollapsedApprovalBar(
        icon: Icons.extension_outlined,
        accentColor: cs.primary,
        title: l.toolSuggestionTitle(permission.suggestedToolName),
        subtitle: _singleLine(permission.toolSuggestionReason),
        onExpand: onExpand,
      );
    }

    if (isPlanApproval) {
      return CollapsedApprovalBar(
        icon: Icons.assignment,
        accentColor: cs.primary,
        title: l.planApproval,
        subtitle: _singleLine(l.planApprovalSummary),
        onExpand: onExpand,
      );
    }

    final presentation = permission?.presentation;
    final title =
        presentation?.title ??
        permission?.displayToolName ??
        l.approvalRequired;
    final rawSubtitle =
        presentation?.primaryTarget ??
        permission?.summary ??
        l.toolApprovalSummary;

    return CollapsedApprovalBar(
      icon: Icons.shield,
      accentColor: appColors.permissionIcon,
      title: title,
      subtitle: _singleLine(rawSubtitle),
      onExpand: onExpand,
    );
  }

  String _singleLine(String value) =>
      value.replaceAll(RegExp(r'\s+'), ' ').trim();
}
