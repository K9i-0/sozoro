import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../features/file_peek/file_path_syntax.dart';
import '../../providers/bridge_cubits.dart';
import '../../theme/app_spacing.dart';
import '../markdown/ccpocket_markdown.dart';

/// A visually distinct card for rendering implementation plans inline in chat.
///
/// Shows a preview of the plan text with a header and optional "View Full Plan"
/// button when the content exceeds [_maxPreviewHeight].
class PlanCard extends StatefulWidget {
  final String planText;
  final VoidCallback onViewFullPlan;
  final FilePathTapCallback? onFileTap;
  final String? documentId;
  final int documentOrder;

  /// Max height for the preview area before fade-out is applied.
  static const double _maxPreviewHeight = 200;

  const PlanCard({
    super.key,
    required this.planText,
    required this.onViewFullPlan,
    this.onFileTap,
    this.documentId,
    this.documentOrder = 0,
  });

  @override
  State<PlanCard> createState() => _PlanCardState();
}

/// Truncates long implementation plans before parsing the collapsed card
/// preview so multi-hundred-line plans are not fully parsed and laid out only
/// to be clipped to [PlanCard._maxPreviewHeight].
@visibleForTesting
({String text, bool truncated}) truncatePlanPreview(String planText) {
  const maxLines = 40;
  const maxChars = 2400;
  var lineCount = 1;
  var cutIndex = -1;
  final limit = planText.length < maxChars ? planText.length : maxChars;
  for (var i = 0; i < limit; i++) {
    if (planText.codeUnitAt(i) == 0x0A /* \n */ ) {
      lineCount++;
      if (lineCount > maxLines) {
        cutIndex = i;
        break;
      }
    }
  }
  if (cutIndex < 0) {
    if (planText.length <= maxChars) {
      return (text: planText, truncated: false);
    }
    cutIndex = maxChars;
    // Avoid splitting a UTF-16 surrogate pair.
    final prevUnit = planText.codeUnitAt(cutIndex - 1);
    if (prevUnit >= 0xD800 && prevUnit <= 0xDBFF) {
      cutIndex--;
    }
  }
  return (text: planText.substring(0, cutIndex), truncated: true);
}

class _PlanCardState extends State<PlanCard> {
  static final RegExp _sectionHeadingPattern = RegExp(
    r'^#{1,3}\s',
    multiLine: true,
  );

  bool _isLongPlan = false;
  late int _sectionCount;

  @override
  void initState() {
    super.initState();
    _sectionCount = _countSections(widget.planText);
  }

  @override
  void didUpdateWidget(covariant PlanCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.planText != widget.planText) {
      _sectionCount = _countSections(widget.planText);
    }
  }

  int _countSections(String text) =>
      _sectionHeadingPattern.allMatches(text).length;

  void _handleOverflowChanged(bool isLongPlan) {
    if (_isLongPlan == isLongPlan) return;
    setState(() => _isLongPlan = isLongPlan);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;

    return Container(
      margin: const EdgeInsets.symmetric(
        vertical: AppSpacing.bubbleMarginV,
        horizontal: AppSpacing.bubbleMarginH,
      ),
      decoration: BoxDecoration(
        color: cs.primary.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(AppSpacing.cardRadius),
        border: Border.all(color: cs.primary.withValues(alpha: 0.25)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          _PlanHeader(
            sectionCount: _sectionCount,
            onTap: _isLongPlan ? widget.onViewFullPlan : null,
          ),
          Divider(height: 1, color: cs.primary.withValues(alpha: 0.15)),
          _PlanBody(
            planText: widget.planText,
            onOverflowChanged: _handleOverflowChanged,
            onFileTap: widget.onFileTap,
            documentId: widget.documentId,
            documentOrder: widget.documentOrder,
          ),
          if (_isLongPlan) _PlanFooter(onViewFullPlan: widget.onViewFullPlan),
        ],
      ),
    );
  }
}

class _PlanHeader extends StatelessWidget {
  final int sectionCount;
  final VoidCallback? onTap;

