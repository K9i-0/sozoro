import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../../services/floating_keyboard_service.dart';
import '../../../widgets/chat_chrome_visibility.dart';
import '../../../widgets/frosted_composer.dart';
import '../../../widgets/soft_keyboard_dismissal.dart';

/// Height reserved above the composer while a completion overlay is shown.
/// Matches the `maxHeight` of the slash / mention overlays plus a gap.
const double floatingComposerCompletionReserve = 228;

/// Gap between a floating keyboard and the composer above it.
const double floatingComposerKeyboardGap = 8;

/// Minimum distance from the top of the layout to the floating composer.
const double floatingComposerTopMargin = 8;

/// Top of the composer while it floats above an iPad floating keyboard.
///
/// The composer sits [floatingComposerKeyboardGap] above the keyboard and
/// only follows it vertically. While a completion overlay is visible, the
/// composer stays at least [completionReserve] below the top so the options
/// (which grow upward from the composer) remain on screen.
@visibleForTesting
double floatingComposerTop({
  required double keyboardTop,
  required double composerHeight,
  required double availableHeight,
  double completionReserve = 0,
}) {
  final minTop = floatingComposerTopMargin + completionReserve;
  final maxTop = math.max(minTop, availableHeight - composerHeight);
  return (keyboardTop - floatingComposerKeyboardGap - composerHeight).clamp(
    minTop,
    maxTop,
  );
}

/// Lets the composer report whether a completion overlay is visible.
class FloatingComposerScope extends InheritedWidget {
  const FloatingComposerScope({
    super.key,
    required this.onCompletionVisibilityChanged,
    required super.child,
  });

  final ValueChanged<bool> onCompletionVisibilityChanged;

  static FloatingComposerScope? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<FloatingComposerScope>();

  @override
  bool updateShouldNotify(FloatingComposerScope oldWidget) => false;
}

/// Exposes the composer state to the chat content: whether it floats above
/// an iPad floating keyboard (to switch keyboard-dismiss gestures) and how
/// much of the content's bottom it covers.
class FloatingComposerStatus extends InheritedWidget {
  const FloatingComposerStatus({
    super.key,
    required this.isFloating,
    this.obscuredBottom = 0,
    this.visibleObscuredBottomListenable,
    required super.child,
  });

  final bool isFloating;

  /// Height at the bottom of the content covered by the bars and the frosted
  /// composer when shown. Scrollables pad by this stable value so their last
  /// item stays reachable without jumping when the chrome hides on scroll.
  final double obscuredBottom;

  /// Live height of the currently visible bottom chrome (animates toward `0`
  /// as the composer slides out of view). Floating buttons above the composer
  /// listen to this so they track the chrome smoothly without rebuilding the
  /// message list.
  final ValueListenable<double>? visibleObscuredBottomListenable;

  static final ValueNotifier<double> _zeroNotifier = ValueNotifier<double>(0);

  /// [obscuredBottom] of the nearest status, registering a dependency.
  static double obscuredBottomOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<FloatingComposerStatus>()
          ?.obscuredBottom ??
      0;

  /// Live [ValueListenable] of the currently visible bottom chrome height, or
  /// `null` when [FloatingComposerLayout] is not providing animated visibility
  /// (e.g. standalone [FloatingComposerStatus] in tests).
  static ValueListenable<double>? maybeVisibleObscuredBottomListenableOf(
    BuildContext context,
  ) => context
      .dependOnInheritedWidgetOfExactType<FloatingComposerStatus>()
      ?.visibleObscuredBottomListenable;

  /// Live [ValueListenable] of the currently visible bottom chrome height.
  /// Falls back to a constant zero listenable when outside
  /// [FloatingComposerLayout].
  static ValueListenable<double> visibleObscuredBottomListenableOf(
    BuildContext context,
  ) => maybeVisibleObscuredBottomListenableOf(context) ?? _zeroNotifier;

  /// Reads the current value without registering a dependency (for gesture
  /// and notification callbacks).
  static bool isFloatingOf(BuildContext context) =>
      context
          .getInheritedWidgetOfExactType<FloatingComposerStatus>()
          ?.isFloating ??
      false;

  @override
  bool updateShouldNotify(FloatingComposerStatus oldWidget) =>
      oldWidget.isFloating != isFloating ||
      oldWidget.obscuredBottom != obscuredBottom ||
      oldWidget.visibleObscuredBottomListenable !=
          visibleObscuredBottomListenable;
}

