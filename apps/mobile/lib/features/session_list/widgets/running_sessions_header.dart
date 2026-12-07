import 'package:material_ui/material_ui.dart';

import '../../../theme/app_theme.dart';
import '../../../widgets/shared_low_fps_clock.dart';

/// Header of the Running section of the session list: the status label and,
/// to its right, the plan usage summary. The usage settings preview renders
/// this same widget so it matches the list.
class RunningSessionsHeader extends StatelessWidget {
  final String label;
  final String emptyLabel;
  final Color color;
  final Widget? usageSummary;
  final bool showEmptyMessage;

  /// Whether at least one session is actively working / waiting for approval.
  /// Keeps the icon stationary when all sessions are idle/ready.
  final bool animate;

  /// Whether this is the header of the session list itself, whose width is
  /// kept in [lastListWidth].
  final bool recordWidth;

  const RunningSessionsHeader({
    super.key,
    required this.label,
    required this.emptyLabel,
    required this.color,
    required this.usageSummary,
    required this.showEmptyMessage,
    this.animate = false,
    this.recordWidth = false,
  });

  /// Width the header last had in the session list, for the settings preview.
  /// Null until the list has been laid out.
  static double? lastListWidth;

  @override
  Widget build(BuildContext context) {
    final appColors = Theme.of(context).extension<AppColors>()!;
    final hasUsage = usageSummary != null;
    final headerRow = Padding(
      padding: EdgeInsets.only(
        left: 2,
        top: hasUsage ? 0 : 10,
        bottom: hasUsage ? 0 : 6,
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: hasUsage ? 44 : 24),
        child: Row(
          key: const ValueKey('running_sessions_header'),
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            _RunningHeaderIcon(
              color: color,
              animate: animate && !showEmptyMessage,
            ),
            const SizedBox(width: 4),
            Text(
              label,
              key: const ValueKey('running_sessions_header_label'),
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.5,
                color: color,
              ),
            ),
            if (hasUsage) ...[
              const SizedBox(width: 10),
              Expanded(child: SizedBox(height: 44, child: usageSummary!)),
            ],
          ],
        ),
      ),
    );

    final header = recordWidth
        ? LayoutBuilder(
            builder: (context, constraints) {
              if (constraints.maxWidth.isFinite) {
                lastListWidth = constraints.maxWidth;
              }
              return headerRow;
            },
          )
        : headerRow;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        header,
        if (showEmptyMessage)
          Padding(
            padding: EdgeInsets.only(left: 4, top: hasUsage ? 0 : 4),
            child: Text(
              emptyLabel,
              key: const ValueKey('running_sessions_empty_message'),
              style: TextStyle(fontSize: 12, color: appColors.subtleText),
            ),
          ),
      ],
    );
  }
}

/// Glowing play icon for the Running section header, echoing the glow and
/// breathing cadence of `SessionStatusDot` on running cards.
class _RunningHeaderIcon extends StatefulWidget {
  final Color color;
  final bool animate;

  const _RunningHeaderIcon({required this.color, required this.animate});

  @override
  State<_RunningHeaderIcon> createState() => _RunningHeaderIconState();
}

class _RunningHeaderIconState extends State<_RunningHeaderIcon>
    with SingleTickerProviderStateMixin {
  static const _pulseDuration = Duration(milliseconds: 1200);
  static const _minPulse = 0.55;
  static const _maxPulse = 1.0;

  AnimationController? _pulseController;
  Animation<double>? _pulseAnimation;
  SharedClockAnimation? _clockAnimation;
  bool _usingLowFps = false;
  bool _shouldAnimate = false;

  void _syncAnimation() {
    final lowFps = useLowFpsStatusAnimations;
    final shouldAnimate = shouldAnimateStatus(context, active: widget.animate);
    _usingLowFps = lowFps;
    _shouldAnimate = shouldAnimate;

    if (lowFps) {
      if (_pulseController != null) {
        _pulseController!.dispose();
        _pulseController = null;
        _pulseAnimation = null;
      }
      _clockAnimation ??= SharedClockAnimation(
        clock: SharedAnimationClock.instance,
        evaluator: (clock) =>
            clock.pulseRange(_pulseDuration, begin: _minPulse, end: _maxPulse),
        idleValue: _maxPulse,
      );
      _clockAnimation!.setActive(shouldAnimate);
    } else {
      if (_clockAnimation != null) {
        _clockAnimation!.dispose();
        _clockAnimation = null;
      }
      if (shouldAnimate) {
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
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncAnimation();
  }

  @override
  void didUpdateWidget(_RunningHeaderIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncAnimation();
  }

  @override
  void dispose() {
    _clockAnimation?.dispose();
    _pulseController?.dispose();
    super.dispose();
  }

  Widget _buildAnimatedIcon(double pulse) {
    return SizedBox.square(
      dimension: 17,
      child: Stack(
        alignment: Alignment.center,
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: RadialGradient(
                colors: [
                  widget.color.withValues(alpha: pulse * 0.32),
                  widget.color.withValues(alpha: 0),
                ],
              ),
            ),
            child: const SizedBox.expand(),
          ),
          Icon(
            Icons.play_arrow_rounded,
            key: const ValueKey('running_sessions_header_icon'),
            size: 17,
            color: widget.color.withValues(alpha: pulse),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.animate) {
      return Icon(
        Icons.play_arrow_rounded,
        key: const ValueKey('running_sessions_header_icon'),
        size: 17,
        color: widget.color.withValues(alpha: 0.88),
      );
    }

    final Animation<double>? animation = _usingLowFps
        ? _clockAnimation
        : _pulseAnimation;
    if (!_shouldAnimate || animation == null) {
      return RepaintBoundary(child: _buildAnimatedIcon(_maxPulse));
    }

    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: animation,
        builder: (context, _) => _buildAnimatedIcon(animation.value),
      ),
    );
  }
}
