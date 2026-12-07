import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'shared_low_fps_clock.dart';

/// Lightweight, repaint-isolated indeterminate activity spinner.
///
/// Unlike Material's `CircularProgressIndicator` (which rebuilds its widget
/// subtree and theme lookups via `AnimatedBuilder` on every display VSync),
/// [AppSpinner] passes its animation directly as `CustomPainter(repaint:)` so
/// zero widget builds occur per tick, wraps itself in a [RepaintBoundary], and
/// respects both [TickerMode.of] and [MediaQuery.disableAnimationsOf].
///
/// On Android (`useLowFpsStatusAnimations`), rotation is driven by the shared
/// ~15 Hz [SharedAnimationClock] instead of a 90/120 Hz `AnimationController`,
/// eliminating full-surface Impeller/Vulkan re-rasterization churn.
class AppSpinner extends StatefulWidget {
  const AppSpinner({
    super.key,
    this.size = 14,
    this.strokeWidth = 2.0,
    this.color,
    this.trackColor,
    this.animate = true,
    this.semanticsLabel,
  }) : assert(size > 0),
       assert(strokeWidth > 0);

  /// Width and height of the square spinner box.
  final double size;

  /// Thickness of the ring stroke.
  final double strokeWidth;

  /// Foreground arc color. Defaults to `Theme.of(context).colorScheme.primary`.
  final Color? color;

  /// Subtle full-ring track color behind the arc. Defaults to a low-opacity
  /// tint of [color].
  final Color? trackColor;

  /// Whether the spinner should rotate (when allowed by [TickerMode] and
  /// [MediaQuery.disableAnimationsOf]).
  final bool animate;

  /// Optional accessibility label.
  final String? semanticsLabel;

  @override
  State<AppSpinner> createState() => _AppSpinnerState();
}

class _AppSpinnerState extends State<AppSpinner>
    with SingleTickerProviderStateMixin {
  static const _rotationPeriod = Duration(milliseconds: 950);

  AnimationController? _vsyncController;
  SharedClockAnimation? _clockAnimation;
  bool _usingLowFps = false;
  bool _shouldAnimate = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncDriver();
  }

  @override
  void didUpdateWidget(covariant AppSpinner oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncDriver();
  }

  void _syncDriver() {
    final lowFps = useLowFpsStatusAnimations;
    final shouldAnimate = shouldAnimateStatus(context, active: widget.animate);
    _usingLowFps = lowFps;
    _shouldAnimate = shouldAnimate;

    if (lowFps) {
      // Tear down any VSync controller so zero 90/120 Hz tickers exist.
      if (_vsyncController != null) {
        _vsyncController!.dispose();
        _vsyncController = null;
      }
      _clockAnimation ??= SharedClockAnimation(
        clock: SharedAnimationClock.instance,
        evaluator: (clock) => clock.phase(_rotationPeriod),
        idleValue: 0.0,
      );
      _clockAnimation!.setActive(shouldAnimate);
    } else {
      if (_clockAnimation != null) {
        _clockAnimation!.dispose();
        _clockAnimation = null;
      }
      if (shouldAnimate) {
        _vsyncController ??= AnimationController(
          vsync: this,
          duration: _rotationPeriod,
        );
        if (!_vsyncController!.isAnimating) {
          _vsyncController!.repeat();
        }
      } else if (_vsyncController != null) {
        if (_vsyncController!.isAnimating) {
          _vsyncController!.stop();
        }
        _vsyncController!.value = 0.0;
      }
    }
  }

  @override
  void dispose() {
    _clockAnimation?.dispose();
    _vsyncController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final color = widget.color ?? theme.colorScheme.primary;
    final trackColor =
        widget.trackColor ?? color.withValues(alpha: isDark ? 0.18 : 0.14);

    final Animation<double>? animation = _usingLowFps
        ? _clockAnimation
        : _vsyncController;

    return Semantics(
      label: widget.semanticsLabel,
      child: RepaintBoundary(
        child: SizedBox.square(
          dimension: widget.size,
          child: CustomPaint(
            painter: _AppSpinnerPainter(
              progress: _shouldAnimate ? animation : null,
              color: color,
              trackColor: trackColor,
              strokeWidth: widget.strokeWidth,
            ),
          ),
        ),
      ),
    );
  }
}

class _AppSpinnerPainter extends CustomPainter {
  _AppSpinnerPainter({
    required this.progress,
    required this.color,
    required this.trackColor,
    required this.strokeWidth,
  }) : _trackPaint = Paint()
         ..color = trackColor
         ..style = PaintingStyle.stroke
         ..strokeWidth = strokeWidth,
       _arcPaint = Paint()
         ..color = color
         ..style = PaintingStyle.stroke
         ..strokeWidth = strokeWidth
         ..strokeCap = StrokeCap.round,
       super(repaint: progress);

  static const _startOffset = -math.pi / 2;
  static const _sweepAngle = 1.4 * math.pi;

  final Animation<double>? progress;
  final Color color;
  final Color trackColor;
  final double strokeWidth;

  final Paint _trackPaint;
  final Paint _arcPaint;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final inset = strokeWidth / 2;
    final diameter = size.shortestSide - strokeWidth;
    if (diameter <= 0) return;

    final left = (size.width - size.shortestSide) / 2 + inset;
    final top = (size.height - size.shortestSide) / 2 + inset;
    final rect = Rect.fromLTWH(left, top, diameter, diameter);
    final center = rect.center;
    final radius = diameter / 2;

    canvas.drawCircle(center, radius, _trackPaint);

    final turns = progress?.value ?? 0.0;
    final startAngle = _startOffset + turns * math.pi * 2;
    canvas.drawArc(rect, startAngle, _sweepAngle, false, _arcPaint);
  }

  @override
  bool shouldRepaint(_AppSpinnerPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.color != color ||
      oldDelegate.trackColor != trackColor ||
      oldDelegate.strokeWidth != strokeWidth;
}
