import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../shared_low_fps_clock.dart';

/// Shared corner radius for [RunningSessionCard] and its status accent layer.
const sessionCardBorderRadius = 14.0;

/// Corner radius of the frame around a session or bot and its workers.
const sessionGroupBorderRadius = sessionCardBorderRadius + 4;

/// Width of the left-edge accent strip so pulsing repaints only a narrow
/// boundary instead of the full card.
const sessionCardAccentWidth = 14.0;

/// Matches the card content's left inset so the glow never tints the project label.
const _leftWashWidth = 12.0;

/// Lights the left edge of a running session card in its status color, with a
/// subtle inward glow that stops before the card's content inset.
///
/// Drawn over the card (including its hairline border) and clipped to the same
/// rounded corners so the lit edge tapers cleanly into the top and bottom
/// borders.
class SessionCardStatusAccentLayer extends StatefulWidget {
  final Color color;

  /// Pulses the edge, matching the status dot's breathing.
  final bool animate;

  /// Draws the edge at all. Seen Ready cards stay unlit so live ones stand out.
  final bool visible;

  /// Corner radii of the card the edge belongs to. With a [bottomRadius] of 0
  /// the edge runs straight down and fades out, as the card goes on below.
  final double topRadius;
  final double bottomRadius;

  const SessionCardStatusAccentLayer({
    super.key,
    required this.color,
    required this.animate,
    required this.visible,
    this.topRadius = sessionCardBorderRadius,
    this.bottomRadius = sessionCardBorderRadius,
  });

  @override
  State<SessionCardStatusAccentLayer> createState() =>
      _SessionCardStatusAccentLayerState();
}

class _SessionCardStatusAccentLayerState
    extends State<SessionCardStatusAccentLayer>
    with SingleTickerProviderStateMixin {
  static const _pulseDuration = Duration(milliseconds: 1200);
  static const _minStrength = 0.55;
  static const _maxStrength = 1.0;

  AnimationController? _pulse;
  Animation<double>? _strength;
  SharedClockAnimation? _clockStrength;
  bool _usingLowFps = false;
  bool _shouldPulse = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncPulse();
  }

  @override
  void didUpdateWidget(SessionCardStatusAccentLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncPulse();
  }

  void _syncPulse() {
    final lowFps = useLowFpsStatusAnimations;
    final shouldPulse = shouldAnimateStatus(
      context,
      active: widget.animate && widget.visible,
    );
    _usingLowFps = lowFps;
    _shouldPulse = shouldPulse;

    if (lowFps) {
      if (_pulse != null) {
        _pulse!.dispose();
        _pulse = null;
        _strength = null;
      }
      _clockStrength ??= SharedClockAnimation(
        clock: SharedAnimationClock.instance,
        evaluator: (clock) => clock.pulseRange(
          _pulseDuration,
          begin: _minStrength,
          end: _maxStrength,
        ),
        idleValue: _maxStrength,
      );
      _clockStrength!.setActive(shouldPulse);
    } else {
      if (_clockStrength != null) {
        _clockStrength!.dispose();
        _clockStrength = null;
      }
      if (shouldPulse) {
        if (_pulse == null) {
          _pulse = AnimationController(vsync: this, duration: _pulseDuration);
          _strength = Tween(
            begin: _minStrength,
            end: _maxStrength,
          ).animate(CurvedAnimation(parent: _pulse!, curve: Curves.easeInOut));
        }
        if (!_pulse!.isAnimating) {
          _pulse!.repeat(reverse: true);
        }
      } else if (_pulse != null) {
        if (_pulse!.isAnimating) {
          _pulse!.stop();
        }
        _pulse!.value = _maxStrength;
      }
    }
  }

  @override
  void dispose() {
    _clockStrength?.dispose();
    _pulse?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.visible) {
      return const SizedBox.shrink();
    }
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final Animation<double>? strengthAnimation = _shouldPulse
        ? (_usingLowFps ? _clockStrength : _strength)
        : null;
    return RepaintBoundary(
      child: IgnorePointer(
        child: ClipRRect(
          borderRadius: BorderRadius.only(
            topLeft: Radius.circular(widget.topRadius),
            bottomLeft: Radius.circular(widget.bottomRadius),
          ),
          child: CustomPaint(
            painter: _LeftEdgeAccentPainter(
              color: widget.color,
              strengthAnimation: strengthAnimation,
              isDark: isDark,
              topRadius: widget.topRadius,
              bottomRadius: widget.bottomRadius,
            ),
          ),
        ),
      ),
    );
  }
}

