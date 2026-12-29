import 'dart:math' as math;

import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../../../models/messages.dart';
import '../../../utils/session_message.dart';
import '../../../utils/structured_error_inference.dart';
import '../../../widgets/bubbles/browser_completion_notice.dart';
import '../../../widgets/frosted_action_button.dart';
import '../../../widgets/indexed_scroll_controller.dart';

const messageNavigationBottomMargin = 6.0;
const _buttonSpacing = 6.0;
const messageNavigationCompactBottomClearance = 36.0;
const messageNavigationBottomClearance =
    messageNavigationBottomMargin +
    2 * FrostedActionButton.dimension +
    _buttonSpacing +
    8;

typedef MessageTargets = ({int? up, int? down});

extension on MessageTargets {
  bool get hasButtons => up != null || down != null;
}

/// Indices increase chronologically. Null disables a direction and -1 is bottom.
MessageTargets messageTargets(
  List<int> stops,
  int firstAtOrBelow, {
  int? lastAligned,
  required bool atTop,
  required bool atBottom,
}) {
  final i = lowerBound(stops, firstAtOrBelow);
  // A collapsed row and the following message can share the same top.
  final firstBelow = lastAligned == null ? firstAtOrBelow : lastAligned + 1;
  final next = lowerBound(stops, atTop ? math.max(1, firstBelow) : firstBelow);
  return (
    up: atTop
        ? null
        : i == 0
        ? 0
        : stops[i - 1],
    down: atBottom
        ? null
        : next < stops.length
        ? stops[next]
        : -1,
  );
}

bool _isOwnMessage(ChatEntry? entry) =>
    entry is UserChatEntry && SessionMessage.parseAll(entry.text) == null;

bool _hasCompletionFooter(List<ChatEntry?> entries) {
  if (entries case [
    ...,
    ServerChatEntry(message: AssistantServerMessage(:final message)),
    ServerChatEntry(message: ResultMessage(subtype: 'success')),
  ]) {
    // Structured notices and errors replace the usual copy action row.
    final blocks = message.content.whereType<TextContent>();
    final text = blocks.map((c) => c.text).join('\n\n');
    return text.trim().isNotEmpty &&
        !blocks.any((c) => c.asyncInput != null) &&
        browserCompletionTitle(text) == null &&
        (text.length > 500 || inferStructuredErrorCode(message: text) == null);
  }
  return false;
}

class MessageNavigation extends ValueNotifier<MessageTargets> {
  MessageNavigation(this.controller) : super((up: null, down: null)) {
    controller.addListener(schedule);
  }
  final IndexedScrollController controller;
  List<ChatEntry?> _entries = const [];
  List<int> _stops = const [];
  double _inset = 0;
  bool _scheduled = false;
  bool _disposed = false;
  static const _epsilon = 1.5;

  final _buttonsVisible = ValueNotifier(false);
  ValueListenable<bool> get buttonsVisible => _buttonsVisible;
  double _extraPadding = 0;

  /// Returns the bottom padding for the current layout.
  double configure(
    List<ChatEntry?> entries,
    double inset, {
    double bottomPadding = 8,
    double safeBottom = 0,
    bool allowCompactClearance = false,
    double statusPillHeight = 0,
  }) {
    final clearance = allowCompactClearance && _hasCompletionFooter(entries)
        ? messageNavigationCompactBottomClearance
        : messageNavigationBottomClearance;
    final padding = value.hasButtons
        ? math.max(bottomPadding, clearance + safeBottom - statusPillHeight)
        : bottomPadding;
    _extraPadding = padding - bottomPadding;
    _inset = inset;
    if (!identical(entries, _entries)) {
      _entries = entries;
      _stops = [
        for (final (i, e) in entries.indexed)
          if (i == 0 ||
              _isOwnMessage(e) ||
              e is ServerChatEntry &&
                  (e.message is ContextCompactionMessage ||
                      e.message is OlderHistoryMarkerMessage))
            i,
      ];
    }
    schedule();
    return padding;
  }

