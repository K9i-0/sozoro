import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:material_ui/material_ui.dart';

/// Standard animation duration for hiding/showing chat top & bottom chrome.
const Duration kChatChromeAnimationDuration = Duration(milliseconds: 220);

/// Standard animation curve for hiding/showing chat top & bottom chrome.
const Curve kChatChromeAnimationCurve = Curves.easeOutCubic;

/// Tracks whether the top & bottom chat chrome (AppBar, mode bar, composer)
/// should hide on scroll to expand the reading viewport in single-pane mode.
///
/// Responds only to user-initiated vertical scroll gestures, ignoring
/// programmatic jumps and streaming auto-scroll.
class ChatChromeVisibilityController {
  ChatChromeVisibilityController({
    this.hideScrollThreshold = 48.0,
    this.showScrollThreshold = 64.0,
    this.nearLatestThreshold = 32.0,
    this.minScrollableExtent = 120.0,
  });

  /// Cumulative drag distance toward older messages before hiding chrome.
  final double hideScrollThreshold;

  /// Cumulative drag distance toward newer messages before restoring chrome.
  final double showScrollThreshold;

  /// Distance from the latest edge within which chrome is always visible.
  final double nearLatestThreshold;

  /// Minimum total scrollable extent required before hiding is allowed.
  final double minScrollableExtent;

  final _headerHidden = ValueNotifier(false);
  final _composerHidden = ValueNotifier(false);
  bool _hidden = false;
  bool _enabled = true;
  bool _forceVisible = false;
  bool _keyboardVisible = false;
  bool _composerFocused = false;
  bool _hasDraft = false;
  bool _userScrollActive = false;
  double _accumulatedTowardPast = 0.0;
  bool _disposed = false;
  bool _notifyScheduled = false;

  /// The AppBar and top overlays follow the transcript even while typing.
  ValueListenable<bool> get headerHidden => _headerHidden;
  ValueListenable<bool> get composerHidden => _composerHidden;
  bool get isHidden => _hidden;

  /// Only the active chat composer opts out of dismiss-on-scroll.
  bool get keepComposerFocus => _enabled && _composerFocused;

  // Preserve both bars for an inactive draft or another field's keyboard.
  bool get _pinned =>
      !_enabled ||
      _forceVisible ||
      (!_composerFocused && (_hasDraft || _keyboardVisible));

  /// Updates external constraints (single-pane mode, keyboard, approval
  /// overlays). Safe to call during `build`.
  void setConstraints({
    required bool enabled,
    required bool forceVisible,
    bool keyboardVisible = false,
  }) {
    _enabled = enabled;
    _forceVisible = forceVisible;
    _keyboardVisible = keyboardVisible;
    if (_pinned) show();
  }

  void setHasDraft(bool hasDraft) {
    if (_hasDraft == hasDraft) return;
    _hasDraft = hasDraft;
    if (_pinned) show();
  }

  void setComposerFocused(bool focused) {
    if (_composerFocused == focused) return;
    _composerFocused = focused;
    if (_pinned) {
      show();
    } else {
      _syncVisibility(deferIfBuilding: true);
    }
  }

  /// Explicitly restores the chrome (e.g. when tapping Scroll to Bottom).
  void show() {
    _accumulatedTowardPast = 0.0;
    _setHidden(false, deferIfBuilding: true);
  }

  /// Resets scroll tracking state when switching sessions or bots.
  void reset() {
    _userScrollActive = false;
    _accumulatedTowardPast = 0.0;
    _setHidden(false, deferIfBuilding: true);
  }

