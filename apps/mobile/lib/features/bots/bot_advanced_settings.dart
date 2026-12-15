import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../models/messages.dart';
import '../../services/bridge_service.dart';
import '../../theme/provider_style.dart';
import '../../widgets/model_picker.dart';
import 'bot_model_picker.dart';
import 'bot_models.dart';
import 'bot_ui.dart';

bool isBotFullAccessPermission(Provider provider, String raw) =>
    provider == Provider.codex
    ? raw == CodexPermissionsMode.fullAccess.value
    : raw == PermissionMode.bypassPermissions.value;

String normalizeBotPermissionForDisplay(Provider provider, String raw) {
  if (provider == Provider.codex) {
    return raw == CodexPermissionsMode.fullAccess.value
        ? CodexPermissionsMode.fullAccess.value
        : CodexPermissionsMode.autoReview.value;
  }
  return raw == PermissionMode.bypassPermissions.value
      ? PermissionMode.bypassPermissions.value
      : PermissionMode.auto.value;
}

String normalizeWorkerPermissionForDisplay(
  Provider provider,
  String raw, {
  String inherited = '',
  bool codexAutoReviewDisabled = false,
}) {
  if (raw.isEmpty) raw = inherited;
  if (provider == Provider.codex) {
    return switch (raw) {
      'default' => CodexPermissionsMode.defaultPermissions.value,
      'fullAccess' => CodexPermissionsMode.fullAccess.value,
      _ =>
        codexAutoReviewDisabled
            ? CodexPermissionsMode.defaultPermissions.value
            : CodexPermissionsMode.autoReview.value,
    };
  }
  return switch (raw) {
    'default' => PermissionMode.defaultMode.value,
    'acceptEdits' => PermissionMode.acceptEdits.value,
    'bypassPermissions' => PermissionMode.bypassPermissions.value,
    _ => PermissionMode.auto.value,
  };
}

PermissionMode _permissionModeFromRaw(String raw) {
  for (final mode in PermissionMode.values) {
    if (mode.value == raw) return mode;
  }
  return PermissionMode.auto;
}

String _permissionLabel(Provider provider, String value) {
  if (provider == Provider.codex) {
    return (codexPermissionsModeFromRaw(value) ??
            CodexPermissionsMode.autoReview)
        .label;
  }
  return _permissionModeFromRaw(value).label;
}

IconData _permissionIcon(Provider provider, String value) {
  if (provider == Provider.codex) {
    return switch (codexPermissionsModeFromRaw(value) ??
        CodexPermissionsMode.autoReview) {
      CodexPermissionsMode.defaultPermissions => Icons.back_hand_outlined,
      CodexPermissionsMode.autoReview => Icons.shield_outlined,
      CodexPermissionsMode.fullAccess => Icons.warning_amber_outlined,
      CodexPermissionsMode.custom => Icons.settings_outlined,
    };
  }
  return switch (_permissionModeFromRaw(value)) {
    PermissionMode.defaultMode => Icons.tune,
    PermissionMode.acceptEdits => Icons.edit_note,
    PermissionMode.plan => Icons.assignment_outlined,
    PermissionMode.auto => Icons.auto_mode_outlined,
    PermissionMode.bypassPermissions => Icons.flash_on,
  };
}

String _permissionDescription(
  AppLocalizations l,
  Provider provider,
  String value, {
  required bool codexAutoReviewDisabled,
}) {
  if (provider == Provider.codex) {
    return switch (codexPermissionsModeFromRaw(value) ??
        CodexPermissionsMode.autoReview) {
      CodexPermissionsMode.defaultPermissions => l.sandboxRestrictedDescription,
      CodexPermissionsMode.autoReview =>
        codexAutoReviewDisabled
            ? l.codexAutoReviewDisabledByPolicy
            : l.codexAutoReviewDescription,
      CodexPermissionsMode.fullAccess => l.sandboxNativeCautionDescription,
      CodexPermissionsMode.custom => '',
    };
  }
  return switch (_permissionModeFromRaw(value)) {
    PermissionMode.defaultMode => l.permissionDefaultDescription,
    PermissionMode.acceptEdits => l.permissionAcceptEditsDescription,
    PermissionMode.plan => l.permissionPlanDescription,
    PermissionMode.auto => l.permissionAutoDescription,
    PermissionMode.bypassPermissions => l.permissionBypassDescription,
  };
}

