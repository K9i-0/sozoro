import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../models/messages.dart';

/// Most detail lines shown before the full request is opened.
const int _maxFoldedDetails = 5;

/// Most text lines each detail may take before the full request is opened.
const int _maxFoldedDetailLines = 3;

/// Lets approval routes outside the card, such as keyboard shortcuts, follow
/// the same rule as its buttons.
class ApprovalReviewController {
  _ApprovalReviewGateState? _gate;

  /// Whether [toolUseId] is on screen and its full request has been shown.
  /// False when nothing is attached, so an unseen request is never approved.
  bool canApprove(String toolUseId) {
    final gate = _gate;
    return gate != null &&
        gate.mounted &&
        gate.widget.toolUseId == toolUseId &&
        gate._canApprove;
  }
}

/// The current review state, passed to [ApprovalReviewGate.builder].
class ApprovalReview {
  const ApprovalReview({
    required this.isLong,
    required this.isFolded,
    required this.canApprove,
    required this.onToggle,
  });

  /// The request does not fit its preview, so it can be folded.
  final bool isLong;
  final bool isFolded;

  /// True for short requests, or once the full text has been opened.
  final bool canApprove;
  final VoidCallback onToggle;
}

/// Folds a long approval request and blocks approval until it was opened.
///
/// The gate alone decides whether to fold. Text may only be clipped while
/// [ApprovalReview.isFolded] is true, so a measuring error can move the
/// threshold slightly but can never hide text while approval is enabled.
class ApprovalReviewGate extends StatefulWidget {
  const ApprovalReviewGate({
    super.key,
    required this.toolUseId,
    required this.permission,
    required this.subject,
    required this.subjectStyle,
    required this.maxSubjectLines,
    this.details = const [],
    this.detailStyle,
    this.subjectInset = 0,
    this.detailInset = 0,
    this.controller,
    this.onOpened,
    required this.builder,
  });

  final String? toolUseId;
  final PermissionRequestMessage? permission;

  /// What is being approved. Null when there is nothing to fold.
  final String? subject;
  final TextStyle subjectStyle;
  final int maxSubjectLines;
  final List<String> details;
  final TextStyle? detailStyle;

  /// Horizontal space around each text within the gate.
  final double subjectInset, detailInset;
  final ApprovalReviewController? controller;

  /// Called after the frame that first lays out the opened text.
  final VoidCallback? onOpened;
  final Widget Function(BuildContext context, ApprovalReview review) builder;

  @override
  State<ApprovalReviewGate> createState() => _ApprovalReviewGateState();
}

class _ApprovalReviewGateState extends State<ApprovalReviewGate> {
  late String _request = _requestOf(widget);
  bool _reviewed = false;
  bool _open = false;

  // Written during layout; stays false until the request has been measured.
  bool _canApprove = false;

  /// A reused tool id with other content is a different request.
  static String _requestOf(ApprovalReviewGate gate) => [
    gate.toolUseId,
    gate.permission?.toolName,
    gate.permission?.presentation.rawDetails,
    gate.subject,
    ...gate.details,
  ].join('\u0000');

  @override
  void initState() {
    super.initState();
    widget.controller?._gate = this;
  }

  @override
  void didUpdateWidget(ApprovalReviewGate oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      _detach(oldWidget.controller);
      widget.controller?._gate = this;
    }
    final request = _requestOf(widget);
    if (request != _request) {
      _request = request;
      _reviewed = _open = _canApprove = false;
    }
  }

  @override
  void dispose() {
    _detach(widget.controller);
    super.dispose();
  }

  void _detach(ApprovalReviewController? controller) {
    if (controller?._gate == this) controller?._gate = null;
  }

  void _toggle() {
    final opening = !_open;
    setState(() {
      _open = opening;
      // Folding again keeps the review: the full text was already shown.
      if (opening) _reviewed = true;
    });
    final onOpened = widget.onOpened;
    if (opening && onOpened != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _open) onOpened();
      });
    }
  }

  bool _exceeds(
    BuildContext context,
    String text,
    TextStyle? style,
    int maxLines,
    double width,
  ) {
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: DefaultTextStyle.of(context).style.merge(style),
      ),
      maxLines: maxLines,
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
    )..layout(maxWidth: math.max(0, width));
    final exceeds = painter.didExceedMaxLines;
    painter.dispose();
    return exceeds;
  }

  bool _isLong(BuildContext context, double width) {
    final subject = widget.subject;
    return widget.details.length > _maxFoldedDetails ||
        (subject != null &&
            _exceeds(
              context,
              subject,
              widget.subjectStyle,
              widget.maxSubjectLines,
              width - widget.subjectInset,
            )) ||
        widget.details.any(
          (line) => _exceeds(
            context,
            line,
            widget.detailStyle,
            _maxFoldedDetailLines,
            width - widget.detailInset,
          ),
        );
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final isLong = _isLong(context, constraints.maxWidth);
      _canApprove = !isLong || _reviewed;
      return widget.builder(
        context,
        ApprovalReview(
          isLong: isLong,
          isFolded: isLong && !_open,
          canApprove: _canApprove,
          onToggle: _toggle,
        ),
      );
    },
  );
}

/// The request's secondary details, shortened only while it is folded.
class ApprovalDetailLines extends StatelessWidget {
  const ApprovalDetailLines({
    super.key,
    required this.lines,
    required this.style,
    required this.review,
  });

  final List<String> lines;
  final TextStyle style;
  final ApprovalReview review;

  @override
  Widget build(BuildContext context) {
    final folded = review.isFolded;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final line in folded ? lines.take(_maxFoldedDetails) : lines)
          Padding(
            padding: const EdgeInsets.only(bottom: 2),
            child: Text(
              line,
              style: style,
              maxLines: folded ? _maxFoldedDetailLines : null,
              overflow: folded ? TextOverflow.ellipsis : null,
            ),
          ),
      ],
    );
  }
}

/// Opens or folds the full request. Takes no space for short requests.
class ApprovalReviewToggle extends StatelessWidget {
  const ApprovalReviewToggle({super.key, required this.review});

  final ApprovalReview review;

  @override
  Widget build(BuildContext context) {
    if (!review.isLong) return const SizedBox.shrink();
    final l = AppLocalizations.of(context);
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: TextButton.icon(
        key: const ValueKey('approval_review_toggle_button'),
        onPressed: review.onToggle,
        style: TextButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          minimumSize: const Size(0, 40),
          textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
        ),
        icon: Icon(
          review.isFolded ? Icons.unfold_more : Icons.unfold_less,
          size: 16,
        ),
        label: Text(review.isFolded ? l.approvalShowFullRequest : l.showLess),
      ),
    );
  }
}

/// Explains why the approval buttons are disabled.
class ApprovalReviewHint extends StatelessWidget {
  const ApprovalReviewHint({super.key, required this.review});

  final ApprovalReview review;

  @override
  Widget build(BuildContext context) {
    if (review.canApprove) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(
        AppLocalizations.of(context).approvalReviewRequired,
        key: const ValueKey('approval_review_hint'),
        style: TextStyle(
          fontSize: 12,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
          height: 1.35,
        ),
      ),
    );
  }
}
