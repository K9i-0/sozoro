import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../theme/app_theme.dart';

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
  late final AnimationController _pulseController;
  late final Animation<double> _pulseAnimation;
  late final AnimationController _orbitController;

  /// Opacity currently applied to the dot (0.4–1.0).
  @visibleForTesting
  double get dotOpacity => _pulseAnimation.value;

  @override
  void initState() {
    super.initState();
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    );
    _pulseAnimation = Tween(begin: 0.4, end: 1.0).animate(
      CurvedAnimation(parent: _pulseController, curve: Curves.easeInOut),
    );
    _orbitController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2000),
    );
    if (widget.animate) {
      _pulseController.repeat(reverse: true);
    } else {
      // Match the resting state didUpdateWidget leaves after a pulse stops,
      // so a dot built idle is not dimmer than one that stopped animating.
      _pulseController.value = 1.0;
    }
    if (widget.inPlanMode) _orbitController.repeat();
  }

  @override
  void didUpdateWidget(SessionStatusDot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.animate && !_pulseController.isAnimating) {
      _pulseController.repeat(reverse: true);
    } else if (!widget.animate && _pulseController.isAnimating) {
      _pulseController.stop();
      _pulseController.value = 1.0;
    }
    if (widget.inPlanMode && !_orbitController.isAnimating) {
      _orbitController.repeat();
    } else if (!widget.inPlanMode && _orbitController.isAnimating) {
      _orbitController.stop();
      _orbitController.reset();
    }
  }

  @override
  void dispose() {
    _pulseController.dispose();
    _orbitController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final appColors = Theme.of(context).extension<AppColors>()!;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: Listenable.merge([_pulseAnimation, _orbitController]),
        builder: (context, child) {
          return CustomPaint(
            size: const Size(14, 14),
            painter: _StatusDotPainter(
              color: widget.color,
              pulseValue: _pulseAnimation.value,
              animate: widget.animate,
              glow: widget.glow,
              inPlanMode: widget.inPlanMode,
              orbitProgress: _orbitController.value,
              planColor: appColors.statusPlan,
              planGlowColor: appColors.statusPlanGlow,
              isDark: isDark,
            ),
          );
        },
      ),
    );
  }
}

class _StatusDotPainter extends CustomPainter {
  final Color color;
  final double pulseValue;
  final bool animate;
  final bool glow;
  final bool inPlanMode;
  final double orbitProgress;
  final Color planColor;
  final Color planGlowColor;
  final bool isDark;

  _StatusDotPainter({
    required this.color,
    required this.pulseValue,
    required this.animate,
    this.glow = false,
    required this.inPlanMode,
    required this.orbitProgress,
    required this.planColor,
    required this.planGlowColor,
    required this.isDark,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    const dotRadius = 5.0;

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
      oldDelegate.pulseValue != pulseValue ||
      oldDelegate.orbitProgress != orbitProgress ||
      oldDelegate.color != color ||
      oldDelegate.glow != glow ||
      oldDelegate.inPlanMode != inPlanMode;
}