  /// Feeds a vertical [ScrollNotification] from the chat transcript.
  ///
  /// Always returns `false` so ancestor listeners still receive the event.
  /// Set [reverse] to `true` for standard bottom-anchored reverse chat lists
  /// (`ListView(reverse: true)`) and `false` for top-down lists (such as the
  /// focused Bot timeline `CustomScrollView`).
  bool handleScrollNotification(
    ScrollNotification notification, {
    bool reverse = true,
  }) {
    if (_disposed) return false;
    if (notification.depth != 0 || notification.metrics.axis != Axis.vertical) {
      return false;
    }

    if (notification is ScrollStartNotification) {
      _userScrollActive = notification.dragDetails != null;
      _accumulatedTowardPast = 0.0;
      return false;
    }

    if (notification is UserScrollNotification) {
      if (notification.direction != ScrollDirection.idle) {
        _userScrollActive = true;
      }
      return false;
    }

    if (notification is ScrollEndNotification) {
      _userScrollActive = false;
      _accumulatedTowardPast = 0.0;
      return false;
    }

    if (notification is! ScrollUpdateNotification) return false;

    final metrics = notification.metrics;
    final scrollableExtent = metrics.maxScrollExtent - metrics.minScrollExtent;
    final distanceFromLatest = reverse
        ? (metrics.pixels - metrics.minScrollExtent)
        : (metrics.maxScrollExtent - metrics.pixels);

    if (_pinned ||
        scrollableExtent < minScrollableExtent ||
        distanceFromLatest <= nearLatestThreshold) {
      _accumulatedTowardPast = 0.0;
      if (_hidden) _setHidden(false);
      return false;
    }

    // Ignore bounce-back outside valid scroll bounds (e.g. iOS overscroll).
    if (metrics.outOfRange) {
      return false;
    }

    // Ignore programmatic scrolls and streaming content layout shifts.
    if (!_userScrollActive && notification.dragDetails == null) {
      return false;
    }

    final delta = notification.scrollDelta ?? 0.0;
    if (delta == 0.0) return false;

    // Positive means scrolling toward older messages (finger drags downward).
    final towardPast = reverse ? delta : -delta;
    if ((towardPast > 0 && _accumulatedTowardPast < 0) ||
        (towardPast < 0 && _accumulatedTowardPast > 0)) {
      _accumulatedTowardPast = 0.0;
    }
    _accumulatedTowardPast += towardPast;

    if (!_hidden && _accumulatedTowardPast >= hideScrollThreshold) {
      _accumulatedTowardPast = 0.0;
      _setHidden(true);
    } else if (_hidden && _accumulatedTowardPast <= -showScrollThreshold) {
      _accumulatedTowardPast = 0.0;
      _setHidden(false);
    }

    return false;
  }

  void _setHidden(bool next, {bool deferIfBuilding = false}) {
    if (_disposed || _hidden == next) return;
    _hidden = next;
    _syncVisibility(deferIfBuilding: deferIfBuilding);
  }

  void _syncVisibility({required bool deferIfBuilding}) {
    if (_disposed) return;
    if (deferIfBuilding &&
        SchedulerBinding.instance.schedulerPhase ==
            SchedulerPhase.persistentCallbacks) {
      if (!_notifyScheduled) {
        _notifyScheduled = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _notifyScheduled = false;
          if (!_disposed) _publishVisibility();
        });
      }
    } else {
      _publishVisibility();
    }
  }

  void _publishVisibility() {
    _headerHidden.value = _hidden;
    _composerHidden.value = _hidden && !_composerFocused;
  }

  void dispose() {
    _disposed = true;
    _headerHidden.dispose();
    _composerHidden.dispose();
  }
}

