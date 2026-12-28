import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// Test-only override for [useLowFpsStatusAnimations].
///
/// When null, [useLowFpsStatusAnimations] follows
/// `defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.macOS`.
@visibleForTesting
bool? debugUseLowFpsStatusAnimationsOverride;

/// Whether ambient status animations and spinners should run on
/// [SharedAnimationClock] (~15 Hz) instead of per-widget display-VSync
/// `AnimationController`s.
///
/// Enabled on:
/// - Android, where Impeller/Vulkan currently has no partial repaint and no
///   `RepaintBoundary` GPU raster cache, so any 90/120 Hz ticker forces
///   full-viewport Vulkan re-rasterization on every VSync.
/// - macOS, where multi-pane layouts show multiple concurrent status indicators
///   and 60/120 Hz Metal frame submissions contend with GPU-heavy desktop apps
///   (such as Blender) and stall text/IME responsiveness.
bool get useLowFpsStatusAnimations =>
    debugUseLowFpsStatusAnimationsOverride ??
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.macOS);

/// Whether a status or spinner animation in [context] should currently animate.
///
/// Subscribes to both [TickerMode.valuesOf] (so hidden workspace panes stop
/// ticking) and [MediaQuery.disableAnimationsOf] (so reduced-motion settings
/// stay static).
bool shouldAnimateStatus(BuildContext context, {bool active = true}) =>
    active &&
    TickerMode.valuesOf(context).enabled &&
    !MediaQuery.disableAnimationsOf(context);

/// A reference-counted, lifecycle-aware low-FPS animation clock shared across
/// all concurrent status animations and spinners.
///
/// Running all active indicators off a single ~15 Hz timer prevents multiple
/// widgets from submitting staggered frames and cuts full-surface Vulkan
/// redraws by 6×–8× on 90/120 Hz Android displays while preserving 0.0 FPS when
/// idle.
///
/// Lifecycle guarantees:
/// - The periodic timer starts ONLY when the first listener attaches.
/// - The periodic timer cancels IMMEDIATELY when the last listener detaches
///   (zero idle CPU/GPU cost and zero pending timers in widget tests).
/// - The timer pauses automatically when the app enters
///   [AppLifecycleState.hidden], [AppLifecycleState.paused], or
///   [AppLifecycleState.detached], and resumes on [AppLifecycleState.resumed]
///   only if listeners are still attached.
class SharedAnimationClock extends ChangeNotifier {
  SharedAnimationClock({this.interval = defaultInterval});

  /// ~15 Hz (67 ms): 6× fewer frames on 90 Hz displays, 8× fewer on 120 Hz.
  static const Duration defaultInterval = Duration(milliseconds: 67);

  /// Process-wide singleton clock used by status widgets on Android.
  static final SharedAnimationClock instance = SharedAnimationClock();

  /// Tick cadence of this clock.
  final Duration interval;

  Timer? _timer;
  int _elapsedMicros = 0;
  int _tickCount = 0;
  bool _observerAttached = false;
  bool _pausedByLifecycle = false;
  late final _ClockLifecycleObserver _lifecycleObserver =
      _ClockLifecycleObserver(this);

  /// Whether the underlying periodic timer is currently active.
  bool get isRunning => _timer?.isActive ?? false;

  /// Whether the clock is currently suppressed because the app is backgrounded.
  bool get isPausedByLifecycle => _pausedByLifecycle;

  /// Total ticks emitted since this clock was created (or last reset).
  int get tickCount => _tickCount;

  /// Accumulated elapsed time across emitted ticks.
  Duration get elapsed => Duration(microseconds: _elapsedMicros);

  /// Whether at least one listener is currently subscribed.
  bool get hasActiveListeners => hasListeners;

  /// Monotonic sawtooth phase in `[0.0, 1.0)` over [period].
  double phase(Duration period) {
    final periodMicros = period.inMicroseconds;
    if (periodMicros <= 0) return 0.0;
    return (_elapsedMicros % periodMicros) / periodMicros;
  }

  /// Smooth symmetric ping-pong pulse in `[0.0, 1.0]` whose half-cycle
  /// duration matches [period] (equivalent to
  /// `AnimationController(duration: period).repeat(reverse: true)` with
  /// [curve]).
  double pulse(Duration period, {Curve curve = Curves.easeInOut}) {
    final periodMicros = period.inMicroseconds;
    if (periodMicros <= 0) return 1.0;
    final fullCycleMicros = periodMicros * 2;
    final pos = (_elapsedMicros % fullCycleMicros) / periodMicros;
    final linear = pos <= 1.0 ? pos : 2.0 - pos;
    return curve.transform(linear.clamp(0.0, 1.0));
  }

  /// Maps [pulse] linearly into `[begin, end]`.
  double pulseRange(
    Duration period, {
    required double begin,
    required double end,
    Curve curve = Curves.easeInOut,
  }) => begin + (end - begin) * pulse(period, curve: curve);

