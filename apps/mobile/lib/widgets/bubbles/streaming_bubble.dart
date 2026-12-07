import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../features/file_peek/file_path_syntax.dart';
import '../../providers/bridge_cubits.dart';
import '../../theme/app_spacing.dart';
import '../../theme/markdown_style.dart';
import '../markdown/ccpocket_markdown.dart';
import '../shared_low_fps_clock.dart';
import 'thinking_bubble.dart';

class StreamingBubble extends StatefulWidget {
  final String text;
  final String thinking;
  final bool animate;
  final FilePathTapCallback? onFileTap;
  final VoidCallback? onBeforeTextUpdate;
  final String? documentId;
  final int documentOrder;

  const StreamingBubble({
    super.key,
    required this.text,
    this.thinking = '',
    this.animate = true,
    this.onFileTap,
    this.onBeforeTextUpdate,
    this.documentId,
    this.documentOrder = 0,
  });

  @override
  State<StreamingBubble> createState() => _StreamingBubbleState();
}

class _StreamingBubbleState extends State<StreamingBubble>
    with SingleTickerProviderStateMixin {
  // Markdown parsing is the expensive part of a streaming update, so cap
  // transient updates at roughly 30 fps while retaining every received
  // character. Completed top-level blocks are additionally cached inside
  // `MarkdownView` so only the trailing block is re-parsed and rebuilt.
  static const _markdownUpdateInterval = Duration(milliseconds: 32);
  static const _cursorDuration = Duration(milliseconds: 600);

  AnimationController? _cursorController;
  SharedClockAnimation? _clockAnimation;
  bool _usingLowFps = false;
  bool _shouldAnimateCursor = false;
  late String _renderedText;
  Timer? _markdownUpdateTimer;

  @override
  void initState() {
    super.initState();
    _renderedText = widget.text;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncCursorAnimation();
  }

  void _syncCursorAnimation() {
    final lowFps = useLowFpsStatusAnimations;
    final shouldAnimate = shouldAnimateStatus(
      context,
      active: widget.animate && _renderedText.isNotEmpty,
    );
    _usingLowFps = lowFps;
    _shouldAnimateCursor = shouldAnimate;

    if (lowFps) {
      if (_cursorController != null) {
        _cursorController!.dispose();
        _cursorController = null;
      }
      _clockAnimation ??= SharedClockAnimation(
        clock: SharedAnimationClock.instance,
        evaluator: (clock) => clock.pulse(_cursorDuration),
        idleValue: 1.0,
      );
      _clockAnimation!.setActive(shouldAnimate);
    } else {
      if (_clockAnimation != null) {
        _clockAnimation!.dispose();
        _clockAnimation = null;
      }
      if (shouldAnimate) {
        _cursorController ??= AnimationController(
          vsync: this,
          duration: _cursorDuration,
        );
        if (!_cursorController!.isAnimating) {
          _cursorController!.repeat(reverse: true);
        }
      } else if (_cursorController != null) {
        if (_cursorController!.isAnimating) {
          _cursorController!.stop();
        }
        _cursorController!.reset();
      }
    }
  }

  @override
  void didUpdateWidget(covariant StreamingBubble oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.text == _renderedText) {
      _syncCursorAnimation();
      return;
    }

    // Flush immediately on the first visible token or when the stream resets /
    // shrinks, using O(1) length checks instead of scanning the full string.
    final isInitialOrReset =
        _renderedText.isEmpty ||
        widget.text.isEmpty ||
        widget.text.length < _renderedText.length;
    if (isInitialOrReset) {
      _markdownUpdateTimer?.cancel();
      _markdownUpdateTimer = null;
      _renderedText = widget.text;
      _syncCursorAnimation();
      return;
    }

    if (oldWidget.animate != widget.animate) {
      _syncCursorAnimation();
    }

    if (_markdownUpdateTimer != null) return;
    _markdownUpdateTimer = Timer(_markdownUpdateInterval, _flushMarkdownText);
  }

  void _flushMarkdownText() {
    _markdownUpdateTimer = null;
    if (!mounted || widget.text == _renderedText) return;
    widget.onBeforeTextUpdate?.call();
    if (!mounted) return;
    setState(() {
      _renderedText = widget.text;
      _syncCursorAnimation();
    });
  }

  @override
  void dispose() {
    _markdownUpdateTimer?.cancel();
    _clockAnimation?.dispose();
    _cursorController?.dispose();
    super.dispose();
  }

  void _recordBlockBuilt(int _, Object? _) {
    if (!kReleaseMode) markdownPerformanceProbe.streamingBlockBuilds++;
  }

  void _recordBlockReused(int _, Object? _) {
    if (!kReleaseMode) markdownPerformanceProbe.streamingBlockReuses++;
  }

  @override
  Widget build(BuildContext context) {
    final hasThinking = widget.thinking.trim().isNotEmpty;
    final hasText = _renderedText.isNotEmpty;
    if (!hasThinking && !hasText) return const SizedBox.shrink();
    final fileSuffixes = hasText && widget.onFileTap != null
        ? FilePathSyntax.cachedSuffixSet(context.watch<FileListCubit>().state)
        : const <String>{};

    final effectiveDocId = widget.documentId != null
        ? '${widget.documentId}:text:0'
        : null;

    final Animation<double> cursorAnimation = _shouldAnimateCursor
        ? (_usingLowFps
              ? (_clockAnimation ?? const AlwaysStoppedAnimation<double>(1.0))
              : (_cursorController ??
                    const AlwaysStoppedAnimation<double>(1.0)))
        : const AlwaysStoppedAnimation<double>(1.0);

    final textSection = hasText
        ? Padding(
            padding: const EdgeInsets.symmetric(
              vertical: AppSpacing.bubbleMarginV,
              horizontal: AppSpacing.bubbleMarginH,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                CcpocketMarkdown(
                  data: _renderedText,
                  isStreaming: true,
                  documentId: effectiveDocId,
                  documentOrder: widget.documentOrder,
                  onFileTap: widget.onFileTap,
                  knownPathSuffixes: fileSuffixes,
                  useChatLinkHandler: true,
                  onBlockBuilt: _recordBlockBuilt,
                  onBlockReused: _recordBlockReused,
                ),
                if (widget.animate)
                  RepaintBoundary(
                    child: _StreamingCursor(animation: cursorAnimation),
                  ),
              ],
            ),
          )
        : null;

    if (!hasThinking) return textSection!;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        ThinkingBubble(
          thinking: widget.thinking,
          isStreaming: widget.animate && widget.text.isEmpty,
        ),
        ?textSection,
      ],
    );
  }
}

class _StreamingCursor extends AnimatedWidget {
  const _StreamingCursor({required Animation<double> animation})
    : super(listenable: animation);

  @override
  Widget build(BuildContext context) {
    final opacity = (listenable as Animation<double>).value;
    final baseColor =
        DefaultTextStyle.of(context).style.color ??
        Theme.of(context).colorScheme.onSurface;
    return Text(
      '\u258D',
      style: TextStyle(
        fontSize: 16,
        height: 1,
        color: baseColor.withValues(alpha: baseColor.a * opacity),
      ),
    );
  }
}
