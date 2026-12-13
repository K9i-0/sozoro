import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../services/bridge_service.dart';
import '../projects/widgets/project_manager_sheet.dart';
import '../settings/state/settings_cubit.dart';
import 'bot_models.dart';
import 'bot_ui.dart';
import 'state/bot_cubit.dart';

final _unixHomePattern = RegExp(r'^/(?:Users|home)/[^/]+(?=/|$)');
final _windowsBackslashHomePattern = RegExp(
  r'^[A-Za-z]:\\Users\\[^\\]+(?=\\|$)',
  caseSensitive: false,
);
final _windowsSlashHomePattern = RegExp(
  r'^[A-Za-z]:/Users/[^/]+(?=/|$)',
  caseSensitive: false,
);

/// Shortens leading home-directory prefixes (`/Users/<name>`, `/home/<name>`,
/// or Windows `C:\Users\<name>`) to `~` for compact display.
String shortenHomePath(String path) {
  if (_unixHomePattern.hasMatch(path)) {
    return path.replaceFirst(_unixHomePattern, '~');
  }
  final winBackslash = _windowsBackslashHomePattern.firstMatch(path);
  if (winBackslash != null) {
    final suffix = path.substring(winBackslash.end).replaceAll('\\', '/');
    return '~$suffix';
  }
  if (_windowsSlashHomePattern.hasMatch(path)) {
    return path.replaceFirst(_windowsSlashHomePattern, '~');
  }
  return path;
}

/// Matches a [BotProject] against a user search query using the project name,
/// raw root paths, and home-shortened root paths.
bool botProjectMatchesQuery(BotProject project, String rawQuery) {
  final query = rawQuery.trim().toLowerCase();
  if (query.isEmpty) return true;
  if (project.name.toLowerCase().contains(query)) return true;
  return project.roots.any(
    (root) =>
        root.toLowerCase().contains(query) ||
        shortenHomePath(root).toLowerCase().contains(query),
  );
}

/// Opens the modal bottom sheet for choosing assigned projects for a bot.
///
/// Returns the confirmed set of project IDs when the user taps Done, or `null`
/// if dismissed.
Future<Set<String>?> showBotProjectPicker({
  required BuildContext context,
  required Set<String> selectedIds,
  bool forManagement = false,
}) {
  FocusManager.instance.primaryFocus?.unfocus();
  final cubit = context.read<BotCubit>();
  final bridge = context.read<BridgeService>();
  final showHiddenDirectories =
      context.read<SettingsCubit?>()?.state.showHiddenDirectories ?? false;
  return showModalBottomSheet<Set<String>>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (_) => BlocProvider<BotCubit>.value(
      value: cubit,
      child: _BotProjectPickerSheet(
        forManagement: forManagement,
        initialSelectedIds: selectedIds,
        bridge: bridge,
        showHiddenDirectories: showHiddenDirectories,
      ),
    ),
  );
}

/// Displays a shortened project root path starting from the folder name.
/// The left fade hints that long paths can be scrolled back horizontally.
class BotProjectRoot extends StatelessWidget {
  const BotProjectRoot(this.root, {super.key});

  final String root;

  @override
  Widget build(BuildContext context) => ShaderMask(
    blendMode: BlendMode.dstIn,
    shaderCallback: (bounds) =>
        const LinearGradient(colors: [Colors.transparent, Colors.black])
            .createShader(Rect.fromLTWH(0, 0, 12, bounds.height)),
    child: SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      reverse: true,
      primary: false,
      padding: const EdgeInsets.only(left: 12),
      child: Text(
        shortenHomePath(root),
        maxLines: 1,
        style: Theme.of(context).textTheme.bodySmall
            ?.copyWith(color: botSecondaryText(context)),
      ),
    ),
  );
}

class _BotProjectPickerSheet extends StatefulWidget {
  const _BotProjectPickerSheet({
    required this.forManagement,
    required this.initialSelectedIds,
    required this.bridge,
    required this.showHiddenDirectories,
  });

  final bool forManagement;
  final Set<String> initialSelectedIds;
  final BridgeService bridge;
  final bool showHiddenDirectories;

  @override
  State<_BotProjectPickerSheet> createState() => _BotProjectPickerSheetState();
}

class _BotProjectPickerSheetState extends State<_BotProjectPickerSheet> {
  late final Set<String> _selected = Set<String>.from(
    widget.initialSelectedIds,
  );
  final _search = TextEditingController();
  final _scroll = ScrollController();
  Set<String> _added = {};
  late final String? _bridgeId;

