import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../theme/app_theme.dart';
import '../shared_low_fps_clock.dart';

class SessionStatusDot extends StatefulWidget {
  final Color color;
  final bool animate;
  final bool glow;
  final bool inPlanMode;
  const SessionStatusDot({
    super.key,
    required this.color,
    required this.animate,
    this.glow = false,
    this.inPlanMode = false,
  });

  @override
  State<SessionStatusDot> createState() => _StatusDotState();
}

class _StatusDotState extends State<SessionStatusDot>
    with TickerProviderStateMixin {
  static const _pulseDuration = Duration(milliseconds: 1200);
  static const _orbitDuration = Duration(milliseconds: 2000);
  static const _minPulse = 0.4;
  static const _maxPulse = 1.0;

  AnimationController? _pulseController;
  Animation<double>? _pulseAnimation;
  AnimationController? _orbitController;

  SharedClockAnimation? _clockPulseAnimation;
  SharedClockAnimation? _clockOrbitAnimation;

  bool _usingLowFps = false;
  bool _shouldPulse = false;

  Animation<double>? _cachedPulse;
  Animation<double>? _cachedOrbit;
  Listenable? _cachedRepaint;

  /// Opacity currently applied to the dot (0.4–1.0).
  @visibleForTesting
  double get dotOpacity {
    if (!_shouldPulse) return _maxPulse;
    final animation = _usingLowFps ? _clockPulseAnimation : _pulseAnimation;
    return animation?.value ?? _maxPulse;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncDrivers();
  }

  @override
  void didUpdateWidget(SessionStatusDot oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncDrivers();
  }

  void _syncDrivers() {
    final lowFps = useLowFpsStatusAnimations;
    final shouldPulse = shouldAnimateStatus(context, active: widget.animate);
    final shouldOrbit = shouldAnimateStatus(context, active: widget.inPlanMode);
    _usingLowFps = lowFps;
    _shouldPulse = shouldPulse;

    if (lowFps) {
      if (_pulseController != null) {
        _pulseController!.dispose();
        _pulseController = null;
        _pulseAnimation = null;
      }
      if (_orbitController != null) {
        _orbitController!.dispose();
        _orbitController = null;
      }
      _clockPulseAnimation ??= SharedClockAnimation(
        clock: SharedAnimationClock.instance,
        evaluator: (clock) =>
            clock.pulseRange(_pulseDuration, begin: _minPulse, end: _maxPulse),
        idleValue: _maxPulse,
      );
      _clockPulseAnimation!.setActive(shouldPulse);

      _clockOrbitAnimation ??= SharedClockAnimation(
        clock: SharedAnimationClock.instance,
        evaluator: (clock) => clock.phase(_orbitDuration),
        idleValue: 0.0,
      );
      _clockOrbitAnimation!.setActive(shouldOrbit);
    } else {
      if (_clockPulseAnimation != null) {
        _clockPulseAnimation!.dispose();
        _clockPulseAnimation = null;
      }
      if (_clockOrbitAnimation != null) {
        _clockOrbitAnimation!.dispose();
        _clockOrbitAnimation = null;
      }
      if (shouldPulse) {
        if (_pulseController == null) {
          _pulseController = AnimationController(
            vsync: this,
            duration: _pulseDuration,
          );
          _pulseAnimation = Tween(begin: _minPulse, end: _maxPulse).animate(
            CurvedAnimation(parent: _pulseController!, curve: Curves.easeInOut),
          );
        }
        if (!_pulseController!.isAnimating) {
          _pulseController!.repeat(reverse: true);
        }
      } else if (_pulseController != null) {
        if (_pulseController!.isAnimating) {
          _pulseController!.stop();
        }
        _pulseController!.value = _maxPulse;
      }

      if (shouldOrbit) {
        _orbitController ??= AnimationController(
          vsync: this,
          duration: _orbitDuration,
        );
        if (!_orbitController!.isAnimating) {
          _orbitController!.repeat();
        }
      } else if (_orbitController != null) {
        if (_orbitController!.isAnimating) {
          _orbitController!.stop();
        }
        _orbitController!.reset();
      }
    }

    final activePulse = shouldPulse
        ? (lowFps ? _clockPulseAnimation : _pulseAnimation)
        : null;
    final activeOrbit = shouldOrbit
        ? (lowFps ? _clockOrbitAnimation : _orbitController)
        : null;
    if (!identical(_cachedPulse, activePulse) ||
        !identical(_cachedOrbit, activeOrbit)) {
      _cachedPulse = activePulse;
      _cachedOrbit = activeOrbit;
      if (activePulse == null) {
        _cachedRepaint = activeOrbit;
      } else if (activeOrbit == null) {
        _cachedRepaint = activePulse;
      } else {
        _cachedRepaint = Listenable.merge([activePulse, activeOrbit]);
      }
    }
  }

  @override
  void dispose() {
    _clockPulseAnimation?.dispose();
    _clockOrbitAnimation?.dispose();
    _pulseController?.dispose();
    _orbitController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final appColors = Theme.of(context).extension<AppColors>()!;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return RepaintBoundary(
      child: CustomPaint(
        size: const Size(14, 14),
        painter: _StatusDotPainter(
          repaint: _cachedRepaint,
          pulseAnimation: _cachedPulse,
          orbitAnimation: _cachedOrbit,
          color: widget.color,
          animate: widget.animate,
          glow: widget.glow,
          inPlanMode: widget.inPlanMode,
          planColor: appColors.statusPlan,
          planGlowColor: appColors.statusPlanGlow,
          isDark: isDark,
        ),
      ),
    );
  }
}

