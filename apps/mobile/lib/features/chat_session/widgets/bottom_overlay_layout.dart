import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../utils/platform_helper.dart';
import '../../../widgets/chat_chrome_visibility.dart';
import 'chat_message_list.dart' show isEditableTextFocused;
import 'floating_composer_layout.dart';

/// Minimum visible height required before capping the overlay to leave chat
/// content visible above it. Smaller viewports (landscape, short windows, or
/// when a soft keyboard is shown) let the overlay use all remaining space.
const double _minHeightForOverlayCap = 460;
const double _minChatPeekHeight = 96;
const double _minCappedOverlayHeight = 320;

class BottomOverlayLayout extends StatefulWidget {
  final Widget content;
  final Widget? overlay;
  final Widget? topOverlay;
  final Widget Function(double overlayHeight)? floatingButtonBuilder;

  /// Optional maximum height fraction (0..1) for [overlay] when the viewport
  /// is tall enough and the soft keyboard is closed, so chat messages above
  /// the overlay stay visible and scrollable.
  final double? maxOverlayHeightFraction;

  const BottomOverlayLayout({
    super.key,
    required this.content,
    this.overlay,
    this.topOverlay,
    this.floatingButtonBuilder,
    this.maxOverlayHeightFraction,
  });

  @override
  State<BottomOverlayLayout> createState() => _BottomOverlayLayoutState();
}

class _BottomOverlayLayoutState extends State<BottomOverlayLayout> {
  final GlobalKey _overlayKey = GlobalKey();
  double _overlayHeight = 0;

  @override
  void initState() {
    super.initState();
    if (widget.overlay != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _syncOverlayHeight());
    }
  }

  void _syncOverlayHeight() {
    if (!mounted) return;
    final box = _overlayKey.currentContext?.findRenderObject() as RenderBox?;
    final nextHeight = box?.size.height ?? 0;
    if ((_overlayHeight - nextHeight).abs() <= 0.5) return;
    setState(() => _overlayHeight = nextHeight);
  }

  @override
  void didUpdateWidget(covariant BottomOverlayLayout oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Reset overlay height when overlay disappears
    if (widget.overlay == null && oldWidget.overlay != null) {
      _overlayHeight = 0;
    }
    // Schedule height sync when overlay appears or changes
    if (widget.overlay != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _syncOverlayHeight());
    }
  }

  @override
  Widget build(BuildContext context) {
    final keyboardInset = MediaQuery.viewInsetsOf(context).bottom;

    return LayoutBuilder(
      builder: (context, constraints) {
        // The body extends behind a collapsible chat header, which stays
        // shown while an approval is pending. Keep the overlay below it.
        final headerInset = ChatHeaderInsetScope.of(context);
        final visibleHeight =
            (constraints.maxHeight - keyboardInset - headerInset).clamp(
              0.0,
              constraints.maxHeight,
            );
        final fraction = widget.maxOverlayHeightFraction;
        final overlayMaxHeight =
            fraction != null &&
                keyboardInset == 0 &&
                visibleHeight >= _minHeightForOverlayCap
            ? math
                  .min(
                    visibleHeight * fraction,
                    visibleHeight - _minChatPeekHeight,
                  )
                  .clamp(_minCappedOverlayHeight, visibleHeight)
            : visibleHeight;
        final bottomObstruction = _overlayHeight + keyboardInset;

        // Clamp so the padding never exceeds the Stack height
        // (e.g. when keyboard + overlay > available height).
        final clampedObstruction = bottomObstruction.clamp(
          0.0,
          constraints.maxHeight,
        );

        return Stack(
          children: [
            // Clip chat content above the overlay so messages don't
            // scroll behind it.
            Padding(
              padding: EdgeInsets.only(bottom: clampedObstruction),
              child: widget.content,
            ),
            if (widget.topOverlay != null) widget.topOverlay!,
            if (widget.floatingButtonBuilder != null)
              Builder(
                builder: (context) {
                  final obscuredBottom =
                      FloatingComposerStatus.obscuredBottomOf(context);
                  final visibleListenable =
                      FloatingComposerStatus.maybeVisibleObscuredBottomListenableOf(
                        context,
                      );
                  final safeBottom = MediaQuery.paddingOf(context).bottom;
                  Widget buildForVisible(double visibleObscured) {
                    final hasComposer = obscuredBottom > 0;
                    final composerInset = bottomObstruction > 0 || !hasComposer
                        ? visibleObscured
                        : math.max(visibleObscured, safeBottom);
                    return widget.floatingButtonBuilder!(
                      bottomObstruction + composerInset,
                    );
                  }

                  if (visibleListenable == null) {
                    return buildForVisible(obscuredBottom);
                  }
                  return ValueListenableBuilder<double>(
                    valueListenable: visibleListenable,
                    builder: (_, visibleObscured, _) =>
                        buildForVisible(visibleObscured),
                  );
                },
              ),
            if (widget.overlay != null)
              Align(
                alignment: Alignment.bottomCenter,
                child: Padding(
                  padding: EdgeInsets.only(bottom: keyboardInset),
                  child: SizedBox(
                    width: double.infinity,
                    height: visibleHeight,
                    child: Align(
                      alignment: Alignment.bottomCenter,
                      child: GestureDetector(
                        behavior: HitTestBehavior.translucent,
                        onVerticalDragStart: (_) {
                          // Only to dismiss the keyboard, as in the chat list.
                          if (!isDesktopPlatform && isEditableTextFocused()) {
                            FocusScope.of(context).unfocus();
                          }
                        },
                        child:
                            NotificationListener<SizeChangedLayoutNotification>(
                              onNotification: (_) {
                                WidgetsBinding.instance.addPostFrameCallback(
                                  (_) => _syncOverlayHeight(),
                                );
                                return false;
                              },
                              child: SizeChangedLayoutNotifier(
                                child: ClipRect(
                                  child: ConstrainedBox(
                                    key: _overlayKey,
                                    constraints: BoxConstraints(
                                      maxHeight: overlayMaxHeight,
                                    ),
                                    child: widget.overlay,
                                  ),
                                ),
                              ),
                            ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