  void schedule() {
    if (_scheduled || _disposed) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (_disposed || controller.positions.length != 1) return;
      final p = controller.position;
      if (!p.hasContentDimensions) return;
      // After a resize or deletion, clearance alone must not keep buttons visible.
      if (p.maxScrollExtent - p.minScrollExtent <= _extraPadding + _epsilon) {
        value = (up: null, down: null);
        _buttonsVisible.value = false;
        return;
      }
      // Only measure mounted rows. Offscreen stops are found by binary search.
      int? first;
      int? lastAbove;
      int? lastAligned;
      for (final tag in controller.tagMap.values) {
        final index = tag.widget.index;
        final box = tag.context.findRenderObject();
        if (box is! RenderBox || !box.attached || !box.hasSize) continue;
        final viewport = RenderAbstractViewport.maybeOf(box);
        if (viewport == null) continue;
        final dy =
            box.localToGlobal(Offset.zero, ancestor: viewport).dy - _inset;
        if (dy < -_epsilon) {
          if (lastAbove == null || index > lastAbove) lastAbove = index;
        } else {
          if (first == null || index < first) first = index;
          if (dy <= _epsilon && (lastAligned == null || index > lastAligned)) {
            lastAligned = index;
          }
        }
      }
      value = messageTargets(
        _stops,
        first ?? (lastAbove == null ? _entries.length : lastAbove + 1),
        lastAligned: lastAligned,
        atTop: p.extentAfter <= _epsilon,
        atBottom: p.extentBefore <= _epsilon,
      );
      _buttonsVisible.value = value.hasButtons;
    });
  }

  bool isMessage(int? index) =>
      index != null &&
      index >= 0 &&
      index < _entries.length &&
      _isOwnMessage(_entries[index]);

  void jump(int target, VoidCallback? onBottom) {
    if (!controller.hasClients) return;
    if (target < 0) {
      controller.cancelAutoScroll();
      if (onBottom != null) {
        onBottom();
      } else {
        controller.jumpTo(controller.position.minScrollExtent);
      }
    } else if (target == 0 && _entries.isEmpty) {
      controller.jumpTo(controller.position.maxScrollExtent);
    } else {
      controller.scrollToIndex(
        target,
        preferPosition: IndexedScrollPosition.begin,
        topInset: _inset,
        indicesIncreaseWithOffset: false,
        duration: Duration.zero,
      );
    }
  }

  @override
  void dispose() {
    _disposed = true;
    controller.removeListener(schedule);
    _buttonsVisible.dispose();
    super.dispose();
  }
}

class MessageNavigationButtons extends StatelessWidget {
  const MessageNavigationButtons({
    super.key,
    required this.navigation,
    this.onBottom,
  });
  final MessageNavigation navigation;
  final VoidCallback? onBottom;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return ValueListenableBuilder<MessageTargets>(
      valueListenable: navigation,
      builder: (context, targets, _) {
        if (!targets.hasButtons) {
          return const SizedBox.shrink();
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          spacing: _buttonSpacing,
          children: [
            for (final up in [true, false])
              _JumpButton(
                navigation: navigation,
                up: up,
                target: up ? targets.up : targets.down,
                onBottom: onBottom,
                l: l,
              ),
          ],
        );
      },
    );
  }
}

class _JumpButton extends StatelessWidget {
  const _JumpButton({
    required this.navigation,
    required this.up,
    required this.target,
    required this.onBottom,
    required this.l,
  });
  final MessageNavigation navigation;
  final bool up;
  final int? target;
  final VoidCallback? onBottom;
  final AppLocalizations l;
  @override
  Widget build(BuildContext context) {
    final destination = target;
    final message = navigation.isMessage(destination);
    final label = message
        ? (up ? l.previousOwnMessage : l.nextOwnMessage)
        : (up ? l.jumpToTop : l.jumpToBottom);
    return Tooltip(
      message: label,
      excludeFromSemantics: true,
      triggerMode: TooltipTriggerMode.manual,
      child: FrostedActionButton(
        tapKey: ValueKey(
          up ? 'scroll_to_top_button' : 'scroll_to_bottom_button',
        ),
        label: label,
        enabled: destination != null,
        onPressed: destination == null
            ? null
            : () => navigation.jump(destination, onBottom),
        onLongPress: destination == null
            ? null
            : () => navigation.jump(up ? 0 : -1, onBottom),
        child: Builder(
          builder: (context) => CustomPaint(
            size: const Size.square(24),
            painter: _JumpIcon(up, IconTheme.of(context).color!),
          ),
        ),
      ),
    );
  }
}

class _JumpIcon extends CustomPainter {
  const _JumpIcon(this.up, this.color);
  final bool up;
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final pen = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round
      ..color = color;
    canvas.drawPath(
      Path()
        ..moveTo(12, 5)
        ..lineTo(4, 5)
        ..quadraticBezierTo(2, 5, 2, 7)
        ..lineTo(2, 14)
        ..quadraticBezierTo(2, 16, 4, 16)
        ..lineTo(5, 16)
        ..lineTo(5, 20)
        ..lineTo(10, 16)
        ..lineTo(12, 16),
      pen,
    );
    if (!up) {
      canvas.translate(0, 24);
      canvas.scale(1, -1);
    }
    const x = 17.0;
    const y = 5.0;
    canvas.drawPath(
      Path()
        ..moveTo(x, 20)
        ..lineTo(x, y)
        ..moveTo(x - 4, y + 4)
        ..lineTo(x, y)
        ..lineTo(x + 4, y + 4),
      pen,
    );
  }

  @override
  bool shouldRepaint(_JumpIcon old) => up != old.up || color != old.color;
}