/// Chat body + bottom bars + composer.
///
/// Normally [bars] and the frosted [composer] sit at the bottom over
/// [content], which extends behind them and gets
/// [FloatingComposerStatus.obscuredBottom] to pad its scrollables. While the
/// composer has focus and an iPad floating keyboard is shown, [bars] stay at
/// the bottom and the composer floats just above the keyboard, so messages
/// stay visible above and below it. Without a composer (approval UI), the
/// content simply ends above the bars.
///
/// While floating, the keyboard follows ChatGPT's behavior: scrolling the
/// chat keeps it open (see [FloatingComposerStatus]); tapping the chat area
/// or swiping the composer down closes it.
///
/// The composer keeps the same element in both modes, so in-progress input,
/// attachments and overlay state survive switching keyboard modes.
class FloatingComposerLayout extends StatefulWidget {
  const FloatingComposerLayout({
    super.key,
    required this.content,
    required this.bars,
    this.composer,
    this.keyboardFrame,
    this.chromeHiddenListenable,
    this.onComposerFocusChanged,
  });

  final Widget content;
  final Widget bars;
  final Widget? composer;

  /// Overrides the [FloatingKeyboardService] lookup (tests).
  final ValueListenable<KeyboardGuideFrame?>? keyboardFrame;

  /// When its value becomes `true`, [bars] and [composer] slide down out of
  /// view while [content] stays full height without shifting its scroll anchor.
  final ValueListenable<bool>? chromeHiddenListenable;

  /// Notifies the parent when focus enters or leaves [composer].
  final ValueChanged<bool>? onComposerFocusChanged;

  @override
  State<FloatingComposerLayout> createState() => _FloatingComposerLayoutState();
}