  const _PlanHeader({required this.sectionCount, this.onTap});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;

    final header = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Row(
        children: [
          Icon(Icons.assignment, size: 18, color: cs.primary),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Implementation Plan',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: cs.primary,
              ),
            ),
          ),
          const SizedBox(width: 8),
          if (sectionCount > 0)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: cs.primary.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                '$sectionCount sections',
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w500,
                  color: cs.primary,
                ),
              ),
            ),
        ],
      ),
    );

    if (onTap == null) return header;
    return InkWell(
      onTap: onTap,
      borderRadius: const BorderRadius.vertical(
        top: Radius.circular(AppSpacing.cardRadius),
      ),
      child: header,
    );
  }
}

class _PlanBody extends StatefulWidget {
  final String planText;
  final ValueChanged<bool> onOverflowChanged;
  final FilePathTapCallback? onFileTap;
  final String? documentId;
  final int documentOrder;

  const _PlanBody({
    required this.planText,
    required this.onOverflowChanged,
    this.onFileTap,
    this.documentId,
    this.documentOrder = 0,
  });

  @override
  State<_PlanBody> createState() => _PlanBodyState();
}

class _PlanBodyState extends State<_PlanBody> {
  final ScrollController _scrollController = ScrollController();
  bool _checkScheduled = false;
  bool _overflows = false;
  late ({String text, bool truncated}) _preview;

  @override
  void initState() {
    super.initState();
    _preview = truncatePlanPreview(widget.planText);
    _overflows = _preview.truncated;
  }

  @override
  void didUpdateWidget(covariant _PlanBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.planText != widget.planText) {
      _preview = truncatePlanPreview(widget.planText);
      if (_preview.truncated) {
        _overflows = true;
      }
    }
  }

  void _scheduleOverflowCheck() {
    if (_checkScheduled) return;
    _checkScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkScheduled = false;
      if (!mounted || !_scrollController.hasClients) return;
      final overflows =
          _preview.truncated ||
          _scrollController.position.maxScrollExtent > 0.5;
      if (_overflows != overflows) {
        setState(() => _overflows = overflows);
      }
      widget.onOverflowChanged(overflows);
    });
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final fileSuffixes = widget.onFileTap != null
        ? FilePathSyntax.cachedSuffixSet(context.watch<FileListCubit>().state)
        : const <String>{};
    final markdownWidget = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: CcpocketMarkdown(
        data: _preview.text,
        documentId: widget.documentId,
        documentOrder: widget.documentOrder,
        onFileTap: widget.onFileTap,
        knownPathSuffixes: fileSuffixes,
        useChatLinkHandler: true,
      ),
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        _scheduleOverflowCheck();
        Widget preview = SingleChildScrollView(
          controller: _scrollController,
          physics: const NeverScrollableScrollPhysics(),
          child: markdownWidget,
        );
        if (_overflows) {
          final cs = Theme.of(context).colorScheme;
          final fadeColor = Color.alphaBlend(
            cs.primary.withValues(alpha: 0.06),
            cs.surface,
          );
          preview = Stack(
            children: [
              preview,
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: 60,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [fadeColor.withValues(alpha: 0), fadeColor],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        }
        return ClipRect(
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              maxHeight: PlanCard._maxPreviewHeight,
            ),
            child: preview,
          ),
        );
      },
    );
  }
}

class _PlanFooter extends StatelessWidget {
  final VoidCallback onViewFullPlan;

  const _PlanFooter({required this.onViewFullPlan});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;

    return InkWell(
      key: const ValueKey('view_full_plan_button'),
      onTap: onViewFullPlan,
      borderRadius: const BorderRadius.vertical(
        bottom: Radius.circular(AppSpacing.cardRadius),
      ),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: BoxDecoration(
          border: Border(
            top: BorderSide(color: cs.primary.withValues(alpha: 0.15)),
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.unfold_more, size: 16, color: cs.primary),
            const SizedBox(width: 4),
            Text(
              'View Full Plan',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: cs.primary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