  @override
  void initState() {
    super.initState();
    _bridgeId = context.read<BotCubit>().bridgeId;
  }

  @override
  void dispose() {
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _manageProjects() async {
    final cubit = context.read<BotCubit>();
    if (!cubit.state.ready || _bridgeId != cubit.bridgeId) return;
    final before = cubit.state.projects.map((p) => p.id).toSet();
    FocusManager.instance.primaryFocus?.unfocus();
    await showProjectManagerSheet(
      context: context,
      bridge: widget.bridge,
      showHiddenDirectories: widget.showHiddenDirectories,
    );
    if (!mounted || _bridgeId != cubit.bridgeId) return;
    await cubit.refresh();
    if (!mounted || _bridgeId != cubit.bridgeId) return;
    final added = cubit.state.projects
        .where((p) => !p.folder && !before.contains(p.id))
        .toList();
    if (added.isEmpty) return;
    // Return to the newly created choices, without granting access to them.
    setState(() {
      _added = added.map((p) => p.id).toSet();
      if (!added.any((p) => botProjectMatchesQuery(p, _search.text))) {
        _search.clear();
      }
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _toggle(String projectId, bool? checked) {
    setState(() {
      if (checked == true) {
        _selected.add(projectId);
      } else {
        _selected.remove(projectId);
      }
    });
  }

  void _confirm() {
    final state = context.read<BotCubit>().state;
    final validSelected = state.loaded
        ? state.projects.map((p) => p.id).where(_selected.contains).toSet()
        : Set<String>.from(_selected);
    Navigator.pop(context, validSelected);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final cubit = context.watch<BotCubit>();
    final state = cubit.state;
    final projects = state.projects;
    final ordered = _added.isEmpty
        ? projects
        : [
            ...projects.where((p) => _added.contains(p.id)),
            ...projects.where((p) => !_added.contains(p.id)),
          ];
    final matches = ordered
        .where((project) => botProjectMatchesQuery(project, _search.text))
        .toList();
    final validSelected = state.loaded
        ? projects.map((p) => p.id).where(_selected.contains).toSet()
        : Set<String>.from(_selected);
    final canManage = state.ready && _bridgeId == cubit.bridgeId;
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;

    return Padding(
      padding: EdgeInsets.only(bottom: keyboard),
      child: FractionallySizedBox(
        heightFactor: 0.85,
        child: SafeArea(
          top: false,
          child: Column(
            children: [
              _BotProjectPickerHeader(
                title: widget.forManagement ? l.botShareOnce : l.botProjects,
                selectedCount: validSelected.length,
                onManage: canManage ? _manageProjects : null,
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                child: _BotProjectSearchBar(
                  controller: _search,
                  onChanged: () => setState(() {}),
                  onClear: () => setState(_search.clear),
                ),
              ),
              Expanded(
                child: ListView.builder(
                  key: const ValueKey('bot_project_picker_list'),
                  controller: _scroll,
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                  itemCount:
                      matches.length + 1 + (widget.forManagement ? 1 : 0),
                  itemBuilder: (context, i) {
                    if (widget.forManagement && i == 0) {
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: Text(
                          l.botShareOnceHint,
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(color: botSecondaryText(context)),
                        ),
                      );
                    }
                    final index = widget.forManagement ? i - 1 : i;
                    if (index == matches.length) {
                      return _BotProjectGuide(
                        noMatches: matches.isEmpty && projects.isNotEmpty,
                        onManage: canManage ? _manageProjects : null,
                      );
                    }
                    final project = matches[index];
                    return _BotProjectPickerOption(
                      key: ValueKey('bot_project_option_${project.id}'),
                      project: project,
                      first: index == 0,
                      last: index == matches.length - 1,
                      selected: _selected.contains(project.id),
                      onChanged: (checked) => _toggle(project.id, checked),
                    );
                  },
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    key: const ValueKey('bot_project_picker_done'),
                    onPressed: canManage ? _confirm : null,
                    child: Text(l.done),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BotProjectPickerHeader extends StatelessWidget {
  const _BotProjectPickerHeader({
    required this.title,
    required this.selectedCount,
    required this.onManage,
  });

  final String title;
  final int selectedCount;
  final VoidCallback? onManage;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 12, 12),
      child: Row(
        children: [
          Expanded(
            child: Row(
              children: [
                Flexible(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleLarge,
                  ),
                ),
                if (selectedCount > 0) ...[
                  const SizedBox(width: 8),
                  _SelectionCountBadge(count: selectedCount),
                ],
              ],
            ),
          ),
          TextButton.icon(
            key: const ValueKey('bot_manage_projects'),
            icon: const Icon(Icons.create_new_folder_outlined, size: 18),
            label: Text(l.manageProjects),
            onPressed: onManage,
          ),
        ],
      ),
    );
  }
}

class _SelectionCountBadge extends StatelessWidget {
  const _SelectionCountBadge({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.primaryContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        child: Text(
          '$count',
          key: const ValueKey('bot_project_picker_count'),
          style: theme.textTheme.labelMedium?.copyWith(
            color: colors.onPrimaryContainer,
          ),
        ),
      ),
    );
  }
}

class _BotProjectSearchBar extends StatelessWidget {
  const _BotProjectSearchBar({
    required this.controller,
    required this.onChanged,
    required this.onClear,
  });

  final TextEditingController controller;
  final VoidCallback onChanged;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final secondary = botSecondaryText(context);
    return TextField(
      key: const ValueKey('bot_project_search'),
      controller: controller,
      decoration: InputDecoration(
        hintText: l.botSearchProjects,
        hintStyle: TextStyle(color: secondary),
        prefixIcon: const Icon(Icons.search, size: 20),
        prefixIconColor: secondary,
        suffixIcon: controller.text.isEmpty
            ? null
            : IconButton(
                key: const ValueKey('bot_project_search_clear'),
                tooltip: l.promptHistoryClearSearch,
                icon: const Icon(Icons.cancel_rounded, size: 18),
                color: secondary,
                onPressed: onClear,
              ),
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(vertical: 12),
      ),
      onChanged: (_) => onChanged(),
    );
  }
}

class _BotProjectGuide extends StatelessWidget {
  const _BotProjectGuide({required this.noMatches, required this.onManage});

  final bool noMatches;
  final VoidCallback? onManage;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 20),
      child: Column(
        children: [
          if (noMatches) ...[
            Text(l.botNoProjectMatches, textAlign: TextAlign.center),
            const SizedBox(height: 12),
          ],
          Text(
            l.botProjectHint,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodySmall
                ?.copyWith(color: botSecondaryText(context)),
          ),
          const SizedBox(height: 6),
          OutlinedButton.icon(
            key: const ValueKey('bot_project_guide_manage'),
            onPressed: onManage,
            icon: const Icon(Icons.create_new_folder_outlined, size: 18),
            label: Text(l.manageProjects),
          ),
        ],
      ),
    );
  }
}

/// A multi-project and its only folder can have the same name and root.
class BotProjectLabel extends StatelessWidget {
  const BotProjectLabel(this.project, {super.key});

  final BotProject project;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return Wrap(
      spacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(project.name, style: theme.textTheme.titleSmall),
        Text(
          project.folder ? l.botProjectFolder : l.botProjectMulti,
          style: theme.textTheme.labelSmall?.copyWith(
            color: botSecondaryText(context),
          ),
        ),
      ],
    );
  }
}

class _BotProjectPickerOption extends StatelessWidget {
  const _BotProjectPickerOption({
    super.key,
    required this.project,
    required this.first,
    required this.last,
    required this.selected,
    required this.onChanged,
  });

