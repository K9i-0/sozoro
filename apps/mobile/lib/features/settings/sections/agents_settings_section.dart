import '../../../widgets/fitting_segments.dart';
import '../../../widgets/preview_badge.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../l10n/app_localizations.dart';
import '../../../models/model_picker_style.dart';
import '../../../models/new_session_tab.dart';
import '../../../services/bridge_service.dart';
import '../../ai_settings/ai_settings_files_screen.dart';
import '../../antigravity_permissions/antigravity_permissions_screen.dart';
import '../../bots/bot_worker_defaults_tile.dart';
import '../../session_list/state/session_list_cubit.dart';
import '../models/settings_catalog.dart';
import '../state/settings_cubit.dart';
import '../state/settings_state.dart';
import '../widgets/enabled_models_bottom_sheet.dart';
import '../widgets/new_session_tabs_bottom_sheet.dart';
import '../widgets/settings_tiles.dart';
import '../widgets/terminal_app_bottom_sheet.dart';

class AgentsSettingsSection extends StatelessWidget {
  const AgentsSettingsSection({
    super.key,
    required this.state,
    required this.visibility,
  });

  final SettingsState state;
  final SettingsVisibility visibility;

  /// Follows the Bridge, which can detect a CLI while this screen is open.
  @override
  Widget build(BuildContext context) => StreamBuilder(
    stream: _maybeBridge(context)?.sessionList,
    builder: (context, _) =>
        _AgentsSettingsContent(state: state, visibility: visibility),
  );
}

class _AgentsSettingsContent extends StatelessWidget {
  const _AgentsSettingsContent({required this.state, required this.visibility});

