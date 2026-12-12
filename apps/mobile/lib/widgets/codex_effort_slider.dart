import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../models/messages.dart';

String codexModelDisplayName(String model) {
  final raw = model.replaceFirst(RegExp(r'^gpt-'), '');
  return raw
      .split('-')
      .where((part) => part.isNotEmpty)
      .map((part) {
        if (RegExp(r'^\d').hasMatch(part)) return part;
        return '${part[0].toUpperCase()}${part.substring(1)}';
      })
      .join(' ');
}

const _quickEffortOrder = <ReasoningEffort>[
  ReasoningEffort.none,
  ReasoningEffort.low,
  ReasoningEffort.medium,
  ReasoningEffort.high,
  ReasoningEffort.xhigh,
];

List<ReasoningEffort> codexQuickEfforts(
  List<ReasoningEffort> availableEfforts, {
  bool includeExtended = false,
}) {
  final effortOrder = [
    ..._quickEffortOrder,
    if (includeExtended) ReasoningEffort.max,
    if (includeExtended) ReasoningEffort.ultra,
  ];
  final efforts = effortOrder
      .where(availableEfforts.contains)
      .toList(growable: false);
  return efforts.isNotEmpty ? efforts : const [ReasoningEffort.none];
}

ReasoningEffort preferredCodexEffort(
  List<ReasoningEffort> availableEfforts, {
  ReasoningEffort? current,
}) {
  if (current != null && availableEfforts.contains(current)) return current;
  if ((current == ReasoningEffort.none || current == ReasoningEffort.minimal) &&
      availableEfforts.contains(ReasoningEffort.low)) {
    return ReasoningEffort.low;
  }
  if (availableEfforts.contains(ReasoningEffort.high)) {
    return ReasoningEffort.high;
  }
  return availableEfforts.firstWhere(
    (effort) => effort != ReasoningEffort.none,
    orElse: () => availableEfforts.first,
  );
}

/// Uses model metadata as a catalog, never as proof of account entitlement.
/// Older Bridges may describe Fast, but cannot safely accept other tier ids.
List<CodexSpeed> codexAvailableSpeeds(
  String? model,
  Map<String, List<String>> modelServiceTiers, {
  Map<String, List<CodexSpeed>> modelServiceTierMetadata = const {},
  bool supportsExtendedServiceTiers = false,
  CodexSpeed currentSpeed = CodexSpeed.standard,
}) {
  final effectiveModel = model;
  final metadata = modelServiceTierMetadata[effectiveModel];
  final advertised =
      metadata ??
      (modelServiceTiers[effectiveModel] ?? const <String>[]).map(
        codexSpeedFromRaw,
      );
  final speeds = <CodexSpeed>[CodexSpeed.standard];
  for (final speed in advertised) {
    if (speed != CodexSpeed.standard &&
        (supportsExtendedServiceTiers || speed == CodexSpeed.fast) &&
        !speeds.contains(speed)) {
      speeds.add(speed);
    }
  }
  // Preserve an existing legacy Fast choice when the old Bridge has no catalog.
  // An explicit empty catalog is different: it says the model has no extra tiers.
  if (!supportsExtendedServiceTiers &&
      !modelServiceTierMetadata.containsKey(effectiveModel) &&
      !modelServiceTiers.containsKey(effectiveModel) &&
      currentSpeed == CodexSpeed.fast) {
    speeds.add(CodexSpeed.fast);
  }
  return speeds;
}

/// Keeps unknown saved/current ids visible rather than relabeling them Standard.
CodexSpeed codexSpeedForDisplay(CodexSpeed speed, List<CodexSpeed> available) =>
    available.where((candidate) => candidate == speed).firstOrNull ?? speed;

String codexSpeedUnavailableMessage(CodexSpeed speed) =>
    '${speed.label} is unavailable for this model or Bridge. Choose another speed.';

