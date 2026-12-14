import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../services/question_draft_store.dart';
import '../theme/app_theme.dart';
import '../utils/request_user_input.dart';

/// Top grab handle displayed on collapsible approval sheets.
class ApprovalSheetDragHandle extends StatelessWidget {
  const ApprovalSheetDragHandle({super.key});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Center(
      child: Padding(
        padding: const EdgeInsets.only(top: 2, bottom: 8),
        child: Container(
          key: const ValueKey('approval_drag_handle'),
          width: 36,
          height: 4,
          decoration: BoxDecoration(
            color: cs.outlineVariant.withValues(alpha: isDark ? 0.9 : 1.0),
            borderRadius: BorderRadius.circular(999),
          ),
        ),
      ),
    );
  }
}

/// Header action button that collapses an approval sheet into its mini bar.
class ApprovalCollapseButton extends StatelessWidget {
  final VoidCallback onCollapse;

  const ApprovalCollapseButton({super.key, required this.onCollapse});

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final cs = Theme.of(context).colorScheme;

    return IconButton(
      key: const ValueKey('collapse_approval_button'),
      icon: Icon(
        Icons.keyboard_arrow_down,
        size: 20,
        color: cs.onSurfaceVariant,
      ),
      tooltip: l.collapseApproval,
      onPressed: onCollapse,
      constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
      padding: EdgeInsets.zero,
    );
  }
}

/// Wraps an approval sheet header so a downward swipe triggers [onCollapse].
///
/// When [onCollapse] is null, [child] is returned unmodified.
class ApprovalCollapseGestureRegion extends StatefulWidget {
  final VoidCallback? onCollapse;
  final Widget child;

  const ApprovalCollapseGestureRegion({
    super.key,
    required this.onCollapse,
    required this.child,
  });

  @override
  State<ApprovalCollapseGestureRegion> createState() =>
      _ApprovalCollapseGestureRegionState();
}

class _ApprovalCollapseGestureRegionState
    extends State<ApprovalCollapseGestureRegion> {
  double _dragDistance = 0;

  void _handleDragStart(DragStartDetails _) {
    _dragDistance = 0;
  }

  void _handleDragUpdate(DragUpdateDetails details) {
    _dragDistance += details.delta.dy;
  }

  void _handleDragEnd(DragEndDetails details) {
    final distance = _dragDistance;
    _dragDistance = 0;
    if (distance > 24 || (details.primaryVelocity ?? 0) > 250) {
      widget.onCollapse?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.onCollapse == null) return widget.child;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onVerticalDragStart: _handleDragStart,
      onVerticalDragUpdate: _handleDragUpdate,
      onVerticalDragEnd: _handleDragEnd,
      child: widget.child,
    );
  }
}

/// Keeps [expandedChild] mounted offstage while [isCollapsed] is true so
/// in-progress question selections, drafts, and scroll positions survive
/// collapsing into [collapsedBar].
class CollapsibleApprovalOverlay extends StatelessWidget {
  final bool isCollapsed;
  final Widget expandedChild;
  final Widget collapsedBar;

  const CollapsibleApprovalOverlay({
    super.key,
    required this.isCollapsed,
    required this.expandedChild,
    required this.collapsedBar,
  });

  @override
  Widget build(BuildContext context) {
    return Stack(
      alignment: Alignment.bottomCenter,
      children: [
        Offstage(
          offstage: isCollapsed,
          child: TickerMode(enabled: !isCollapsed, child: expandedChild),
        ),
        if (isCollapsed) collapsedBar,
      ],
    );
  }
}

/// Compact docked single-row bar shown when an approval sheet is collapsed.
///
/// Tap anywhere on the bar or swipe up to re-expand the full approval UI.
class CollapsedApprovalBar extends StatefulWidget {
  final IconData icon;
  final Color accentColor;
  final String title;
  final String? subtitle;
  final double? progress;
  final VoidCallback onExpand;

  const CollapsedApprovalBar({
    super.key,
    required this.icon,
    required this.accentColor,
    required this.title,
    this.subtitle,
    this.progress,
    required this.onExpand,
  });

  @override
  State<CollapsedApprovalBar> createState() => _CollapsedApprovalBarState();
}

class _CollapsedApprovalBarState extends State<CollapsedApprovalBar> {
  double _dragDistance = 0;

  void _handleDragStart(DragStartDetails _) {
    _dragDistance = 0;
  }

  void _handleDragUpdate(DragUpdateDetails details) {
    _dragDistance += details.delta.dy;
  }

