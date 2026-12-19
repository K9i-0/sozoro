import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../../../services/hidden_projects_store.dart';
import '../../../theme/app_theme.dart';

/// Edit the projects hidden from the recent-session history
/// (docs/hidden-projects.md).
Future<void> showHiddenProjectsSheet({
  required BuildContext context,
  required HiddenProjectsStore store,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    useSafeArea: true,
    builder: (context) => HiddenProjectsSheet(store: store),
  );
}

class HiddenProjectsSheet extends StatefulWidget {
  final HiddenProjectsStore store;

  const HiddenProjectsSheet({super.key, required this.store});

  @override
  State<HiddenProjectsSheet> createState() => _HiddenProjectsSheetState();
}

class _HiddenProjectsSheetState extends State<HiddenProjectsSheet> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _add() {
    widget.store.addPattern(_controller.text);
    _controller.clear();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final subtle = theme.extension<AppColors>()!.subtleText;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.85,
        ),
        child: ValueListenableBuilder<HiddenProjectsSetting>(
          valueListenable: widget.store.setting,
          builder: (context, setting, _) => ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(0, 0, 0, 24),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
                child: Text(
                  l.hiddenProjects,
                  style: theme.textTheme.titleMedium,
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Text(
                  l.hiddenProjectsDescription,
                  style: TextStyle(fontSize: 12, color: subtle),
                ),
              ),
              SwitchListTile(
                key: const ValueKey('hidden_projects_temp_dirs'),
                title: Text(l.hiddenProjectsTempDirs),
                subtitle: Text(l.hiddenProjectsTempDirsSubtitle),
                value: setting.tempDirs,
                onChanged: widget.store.setTempDirs,
              ),
              const Divider(height: 1),
              if (setting.patterns.isEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
                  child: Text(
                    l.hiddenProjectsEmpty,
                    style: TextStyle(fontSize: 13, color: subtle),
                  ),
                ),
              for (final pattern in setting.patterns)
                ListTile(
                  key: ValueKey('hidden_project_$pattern'),
                  leading: const Icon(Icons.visibility_off_outlined),
                  title: Text(
                    pattern,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: IconButton(
                    key: ValueKey('hidden_project_remove_$pattern'),
                    tooltip: l.remove,
                    icon: const Icon(Icons.close),
                    onPressed: () => widget.store.removePattern(pattern),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        key: const ValueKey('hidden_project_input'),
                        controller: _controller,
                        autocorrect: false,
                        enableSuggestions: false,
                        textInputAction: TextInputAction.done,
                        onSubmitted: (_) => _add(),
                        decoration: InputDecoration(
                          isDense: true,
                          hintText: l.hiddenProjectsPatternHint,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    ListenableBuilder(
                      listenable: _controller,
                      builder: (context, _) => FilledButton(
                        key: const ValueKey('hidden_project_add'),
                        onPressed: _controller.text.trim().isEmpty
                            ? null
                            : _add,
                        child: Text(l.add),
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
                child: Text(
                  l.hiddenProjectsPatternHelp,
                  style: TextStyle(fontSize: 12, color: subtle),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