  @override
  void addListener(VoidCallback listener) {
    final wasEmpty = !hasListeners;
    super.addListener(listener);
    if (wasEmpty && hasListeners) {
      _attachLifecycleObserver();
      _syncTimer();
    }
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    if (!hasListeners) {
      _stopTimer();
      _detachLifecycleObserver();
    }
  }

  @visibleForTesting
  void handleAppLifecycleStateChanged(AppLifecycleState state) {
    if (_shouldPauseForLifecycle(state)) {
      _pausedByLifecycle = true;
      _stopTimer();
    } else if (state == AppLifecycleState.resumed) {
      _pausedByLifecycle = false;
      _syncTimer();
    }
  }

  /// Resets elapsed counters in unit tests (only safe when idle).
  @visibleForTesting
  void resetForTest() {
    _stopTimer();
    _detachLifecycleObserver();
    _elapsedMicros = 0;
    _tickCount = 0;
    _pausedByLifecycle = false;
  }

  static bool _shouldPauseForLifecycle(AppLifecycleState? state) =>
      state == AppLifecycleState.hidden ||
      state == AppLifecycleState.paused ||
      state == AppLifecycleState.detached;

  static WidgetsBinding? _maybeWidgetsBinding() {
    try {
      return WidgetsBinding.instance;
    } on Object {
      return null;
    }
  }

  void _attachLifecycleObserver() {
    if (_observerAttached) return;
    final binding = _maybeWidgetsBinding();
    if (binding == null) return;
    _pausedByLifecycle = _shouldPauseForLifecycle(binding.lifecycleState);
    binding.addObserver(_lifecycleObserver);
    _observerAttached = true;
  }

  void _detachLifecycleObserver() {
    if (!_observerAttached) return;
    _maybeWidgetsBinding()?.removeObserver(_lifecycleObserver);
    _observerAttached = false;
    _pausedByLifecycle = false;
  }

  void _syncTimer() {
    if (!hasListeners || _pausedByLifecycle) {
      _stopTimer();
      return;
    }
    if (_timer != null) return;
    _timer = Timer.periodic(interval, _onTick);
  }

  void _stopTimer() {
    _timer?.cancel();
    _timer = null;
  }

  void _onTick(Timer _) {
    if (!hasListeners || _pausedByLifecycle) {
      _stopTimer();
      return;
    }
    _tickCount++;
    _elapsedMicros += interval.inMicroseconds;
    notifyListeners();
  }

  @override
  void dispose() {
    _stopTimer();
    _detachLifecycleObserver();
    super.dispose();
  }
}

class _ClockLifecycleObserver with WidgetsBindingObserver {
  _ClockLifecycleObserver(this._clock);

  final SharedAnimationClock _clock;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _clock.handleAppLifecycleStateChanged(state);
  }
}

/// An [Animation<double>] backed by a [SharedAnimationClock] whose clock
/// subscription is gated by both [active] and active downstream listeners.
///
/// When [active] is false, no downstream listener is attached, or after
/// [dispose], this animation holds ZERO listeners on [clock] and reports
/// [idleValue]. That ensures hidden workspace panes (`TickerMode == false`),
/// reduced-motion settings, and idle states never keep the shared timer alive.
class SharedClockAnimation extends Animation<double>
    with AnimationLocalListenersMixin, AnimationLocalStatusListenersMixin {
  SharedClockAnimation({
    required this.clock,
    required this.evaluator,
    this.idleValue = 1.0,
  });

  final SharedAnimationClock clock;
  final double Function(SharedAnimationClock clock) evaluator;
  final double idleValue;

  bool _active = false;
  bool _subscribed = false;
  bool _disposed = false;
  int _listenerCount = 0;

  bool get isActive => _active;

  /// Updates whether this animation should subscribe to [clock].
  void setActive(bool value) {
    if (_disposed || _active == value) return;
    _active = value;
    _syncSubscription();
  }

  @override
  void didRegisterListener() {
    _listenerCount++;
    _syncSubscription();
  }

  @override
  void didUnregisterListener() {
    if (_listenerCount > 0) _listenerCount--;
    _syncSubscription();
  }

  void _syncSubscription() {
    final shouldSubscribe = !_disposed && _active && _listenerCount > 0;
    if (shouldSubscribe && !_subscribed) {
      clock.addListener(_onClockTick);
      _subscribed = true;
    } else if (!shouldSubscribe && _subscribed) {
      clock.removeListener(_onClockTick);
      _subscribed = false;
    }
  }

  void _onClockTick() {
    if (!_disposed && _active) {
      notifyListeners();
    }
  }

  @override
  AnimationStatus get status =>
      _active ? AnimationStatus.forward : AnimationStatus.dismissed;

  @override
  double get value => _active ? evaluator(clock) : idleValue;

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _active = false;
    if (_subscribed) {
      clock.removeListener(_onClockTick);
      _subscribed = false;
    }
    _listenerCount = 0;
    clearListeners();
    clearStatusListeners();
  }
}
