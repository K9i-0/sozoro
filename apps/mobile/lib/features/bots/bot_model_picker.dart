import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../models/messages.dart';
import '../../services/bridge_service.dart';
import '../../utils/model_filter.dart';
import '../../widgets/antigravity_model_options_panel.dart';
import '../../widgets/codex_effort_slider.dart';
import '../../widgets/model_picker.dart';
import '../settings/state/settings_cubit.dart';
import '../settings/state/settings_state.dart';

/// The empty value leaves the choice to the provider, including on a new bot.
/// Never pick the first model or synthesize reasoning levels for a missing list.
class BotModelPicker extends StatefulWidget {
  const BotModelPicker({
    super.key,
    required this.provider,
    required this.model,
    required this.effort,
    required this.canSetEffort,
    required this.onChanged,
    this.keyPrefix = 'bot',
    this.leadingRows = const [],
    this.cardColor,
  });

  final Provider provider;
  final String model;
  final String effort;
  final bool canSetEffort;
  final void Function(String model, String effort)? onChanged;
  final String keyPrefix;
  final List<Widget> leadingRows;
  final Color? cardColor;

  @override
  State<BotModelPicker> createState() => _BotModelPickerState();
}

class _BotModelPickerState extends State<BotModelPicker> {
  late final _bridge = context.read<BridgeService>();
  StreamSubscription<Object?>? _catalog;
  Timer? _timeout;
  bool _loading = false;

  bool get _codex => widget.provider == Provider.codex;

  @override
  void initState() {
    super.initState();
    if (_codex) {
      // The first session list can be replaced by the live model/list result.
      _catalog = _bridge.sessionList.listen((_) => setState(() {}));
    } else {
      _catalog = _bridge.antigravityCatalogResults.listen((_) {
        _timeout?.cancel();
        setState(() => _loading = false);
      });
      if (_bridge.supportsAntigravityCatalog) _requestCatalog();
    }
  }

  void _requestCatalog() {
    _loading = true;
    _timeout?.cancel();
    _timeout = Timer(const Duration(seconds: 20), () {
      setState(() => _loading = false);
    });
    _bridge.requestAntigravityCatalog();
  }

  @override
  void dispose() {
    _timeout?.cancel();
    _catalog?.cancel();
    super.dispose();
  }

  List<String> _codexLevels(SettingsState settings) {
    if (_bridge.codexFallbackEffortModels.contains(widget.model)) {
      return const [];
    }
    final levels = _bridge.codexModelReasoningEfforts[widget.model] ?? const [];
    return [
      for (final effort in levels.map(reasoningEffortByValue).nonNulls)
        if (codexSupportsReasoningEffort(widget.model, effort) &&
            (settings.showCodexPersistent ||
                effort != ReasoningEffort.persistent) &&
            (settings.showExtendedCodexEfforts ||
                (effort != ReasoningEffort.max &&
                    effort != ReasoningEffort.ultra)))
          effort.value,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final settings =
        context.watch<SettingsCubit?>()?.state ?? const SettingsState();
    final agy = _bridge.antigravityCatalog;
    final families = agy?.modelOptions ?? const [];
    final names = <String, String>{
      if (_codex)
        for (final id
            in _bridge.codexModels.isEmpty
                ? defaultCodexModels
                : _bridge.codexModels)
          id: codexModelDisplayName(id)
      else if (families.isNotEmpty)
        for (final option in families) option.id: option.name
      else
        for (final option in agy?.models ?? const <AntigravityModel>[])
          option.id: option.name,
    };
    final models = filterEnabledModels(
      models: names.keys.toList(),
      enabledIds: settings.enabledModelsForProvider(widget.provider),
      currentId: widget.model,
      idOf: (id) => id,
    );
    final levels = <String>[];
    if (widget.canSetEffort && models.contains(widget.model)) {
      if (_codex) {
        levels.addAll(_codexLevels(settings));
      } else {
        final family = families.where((o) => o.id == widget.model).firstOrNull;
        levels.addAll(
          sortAntigravityThoughtLevels(family?.thoughtLevels ?? const []),
        );
      }
    }

    Widget row(
      String key,
      String title,
      String selected,
      List<String> values,
      String Function(String) label,
      ValueChanged<String> select,
    ) {
      String display(String id) => id.isEmpty ? l.botDefault : label(id);
      return ModelPickerRow(
        key: ValueKey(key),
        label: title,
        value: display(selected),
        onTap: widget.onChanged == null || (values.isEmpty && selected.isEmpty)
            ? null
            : (anchor) {
                FocusScope.of(context).unfocus();
                showModelPicker<String>(
                  context: context,
                  anchorContext: anchor,
                  style: settings.modelPickerStyle,
                  title: title,
                  values: {'', ...values}.toList(),
                  selected: selected,
                  label: display,
                  optionKey: (id) =>
                      '${key}_${id.isEmpty ? 'default' : id}_option',
                  onSelected: (id) {
                    if (mounted) select(id);
                  },
                );
              },
      );
    }

    final String? hint;
    if (models.isNotEmpty) {
      hint = widget.canSetEffort ? null : l.botEffortUpdate;
    } else if (_loading) {
      hint = l.settingsEnabledModelsLoading;
    } else {
      hint = _bridge.supportsAntigravityCatalog
          ? l.botModelsFailed
          : l.botUpdate;
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Material(
          color:
              widget.cardColor ??
              Theme.of(context).colorScheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(14),
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              for (final leading in widget.leadingRows) ...[
                leading,
                const Divider(height: 1, indent: 16),
              ],
              row(
                '${widget.keyPrefix}_model',
                l.model,
                widget.model,
                models,
                (id) => names[id] ?? id,
                (id) => widget.onChanged?.call(id, ''),
              ),
              const Divider(height: 1, indent: 16),
              row(
                '${widget.keyPrefix}_effort',
                l.effort,
                widget.effort,
                levels,
                (id) => _codex
                    ? ReasoningEffort.fromValue(id).label
                    : antigravityThoughtLevelLabel(id),
                (id) => widget.onChanged?.call(widget.model, id),
              ),
            ],
          ),
        ),
        if (hint != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    hint,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
                if (models.isEmpty &&
                    !_loading &&
                    _bridge.supportsAntigravityCatalog)
                  TextButton(
                    onPressed: () => setState(_requestCatalog),
                    child: Text(l.retry),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}