  void _handleDragEnd(DragEndDetails details) {
    final distance = _dragDistance;
    _dragDistance = 0;
    if (distance < -20 || (details.primaryVelocity ?? 0) < -200) {
      widget.onExpand();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final subtitle = widget.subtitle?.trim();
    final hasSubtitle = subtitle != null && subtitle.isNotEmpty;

    return Semantics(
      button: true,
      label: '${widget.title} ${l.expandApproval}',
      child: GestureDetector(
        key: const ValueKey('collapsed_approval_bar'),
        behavior: HitTestBehavior.opaque,
        onTap: widget.onExpand,
        onVerticalDragStart: _handleDragStart,
        onVerticalDragUpdate: _handleDragUpdate,
        onVerticalDragEnd: _handleDragEnd,
        child: Container(
          width: double.infinity,
          clipBehavior: Clip.antiAlias,
          decoration: ShapeDecoration(
            color: cs.surfaceContainerHigh,
            shape: RoundedRectangleBorder(
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(18),
              ),
              side: BorderSide(
                color: cs.outlineVariant.withValues(alpha: isDark ? 0.85 : 0.9),
                width: 1,
              ),
            ),
            shadows: [
              BoxShadow(
                color: Colors.black.withValues(alpha: isDark ? 0.36 : 0.08),
                blurRadius: 18,
                offset: const Offset(0, -4),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.progress case final progress?)
                LinearProgressIndicator(
                  value: progress.clamp(0.0, 1.0),
                  minHeight: 3,
                  backgroundColor: cs.outlineVariant.withValues(alpha: 0.45),
                  valueColor: AlwaysStoppedAnimation<Color>(cs.primary),
                ),
              SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
                  child: Row(
                    children: [
                      Container(
                        width: 28,
                        height: 28,
                        decoration: BoxDecoration(
                          color: widget.accentColor.withValues(
                            alpha: isDark ? 0.16 : 0.10,
                          ),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: widget.accentColor.withValues(
                              alpha: isDark ? 0.28 : 0.22,
                            ),
                            width: 1,
                          ),
                        ),
                        child: Icon(
                          widget.icon,
                          color: widget.accentColor,
                          size: 16,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              widget.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                                color: cs.onSurface,
                                letterSpacing: -0.1,
                              ),
                            ),
                            if (hasSubtitle) ...[
                              const SizedBox(height: 1),
                              Text(
                                subtitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: cs.onSurfaceVariant,
                                  height: 1.25,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Tooltip(
                        message: l.expandApproval,
                        child: Padding(
                          key: const ValueKey('expand_approval_button'),
                          padding: const EdgeInsets.all(6),
                          child: Icon(
                            Icons.keyboard_arrow_up,
                            size: 20,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Collapsed mini bar for [AskUserQuestionWidget] that tracks the live page
/// progress in [QuestionDraftStore].
class AskUserCollapsedApprovalBar extends StatefulWidget {
  final String toolUseId;
  final Map<String, dynamic> input;
  final String agentName;
  final VoidCallback onExpand;

  const AskUserCollapsedApprovalBar({
    super.key,
    required this.toolUseId,
    required this.input,
    required this.agentName,
    required this.onExpand,
  });

  @override
  State<AskUserCollapsedApprovalBar> createState() =>
      _AskUserCollapsedApprovalBarState();
}

class _AskUserCollapsedApprovalBarState
    extends State<AskUserCollapsedApprovalBar> {
  late QuestionDraft _draft;

  @override
  void initState() {
    super.initState();
    _draft = QuestionDraftStore.instance.acquire(widget.toolUseId);
  }

  @override
  void didUpdateWidget(covariant AskUserCollapsedApprovalBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.toolUseId == widget.toolUseId) return;
    QuestionDraftStore.instance.release(oldWidget.toolUseId, _draft);
    _draft = QuestionDraftStore.instance.acquire(widget.toolUseId);
  }

  @override
  void dispose() {
    QuestionDraftStore.instance.release(widget.toolUseId, _draft);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final appColors = Theme.of(context).extension<AppColors>()!;
    final questions = requestUserInputQuestions(widget.input);
    final isMultiQuestion = questions.length > 1;
    final totalPages = isMultiQuestion ? questions.length + 1 : 1;

    return ListenableBuilder(
      listenable: _draft,
      builder: (context, _) {
        final page = _draft.currentPage.clamp(0, totalPages - 1);
        final title = isMultiQuestion
            ? '${l.agentIsAsking(widget.agentName)} (${page + 1}/$totalPages)'
            : l.agentIsAsking(widget.agentName);
        final String? subtitle;
        if (questions.isEmpty) {
          subtitle = null;
        } else if (isMultiQuestion && page >= questions.length) {
          subtitle = l.submitAllAnswers;
        } else {
          subtitle = questions[page]['question'] as String?;
        }
        return CollapsedApprovalBar(
          icon: Icons.help_outline,
          accentColor: appColors.permissionIcon,
          title: title,
          subtitle: subtitle,
          progress: isMultiQuestion ? (page + 1) / totalPages : null,
          onExpand: widget.onExpand,
        );
      },
    );
  }
}