  final BotProject project;
  final bool first;
  final bool last;
  final bool selected;
  final ValueChanged<bool?>? onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final secondary = botSecondaryText(context);
    const radius = Radius.circular(14);
    return Material(
      color: colors.surfaceContainerHigh,
      borderRadius: BorderRadius.vertical(
        top: first ? radius : Radius.zero,
        bottom: last ? radius : Radius.zero,
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          ListTileTheme.merge(
            horizontalTitleGap: 4,
            child: CheckboxListTile(
              key: ValueKey('bot_project_${project.id}'),
              contentPadding: const EdgeInsetsDirectional.only(
                start: 14,
                end: 6,
              ),
              title: Padding(
                padding: const EdgeInsets.only(left: 12),
                child: BotProjectLabel(project),
              ),
              secondary: Icon(
                project.folder
                    ? Icons.folder_outlined
                    : Icons.folder_copy_outlined,
                color: selected ? colors.primary : secondary,
                size: 20,
              ),
              subtitle: project.roots.isEmpty
                  ? null
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (final root in project.roots) BotProjectRoot(root),
                      ],
                    ),
              value: selected,
              onChanged: onChanged,
            ),
          ),
          if (!last) const Divider(height: 1, thickness: .5, indent: 50),
        ],
      ),
    );
  }
}
