import 'dart:convert';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../widgets/frosted_action_button.dart';
import 'bot_models.dart';
import 'bot_tts_player.dart';
import 'bot_ui.dart';
import 'state/bot_cubit.dart';

/// Validates that [raw] is empty or decodes to a JSON object.
bool isValidBotTtsExtraParams(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return true;
  try {
    final decoded = jsonDecode(trimmed);
    return decoded is Map<String, dynamic>;
  } catch (_) {
    return false;
  }
}

class BotTtsSettingsSection extends StatefulWidget {
  const BotTtsSettingsSection({
    super.key,
    required this.value,
    required this.enabled,
    required this.onChanged,
    this.botId,
  });

  final BotTtsConfig value;
  final bool enabled;
  final String? botId;
  final ValueChanged<BotTtsConfig> onChanged;

  @override
  State<BotTtsSettingsSection> createState() => _BotTtsSettingsSectionState();
}

class _BotTtsSettingsSectionState extends State<BotTtsSettingsSection> {
  late final _voice = TextEditingController(text: widget.value.voice);
  late final _instructions = TextEditingController(
    text: widget.value.instructions,
  );
  late final _model = TextEditingController(text: widget.value.model);
  late final _extraParams = TextEditingController(
    text: widget.value.extraParams,
  );

  BotTtsVoices? _catalog;
  bool _loadingCatalog = true;

  @override
  void initState() {
    super.initState();
    _loadVoices();
  }

  @override
  void dispose() {
    _voice.dispose();
    _instructions.dispose();
    _model.dispose();
    _extraParams.dispose();
    super.dispose();
  }

  Future<void> _loadVoices() async {
    final cubit = context.read<BotCubit>();
    try {
      final result = await cubit.ttsVoices();
      if (!mounted) return;
      setState(() {
        _catalog = result;
        _loadingCatalog = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _catalog = const BotTtsVoices();
        _loadingCatalog = false;
      });
    }
  }

  void _emit(BotTtsConfig next) {
    widget.onChanged(next);
  }