class BotAdvancedSettings extends StatelessWidget {
  const BotAdvancedSettings({
    super.key,
    required this.botProvider,
    required this.botPermissionMode,
    required this.workerSettings,
    this.workerDefaults,
    this.savedWorkerSettings,
    required this.canSetEffort,
    required this.enabled,
    required this.onBotPermissionChanged,
    required this.onWorkerSettingsChanged,
  });

  final Provider botProvider;
  final String botPermissionMode;
  final BotWorkerSettings workerSettings;
  final BotWorkerSettings? workerDefaults;
  final BotWorkerSettings? savedWorkerSettings;
  final bool canSetEffort;
  final bool enabled;
  final ValueChanged<String> onBotPermissionChanged;
  final ValueChanged<BotWorkerSettings> onWorkerSettingsChanged;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final bridge = context.read<BridgeService?>();
    final codexAutoReviewDisabled = bridge?.codexAutoReviewDisabled ?? false;

    final effectiveBotPerm = normalizeBotPermissionForDisplay(
      botProvider,
      botPermissionMode,
    );
    final botFullAccess = isBotFullAccessPermission(
      botProvider,
      effectiveBotPerm,
    );
    final codexWorkerPerm = normalizeWorkerPermissionForDisplay(
      Provider.codex,
      workerSettings.codex.permissionMode,
      inherited: workerDefaults?.codex.permissionMode ?? '',
      codexAutoReviewDisabled: codexAutoReviewDisabled,
    );
    final agyWorkerPerm = normalizeWorkerPermissionForDisplay(
      Provider.antigravity,
      workerSettings.antigravity.permissionMode,
      inherited: workerDefaults?.antigravity.permissionMode ?? '',
    );
    final hasAnyFullAccess =
        botFullAccess ||
        codexWorkerPerm == CodexPermissionsMode.fullAccess.value ||
        agyWorkerPerm == PermissionMode.bypassPermissions.value;