/// Wraps a chat [AppBar] so it slides up out of view when [hiddenListenable]
/// becomes `true`, while optionally keeping a [persistentTopOverlay] (such as
/// the session [StatusLine]) pinned right below the system status bar.
class CollapsibleChatAppBar extends StatelessWidget
    implements PreferredSizeWidget {
  const CollapsibleChatAppBar({
    super.key,
    required this.child,
    required this.hiddenListenable,
    this.persistentTopOverlay,
    this.showStatusBarScrim = true,
  });

  final PreferredSizeWidget child;
  final ValueListenable<bool> hiddenListenable;
  final Widget? persistentTopOverlay;
  final bool showStatusBarScrim;

  @override
  Size get preferredSize => child.preferredSize;

  @override
  Widget build(BuildContext context) {
    final topPadding = MediaQuery.paddingOf(context).top;
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final duration = disableAnimations
        ? Duration.zero
        : kChatChromeAnimationDuration;
    final surface = Theme.of(context).colorScheme.surface;

    return ValueListenableBuilder<bool>(
      valueListenable: hiddenListenable,
      builder: (context, hidden, appBarChild) {
        return Stack(
          clipBehavior: Clip.none,
          children: [
            ClipRect(
              child: AnimatedSlide(
                key: const ValueKey('collapsible_chat_appbar_slide'),
                offset: hidden ? const Offset(0, -1) : Offset.zero,
                duration: duration,
                curve: kChatChromeAnimationCurve,
                child: IgnorePointer(
                  ignoring: hidden,
                  child: ExcludeSemantics(
                    excluding: hidden,
                    child: appBarChild,
                  ),
                ),
              ),
            ),
            if (showStatusBarScrim || persistentTopOverlay != null)
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: IgnorePointer(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (showStatusBarScrim && topPadding > 0)
                        AnimatedOpacity(
                          opacity: hidden ? 1.0 : 0.0,
                          duration: duration,
                          curve: kChatChromeAnimationCurve,
                          child: Container(
                            height: topPadding,
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [
                                  surface.withValues(alpha: 0.96),
                                  surface.withValues(alpha: 0.86),
                                ],
                              ),
                            ),
                          ),
                        )
                      else if (topPadding > 0)
                        SizedBox(height: topPadding),
                      ?persistentTopOverlay,
                    ],
                  ),
                ),
              ),
          ],
        );
      },
      child: child,
    );
  }
}

/// Creates and disposes a [ChatChromeVisibilityController] scoped to [resetKey]
/// (e.g. the active session ID), resetting visibility whenever [resetKey]
/// changes.
ChatChromeVisibilityController useChatChromeVisibility(
  Object? resetKey,
  TextEditingController input,
) {
  final controller = useMemoized(ChatChromeVisibilityController.new);
  useEffect(() => controller.dispose, const []);
  useEffect(() {
    controller.reset();
    return null;
  }, [resetKey]);
  useEffect(() {
    void syncDraft() => controller.setHasDraft(input.text.trim().isNotEmpty);
    syncDraft();
    input.addListener(syncDraft);
    return () => input.removeListener(syncDraft);
  }, [input]);
  return controller;
}

/// Provides the top inset covered by an overlaid collapsible chat header
/// (status bar + AppBar) when `extendBodyBehindAppBar` is active.
class ChatHeaderInsetScope extends InheritedWidget {
  const ChatHeaderInsetScope({
    super.key,
    required this.topInset,
    required super.child,
  });

  final double topInset;

  static double of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<ChatHeaderInsetScope>()
          ?.topInset ??
      0.0;

  @override
  bool updateShouldNotify(ChatHeaderInsetScope oldWidget) =>
      (oldWidget.topInset - topInset).abs() > 0.5;
}

/// Positions [child] directly below the overlaid collapsible chat header
/// (at `top: ChatHeaderInsetScope.of(context)`).
class ChatHeaderInsetPositioned extends StatelessWidget {
  const ChatHeaderInsetPositioned({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Positioned(
      top: ChatHeaderInsetScope.of(context),
      left: 0,
      right: 0,
      child: child,
    );
  }
}

/// Slides and fades a top chat overlay (such as `SessionModeBar` or
/// `UsageSummaryBar`) out of view when [hiddenListenable] is `true`.
class CollapsibleTopOverlay extends StatelessWidget {
  const CollapsibleTopOverlay({
    super.key,
    required this.hiddenListenable,
    required this.child,
  });

  final ValueListenable<bool> hiddenListenable;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final duration = disableAnimations
        ? Duration.zero
        : kChatChromeAnimationDuration;

    return ValueListenableBuilder<bool>(
      valueListenable: hiddenListenable,
      builder: (context, hidden, overlayChild) {
        return IgnorePointer(
          ignoring: hidden,
          child: ExcludeSemantics(
            excluding: hidden,
            child: AnimatedSlide(
              offset: hidden ? const Offset(0, -1.5) : Offset.zero,
              duration: duration,
              curve: kChatChromeAnimationCurve,
              child: AnimatedOpacity(
                opacity: hidden ? 0.0 : 1.0,
                duration: duration,
                curve: kChatChromeAnimationCurve,
                child: overlayChild,
              ),
            ),
          ),
        );
      },
      child: child,
    );
  }
}
