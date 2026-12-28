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
import 'bot_models.dart';

/// Empty fields follow the shared worker selection, when provided, and
/// otherwise the provider. Keep the selection itself separate from its label.
class BotModelPicker extends StatefulWidget {
  const BotModelPicker({
    super.key,
    required this.provider,
    required this.model,
    required this.effort,
    required this.canSetEffort,
    required this.onChanged,
    this.inherited,
    this.savedEffort,
    this.editingDefaults = false,
    this.keyPrefix = 'bot',
    this.leadingRows = const [],
    this.cardColor,
  });

  final Provider provider;
  final String model;
  final String effort;
  final bool canSetEffort;
  final void Function(String model, String effort)? onChanged;
  final BotWorkerProviderSettings? inherited;
  final String? savedEffort;
  final bool editingDefaults;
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
  bool get _claude => widget.provider == Provider.claude;

  /// Claude Code lists the model it uses when none is selected.
  static const _claudeDefault = 'default';

  @override
  void initState() {
    super.initState();
    if (_codex || _claude) {
      // The first session list can be replaced by the live model/list result.
      _catalog = _bridge.sessionList.listen((_) => setState(() {}));
    } else if (widget.provider == Provider.antigravity) {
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

  List<String> _supportedLevels(String model) {
    if (!widget.canSetEffort) return const [];
    if (_claude) {
      final key = model.isEmpty ? _claudeDefault : model;
      return [
        for (final level in _bridge.claudeModelEfforts[key] ?? const <String>[])
          if (claudeEffortByValue(level) != null) level,
      ];
    }
    if (model.isEmpty) return const [];
    if (widget.provider == Provider.antigravity) {
      final families = _bridge.antigravityCatalog?.modelOptions ?? const [];
      final family = families.where((o) => o.id == model).firstOrNull;
      return sortAntigravityThoughtLevels(family?.thoughtLevels ?? const []);
    }
    if (!_codex || _bridge.codexFallbackEffortModels.contains(model)) {
      return const [];
    }
    final levels = _bridge.codexModelReasoningEfforts[model] ?? const [];
    return [
      for (final effort in levels.map(reasoningEffortByValue).nonNulls)
        if (codexSupportsReasoningEffort(model, effort)) effort.value,
    ];
  }

  bool _visibleLevel(String value, SettingsState settings) {
    if (!_codex) return true;
    final effort = reasoningEffortByValue(value);
    return (settings.showCodexPersistent ||
            effort != ReasoningEffort.persistent) &&
        (settings.showExtendedCodexEfforts ||
            (effort != ReasoningEffort.max && effort != ReasoningEffort.ultra));
  }

  void _selectModel(String id) {
    // Returning to inheritance can leave a previously saved level dormant.
    // A new draft level must be supported by the resulting model.
    final inherit = id.isEmpty && widget.inherited != null;
    final model = inherit ? widget.inherited!.model : id;
    final keepEffort =
        (inherit && widget.savedEffort == widget.effort) ||
        ((widget.inherited != null || widget.editingDefaults) &&
            _supportedLevels(model).contains(widget.effort));
    widget.onChanged?.call(id, keepEffort ? widget.effort : '');
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final settings =
        context.watch<SettingsCubit?>()?.state ?? const SettingsState();
    final agy = widget.provider == Provider.antigravity
        ? _bridge.antigravityCatalog
        : null;
    final families = agy?.modelOptions ?? const [];
    final names = <String, String>{
      if (_codex)
        for (final id
            in _bridge.codexModels.isEmpty
                ? defaultCodexModels
                : _bridge.codexModels)
          id: codexModelDisplayName(id)
      else if (_claude) ...{
        for (final id in _bridge.claudeModels) id: id,
        for (final option in _bridge.claudeModelOptions)
          option.value: option.label,
      } else if (families.isNotEmpty)
        for (final option in families) option.id: option.name
      else
        for (final option in agy?.models ?? const <AntigravityModel>[])
          option.id: option.name,
    };
    final shared = widget.inherited;
    final model = widget.model.isNotEmpty ? widget.model : shared?.model ?? '';
    final models = filterEnabledModels(
      models: [
        // "Default" already stands for it.
        for (final id in names.keys)
          if (!_claude || id != _claudeDefault || id == model) id,
      ],
      enabledIds: settings.enabledModelsForProvider(widget.provider),
      currentId: model,
      idOf: (id) => id,
    );
    // Visibility preferences only filter the menu, never a saved setting.
    final supported = models.contains(model) || (_claude && model.isEmpty)
        ? _supportedLevels(model)
        : const <String>[];
    final levels = supported.where((v) => _visibleLevel(v, settings)).toList();
    final sharedEffort = shared?.effort ?? '';
    final inheritedEffort =
        model == shared?.model || supported.contains(sharedEffort)
        ? sharedEffort
        : '';
    final inactive =
        shared != null &&
        widget.model.isEmpty &&
        widget.effort.isNotEmpty &&
        !supported.contains(widget.effort);
    final skipped = inactive
        ? widget.effort
        : widget.effort.isEmpty && inheritedEffort.isEmpty
        ? sharedEffort
        : '';
    String effortLabel(String id) {
      if (_codex) return ReasoningEffort.fromValue(id).label;
      if (_claude) return claudeEffortByValue(id)?.label ?? id;
      return widget.provider == Provider.antigravity
          ? antigravityThoughtLevelLabel(id)
          : id;
    }

    Widget row(
      String key,
      String title,
      String selected,
      List<String> values,
      String Function(String) label,
      ValueChanged<String> select, {
      required String inherited,
      bool inactive = false,
    }) {
      String display(String id) {
        if (id.isNotEmpty) return label(id);
        if (shared == null) return l.botDefault;
        return l.botWorkerInherited(
          inherited.isEmpty ? l.botDefault : label(inherited),
        );
      }

      return ModelPickerRow(
        key: ValueKey(key),
        label: title,
        value: display(inactive ? '' : selected),
        wrapValue: shared != null || widget.editingDefaults,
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

    final canRequestCatalog =
        widget.provider == Provider.antigravity &&
        _bridge.supportsAntigravityCatalog;
    final String? hint;
    if (models.isNotEmpty) {
      hint = widget.canSetEffort ? null : l.botEffortUpdate;
    } else if (_loading) {
      hint = l.settingsEnabledModelsLoading;
    } else {
      hint = _claude || canRequestCatalog ? l.botModelsFailed : l.botUpdate;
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
                _selectModel,
                inherited: shared?.model ?? '',
              ),
              const Divider(height: 1, indent: 16),
              row(
                '${widget.keyPrefix}_effort',
                shared != null || widget.editingDefaults
                    ? l.botWorkerEffort
                    : l.effort,
                widget.effort,
                levels,
                effortLabel,
                (id) => widget.onChanged?.call(widget.model, id),
                inherited: inheritedEffort,
                inactive: inactive,
              ),
            ],
          ),
        ),
        if (skipped.isNotEmpty && (!_loading || models.isNotEmpty))
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              l.botWorkerInactiveEffort(effortLabel(skipped)),
              style: Theme.of(context).textTheme.bodySmall,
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
                if (models.isEmpty && !_loading && canRequestCatalog)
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