/// Model / effort / speed panel shared by Codex and Claude settings.
class CodexSettingsPanel extends StatelessWidget {
  final String modelLabel;
  final String effortLabel;
  final bool stackedEffort;
  final CodexSpeed speed;
  final bool supportsFast;
  final List<CodexSpeed>? availableSpeeds;
  final ValueChanged<CodexSpeed>? onSpeedChanged;
  final String speedButtonKey;
  final bool showAdvanced;
  final String advancedLabel;
  final String toggleButtonKey;
  final VoidCallback onToggleMode;
  final String quickPanelKey;
  final String advancedPanelKey;
  final String modelLabelKey;
  final String effortLabelKey;
  final Widget quickChild;
  final Widget advancedChild;

  /// Opens the model picker straight from the header's model name.
  final VoidCallback? onModelTap;

  /// Variant of [onModelTap] that receives the model button's [BuildContext]
  /// so inline popup menus can anchor directly to it.
  final ValueChanged<BuildContext>? onModelTapWithContext;

  /// Whether to show the leading speed (bolt) button in the header.
  final bool showSpeedButton;

  const CodexSettingsPanel({
    super.key,
    required this.modelLabel,
    required this.effortLabel,
    this.stackedEffort = false,
    this.speed = CodexSpeed.standard,
    this.supportsFast = false,
    this.availableSpeeds,
    this.onSpeedChanged,
    this.speedButtonKey = 'speed_button',
    this.showSpeedButton = true,
    required this.showAdvanced,
    required this.advancedLabel,
    required this.toggleButtonKey,
    required this.onToggleMode,
    required this.quickPanelKey,
    required this.advancedPanelKey,
    required this.modelLabelKey,
    required this.effortLabelKey,
    required this.quickChild,
    required this.advancedChild,
    this.onModelTap,
    this.onModelTapWithContext,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final speeds =
        availableSpeeds ??
        [CodexSpeed.standard, if (supportsFast) CodexSpeed.fast];
    final displaySpeed = codexSpeedForDisplay(speed, speeds);
    return Material(
      color: cs.surfaceContainerHigh,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.45)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _CodexSettingsHeader(
            modelLabel: modelLabel,
            effortLabel: effortLabel,
            stackedEffort: stackedEffort,
            speed: displaySpeed,
            availableSpeeds: speeds,
            onSpeedChanged: onSpeedChanged,
            speedButtonKey: speedButtonKey,
            showSpeedButton: showSpeedButton,
            showAdvanced: showAdvanced,
            advancedLabel: advancedLabel,
            toggleButtonKey: toggleButtonKey,
            onToggleMode: onToggleMode,
            modelLabelKey: modelLabelKey,
            effortLabelKey: effortLabelKey,
            onModelTap: onModelTap,
            onModelTapWithContext: onModelTapWithContext,
          ),
          if (!speeds.contains(speed))
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: Text(
                codexSpeedUnavailableMessage(displaySpeed),
                key: const ValueKey('codex_speed_unavailable'),
                style: TextStyle(color: cs.error, fontSize: 12),
              ),
            ),
          if (speeds.any(
            (candidate) =>
                candidate != CodexSpeed.standard &&
                candidate != CodexSpeed.fast,
          ))
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: Text(
                'Higher speeds use more of your allowance. Access depends on your account.',
                style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12),
              ),
            ),
          AnimatedSize(
            duration: const Duration(milliseconds: 260),
            curve: Curves.easeInOutCubic,
            alignment: Alignment.topCenter,
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 220),
              reverseDuration: const Duration(milliseconds: 180),
              switchInCurve: Curves.easeOutCubic,
              switchOutCurve: Curves.easeInCubic,
              transitionBuilder: (child, animation) {
                final offset = Tween<Offset>(
                  begin: const Offset(0, 0.025),
                  end: Offset.zero,
                ).animate(animation);
                return FadeTransition(
                  opacity: animation,
                  child: SlideTransition(position: offset, child: child),
                );
              },
              child: KeyedSubtree(
                key: ValueKey(showAdvanced ? advancedPanelKey : quickPanelKey),
                child: showAdvanced ? advancedChild : quickChild,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CodexSettingsHeader extends StatelessWidget {
  final String modelLabel;
  final String effortLabel;
  final bool stackedEffort;
  final CodexSpeed speed;
  final List<CodexSpeed> availableSpeeds;
  final ValueChanged<CodexSpeed>? onSpeedChanged;
  final String speedButtonKey;
  final bool showSpeedButton;
  final bool showAdvanced;
  final String advancedLabel;
  final String toggleButtonKey;
  final VoidCallback onToggleMode;
  final String modelLabelKey;
  final String effortLabelKey;
  final VoidCallback? onModelTap;
  final ValueChanged<BuildContext>? onModelTapWithContext;

  const _CodexSettingsHeader({
    required this.modelLabel,
    required this.effortLabel,
    required this.stackedEffort,
    required this.speed,
    required this.availableSpeeds,
    required this.onSpeedChanged,
    required this.speedButtonKey,
    required this.showSpeedButton,
    required this.showAdvanced,
    required this.advancedLabel,
    required this.toggleButtonKey,
    required this.onToggleMode,
    required this.modelLabelKey,
    required this.effortLabelKey,
    this.onModelTap,
    this.onModelTapWithContext,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final onModelTap = this.onModelTap;
    final onModelTapWithContext = this.onModelTapWithContext;
    final canTapModel = onModelTap != null || onModelTapWithContext != null;
    final stacked = stackedEffort && !showAdvanced;
    final modelText = Text(
      '$modelLabel${speed != CodexSpeed.standard && speed != CodexSpeed.fast ? ' · ${speed.label}' : ''}',
      key: ValueKey(modelLabelKey),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: stacked
          ? TextStyle(color: cs.onSurfaceVariant, fontSize: 13)
          : const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
    );
    final accent = stacked
        ? codexEffortAccent(context, effortLabel) ??
              (cs.brightness == Brightness.dark
                  ? const Color(0xff93ceff)
                  : const Color(0xff1465a0))
        : null;
    final effortText = Text(
      effortLabel,
      key: ValueKey(effortLabelKey),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: accent ?? cs.onSurfaceVariant,
        fontSize: accent == null ? 12 : 16,
        fontWeight: accent == null ? FontWeight.w400 : FontWeight.w600,
      ),
    );

    final modelButton = !canTapModel
        ? modelText
        : Builder(
            builder: (buttonContext) => InkWell(
              key: ValueKey('${modelLabelKey}_button'),
              borderRadius: BorderRadius.circular(8),
              onTap: () {
                HapticFeedback.selectionClick();
                if (onModelTapWithContext != null) {
                  onModelTapWithContext(buttonContext);
                } else {
                  onModelTap?.call();
                }
              },
              child: Padding(
                padding: stacked
                    ? const EdgeInsets.symmetric(vertical: 4)
                    : const EdgeInsets.fromLTRB(6, 8, 2, 8),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(child: modelText),
                    Icon(
                      stacked
                          ? Icons.chevron_right_rounded
                          : Icons.arrow_drop_down_rounded,
                      size: stacked ? 16 : 20,
                      color: cs.onSurfaceVariant,
                    ),
                  ],
                ),
              ),
            ),
          );
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 6, 4, 2),
      child: Row(
        children: [
          if (showSpeedButton && onSpeedChanged != null) ...[
            CodexSpeedButton(
              speed: speed,
              enabled: availableSpeeds.contains(CodexSpeed.fast),
              availableSpeeds: availableSpeeds,
              onChanged: onSpeedChanged!,
              buttonKey: speedButtonKey,
            ),
            const SizedBox(width: 4),
          ] else
            const SizedBox(width: 8),
          if (stacked)
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [effortText, modelButton],
              ),
            )
          else
            Expanded(
              child: Row(
                children: [
                  Flexible(child: modelButton),
                  SizedBox(width: !canTapModel ? 8 : 4),
                  Semantics(
                    label: 'Effort',
                    value: effortLabel,
                    excludeSemantics: true,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 112),
                      child: effortText,
                    ),
                  ),
                ],
              ),
            ),
          const SizedBox(width: 2),
          Semantics(
            toggled: showAdvanced,
            child: Tooltip(
              message: advancedLabel,
              child: IconButton(
                key: ValueKey(toggleButtonKey),
                onPressed: () {
                  HapticFeedback.selectionClick();
                  onToggleMode();
                },
                style: IconButton.styleFrom(
                  backgroundColor: showAdvanced
                      ? cs.primary.withValues(alpha: 0.14)
                      : Colors.transparent,
                  foregroundColor: showAdvanced
                      ? cs.primary
                      : cs.onSurfaceVariant,
                  visualDensity: VisualDensity.compact,
                ),
                icon: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 180),
                  transitionBuilder: (child, animation) => FadeTransition(
                    opacity: animation,
                    child: ScaleTransition(scale: animation, child: child),
                  ),
                  child: Icon(
                    showAdvanced
                        ? Icons.linear_scale_rounded
                        : Icons.tune_rounded,
                    key: ValueKey(showAdvanced),
                    size: 19,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Discrete slider over ordered levels (used for Claude effort).
class SettingsLevelSlider<T> extends StatelessWidget {
  final List<T> levels;
  final T value;
  final String Function(T) labelOf;
  final ValueChanged<T> onChanged;
  final String sliderKey;

  const SettingsLevelSlider({
    super.key,
    required this.levels,
    required this.value,
    required this.labelOf,
    required this.onChanged,
    required this.sliderKey,
  });

  @override
  Widget build(BuildContext context) {
    if (levels.isEmpty) return const SizedBox.shrink();
    final selectedIndex = levels.indexOf(value);
    final sliderIndex = selectedIndex < 0 ? levels.length - 1 : selectedIndex;
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      child: SliderTheme(
        data: SliderTheme.of(context).copyWith(
          trackHeight: 7,
          activeTrackColor: cs.primary,
          inactiveTrackColor: cs.surfaceContainerHighest,
          thumbColor: cs.primary,
          overlayColor: cs.primary.withValues(alpha: 0.12),
          tickMarkShape: const RoundSliderTickMarkShape(tickMarkRadius: 2),
          activeTickMarkColor: cs.onPrimary.withValues(alpha: 0.45),
          inactiveTickMarkColor: cs.onSurfaceVariant.withValues(alpha: 0.45),
        ),
        child: Semantics(
          label: 'Effort',
          value: labelOf(levels[sliderIndex]),
          child: Slider(
            key: ValueKey(sliderKey),
            value: sliderIndex.toDouble(),
            min: 0,
            max: (levels.length - 1).toDouble(),
            divisions: levels.length > 1 ? levels.length - 1 : null,
            label: labelOf(levels[sliderIndex]),
            onChanged: levels.length < 2
                ? null
                : (raw) {
                    final next = levels[raw.round()];
                    if (next == value) return;
                    HapticFeedback.selectionClick();
                    onChanged(next);
                  },
          ),
        ),
      ),
    );
  }
}

Color? codexEffortAccent(BuildContext context, String label) {
  final dark = Theme.of(context).brightness == Brightness.dark;
  return switch (label) {
    'Persistent' => dark ? const Color(0xffc79aff) : const Color(0xff733bb1),
    'Ultra' => dark ? const Color(0xffaa69ff) : const Color(0xff6531cb),
    _ => null,
  };
}

class _EffortTrack extends CustomPainter {
  final bool persistent;
  const _EffortTrack({required this.persistent});

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Rect.fromCenter(
      center: size.center(Offset.zero),
      width: size.width,
      height: 26,
    );
    final gradient = LinearGradient(
      colors: persistent
          ? const [Color(0xff362061), Color(0xff7750a4), Color(0xff38205c)]
          : const [Color(0xff3564fc), Color(0xff9860ff), Color(0xff7755ff)],
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(13)),
      Paint()..shader = gradient.createShader(rect),
    );
    // A fixed pattern keeps the stars still across rebuilds and slider drags.
    final random = math.Random(63);
    final paint = Paint();
    final count = size.width / (persistent ? 6 : 13);
    for (var i = 0; i < count; i++) {
      final point = Offset(
        10 + random.nextDouble() * (size.width - 20),
        rect.top + 4 + random.nextDouble() * 18,
      );
      paint.color = Colors.white.withValues(
        alpha: .3 + random.nextDouble() * .5,
      );
      canvas.drawCircle(point, .55 + random.nextDouble() * 1.1, paint);
    }
  }

  @override
  bool shouldRepaint(_EffortTrack oldDelegate) =>
      persistent != oldDelegate.persistent;
}