class _StatusDotPainter extends CustomPainter {
  final Animation<double>? pulseAnimation;
  final Animation<double>? orbitAnimation;
  final Color color;
  final bool animate;
  final bool glow;
  final bool inPlanMode;
  final Color planColor;
  final Color planGlowColor;
  final bool isDark;

  _StatusDotPainter({
    required super.repaint,
    required this.pulseAnimation,
    required this.orbitAnimation,
    required this.color,
    required this.animate,
    this.glow = false,
    required this.inPlanMode,
    required this.planColor,
    required this.planGlowColor,
    required this.isDark,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    const dotRadius = 5.0;
    final pulseValue = pulseAnimation?.value ?? 1.0;

    // Soft radial halo behind the dot (replaces MaskFilter.blur).
    if (animate || glow) {
      final glowAlpha = animate ? pulseValue * 0.45 : 0.4;
      const haloRadius = dotRadius + 3.5;
      final haloRect = Rect.fromCircle(center: center, radius: haloRadius);
      final glowPaint = Paint()
        ..shader = RadialGradient(
          colors: [
            color.withValues(alpha: glowAlpha),
            color.withValues(alpha: glowAlpha * 0.35),
            color.withValues(alpha: 0),
          ],
          stops: const [0.45, 0.72, 1.0],
        ).createShader(haloRect);
      canvas.drawCircle(center, haloRadius, glowPaint);
    }

    // Main dot
    final dotPaint = Paint()..color = color.withValues(alpha: pulseValue);
    canvas.drawCircle(center, dotRadius, dotPaint);

    // Plan mode: orbiting light around the dot (analytic trig + radial gradients,
    // avoiding Path.computeMetrics, evenOdd clipPath, and MaskFilter.blur).
    if (inPlanMode) {
      const orbitRadius = dotRadius + 2.5;
      final orbitProgress = orbitAnimation?.value ?? 0.0;
      final angle = orbitProgress * 2 * math.pi;
      final lightPos = Offset(
        center.dx + math.cos(angle) * orbitRadius,
        center.dy + math.sin(angle) * orbitRadius,
      );

      // Subtle trailing ring arc
      final ringRect = Rect.fromCircle(center: center, radius: orbitRadius);
      final ringPaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..strokeCap = StrokeCap.round
        ..shader = SweepGradient(
          startAngle: 0,
          endAngle: math.pi * 2,
          transform: GradientRotation(angle - math.pi * 0.6),
          colors: [
            Colors.transparent,
            planColor.withValues(alpha: isDark ? 0.55 : 0.4),
            planGlowColor.withValues(alpha: isDark ? 0.95 : 0.8),
            Colors.transparent,
          ],
          stops: const [0.0, 0.18, 0.30, 0.36],
        ).createShader(ringRect);
      canvas.drawCircle(center, orbitRadius, ringPaint);

      // Soft glow + bright core at the orbiting point
      final glowRect = Rect.fromCircle(center: lightPos, radius: 4.5);
      canvas.drawCircle(
        lightPos,
        4.5,
        Paint()
          ..shader = RadialGradient(
            colors: [
              planGlowColor.withValues(alpha: isDark ? 1.0 : 0.85),
              planColor.withValues(alpha: isDark ? 0.4 : 0.25),
              Colors.transparent,
            ],
            stops: const [0.0, 0.45, 1.0],
          ).createShader(glowRect),
      );
    }
  }

  @override
  bool shouldRepaint(_StatusDotPainter oldDelegate) =>
      oldDelegate.pulseAnimation != pulseAnimation ||
      oldDelegate.orbitAnimation != orbitAnimation ||
      oldDelegate.color != color ||
      oldDelegate.animate != animate ||
      oldDelegate.glow != glow ||
      oldDelegate.inPlanMode != inPlanMode ||
      oldDelegate.planColor != planColor ||
      oldDelegate.planGlowColor != planGlowColor ||
      oldDelegate.isDark != isDark;
}