  final SettingsState state;
  final SettingsVisibility visibility;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final cubit = context.read<SettingsCubit>();
    final agents = state.enabledSessionTabs;
    final sessions = context.watch<SessionListCubit?>();
    final bridge = _maybeBridge(context);
    bool isDetected(NewSessionTab agent) =>
        bridge?.supportsProvider(agent) ?? false;
    final listed = listedAgents(enabled: agents, isDetected: isDetected);
    final usable = detectedAgents(agents, isDetected: isDetected);
    // The Bridge names their sessions; the others have titles of their own.
    final named = [
      if (visibility.codexEnabled) NewSessionTab.codex,
      if (usable.contains(NewSessionTab.copilot)) NewSessionTab.copilot,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsGroup(
          children: [
            SettingsItem(
              id: SettingsEntryIds.enabledAgents,
              child: SettingsControlTile(
                icon: Icons.smart_toy_rounded,
                title: l.settingsEnabledAgents,
                description: l.optionalCliTabsSubtitle(
                  listed
                      .where((p) => p.isOptional)
                      .map((p) => p.cliLabel)
                      .join(' / '),
                ),
                control: FittingSegments<NewSessionTab>(
                  key: const ValueKey('enabled_agents_selector'),
                  multiSelectionEnabled: true,
                  options: [
                    for (final agent in listed)
                      (
                        value: agent,
                        label: agent.label,
                        labelKey: ValueKey('enabled_agent_${agent.value}'),
                      ),
                  ],
                  selected: agents.toSet(),
                  onSelectionChanged: (selection) {
                    for (final agent in listed) {
                      cubit.setAgentEnabled(agent, selection.contains(agent));
                    }
                  },
                ),
              ),
            ),
            if (visibility.multipleAgents)
              SettingsItem(
                id: SettingsEntryIds.newSessionTabs,
                child: SettingsNavTile(
                  icon: Icons.tab_rounded,
                  title: Text(l.settingsNewSessionTabs),
                  subtitle: usable.map((t) => t.localizedLabel(l)).join(', '),
                  onTap: () => showNewSessionTabsBottomSheet(
                    context: context,
                    current: usable,
                    onChanged: cubit.setNewSessionTabs,
                  ),
                ),
              ),
            SettingsItem(
              id: SettingsEntryIds.enabledModels,
              child: SettingsNavTile(
                key: const ValueKey('enabled_models_tile'),
                icon: Icons.checklist_rounded,
                title: Text(l.settingsEnabledModels),
                subtitle: _enabledModelsSummary(l, usable, state),
                onTap: () => showEnabledModelsBottomSheet(
                  context: context,
                  agents: usable,
                  initialEnabledByProvider: state.enabledModelsByProvider,
                  bridge: _maybeBridge(context),
                  onSaved: (updated) {
                    for (final entry in updated.entries) {
                      cubit.setEnabledModelsForProvider(entry.key, entry.value);
                    }
                  },
                ),
              ),
            ),
            SettingsItem(
              id: SettingsEntryIds.modelPickerStyle,
              child: SettingsControlTile(
                key: const ValueKey('model_picker_style_tile'),
                icon: Icons.arrow_drop_down_circle_outlined,
                title: l.settingsModelPickerStyle,
                description: l.settingsModelPickerStyleSubtitle,
                control: SegmentedButton<ModelPickerStyle>(
                  key: const ValueKey('model_picker_style_selector'),
                  showSelectedIcon: false,
                  segments: [
                    ButtonSegment(
                      value: ModelPickerStyle.bottomSheet,
                      icon: const Icon(Icons.view_agenda_outlined, size: 18),
                      label: Text(l.modelPickerStyleBottomSheet),
                    ),
                    ButtonSegment(
                      value: ModelPickerStyle.popupMenu,
                      icon: const Icon(Icons.menu_open_rounded, size: 18),
                      label: Text(l.modelPickerStylePopupMenu),
                    ),
                  ],
                  selected: {state.modelPickerStyle},
                  onSelectionChanged: (selection) =>
                      cubit.setModelPickerStyle(selection.first),
                ),
              ),
            ),
            const SettingsItem(
              id: SettingsEntryIds.agentWorkerDefaults,
              child: BotWorkerDefaultsTile(
                tileKey: ValueKey('agent_worker_defaults'),
              ),
            ),
            SettingsItem(
              id: SettingsEntryIds.aiSettingsFiles,
              child: SettingsNavTile(
                key: const ValueKey('ai_settings_files_tile'),
                icon: Icons.edit_note_rounded,
                title: Text(l.aiSettingsFilesTitle),
                subtitle: l.aiSettingsFilesSubtitle,
                onTap: () {
                  final bridge = _maybeBridge(context);
                  if (bridge == null) return;
                  showAiSettingsFiles(context, bridge: bridge);
                },
              ),
            ),
            SettingsItem(
              id: SettingsEntryIds.antigravityPermissions,
              child: SettingsNavTile(
                key: const ValueKey('antigravity_permissions_tile'),
                icon: Icons.verified_user_outlined,
                title: Text(l.antigravityPermissionsTitle),
                subtitle: l.antigravityPermissionsSubtitle,
                onTap: () {
                  final bridge = _maybeBridge(context);
                  if (bridge == null) return;
                  showAntigravityPermissions(context, bridge: bridge);
                },
              ),
            ),
          ],
        ),
        if (named.isNotEmpty)
          SettingsGroup(
            title: l.settingsGroupSessions,
            children: [
              SettingsItem(
                id: SettingsEntryIds.autoRenameCodex,
                child: SettingsSwitchTile(
                  icon: Icons.drive_file_rename_outline_rounded,
                  title: l.autoRenameSessions,
                  subtitle: l.autoRenameSessionsSubtitle(
                    named.map((agent) => agent.label).join(' / '),
                  ),
                  value: state.autoRenameCodexSessions,
                  onChanged: cubit.setAutoRenameCodexSessions,
                ),
              ),
              if (visibility.codexEnabled) ...[
                SettingsItem(
                  id: SettingsEntryIds.extendedCodexEfforts,
                  child: SettingsSwitchTile(
                    key: const ValueKey('show_extended_codex_efforts_toggle'),
                    icon: Icons.linear_scale_rounded,
                    title: l.showExtendedCodexEfforts,
                    subtitle: l.showExtendedCodexEffortsSubtitle,
                    value: state.showExtendedCodexEfforts,
                    onChanged: cubit.setShowExtendedCodexEfforts,
                  ),
                ),
                SettingsItem(
                  id: SettingsEntryIds.codexPersistent,
                  child: SettingsSwitchTile(
                    key: const ValueKey('show_codex_persistent_toggle'),
                    icon: Icons.all_inclusive_rounded,
                    title: l.showCodexPersistent,
                    subtitle: l.showCodexPersistentSubtitle,
                    value: state.showCodexPersistent,
                    onChanged: cubit.setShowCodexPersistent,
                  ),
                ),
              ],
            ],
          ),
        SettingsGroup(
          title: l.settingsGroupFilesAndApps,
          children: [
            SettingsItem(
              id: SettingsEntryIds.showHiddenDirectories,
              child: SettingsSwitchTile(
                key: const ValueKey('show_hidden_directories_toggle'),
                icon: Icons.folder_open_rounded,
                title: l.showHiddenDirectories,
                subtitle: l.showHiddenDirectoriesSubtitle,
                value: state.showHiddenDirectories,
                onChanged: cubit.setShowHiddenDirectories,
              ),
            ),
            SettingsItem(
              id: SettingsEntryIds.showBridgeName,
              child: SettingsSwitchTile(
                icon: Icons.dns_rounded,
                title: l.showBridgeNameInSessionList,
                subtitle: l.showBridgeNameInSessionListSubtitle,
                value: state.showBridgeNameInSessionList,
                onChanged: cubit.setShowBridgeNameInSessionList,
              ),
            ),
            SettingsItem(
              id: SettingsEntryIds.hideRunningWorkers,
              child: SettingsSwitchTile(
                key: const ValueKey('hide_running_workers_toggle'),
                icon: Icons.account_tree_outlined,
                title: l.hideRunningWorkers,
                subtitle: l.hideRunningWorkersSubtitle,
                value: sessions?.state.runningManualOnly ?? false,
                onChanged: sessions != null && sessions.canSetRunningManualOnly
                    ? sessions.setRunningManualOnly
                    : null,
              ),
            ),
            SettingsItem(
              id: SettingsEntryIds.prioritizePinnedRunningSessions,
              child: SettingsSwitchTile(
                key: const ValueKey(
                  'prioritize_pinned_running_sessions_toggle',
                ),
                icon: Icons.push_pin_outlined,
                title: l.prioritizePinnedRunningSessions,
                subtitle: l.prioritizePinnedRunningSessionsSubtitle,
                value: state.prioritizePinnedRunningSessions,
                onChanged: cubit.setPrioritizePinnedRunningSessions,
              ),
            ),
            if (visibility.terminalAppEnabled)
              SettingsItem(
                id: SettingsEntryIds.terminalApp,
                child: SettingsNavTile(
                  icon: Icons.terminal_rounded,
                  title: Row(
                    children: [
                      Flexible(child: Text(l.terminalApp)),
                      const SizedBox(width: 8),
                      PreviewBadge(label: l.terminalAppExperimental),
                    ],
                  ),
                  subtitle: state.terminalApp.isConfigured
                      ? state.terminalApp.displayName
                      : l.terminalAppNone,
                  onTap: () => showTerminalAppBottomSheet(
                    context: context,
                    current: state.terminalApp,
                    onChanged: cubit.setTerminalApp,
                    onClear: cubit.clearTerminalApp,
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

BridgeService? _maybeBridge(BuildContext context) {
  try {
    return context.read<BridgeService>();
  } on ProviderNotFoundException {
    return null;
  }
}

String _enabledModelsSummary(
  AppLocalizations l,
  List<NewSessionTab> agents,
  SettingsState state,
) {
  final parts = <String>[];
  for (final agent in agents) {
    final enabled = state.enabledModelsForProvider(agent);
    if (enabled.isNotEmpty) {
      parts.add('${agent.label}: ${enabled.length}');
    }
  }
  return parts.isEmpty ? l.settingsEnabledModelsAll : parts.join(', ');
}