  Future<void> _togglePreview() async {
    final cubit = context.read<BotCubit>();
    if (cubit.ttsPlayer.state.isPreviewActive) {
      await cubit.ttsPlayer.stop();
      return;
    }
    if (!isValidBotTtsExtraParams(_extraParams.text)) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(
            content: Text(AppLocalizations.of(context).botTtsInvalidJson),
          ),
        );
      }
      return;
    }
    final l = AppLocalizations.of(context);
    await botAction(
      context,
      () => cubit.ttsPlayer.playPreview(
        l.botTtsTestSample,
        botId: widget.botId,
        tts: widget.value,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final secondary = botSecondaryText(context);
    final cubit = context.read<BotCubit>();
    final active = widget.enabled && widget.value.enabled;
    final extraValid = isValidBotTtsExtraParams(_extraParams.text);
    final catalog = _catalog;

    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Material(
        borderRadius: BorderRadius.circular(14),
        color: theme.colorScheme.surfaceContainerHigh,
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Icon(Icons.record_voice_over_outlined, size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      l.botTtsSection,
                      style: theme.textTheme.titleSmall,
                    ),
                  ),
                  Switch.adaptive(
                    key: const ValueKey('bot_tts_enabled_toggle'),
                    value: widget.value.enabled,
                    onChanged: widget.enabled
                        ? (v) => _emit(widget.value.copyWith(enabled: v))
                        : null,
                  ),
                ],
              ),
              if (widget.value.enabled) ...[
                const SizedBox(height: 8),
                TextField(
                  key: const ValueKey('bot_tts_voice_field'),
                  controller: _voice,
                  enabled: active,
                  maxLength: 120,
                  decoration: InputDecoration(
                    labelText: l.botTtsVoice,
                    hintText: catalog != null && catalog.defaultVoice.isNotEmpty
                        ? '${l.botTtsVoiceHint} (${catalog.defaultVoice})'
                        : l.botTtsVoiceHint,
                    counterText: '',
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                  onChanged: (v) => _emit(widget.value.copyWith(voice: v)),
                ),
                if (!_loadingCatalog &&
                    catalog != null &&
                    catalog.voices.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final voice in catalog.voices.take(12))
                        ChoiceChip(
                          key: ValueKey('bot_tts_voice_chip_$voice'),
                          label: Text(voice),
                          selected: _voice.text.trim() == voice,
                          onSelected: active
                              ? (selected) {
                                  final next = selected ? voice : '';
                                  _voice.text = next;
                                  _emit(widget.value.copyWith(voice: next));
                                }
                              : null,
                        ),
                    ],
                  ),
                ] else if (!_loadingCatalog &&
                    catalog != null &&
                    !catalog.reachable) ...[
                  const SizedBox(height: 6),
                  Text(
                    l.botTtsServerUnreachable,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: secondary,
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                TextField(
                  key: const ValueKey('bot_tts_instructions_field'),
                  controller: _instructions,
                  enabled: active,
                  minLines: 1,
                  maxLines: 3,
                  maxLength: 1000,
                  decoration: InputDecoration(
                    labelText: l.botTtsInstructions,
                    hintText: l.botTtsInstructionsHint,
                    counterText: '',
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                  onChanged: (v) =>
                      _emit(widget.value.copyWith(instructions: v)),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Text(l.botTtsSpeed, style: theme.textTheme.bodySmall),
                    Expanded(
                      child: Slider(
                        key: const ValueKey('bot_tts_speed_slider'),
                        value: widget.value.speed.clamp(0.5, 2.0),
                        min: 0.5,
                        max: 2.0,
                        divisions: 30,
                        label: '${widget.value.speed.toStringAsFixed(2)}x',
                        onChanged: active
                            ? (v) => _emit(
                                widget.value.copyWith(
                                  speed: double.parse(v.toStringAsFixed(2)),
                                ),
                              )
                            : null,
                      ),
                    ),
                    SizedBox(
                      width: 44,
                      child: Text(
                        '${widget.value.speed.toStringAsFixed(2)}x',
                        textAlign: TextAlign.end,
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: secondary,
                        ),
                      ),
                    ),
                  ],
                ),
                ExpansionTile(
                  key: const ValueKey('bot_tts_advanced_tile'),
                  tilePadding: EdgeInsets.zero,
                  shape: const Border(),
                  collapsedShape: const Border(),
                  title: Text(
                    l.botAdvancedSettings,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: secondary,
                    ),
                  ),
                  children: [
                    const SizedBox(height: 4),
                    TextField(
                      key: const ValueKey('bot_tts_model_field'),
                      controller: _model,
                      enabled: active,
                      maxLength: 160,
                      decoration: InputDecoration(
                        labelText: l.botTtsModel,
                        hintText:
                            catalog != null && catalog.defaultModel.isNotEmpty
                            ? catalog.defaultModel
                            : l.botTtsModelHint,
                        counterText: '',
                        border: const OutlineInputBorder(),
                        isDense: true,
                      ),
                      onChanged: (v) => _emit(widget.value.copyWith(model: v)),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      key: const ValueKey('bot_tts_extra_params_field'),
                      controller: _extraParams,
                      enabled: active,
                      minLines: 1,
                      maxLines: 3,
                      maxLength: 2000,
                      decoration: InputDecoration(
                        labelText: l.botTtsExtraParams,
                        hintText: l.botTtsExtraParamsHint,
                        errorText: extraValid ? null : l.botTtsInvalidJson,
                        counterText: '',
                        border: const OutlineInputBorder(),
                        isDense: true,
                      ),
                      onChanged: (v) {
                        setState(() {});
                        _emit(widget.value.copyWith(extraParams: v));
                      },
                    ),
                    const SizedBox(height: 6),
                  ],
                ),
                const SizedBox(height: 4),
                ValueListenableBuilder<BotTtsPlaybackState>(
                  valueListenable: cubit.ttsPlayer.listenable,
                  builder: (context, playback, _) {
                    final loading =
                        playback.preview &&
                        playback.status == BotTtsStatus.loading;
                    final playing =
                        playback.preview &&
                        playback.status == BotTtsStatus.playing;
                    return Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: OutlinedButton.icon(
                        key: const ValueKey('bot_tts_test_button'),
                        onPressed: active && !loading ? _togglePreview : null,
                        icon: loading
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : Icon(
                                playing
                                    ? Icons.stop_rounded
                                    : Icons.play_arrow_rounded,
                                size: 18,
                              ),
                        label: Text(playing ? l.botTtsStop : l.botTtsTest),
                      ),
                    );
                  },
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class BotAutoSpeakButton extends StatelessWidget {
  const BotAutoSpeakButton({super.key, required this.botId});

  final String botId;

  @override
  Widget build(BuildContext context) {
    final cubit = context.read<BotCubit>();
    final l = AppLocalizations.of(context);
    final colors = Theme.of(context).colorScheme;
    return ValueListenableBuilder<int>(
      valueListenable: cubit.autoSpeakChanges,
      builder: (context, _, _) {
        final on = cubit.autoSpeakEnabled(botId);
        return Padding(
          padding: const EdgeInsetsDirectional.only(end: 6),
          child: Tooltip(
            message: on ? l.botTtsAutoSpeakOn : l.botTtsAutoSpeakOff,
            child: FrostedActionButton(
              key: const ValueKey('bot_auto_speak_toggle'),
              onPressed: () => cubit.setAutoSpeakEnabled(botId, !on),
              child: Icon(
                on ? Icons.volume_up_rounded : Icons.volume_off_outlined,
                size: 20,
                color: on ? colors.primary : null,
              ),
            ),
          ),
        );
      },
    );
  }
}

class BotPostSpeakButton extends StatelessWidget {
  const BotPostSpeakButton({
    super.key,
    required this.botId,
    required this.postId,
  });

  final String botId;
  final String postId;

  @override
  Widget build(BuildContext context) {
    final cubit = context.read<BotCubit>();
    final l = AppLocalizations.of(context);
    final colors = Theme.of(context).colorScheme;
    final secondary = botSecondaryText(context);
    return ValueListenableBuilder<BotTtsPlaybackState>(
      valueListenable: cubit.ttsPlayer.listenable,
      builder: (context, playback, _) {
        final loading = playback.isLoadingFor(botId, postId);
        final playing = playback.isPlayingFor(botId, postId);
        return Semantics(
          button: true,
          label: playing || loading ? l.botTtsStop : l.botTtsPlay,
          child: InkWell(
            key: ValueKey('bot_speak_$postId'),
            borderRadius: BorderRadius.circular(14),
            onTap: () => botAction(
              context,
              () => cubit.ttsPlayer.togglePost(botId, postId),
            ),
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: loading
                  ? SizedBox(
                      width: 15,
                      height: 15,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: colors.primary,
                      ),
                    )
                  : Icon(
                      playing
                          ? Icons.stop_circle_outlined
                          : Icons.volume_up_outlined,
                      size: 16,
                      color: playing ? colors.primary : secondary,
                    ),
            ),
          ),
        );
      },
    );
  }
}
