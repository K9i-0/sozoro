import 'dart:async';

import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../widgets/shared_low_fps_clock.dart';
import 'bot_icon.dart';
import 'bot_models.dart';
import 'bot_ui.dart';
import 'state/bot_cubit.dart';

/// Circular actions follow the size and baseline of a story.
class BotActionAvatar extends StatelessWidget {
  const BotActionAvatar({
    super.key,
    this.icon,
    this.badge,
    this.size = 50,
    this.child,
  });

  final IconData? icon;
  final IconData? badge;
  final double size;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return SizedBox.square(
      dimension: size,
      child: Stack(
        fit: StackFit.expand,
        children: [
          child ??
              Padding(
                padding: const EdgeInsets.all(1),
                child: DecoratedBox(
                  decoration: ShapeDecoration(
                    color: colors.surfaceContainerHigh,
                    shape: CircleBorder(
                      side: BorderSide(color: colors.outlineVariant, width: .6),
                    ),
                  ),
                  child: icon == null
                      ? BotIcon(
                          BotGlyph.bot,
                          size: size * .5,
                          color: botSecondaryText(context),
                        )
                      : Icon(
                          icon,
                          size: size * .42,
                          color: botSecondaryText(context),
                        ),
                ),
              ),
          if (badge != null)
            PositionedDirectional(
              bottom: 0,
              end: 0,
              child: DecoratedBox(
                decoration: ShapeDecoration(
                  color: colors.primary,
                  shape: CircleBorder(
                    side: BorderSide(width: 2, color: colors.surface),
                  ),
                ),
                child: Padding(
                  padding: EdgeInsets.all(size > 50 ? 5 : 3),
                  child: Icon(badge, size: 15, color: colors.onPrimary),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class BotAvatar extends StatefulWidget {
  const BotAvatar({
    super.key,
    this.bot,
    this.preview,
    this.size = 48,
    this.showStatus = true,
  }) : plain = false;

  /// A static sender icon for a message or a session's project label.
  const BotAvatar.inline({super.key, required this.bot})
    : size = inlineSize,
      plain = true,
      showStatus = false,
      preview = null;

  static const inlineSize = 17.0;

  final BotProfile? bot;
  final BotArtwork? preview;
  final double size;
  final bool plain;
  final bool showStatus;

  @override
  State<BotAvatar> createState() => _BotAvatarState();
}

class _BotAvatarState extends State<BotAvatar> {
  Future<BotArtwork>? _art;
  int _jump = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    final bot = widget.bot;
    _art = bot?.icon == null ? null : context.read<BotCubit>().artwork(bot!);
  }

  @override
  void didUpdateWidget(BotAvatar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.bot?.icon != widget.bot?.icon ||
        oldWidget.bot?.iconKind != widget.bot?.iconKind ||
        oldWidget.bot?.id != widget.bot?.id) {
      _load();
    }
    if (oldWidget.bot?.busy == true &&
        widget.bot?.busy == false &&
        widget.bot?.error == null) {
      _jump++;
    }
  }

  @override
  Widget build(BuildContext context) {
    final bot = widget.bot;
    final colors = Theme.of(context).colorScheme;
    final l = AppLocalizations.of(context);
    final error = widget.showStatus && (bot?.error?.isNotEmpty ?? false);
    final waiting = widget.showStatus && bot?.waiting == true;
    final busy = widget.showStatus && bot?.busy == true;
    final size = widget.size;
    final ring = widget.showStatus && bot?.hasReport == true;
    final hue = (bot?.id ?? '').codeUnits.fold<int>(
      12,
      (n, c) => (n * 31 + c) % 360,
    );
    final tint = HSLColor.fromAHSL(
      1,
      hue.toDouble(),
      .53,
      Theme.of(context).brightness == Brightness.dark ? .73 : .36,
    ).toColor();
    final state = bot?.statusDescription(l) ?? '';
    return Semantics(
      image: true,
      label: bot == null ? null : [bot.name, state].join(', '),
      child: SizedBox.square(
        dimension: size,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: ring
                      ? Border.all(color: colors.primary, width: 2)
                      : null,
                ),
                child: FutureBuilder<BotArtwork>(
                  key: ValueKey((bot?.id, bot?.icon, bot?.iconKind)),
                  future: _art,
                  builder: (context, snapshot) {
                    final image = widget.preview ?? snapshot.data;
                    if (image != null && image.animated) {
                      return Padding(
                        padding: EdgeInsets.all(ring ? 4 : 0),
                        child: _PetSprite(
                          art: image,
                          row: error
                              ? 5
                              : waiting
                              ? 6
                              : busy
                              ? 7
                              : 0,
                          jump: _jump,
                          still: widget.plain,
                        ),
                      );
                    }
                    return Padding(
                      padding: EdgeInsets.all(ring ? 4 : 1),
                      child: ClipOval(
                        child: ColoredBox(
                          color: Color.alphaBlend(
                            tint.withValues(alpha: .14),
                            colors.surface,
                          ),
                          child: image == null
                              ? BotIcon(
                                  BotGlyph.bot,
                                  color: tint,
                                  size: size * .54,
                                )
                              : Image.memory(image.bytes, fit: BoxFit.cover),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
            if (widget.showStatus && bot?.hasIssue == true)
              Positioned(
                top: -1,
                right: -1,
                child: _Mark(
                  color: colors.error,
                  icon: Icons.priority_high_rounded,
                ),
              ),
            if (waiting)
              Positioned(
                left: -1,
                bottom: -1,
                child: _Mark(
                  color: colors.tertiary,
                  icon: Icons.more_horiz_rounded,
                ),
              ),
            if (widget.showStatus && bot != null && bot.active)
              Positioned(
                right: -1,
                bottom: -1,
                child: _Mark(
                  color: bot.activityColor(context),
                  icon: bot.calling ? Icons.call_rounded : Icons.bolt_rounded,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Mark extends StatelessWidget {
  const _Mark({required this.color, required this.icon});
  final Color color;
  final IconData icon;
  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      color: color,
      border: Border.all(
        color: Theme.of(context).colorScheme.surface,
        width: 2,
      ),
    ),
    child: Padding(
      padding: const EdgeInsets.all(3),
      child: Icon(
        icon,
        size: 12,
        color: ThemeData.estimateBrightnessForColor(color) == Brightness.dark
            ? Colors.white
            : Colors.black,
      ),
    ),
  );
}

/// Both Pets layouts have the same first nine rows. Draw only valid cells.
class _PetSprite extends StatefulWidget {
  const _PetSprite({
    required this.art,
    required this.row,
    required this.jump,
    required this.still,
  });
  final BotArtwork art;
  final int row, jump;
  final bool still;
  @override
  State<_PetSprite> createState() => _PetSpriteState();
}

class _PetSpriteState extends State<_PetSprite> with WidgetsBindingObserver {
  bool _foreground = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    _foreground = state == null || state == AppLifecycleState.resumed;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (_foreground) {
      _check();
    } else {
      _stop();
    }
  }

  static const _durations = {
    0: [280, 110, 110, 140, 140, 320],
    4: [140, 140, 140, 140, 280],
    5: [140, 140, 140, 140, 140, 140, 140, 240],
    6: [150, 150, 150, 150, 150, 260],
    7: [120, 120, 120, 120, 120, 220],
  };

  /// On the shared low-FPS clock, the idle row plays this many loops after it
  /// appears or its state changes, then rests on its first frame. Status rows
  /// (busy, waiting, error) keep animating like other status indicators.
  static const idleLoops = 3;

  int _frame = 0;
  bool _jumping = false;
  Timer? _timer;
  bool _enabled = false;
  final _positions = <ScrollPosition>[];

  final _clock = SharedAnimationClock.instance;
  bool _onClock = false;
  int _elapsedMicros = 0;
  int _loops = 0;

  int get _row => _jumping ? 4 : widget.row;
  bool get _resting =>
      useLowFpsStatusAnimations && _row == 0 && _loops >= idleLoops;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _enabled =
        !widget.still &&
        !MediaQuery.disableAnimationsOf(context) &&
        TickerMode.valuesOf(context).enabled;
    for (final position in _positions) {
      position.removeListener(_check);
    }
    _positions.clear();
    context.visitAncestorElements((element) {
      if (element is StatefulElement && element.state is ScrollableState) {
        final position = (element.state as ScrollableState).position;
        _positions.add(position);
        position.addListener(_check);
      }
      return true;
    });
    _reset();
  }

  @override
  void didUpdateWidget(_PetSprite oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.jump != oldWidget.jump ||
        oldWidget.row != widget.row ||
        widget.art != oldWidget.art) {
      _jumping = _enabled && widget.row == 0 && widget.jump != oldWidget.jump;
      _reset();
    }
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
    if (_onClock) {
      _clock.removeListener(_tick);
      _onClock = false;
    }
  }

  void _reset() {
    _stop();
    _frame = 0;
    _elapsedMicros = 0;
    _loops = 0;
    if (!_enabled) {
      _jumping = false;
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _check());
  }

  bool get _visible {
    final box = context.findRenderObject();
    if (box == null || !box.attached) return false;
    for (
      var ancestor = box.parent;
      ancestor != null;
      ancestor = ancestor.parent
    ) {
      if (ancestor is! RenderAbstractViewport) continue;
      final rect = MatrixUtils.transformRect(
        box.getTransformTo(ancestor),
        box.paintBounds,
      );
      if (!rect.overlaps(ancestor.paintBounds)) return false;
    }
    return true;
  }

  void _check() {
    if (!mounted || !_foreground || !_enabled || _resting) return;
    if (_timer != null || _onClock || !_visible) return;
    if (useLowFpsStatusAnimations) {
      // Advance on the shared ~15 Hz clock so pets submit frames together with
      // other status animations instead of on their own staggered timers.
      _clock.addListener(_tick);
      _onClock = true;
      return;
    }
    _timer = Timer(Duration(milliseconds: _durations[_row]![_frame]), () {
      _timer = null;
      if (!mounted || !_enabled) return;
      setState(_advance);
      _check();
    });
  }

  void _advance() {
    _frame = (_frame + 1) % _durations[_row]!.length;
    if (_frame != 0) return;
    if (_row == 0) _loops++;
    _jumping = false;
  }

  void _tick() {
    if (!mounted || !_enabled || !_visible) {
      _stop();
      return;
    }
    _elapsedMicros += _clock.interval.inMicroseconds;
    var changed = false;
    while (_elapsedMicros >= _durations[_row]![_frame] * 1000) {
      _elapsedMicros -= _durations[_row]![_frame] * 1000;
      _advance();
      changed = true;
      if (_resting) {
        _stop();
        break;
      }
    }
    if (changed) setState(() {});
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stop();
    for (final position in _positions) {
      position.removeListener(_check);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (_, constraints) {
      // Clip to one 192×208 frame. A square viewport would expose both
      // neighbouring columns in the space beside the centered frame.
      final frame = applyBoxFit(
        BoxFit.contain,
        const Size(192, 208),
        constraints.biggest,
      ).destination;
      return Center(
        child: SizedBox.fromSize(
          size: frame,
          child: ClipRect(
            child: OverflowBox(
              alignment: Alignment.topLeft,
              minWidth: 0,
              maxWidth: double.infinity,
              minHeight: 0,
              maxHeight: double.infinity,
              child: Transform.translate(
                offset: Offset(-_frame * frame.width, -_row * frame.height),
                child: Image.memory(
                  widget.art.bytes,
                  width: frame.width * 8,
                  fit: BoxFit.fitWidth,
                  // Avoid mipmaps that blend pixels across cell boundaries.
                  filterQuality: FilterQuality.low,
                  gaplessPlayback: true,
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}