    final summaryParts = <String>[
      if (botFullAccess)
        'Bot · ${_permissionLabel(botProvider, effectiveBotPerm)}',
      for (final (provider, settings, permission) in [
        (Provider.codex, workerSettings.codex, codexWorkerPerm),
        (Provider.antigravity, workerSettings.antigravity, agyWorkerPerm),
      ])
        if (isBotFullAccessPermission(provider, permission) ||
            !settings.isDefault)
          '${provider.label} · ${_workerSummary(l, provider, settings, permission)}',
      if (workerSettings.isDefault &&
          workerDefaults?.isDefault == false &&
          !hasAnyFullAccess)
        l.botWorkerUsesShared,
    ];

    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Material(
        borderRadius: BorderRadius.circular(14),
        color: colors.surfaceContainerHigh,
        clipBehavior: Clip.antiAlias,
        child: ExpansionTile(
          key: const ValueKey('bot_advanced_settings'),
          shape: const Border(),
          collapsedShape: const Border(),
          tilePadding: const EdgeInsets.symmetric(horizontal: 14),
          childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
          leading: Icon(
            hasAnyFullAccess
                ? Icons.warning_amber_outlined
                : Icons.tune_rounded,
            size: 20,
            color: hasAnyFullAccess ? colors.error : null,
          ),
          title: Text(l.botAdvancedSettings, style: theme.textTheme.titleSmall),
          subtitle: summaryParts.isEmpty
              ? null
              : Text(
                  summaryParts.join(' · '),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: hasAnyFullAccess
                        ? colors.error
                        : botSecondaryText(context),
                  ),
                ),
          children: [
            _BotPermissionSection(
              provider: botProvider,
              permissionMode: effectiveBotPerm,
              codexAutoReviewDisabled: codexAutoReviewDisabled,
              enabled: enabled,
              onChanged: onBotPermissionChanged,
            ),
            const SizedBox(height: 16),
            _WorkerSettingsHeader(
              title: l.botWorkerSettings,
              hint: workerDefaults == null
                  ? l.botWorkerSettingsHint
                  : '${l.botWorkerSettingsHint}\n${l.botWorkerInheritHint}',
            ),
            const SizedBox(height: 10),
            BotWorkerProviderSection(
              provider: Provider.codex,
              keyPrefix: 'bot_worker_codex',
              settings: workerSettings.codex,
              inherited: workerDefaults?.codex,
              savedEffort: savedWorkerSettings?.codex.effort,
              canSetEffort: canSetEffort,
              codexAutoReviewDisabled: codexAutoReviewDisabled,
              enabled: enabled,
              onChanged: (next) =>
                  onWorkerSettingsChanged(workerSettings.copyWith(codex: next)),
            ),
            const SizedBox(height: 14),
            BotWorkerProviderSection(
              provider: Provider.antigravity,
              keyPrefix: 'bot_worker_antigravity',
              settings: workerSettings.antigravity,
              inherited: workerDefaults?.antigravity,
              savedEffort: savedWorkerSettings?.antigravity.effort,
              canSetEffort: canSetEffort,
              codexAutoReviewDisabled: codexAutoReviewDisabled,
              enabled: enabled,
              onChanged: (next) => onWorkerSettingsChanged(
                workerSettings.copyWith(antigravity: next),
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _workerSummary(
    AppLocalizations l,
    Provider provider,
    BotWorkerProviderSettings settings,
    String permission,
  ) {
    final parts = <String>[
      if (settings.permissionMode.isNotEmpty)
        _permissionLabel(provider, permission)
      else if (isBotFullAccessPermission(provider, permission))
        l.botWorkerInherited(_permissionLabel(provider, permission)),
      if (settings.model.isNotEmpty) settings.model,
      // A saved effort alone can be dormant. Only the expanded picker has
      // the live catalog to show its effective value.
      if (settings.effort.isNotEmpty && settings.model.isNotEmpty)
        settings.effort,
    ];
    return parts.isEmpty ? l.botWorkerOverrides : parts.join(' / ');
  }
}

class _BotPermissionSection extends StatelessWidget {
  const _BotPermissionSection({
    required this.provider,
    required this.permissionMode,
    required this.codexAutoReviewDisabled,
    required this.enabled,
    required this.onChanged,
  });

  final Provider provider;
  final String permissionMode;
  final bool codexAutoReviewDisabled;
  final bool enabled;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final fullAccess = isBotFullAccessPermission(provider, permissionMode);
    final modes = provider == Provider.codex
        ? [
            CodexPermissionsMode.autoReview.value,
            CodexPermissionsMode.fullAccess.value,
          ]
        : [PermissionMode.auto.value, PermissionMode.bypassPermissions.value];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Text(
            l.botPermissions,
            style: theme.textTheme.labelMedium?.copyWith(
              color: botSecondaryText(context),
            ),
          ),
        ),
        Material(
          color: colors.surfaceContainer,
          borderRadius: BorderRadius.circular(12),
          clipBehavior: Clip.antiAlias,
          child: ModelPickerRow(
            key: const ValueKey('bot_permission_mode'),
            label: l.botWorkerPermissions,
            value: _permissionLabel(provider, permissionMode),
            valueColor: fullAccess ? colors.error : null,
            onTap: !enabled
                ? null
                : (_) => _showPermissionSheet(
                    context: context,
                    title: l.botPermissions,
                    provider: provider,
                    modes: modes,
                    current: permissionMode,
                    optionKeyPrefix: 'bot_permission_mode',
                    codexAutoReviewDisabled: codexAutoReviewDisabled,
                    onSelected: (selected) {
                      final defaultVal = provider == Provider.codex
                          ? CodexPermissionsMode.autoReview.value
                          : PermissionMode.auto.value;
                      onChanged(selected == defaultVal ? '' : selected);
                    },
                  ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(
            fullAccess ? l.botFullAccessWarning : l.botPermissionsHint,
            style: theme.textTheme.bodySmall?.copyWith(
              color: fullAccess ? colors.error : botSecondaryText(context),
            ),
          ),
        ),
      ],
    );
  }
}

class _WorkerSettingsHeader extends StatelessWidget {
  const _WorkerSettingsHeader({required this.title, required this.hint});

  final String title;
  final String hint;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final secondary = botSecondaryText(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          title,
          style: theme.textTheme.labelMedium?.copyWith(color: secondary),
        ),
        const SizedBox(height: 2),
        Text(
          hint,
          style: theme.textTheme.bodySmall?.copyWith(color: secondary),
        ),
      ],
    );
  }
}