class _FloatingComposerLayoutState extends State<FloatingComposerLayout>
    with SingleTickerProviderStateMixin {
  final BackdropKey _backdropKey = BackdropKey();
  late final AnimationController _hideController;
  late final Animation<double> _hideAnimation;
  final ValueNotifier<double> _visibleObscuredBottom = ValueNotifier<double>(0);
  ValueListenable<KeyboardGuideFrame?>? _keyboardFrame;
  bool _composerFocused = false;
  bool _completionVisible = false;
  bool _chromeHidden = false;
  bool _chromeOffscreen = false;
  bool _clipping = false;
  Offset _origin = Offset.zero;
  double _obscuredBottom = 0;

  @override
  void initState() {
    super.initState();
    _hideController = AnimationController(
      vsync: this,
      duration: kChatChromeAnimationDuration,
    );
    _hideAnimation = CurvedAnimation(
      parent: _hideController,
      curve: kChatChromeAnimationCurve,
    );
    _hideController.addListener(_onHideProgressChanged);
    _chromeHidden = widget.chromeHiddenListenable?.value ?? false;
    if (_chromeHidden) {
      _hideController.value = 1.0;
      _chromeOffscreen = true;
      _clipping = true;
    }
    widget.chromeHiddenListenable?.addListener(_onChromeHiddenChanged);
  }

  /// Reported by the layout delegate; applied on the next frame.
  void _onObscuredBottomChanged(double value) {
    final visible = _computeVisibleObscuredBottom(value);
    if ((_visibleObscuredBottom.value - visible).abs() > 0.5) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _updateVisibleObscuredBottom();
      });
    }
    if ((value - _obscuredBottom).abs() <= 0.5) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || (value - _obscuredBottom).abs() <= 0.5) return;
      setState(() {
        _obscuredBottom = value;
        _updateVisibleObscuredBottom();
      });
    });
  }

  double _computeVisibleObscuredBottom(double obscured) {
    final progress = _effectiveHideProgress;
    return math.max(0.0, obscured * (1.0 - progress));
  }

  double get _effectiveHideProgress {
    if (widget.composer == null) return 0.0;
    return _hideAnimation.value;
  }

  void _updateVisibleObscuredBottom() {
    final next = _computeVisibleObscuredBottom(_obscuredBottom);
    if ((_visibleObscuredBottom.value - next).abs() > 0.5 ||
        (next == 0 && _visibleObscuredBottom.value != 0)) {
      _visibleObscuredBottom.value = next;
    }
  }

  void _onHideProgressChanged() {
    _updateVisibleObscuredBottom();
    final offscreen = _hideController.value >= 1.0 && _chromeHidden;
    final clipping = _chromeHidden || _hideController.value > 0.0;
    if ((offscreen != _chromeOffscreen || clipping != _clipping) && mounted) {
      setState(() {
        _chromeOffscreen = offscreen;
        _clipping = clipping;
      });
    }
  }

  void _onChromeHiddenChanged() {
    final next = widget.chromeHiddenListenable?.value ?? false;
    if (next == _chromeHidden) return;
    _chromeHidden = next;
    if (!mounted) return;
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    if (disableAnimations) {
      _hideController.value = next ? 1.0 : 0.0;
      _updateVisibleObscuredBottom();
      setState(() {
        _chromeOffscreen = next;
        _clipping = next;
      });
    } else {
      setState(() {
        if (!next) _chromeOffscreen = false;
        _clipping = true;
      });
      unawaited(_hideController.animateTo(next ? 1.0 : 0.0));
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _resolveKeyboardFrame();
  }

  @override
  void didUpdateWidget(covariant FloatingComposerLayout oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.keyboardFrame != widget.keyboardFrame) {
      _resolveKeyboardFrame();
    }
    if (oldWidget.chromeHiddenListenable != widget.chromeHiddenListenable) {
      oldWidget.chromeHiddenListenable?.removeListener(_onChromeHiddenChanged);
      widget.chromeHiddenListenable?.addListener(_onChromeHiddenChanged);
      _onChromeHiddenChanged();
    }
    if (oldWidget.composer != null && widget.composer == null) {
      _clearComposerFocus();
      _updateVisibleObscuredBottom();
    }
  }

  void _resolveKeyboardFrame() {
    final next =
        widget.keyboardFrame ??
        context.read<FloatingKeyboardService?>()?.floatingFrame;
    if (identical(next, _keyboardFrame)) return;
    _keyboardFrame?.removeListener(_onKeyboardFrameChanged);
    _keyboardFrame = next;
    _keyboardFrame?.addListener(_onKeyboardFrameChanged);
  }

  @override
  void dispose() {
    widget.chromeHiddenListenable?.removeListener(_onChromeHiddenChanged);
    _clearComposerFocus();
    _hideController.removeListener(_onHideProgressChanged);
    _hideController.dispose();
    _visibleObscuredBottom.dispose();
    _keyboardFrame?.removeListener(_onKeyboardFrameChanged);
    super.dispose();
  }

  void _onKeyboardFrameChanged() {
    if (mounted) setState(() {});
  }

  void _onComposerFocusChanged(bool focused) {
    if (focused == _composerFocused) return;
    setState(() => _composerFocused = focused);
    widget.onComposerFocusChanged?.call(focused);
  }

  // Removing the Focus widget for an approval or a disconnect can dispose
  // its listener before the focus loss is delivered.
  void _clearComposerFocus() {
    if (!_composerFocused) return;
    _composerFocused = false;
    widget.onComposerFocusChanged?.call(false);
  }

  /// Called from the composer's build (via hooks), so defer the rebuild.
  void _onCompletionVisibilityChanged(bool visible) {
    if (visible == _completionVisible) return;
    _completionVisible = visible;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() {});
    });
  }

  double _composerDragDistance = 0;

  void _dismissKeyboard() {
    FocusManager.instance.primaryFocus?.unfocus();
    unawaited(hideSoftKeyboard());
  }

  void _onComposerDragEnd(DragEndDetails details) {
    final distance = _composerDragDistance;
    _composerDragDistance = 0;
    if (distance > 24 || (details.primaryVelocity ?? 0) > 300) {
      _dismissKeyboard();
    }
  }

  /// The native rect is in view coordinates; keep our global origin from the
  /// last layout to convert it.
  void _syncOrigin() {
    if (!mounted) return;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize || !box.attached) return;
    final origin = box.localToGlobal(Offset.zero);
    if ((origin - _origin).distance <= 0.5) return;
    setState(() => _origin = origin);
  }

  @override
  Widget build(BuildContext context) {
    final frame = _keyboardFrame?.value;
    final composer = widget.composer;
    final floating =
        frame != null &&
        composer != null &&
        _composerFocused &&
        View.of(context).viewInsets.bottom == 0;
    if (frame != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _syncOrigin());
    }

    final hideActive = !floating && composer != null;
    final chromeHidden = hideActive && _chromeHidden;
    final chromeOffscreen = hideActive && _chromeOffscreen;

    return BackdropGroup(
      backdropKey: _backdropKey,
      child: ClipRect(
        clipBehavior: hideActive && _clipping ? Clip.hardEdge : Clip.none,
        child: CustomMultiChildLayout(
          delegate: _FloatingComposerLayoutDelegate(
            keyboardTop: floating ? frame.rect.top - _origin.dy : null,
            completionReserve: _completionVisible
                ? floatingComposerCompletionReserve
                : 0,
            onObscuredBottomChanged: _onObscuredBottomChanged,
            hideProgress: hideActive ? _hideAnimation : null,
          ),
          children: [
            LayoutId(
              id: _Slot.content,
              child: FloatingComposerStatus(
                isFloating: floating,
                obscuredBottom: _obscuredBottom,
                visibleObscuredBottomListenable: _visibleObscuredBottom,
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  // Inner taps (buttons, links) win the arena; plain chat area
                  // taps close the floating keyboard.
                  onTap: floating ? _dismissKeyboard : null,
                  child: widget.content,
                ),
              ),
            ),
            LayoutId(
              id: _Slot.bars,
              child: IgnorePointer(
                ignoring: chromeHidden,
                child: ExcludeSemantics(
                  excluding: chromeHidden,
                  child: Visibility(
                    visible: !chromeOffscreen,
                    maintainState: true,
                    maintainAnimation: true,
                    maintainSize: true,
                    child: widget.bars,
                  ),
                ),
              ),
            ),
            if (composer != null)
              LayoutId(
                id: _Slot.composer,
                child: IgnorePointer(
                  ignoring: chromeHidden,
                  child: ExcludeSemantics(
                    excluding: chromeHidden,
                    child: Visibility(
                      visible: !chromeOffscreen,
                      maintainState: true,
                      maintainAnimation: true,
                      maintainSize: true,
                      child: FloatingComposerScope(
                        onCompletionVisibilityChanged:
                            _onCompletionVisibilityChanged,
                        child: Focus(
                          canRequestFocus: false,
                          skipTraversal: true,
                          includeSemantics: false,
                          onFocusChange: _onComposerFocusChanged,
                          child: GestureDetector(
                            behavior: HitTestBehavior.translucent,
                            onVerticalDragStart: floating
                                ? (_) => _composerDragDistance = 0
                                : null,
                            onVerticalDragUpdate: floating
                                ? (details) =>
                                      _composerDragDistance += details.delta.dy
                                : null,
                            onVerticalDragEnd: floating
                                ? _onComposerDragEnd
                                : null,
                            child: _FloatingComposerFrame(
                              floating: floating,
                              child: composer,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

enum _Slot { content, bars, composer }

class _FloatingComposerLayoutDelegate extends MultiChildLayoutDelegate {
  _FloatingComposerLayoutDelegate({
    required this.keyboardTop,
    required this.completionReserve,
    required this.onObscuredBottomChanged,
    required this.hideProgress,
  }) : super(relayout: hideProgress);

  /// Floating keyboard top in local coordinates; null when not floating.
  final double? keyboardTop;
  final double completionReserve;
  final ValueChanged<double> onObscuredBottomChanged;
  final Animation<double>? hideProgress;

  @override
  void performLayout(Size size) {
    final childConstraints = BoxConstraints(
      minWidth: size.width,
      maxWidth: size.width,
      maxHeight: size.height,
    );
    final barsHeight = layoutChild(_Slot.bars, childConstraints).height;
    final composerHeight = hasChild(_Slot.composer)
        ? layoutChild(_Slot.composer, childConstraints).height
        : 0.0;

    final hasComposer = hasChild(_Slot.composer);
    final double barsTop;
    final double composerTop;
    var contentHeight = size.height;
    final keyboardTop = this.keyboardTop;
    if (keyboardTop == null) {
      composerTop = size.height - composerHeight;
      barsTop = composerTop - barsHeight;
      // The frosted composer (and the bars above it) cover the content.
      // Without a composer, the content ends above the bars as before.
      if (!hasComposer) contentHeight = barsTop;
    } else {
      barsTop = size.height - barsHeight;
      composerTop = floatingComposerTop(
        keyboardTop: keyboardTop,
        composerHeight: composerHeight,
        availableHeight: barsTop,
        completionReserve: completionReserve,
      );
      contentHeight = barsTop;
    }
    contentHeight = math.max(0, contentHeight);
    // Everything from the composer's (or, without one, the bars') top down
    // covers the content. While floating this lets the newest message scroll
    // up above the composer, with older ones passing below it (ChatGPT-like).
    final coveredFrom = hasComposer ? math.min(composerTop, barsTop) : barsTop;
    onObscuredBottomChanged(math.max(0, contentHeight - coveredFrom));

    final slideOffset =
        (hideProgress?.value ?? 0.0) * (barsHeight + composerHeight);

    layoutChild(
      _Slot.content,
      BoxConstraints.tightFor(width: size.width, height: contentHeight),
    );
    positionChild(_Slot.content, Offset.zero);
    positionChild(_Slot.bars, Offset(0, barsTop + slideOffset));
    if (hasChild(_Slot.composer)) {
      positionChild(_Slot.composer, Offset(0, composerTop + slideOffset));
    }
  }

  @override
  bool shouldRelayout(_FloatingComposerLayoutDelegate oldDelegate) =>
      oldDelegate.keyboardTop != keyboardTop ||
      oldDelegate.completionReserve != completionReserve ||
      oldDelegate.hideProgress != hideProgress;
}

/// Frosts the composer so the chat shows through, and rounds and lifts it
/// while floating. It keeps the pane's full width in both modes (multi-pane
/// layouts stay consistent).
/// The widget types never change between modes, so the composer subtree keeps
/// its state.
class _FloatingComposerFrame extends StatelessWidget {
  const _FloatingComposerFrame({required this.floating, required this.child});

  final bool floating;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    const style = ComposerGlassStyle();
    final useBlur = shouldUseLiveBackdropBlur(context);
    final radius = BorderRadius.circular(floating ? 20 : 0);
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final cs = theme.colorScheme;
    final edgeColor = useBlur
        ? Colors.white.withValues(alpha: isDark ? 0.14 : 0.55)
        : nonBlurredChromeBorderColor(cs, isDark: isDark);
    // Frosted glass when enabled; solid elevated surface when disabled to
    // avoid live BackdropFilter blur passes and crisp text bleed-through.
    final surfaceDecoration = BoxDecoration(
      borderRadius: radius,
      color: useBlur ? null : nonBlurredChromeSurfaceColor(cs),
      gradient: useBlur
          ? LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                Colors.white.withValues(
                  alpha: isDark ? style.darkTopAlpha : style.lightTopAlpha,
                ),
                (isDark ? cs.surfaceContainerHigh : cs.surface).withValues(
                  alpha: isDark
                      ? style.darkBottomAlpha
                      : style.lightBottomAlpha,
                ),
              ],
            )
          : null,
      // A full border would draw lines down the pane edges when docked.
      border: floating
          ? Border.all(color: edgeColor)
          : Border(top: BorderSide(color: edgeColor)),
    );
    final frostedChild = DecoratedBox(
      decoration: surfaceDecoration,
      child: FrostedComposer(
        enabled: true,
        fillOpacity: useBlur ? style.fillOpacity : 1.0,
        // On a short window (a phone in landscape with the keyboard up
        // leaves about 50pt) the composer is taller than the layout. It
        // scrolls then instead of overflowing. The scroll view is always
        // here, so the composer keeps its place in the tree and its focus;
        // with room to spare it has no extent and takes no drags.
        child: SingleChildScrollView(
          primary: false,
          physics: const ClampingScrollPhysics(),
          clipBehavior: Clip.none,
          child: child,
        ),
      ),
    );
    final showShadow = useBlur || !flattenNonBlurredChromeShadows;
    return RepaintBoundary(
      child: MediaQuery.removePadding(
        context: context,
        removeBottom: floating,
        child: DecoratedBox(
          key: const ValueKey('floating_composer_frame'),
          decoration: BoxDecoration(
            borderRadius: radius,
            boxShadow: showShadow
                ? [
                    if (floating)
                      BoxShadow(
                        color: Colors.black.withValues(
                          alpha: isDark ? 0.24 : 0.08,
                        ),
                        blurRadius: 18,
                        offset: const Offset(0, 8),
                      )
                    else
                      BoxShadow(
                        color: Colors.black.withValues(
                          alpha: isDark ? 0.16 : 0.08,
                        ),
                        blurRadius: 8,
                        offset: const Offset(0, -2),
                      ),
                  ]
                : null,
          ),
          child: ClipRRect(
            borderRadius: radius,
            // Always clip: an unclipped BackdropFilter blurs the whole screen.
            clipBehavior: floating ? Clip.antiAlias : Clip.hardEdge,
            child: useBlur
                ? BackdropFilter.grouped(
                    filter: style.blurSigma == floatingChromeBlurSigma
                        ? floatingChromeBlurFilter
                        : ImageFilter.blur(
                            sigmaX: style.blurSigma,
                            sigmaY: style.blurSigma,
                          ),
                    child: frostedChild,
                  )
                : frostedChild,
          ),
        ),
      ),
    );
  }
}