/// Draws a slender luminous rim along the left edge: full width down the
/// straight side, tapering to nothing through each left corner so it ends
/// exactly where the corner meets the top and bottom edges.
class _LeftEdgeAccentPainter extends CustomPainter {
  final Color color;
  final Animation<double>? strengthAnimation;
  final bool isDark;
  final double topRadius;
  final double bottomRadius;

  _LeftEdgeAccentPainter({
    required this.color,
    required this.strengthAnimation,
    required this.isDark,
    required this.topRadius,
    required this.bottomRadius,
  }) : super(repaint: strengthAnimation);

  static const _rimWidth = 1.9;
  static const _haloWidth = 5.0;
  static const _coreWidth = 0.85;
  static const _fadeHeight = 32.0;

  /// Cache tapered paths by `(height, width, top and bottom radius)` so animated frames do not rebuild
  /// curve geometry every tick.
  static final Map<(double, double, double, double), Path> _pathCache = {};
  static const _maxPathCacheEntries = 32;

  /// Dark neutral colors on a light surface (e.g. unseen Ready using onSurface)
  /// look like shadows/smudges if blurred; keep them crisp and restrained.
  bool get _isLightNeutral => !isDark && color.computeLuminance() < 0.15;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;

    final s = strengthAnimation?.value ?? 1.0;
    final h = size.height;
    final topFrac = (topRadius / h).clamp(0.05, 0.45);
    final bottomFrac = (bottomRadius / h).clamp(0.05, 0.45);
    final fadesOut = bottomRadius == 0;
    if (fadesOut) canvas.saveLayer(Offset.zero & size, Paint());