class BotWorkerProviderSection extends StatelessWidget {
  const BotWorkerProviderSection({
    super.key,
    required this.provider,
    required this.keyPrefix,
    required this.settings,
    this.inherited,
    this.savedEffort,
    this.editingDefaults = false,
    required this.canSetEffort,
    required this.codexAutoReviewDisabled,
    required this.enabled,
    required this.onChanged,
  });

  final Provider provider;
  final String keyPrefix;
  final BotWorkerProviderSettings settings;
  final BotWorkerProviderSettings? inherited;
  final String? savedEffort;
  final bool editingDefaults;
  final bool canSetEffort;
  final bool codexAutoReviewDisabled;
  final bool enabled;
  final ValueChanged<BotWorkerProviderSettings> onChanged;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final style = providerStyleFor(context, provider);
    String effectivePermission(String mode) =>
        normalizeWorkerPermissionForDisplay(
          provider,
          mode,
          inherited: inherited?.permissionMode ?? '',
          codexAutoReviewDisabled: codexAutoReviewDisabled,
        );
    final effectivePerm = effectivePermission(settings.permissionMode);
    final fallback = effectivePermission('');
    final fallbackLabel = _permissionLabel(provider, fallback);
    final inheritedLabel = inherited != null
        ? l.botWorkerInherited(fallbackLabel)
        : editingDefaults
        ? '${l.botDefault} · $fallbackLabel'
        : null;
    final fullAccess = isBotFullAccessPermission(provider, effectivePerm);
    final selectedMode = settings.permissionMode.isEmpty
        ? inherited?.permissionMode ?? ''
        : settings.permissionMode;
    final restrictedByPolicy =
        provider == Provider.codex &&
        codexAutoReviewDisabled &&
        (selectedMode.isEmpty ||
            selectedMode == CodexPermissionsMode.autoReview.value);
    final modes = provider == Provider.codex
        ? [
            CodexPermissionsMode.defaultPermissions.value,
            CodexPermissionsMode.autoReview.value,
            CodexPermissionsMode.fullAccess.value,
          ]
        : [
            PermissionMode.defaultMode.value,
            PermissionMode.acceptEdits.value,
            PermissionMode.auto.value,
            PermissionMode.bypassPermissions.value,
          ];
    final defaultVal = provider == Provider.codex
        ? CodexPermissionsMode.autoReview.value
        : PermissionMode.auto.value;

    final permissionRow = ModelPickerRow(
      key: ValueKey('${keyPrefix}_permission'),
      label: l.botWorkerPermissions,
      wrapValue: inheritedLabel != null,
      value: settings.permissionMode.isEmpty && inheritedLabel != null
          ? inheritedLabel
          : _permissionLabel(provider, effectivePerm),
      valueColor: fullAccess ? colors.error : null,
      onTap: !enabled
          ? null
          : (_) => _showPermissionSheet(
              context: context,
              title: '${provider.label} · ${l.botWorkerPermissions}',
              provider: provider,
              modes: modes,
              current: inheritedLabel != null
                  ? settings.permissionMode
                  : settings.permissionMode.isEmpty
                  ? defaultVal
                  : settings.permissionMode,
              resetMode: inheritedLabel == null ? null : fallback,
              resetLabel: inheritedLabel,
              optionKeyPrefix: '${keyPrefix}_permission',
              codexAutoReviewDisabled: codexAutoReviewDisabled,
              onSelected: (selected) => onChanged(
                settings.copyWith(
                  permissionMode:
                      inheritedLabel == null && selected == defaultVal
                      ? ''
                      : selected,
                ),
              ),
            ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Row(
            children: [
              ProviderIcon(provider, color: style.foreground, size: 15),
              const SizedBox(width: 6),
              Text(provider.label, style: theme.textTheme.labelLarge),
            ],
          ),
        ),
        BotModelPicker(
          key: ValueKey('${keyPrefix}_picker'),
          provider: provider,
          model: settings.model,
          effort: settings.effort,
          inherited: inherited,
          editingDefaults: editingDefaults,
          savedEffort: savedEffort,
          canSetEffort: canSetEffort,
          keyPrefix: keyPrefix,
          cardColor: editingDefaults
              ? colors.surfaceContainerHigh
              : colors.surfaceContainer,
          leadingRows: [permissionRow],
          onChanged: enabled
              ? (model, effort) =>
                    onChanged(settings.copyWith(model: model, effort: effort))
              : null,
        ),
        if (fullAccess || restrictedByPolicy)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              fullAccess
                  ? l.botFullAccessWarning
                  : l.codexAutoReviewDisabledByPolicy,
              style: theme.textTheme.bodySmall?.copyWith(
                color: fullAccess ? colors.error : botSecondaryText(context),
              ),
            ),
          ),
      ],
    );
  }
}