class CodexEffortSlider extends StatelessWidget {
  final List<ReasoningEffort> efforts;
  final ReasoningEffort value;
  final ValueChanged<ReasoningEffort> onChanged;
  final String sliderKey;
  final bool includeExtended;
  final bool showPersistent;
  final ReasoningEffort? previousEffort;

  const CodexEffortSlider({
    super.key,
    required this.efforts,
    required this.value,
    required this.onChanged,
    required this.sliderKey,
    this.includeExtended = false,
    this.showPersistent = false,
    this.previousEffort,
  });

  @override
  Widget build(BuildContext context) {
    final quickEfforts = codexQuickEfforts(
      efforts,
      includeExtended: includeExtended,
    );
    final persistent = value == ReasoningEffort.persistent;
    final ultra = value == ReasoningEffort.ultra;
    final offerPersistent =
        showPersistent && efforts.contains(ReasoningEffort.persistent);
    final wideTrack = ultra || offerPersistent;
    const thumbRadius = 16.0;
    const overlayRadius = 24.0;
    // Align both ends of the painted pill with the outer edges of the thumb.
    const inset = overlayRadius - thumbRadius;
    final cs = Theme.of(context).colorScheme;
    if (persistent) {
      final regular = efforts
          .where((e) => e != ReasoningEffort.persistent)
          .toList();
      return Padding(
        padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
        child: Semantics(
          button: true,
          toggled: true,
          label: 'Persistent',
          child: InkWell(
            key: ValueKey('${sliderKey}_persistent'),
            borderRadius: BorderRadius.circular(24),
            onTap: () {
              HapticFeedback.selectionClick();
              onChanged(preferredCodexEffort(regular, current: previousEffort));
            },
            child: const SizedBox(
              height: 48,
              child: CustomPaint(
                painter: _EffortTrack(persistent: true),
                child: Align(
                  alignment: Alignment.centerRight,
                  child: CircleAvatar(
                    radius: 16,
                    backgroundColor: Colors.white,
                    child: Icon(
                      Icons.all_inclusive_rounded,
                      color: Color(0xff562795),
                      size: 21,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }
    final selectedIndex = quickEfforts.indexOf(value);
    final sliderIndex = selectedIndex < 0
        ? quickEfforts.length - 1
        : selectedIndex;

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      child: Row(
        children: [
          Expanded(
            child: Stack(
              alignment: Alignment.center,
              children: [
                if (wideTrack)
                  Positioned.fill(
                    left: inset,
                    right: inset,
                    child: Center(
                      child: SizedBox(
                        key: ValueKey('${sliderKey}_track'),
                        width: double.infinity,
                        height: 26,
                        child: ultra
                            ? const CustomPaint(
                                painter: _EffortTrack(persistent: false),
                              )
                            : DecoratedBox(
                                decoration: ShapeDecoration(
                                  color: cs.surfaceContainerHighest,
                                  shape: const StadiumBorder(),
                                ),
                              ),
                      ),
                    ),
                  ),
                SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    // Rounded discrete tracks inset the stops by half their
                    // height. Paint the pill separately so the drag range stays fixed.
                    trackHeight: wideTrack ? 0 : 7,
                    thumbShape: RoundSliderThumbShape(
                      enabledThumbRadius: wideTrack ? thumbRadius : 10,
                      elevation: wideTrack ? 0 : 1,
                    ),
                    overlayShape: wideTrack
                        ? const RoundSliderOverlayShape(
                            overlayRadius: overlayRadius,
                          )
                        : null,
                    trackShape: wideTrack
                        ? const RoundedRectSliderTrackShape()
                        : null,
                    activeTrackColor: wideTrack
                        ? Colors.transparent
                        : cs.primary,
                    inactiveTrackColor: wideTrack
                        ? Colors.transparent
                        : cs.surfaceContainerHighest,
                    thumbColor: wideTrack ? Colors.white : cs.primary,
                    overlayColor: cs.primary.withValues(alpha: 0.12),
                    tickMarkShape: ultra
                        ? SliderTickMarkShape.noTickMark
                        : const RoundSliderTickMarkShape(tickMarkRadius: 2),
                    activeTickMarkColor: cs.onPrimary.withValues(alpha: 0.45),
                    inactiveTickMarkColor: cs.onSurfaceVariant.withValues(
                      alpha: 0.45,
                    ),
                  ),
                  child: Semantics(
                    label: 'Effort',
                    value: value.label,
                    child: Slider(
                      key: ValueKey(sliderKey),
                      value: sliderIndex.toDouble(),
                      min: 0,
                      max: (quickEfforts.length - 1).toDouble(),
                      divisions: quickEfforts.length > 1
                          ? quickEfforts.length - 1
                          : null,
                      label: quickEfforts[sliderIndex].label,
                      onChanged: quickEfforts.length < 2
                          ? null
                          : (raw) {
                              final next = quickEfforts[raw.round()];
                              if (next == value) return;
                              HapticFeedback.selectionClick();
                              onChanged(next);
                            },
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (offerPersistent)
            IconButton.filledTonal(
              key: ValueKey('${sliderKey}_persistent'),
              tooltip: 'Persistent',
              isSelected: false,
              style: IconButton.styleFrom(
                minimumSize: const Size.square(32),
                padding: const EdgeInsets.all(5),
                iconSize: 21,
                backgroundColor: Colors.white,
                foregroundColor: const Color(0xff626266),
                side: BorderSide(color: cs.outlineVariant),
              ),
              icon: const Icon(Icons.all_inclusive_rounded),
              onPressed: () {
                HapticFeedback.selectionClick();
                onChanged(ReasoningEffort.persistent);
              },
            ),
        ],
      ),
    );
  }
}

class CodexSpeedButton extends StatelessWidget {
  final CodexSpeed speed;
  final ValueChanged<CodexSpeed> onChanged;
  final String buttonKey;
  final bool enabled;
  final List<CodexSpeed>? availableSpeeds;

  const CodexSpeedButton({
    super.key,
    required this.speed,
    required this.onChanged,
    required this.buttonKey,
    this.enabled = true,
    this.availableSpeeds,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isFast = speed == CodexSpeed.fast;
    final speeds =
        availableSpeeds ?? [CodexSpeed.standard, if (enabled) CodexSpeed.fast];
    final useMenu =
        speeds.any(
          (candidate) =>
              candidate != CodexSpeed.standard && candidate != CodexSpeed.fast,
        ) ||
        !speeds.contains(speed);
    if (useMenu) {
      return PopupMenuButton<CodexSpeed>(
        key: ValueKey(buttonKey),
        tooltip: '${speed.label}: choose speed',
        initialValue: speed,
        onSelected: (next) {
          HapticFeedback.selectionClick();
          onChanged(next);
        },
        itemBuilder: (_) => [
          for (final candidate in speeds)
            PopupMenuItem<CodexSpeed>(
              key: ValueKey('codex_speed_${candidate.value}_option'),
              value: candidate,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(child: Text(candidate.label)),
                        if (candidate == speed) const Icon(Icons.check),
                      ],
                    ),
                    if (candidate.description != null) ...[
                      const SizedBox(height: 4),
                      Text(
                        candidate.description!,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ],
                ),
              ),
            ),
        ],
        icon: Icon(
          speed == CodexSpeed.standard ? Icons.bolt_outlined : Icons.bolt,
          color: speed == CodexSpeed.standard
              ? cs.onSurfaceVariant
              : cs.primary,
        ),
      );
    }
    return Tooltip(
      message: isFast ? 'Fast mode on' : 'Fast mode off',
      child: IconButton(
        key: ValueKey(buttonKey),
        onPressed: enabled
            ? () {
                HapticFeedback.lightImpact();
                onChanged(isFast ? CodexSpeed.standard : CodexSpeed.fast);
              }
            : null,
        icon: Icon(
          isFast ? Icons.bolt : Icons.bolt_outlined,
          color: isFast ? cs.primary : cs.onSurfaceVariant,
        ),
        visualDensity: VisualDensity.compact,
      ),
    );
  }
}
