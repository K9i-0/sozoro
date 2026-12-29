import 'package:collection/collection.dart';
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../../../models/messages.dart';
import '../../../widgets/frosted_action_button.dart';
import '../../../widgets/indexed_scroll_controller.dart';

typedef MessageTargets = ({int? up, int? down});

/// Indices increase chronologically. Null disables a direction and -1 is bottom.
MessageTargets messageTargets(
  List<int> stops,
  int firstAtOrBelow, {
  required bool aligned,
  required bool atTop,
  required bool atBottom,
}) {
  final i = lowerBound(stops, firstAtOrBelow);
  final next =
      i + (aligned && i < stops.length && stops[i] == firstAtOrBelow ? 1 : 0);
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

  void configure(List<ChatEntry?> entries, double inset) {
    _inset = inset;
    if (!identical(entries, _entries)) {
      _entries = entries;
      _stops = [
        for (final (i, e) in entries.indexed)
          if (i == 0 ||
              e is UserChatEntry ||
              e is ServerChatEntry &&
                  (e.message is ContextCompactionMessage ||
                      e.message is OlderHistoryMarkerMessage))
            i,
      ];
    }
    schedule();
  }

  void schedule() {
    if (_scheduled || _disposed) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (_disposed || controller.positions.length != 1) return;
      final p = controller.position;
      if (!p.hasContentDimensions) return;
      // Only measure mounted rows. Offscreen stops are found by binary search.
      int? first;
      int? lastAbove;
      var aligned = false;
      for (final tag in controller.tagMap.values) {
        final index = tag.widget.index;
        if (first != null && index >= first) continue;
        final box = tag.context.findRenderObject();
        if (box is! RenderBox || !box.attached || !box.hasSize) continue;
        final viewport = RenderAbstractViewport.maybeOf(box);
        if (viewport == null) continue;
        final dy =
            box.localToGlobal(Offset.zero, ancestor: viewport).dy - _inset;
        if (dy < -_epsilon) {
          if (lastAbove == null || index > lastAbove) lastAbove = index;
        } else {
          first = index;
          aligned = dy.abs() <= _epsilon;
        }
      }
      value = messageTargets(
        _stops,
        first ?? (lastAbove == null ? _entries.length : lastAbove + 1),
        aligned: aligned,
        atTop: p.extentAfter <= _epsilon,
        atBottom: p.extentBefore <= _epsilon,
      );
    });
  }

  bool isMessage(int? index) =>
      index != null &&
      index >= 0 &&
      index < _entries.length &&
      _entries[index] is UserChatEntry;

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
        if (targets.up == null && targets.down == null) {
          return const SizedBox.shrink();
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          spacing: 8,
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
    final message = navigation.isMessage(target);
    final label = message
        ? (up ? l.previousOwnMessage : l.nextOwnMessage)
        : (up ? l.jumpToTop : l.jumpToBottom);
    return Tooltip(
      message: label,
      excludeFromSemantics: true,
      triggerMode: TooltipTriggerMode.manual,
      child: Opacity(
        opacity: target == null ? 0.38 : 1,
        child: FrostedActionButton(
          tapKey: ValueKey(
            up ? 'scroll_to_top_button' : 'scroll_to_bottom_button',
          ),
          label: label,
          enabled: target != null,
          onPressed: () => navigation.jump(target!, onBottom),
          onLongPress: () => navigation.jump(up ? 0 : -1, onBottom),
          child: Builder(
            builder: (context) => CustomPaint(
              size: const Size.square(24),
              painter: _JumpIcon(up, message, IconTheme.of(context).color!),
            ),
          ),
        ),
      ),
    );
  }
}

class _JumpIcon extends CustomPainter {
  const _JumpIcon(this.up, this.message, this.color);
  final bool up, message;
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final pen = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round
      ..color = color;
    if (message) {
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
    }
    if (!up) {
      canvas.translate(0, 24);
      canvas.scale(1, -1);
    }
    final x = message ? 17.0 : 12.0;
    final y = message ? 5.0 : 8.0;
    if (!message) canvas.drawLine(const Offset(5, 3), const Offset(19, 3), pen);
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
  bool shouldRepaint(_JumpIcon old) =>
      up != old.up || message != old.message || color != old.color;
}