    // Delicate non-linear inward wash stopping at 12px (also replaces an
    // expensive MaskFilter.blur halo with a zero-blur soft gradient).
    final washRect = Rect.fromLTWH(0, 0, _leftWashWidth, h);
    canvas.drawRect(
      washRect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
          stops: const [0.0, 0.25, 0.60, 1.0],
          colors: [
            color.withValues(
              alpha: isDark
                  ? 0.22 * s
                  : (_isLightNeutral ? 0.03 * s : 0.09 * s),
            ),
            color.withValues(
              alpha: isDark
                  ? 0.08 * s
                  : (_isLightNeutral ? 0.008 * s : 0.025 * s),
            ),
            color.withValues(alpha: isDark ? 0.018 * s : 0.0),
            color.withValues(alpha: 0.0),
          ],
        ).createShader(washRect),
    );

    final verticalRect = Offset.zero & size;

    // Soft blur-free outer halo along the curved edge.
    if (!_isLightNeutral) {
      final haloPath = _cachedTaperedEdgePath(h, _haloWidth);
      canvas.drawPath(
        haloPath,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.centerLeft,
            end: Alignment.centerRight,
            colors: [
              color.withValues(alpha: (isDark ? 0.34 : 0.12) * s),
              color.withValues(alpha: 0.0),
            ],
          ).createShader(Rect.fromLTWH(0, 0, _haloWidth, h)),
      );
    }

    final edgePath = _cachedTaperedEdgePath(h, _rimWidth);

    // Crisp rim line with subtle vertical fade into the corner tips.
    final peakAlpha = (_isLightNeutral ? 0.80 : 0.96) * s;
    final tipAlpha = (_isLightNeutral ? 0.30 : 0.45) * s;
    canvas.drawPath(
      edgePath,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          stops: [0.0, topFrac, 1.0 - bottomFrac, 1.0],
          colors: [
            color.withValues(alpha: tipAlpha),
            color.withValues(alpha: peakAlpha),
            color.withValues(alpha: peakAlpha),
            color.withValues(alpha: fadesOut ? peakAlpha : tipAlpha),
          ],
        ).createShader(verticalRect),
    );

    // Ultra-fine luminous core along the outer rim in dark mode.
    if (isDark) {
      final corePath = _cachedTaperedEdgePath(h, _coreWidth);
      final coreColor = Color.lerp(color, Colors.white, 0.42)!;
      canvas.drawPath(
        corePath,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            stops: [0.0, topFrac * 1.2, 1.0 - bottomFrac * 1.2, 1.0],
            colors: [
              coreColor.withValues(alpha: 0.0),
              coreColor.withValues(alpha: 0.72 * s),
              coreColor.withValues(alpha: 0.72 * s),
              coreColor.withValues(alpha: fadesOut ? 0.72 * s : 0.0),
            ],
          ).createShader(verticalRect),
      );
    }

    if (fadesOut) {
      // One mask for the wash, halo, rim and core, so that they end together.
      final fade = math.min(_fadeHeight, h / 2);
      final fadeRect = Rect.fromLTWH(0, h - fade, size.width, fade);
      canvas
        ..drawRect(
          fadeRect,
          Paint()
            ..blendMode = BlendMode.dstIn
            ..shader = const LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Colors.black, Colors.transparent],
            ).createShader(fadeRect),
        )
        ..restore();
    }
  }

  Path _cachedTaperedEdgePath(double height, double width) {
    final roundedH = (height * 2).roundToDouble() / 2;
    final key = (roundedH, width, topRadius, bottomRadius);
    final existing = _pathCache[key];
    if (existing != null) return existing;
    if (_pathCache.length >= _maxPathCacheEntries) {
      _pathCache.clear();
    }
    return _pathCache[key] = _buildTaperedEdgePath(
      roundedH,
      width,
      topRadius,
      bottomRadius,
    );
  }

  static Path _buildTaperedEdgePath(
    double h,
    double width,
    double topRadius,
    double bottomRadius,
  ) {
    final r = math.min(topRadius, h / 2);
    final rb = math.min(bottomRadius, h / 2);
    final w = math.min(width, math.max(0.5, r - 0.5));
    final outerTop = Rect.fromCircle(center: Offset(r, r), radius: r);
    final outerBottom = Rect.fromCircle(center: Offset(rb, h - rb), radius: rb);
    // The inner edge is an ellipse narrower than the corner circle by [w]:
    // it sits [w] inside along the straight side and meets the corner at the
    // top and bottom edges, producing a smooth C1 taper to zero.
    final innerTop = Rect.fromCenter(
      center: Offset(r, r),
      width: 2 * (r - w),
      height: 2 * r,
    );
    final innerBottom = Rect.fromCenter(
      center: Offset(rb, h - rb),
      width: 2 * math.max(0, rb - w),
      height: 2 * rb,
    );
    final path = Path()
      ..moveTo(r, 0)
      ..arcTo(outerTop, 1.5 * math.pi, -0.5 * math.pi, false)
      ..lineTo(0, h - rb);
    if (rb > 0) {
      path
        ..arcTo(outerBottom, math.pi, -0.5 * math.pi, false)
        ..arcTo(innerBottom, 0.5 * math.pi, 0.5 * math.pi, false);
    } else {
      path.lineTo(w, h);
    }
    return path
      ..lineTo(w, r)
      ..arcTo(innerTop, math.pi, 0.5 * math.pi, false)
      ..close();
  }

  @override
  bool shouldRepaint(_LeftEdgeAccentPainter old) =>
      old.color != color ||
      old.strengthAnimation != strengthAnimation ||
      old.isDark != isDark ||
      old.topRadius != topRadius ||
      old.bottomRadius != bottomRadius;
}
