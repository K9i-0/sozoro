import 'package:material_ui/material_ui.dart';

import '../../../models/messages.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/shared_low_fps_clock.dart';

/// A thin glowing line at the bottom of the AppBar that indicates session status.
///
/// When active (running/starting/compacting), the line pulses with a glow effect.
/// When idle, it shows as a subtle static line.
class StatusLine extends StatefulWidget implements PreferredSizeWidget {
  final ProcessStatus status;
  final bool inPlanMode;

  const StatusLine({super.key, required this.status, this.inPlanMode = false});

  @override
  Size get preferredSize => const Size.fromHeight(2);

  @override
  State<StatusLine> createState() => _StatusLineState();
}

class _StatusLineState extends State<StatusLine>
    with SingleTickerProviderStateMixin {
  static const _pulseDuration = Duration(milliseconds: 1500);
  static const _minOpacity = 0.3;
  static const _maxOpacity = 1.0;
  static const _staticActiveOpacity = 0.85;

  AnimationController? _controller;
  Animation<double>? _glowAnimation;
  SharedClockAnimation? _clockAnimation;
  bool _usingLowFps = false;
  bool _shouldAnimate = false;

  bool get _isActive =>
      widget.status == ProcessStatus.running ||
      widget.status == ProcessStatus.starting ||
      widget.status == ProcessStatus.compacting;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncDriver();
  }

  @override
  void didUpdateWidget(StatusLine oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncDriver();
  }

  void _syncDriver() {
    final lowFps = useLowFpsStatusAnimations;
    final shouldAnimate = shouldAnimateStatus(context, active: _isActive);
    _usingLowFps = lowFps;
    _shouldAnimate = shouldAnimate;

    if (lowFps) {
      if (_controller != null) {
        _controller!.dispose();
        _controller = null;
        _glowAnimation = null;
      }
      _clockAnimation ??= SharedClockAnimation(
        clock: SharedAnimationClock.instance,
        evaluator: (clock) => clock.pulseRange(
          _pulseDuration,
          begin: _minOpacity,
          end: _maxOpacity,
        ),
        idleValue: _staticActiveOpacity,
      );
      _clockAnimation!.setActive(shouldAnimate);
    } else {
      if (_clockAnimation != null) {
        _clockAnimation!.dispose();
        _clockAnimation = null;
      }
      if (shouldAnimate) {
        if (_controller == null) {
          _controller = AnimationController(
            duration: _pulseDuration,
            vsync: this,
          );
          _glowAnimation = Tween<double>(begin: _minOpacity, end: _maxOpacity)
              .animate(
                CurvedAnimation(parent: _controller!, curve: Curves.easeInOut),
              );
        }
        if (!_controller!.isAnimating) {
          _controller!.repeat(reverse: true);
        }
      } else if (_controller != null) {
        if (_controller!.isAnimating) {
          _controller!.stop();
        }
        _controller!.reset();
      }
    }
  }

  @override
  void dispose() {
    _clockAnimation?.dispose();
    _controller?.dispose();
    super.dispose();
  }

  Widget _buildActiveLine(Color color, double glowOpacity) {
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            color.withValues(alpha: glowOpacity * 0.45),
            color.withValues(alpha: glowOpacity),
            color.withValues(alpha: glowOpacity * 0.45),
          ],
        ),
      ),
      child: const SizedBox(height: 2, width: double.infinity),
    );
  }

  @override
  Widget build(BuildContext context) {
    final appColors = Theme.of(context).extension<AppColors>()!;

    final color = switch (widget.status) {
      ProcessStatus.starting => appColors.statusStarting,
      ProcessStatus.idle => appColors.statusIdle,
      ProcessStatus.running => appColors.statusRunning,
      ProcessStatus.waitingApproval => appColors.statusApproval,
      ProcessStatus.compacting => appColors.statusCompacting,
    };

    if (!_isActive) {
      return ColoredBox(
        color: color.withValues(alpha: 0.4),
        child: const SizedBox(height: 2, width: double.infinity),
      );
    }

    final Animation<double>? animation = _usingLowFps
        ? _clockAnimation
        : _glowAnimation;
    if (!_shouldAnimate || animation == null) {
      return RepaintBoundary(
        child: _buildActiveLine(color, _staticActiveOpacity),
      );
    }

    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: animation,
        builder: (context, child) => _buildActiveLine(color, animation.value),
      ),
    );
  }
}