Future<void> _showPermissionSheet({
  required BuildContext context,
  required String title,
  required Provider provider,
  required List<String> modes,
  required String current,
  String? resetLabel,
  String? resetMode,
  required String optionKeyPrefix,
  required bool codexAutoReviewDisabled,
  required ValueChanged<String> onSelected,
}) {
  final l = AppLocalizations.of(context);
  return showModalBottomSheet<void>(
    context: context,
    useSafeArea: true,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheetContext) {
      final cs = Theme.of(sheetContext).colorScheme;
      return SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.75,
          ),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
            children: [
              ListTile(
                title: Text(
                  title,
                  style: Theme.of(sheetContext).textTheme.titleLarge,
                ),
              ),
              if (resetLabel != null && resetMode != null)
                _PermissionOptionTile(
                  key: ValueKey('${optionKeyPrefix}_inherit'),
                  icon: Icons.restore_rounded,
                  label: resetLabel,
                  description: _permissionDescription(
                    l,
                    provider,
                    resetMode,
                    codexAutoReviewDisabled: codexAutoReviewDisabled,
                  ),
                  selected: current.isEmpty,
                  disabled: false,
                  accentColor: isBotFullAccessPermission(provider, resetMode)
                      ? cs.error
                      : cs.primary,
                  onTap: () {
                    HapticFeedback.selectionClick();
                    Navigator.pop(sheetContext);
                    onSelected('');
                  },
                ),
              for (final mode in modes)
                _PermissionOptionTile(
                  key: ValueKey('${optionKeyPrefix}_$mode'),
                  icon: _permissionIcon(provider, mode),
                  label: _permissionLabel(provider, mode),
                  description: _permissionDescription(
                    l,
                    provider,
                    mode,
                    codexAutoReviewDisabled: codexAutoReviewDisabled,
                  ),
                  selected: mode == current,
                  disabled:
                      provider == Provider.codex &&
                      codexAutoReviewDisabled &&
                      mode == CodexPermissionsMode.autoReview.value,
                  accentColor: isBotFullAccessPermission(provider, mode)
                      ? cs.error
                      : cs.primary,
                  onTap: () {
                    HapticFeedback.selectionClick();
                    Navigator.pop(sheetContext);
                    onSelected(mode);
                  },
                ),
            ],
          ),
        ),
      );
    },
  );
}

class _PermissionOptionTile extends StatelessWidget {
  const _PermissionOptionTile({
    super.key,
    required this.icon,
    required this.label,
    required this.description,
    required this.selected,
    required this.disabled,
    required this.accentColor,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final String description;
  final bool selected;
  final bool disabled;
  final Color accentColor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ListTile(
      enabled: !disabled,
      selected: selected,
      leading: Icon(
        icon,
        color: disabled
            ? cs.onSurface.withValues(alpha: 0.38)
            : selected
            ? accentColor
            : cs.onSurfaceVariant,
      ),
      title: Text(
        label,
        style: TextStyle(
          color: disabled
              ? cs.onSurface.withValues(alpha: 0.38)
              : selected
              ? accentColor
              : null,
          fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
        ),
      ),
      subtitle: description.isEmpty ? null : Text(description),
      trailing: selected ? Icon(Icons.check_rounded, color: accentColor) : null,
      onTap: disabled ? null : onTap,
    );
  }
}
