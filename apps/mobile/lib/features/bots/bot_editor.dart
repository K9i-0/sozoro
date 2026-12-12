import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../services/bridge_service.dart';
import '../../theme/provider_style.dart';
import '../projects/widgets/project_manager_sheet.dart';
import '../settings/state/settings_cubit.dart';
import 'bot_avatar.dart';
import 'bot_client.dart';
import 'bot_icon_picker.dart';
import 'bot_model_picker.dart';
import 'bot_models.dart';
import 'bot_ui.dart';
import 'state/bot_cubit.dart';

Future<void> editBot(
  BuildContext context, {
  BotProfile? existing,
  String? provider,
  bool showMemory = false,
}) async {
  final cubit = context.read<BotCubit>();
  final bridgeId = cubit.bridgeId;
  await cubit.refresh();
  if (!context.mounted || bridgeId != cubit.bridgeId) return;
  if (existing != null) {
    await cubit.load(existing.id);
    if (!context.mounted) return;
    final detail = cubit.state.threads[existing.id];
    if (detail == null) {
      botFeedback(context, BotException(cubit.state.error ?? 'bot_not_found'));
      return;
    }
    existing = detail.bot;
  }
  if (!context.mounted) return;
  final id = await showBotEditor<String>(
    context,
    BotEditor(bot: existing, provider: provider, showMemory: showMemory),
  );
  if (id == null) return;
  await cubit.refresh();
  if (existing == null && context.mounted) openBots(context, id: id);
}

class BotEditor extends StatefulWidget {
  const BotEditor({
    super.key,
    this.bot,
    this.provider,
    this.showMemory = false,
  });
  final bool showMemory;
  final BotProfile? bot;
  final String? provider;
  @override
  State<BotEditor> createState() => _BotEditorState();
}

class _BotEditorState extends State<BotEditor> {
  late final _name = TextEditingController(text: widget.bot?.name);
  late String _model = widget.bot?.model ?? '';
  late String _effort = widget.bot?.effort ?? '';
  final _search = TextEditingController();
  final _forget = <String>{};

  late String _provider = widget.bot?.provider ?? widget.provider ?? 'codex';
  late final _selected = <String>{...?widget.bot?.projectIds};
  late final String? _bridgeId;
  bool _saving = false;
  @override
  void initState() {
    super.initState();
    _bridgeId = context.read<BotCubit>().bridgeId;
  }

  bool _canEdit(BotCubit cubit) {
    final state = cubit.state;
    return state.visible &&
        state.loaded &&
        state.error == null &&
        _bridgeId == cubit.bridgeId &&
        (widget.bot == null ||
            state.bot(widget.bot!.id)?.version == widget.bot!.version);
  }

  bool _loadingIcon = false;
  BotJson? _icon;
  BotArtwork? _preview;
  String? _error;

  @override
  void dispose() {
    for (final controller in [_name, _search]) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving || _loadingIcon) return;
    if (_name.text.trim().isEmpty) {
      setState(() => _error = 'invalid_arguments');
      return;
    }
    final cubit = context.read<BotCubit>();
    if (!_canEdit(cubit)) return;
    final bot = widget.bot;
    if (!cubit.state.canSetEffort &&
        _effort.isNotEmpty &&
        _effort != bot?.effort) {
      setState(() => _error = 'unsupported');
      return;
    }
    final projects = cubit.state.projects
        .where((p) => _selected.contains(p.id))
        .map((p) => p.id)
        .toList();
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final result = await cubit.send(
        bot == null ? 'create' : 'update',
        id: bot?.id,
        args: {
          'version': ?bot?.version,
          'icon': ?_icon,
          if (_forget.any((id) => id != 'role' && id != 'memory'))
            'forget': _forget.difference({'role', 'memory'}).toList(),
          'config': {
            'name': _name.text.trim(),
            'model': _model,
            if (cubit.state.canSetEffort) 'effort': _effort,
            'role': _forget.contains('role') ? '' : bot?.role ?? '',
            'memory': _forget.contains('memory') ? '' : bot?.memory ?? '',
            'provider': _provider,
            'projectIds': projects,
          },
        },
      );
      if (mounted) Navigator.pop(context, result['bot']['id'] as String);
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = botErrorCode(e);
          _saving = false;
        });
      }
    }
  }

  Future<void> _pick() async {
    final l = AppLocalizations.of(context);
    final cubit = context.read<BotCubit>();
    final kind = await pickBotIconSource(context);
    if (!mounted || kind == null || !_canEdit(cubit)) return;
    if (kind == 'default') {
      setState(() {
        _icon = {'kind': kind};
        _preview = null;
        _error = null;
      });
      return;
    }
    setState(() {
      _loadingIcon = true;
      _error = null;
    });
    try {
      final BotJson input;
      if (kind == 'host') {
        final pets = botRows((await cubit.send('pets'))['pets']);
        if (!mounted) return;
        if (pets.isEmpty) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(l.botNoPet)));
          return;
        }
        setState(() => _loadingIcon = false);
        final petId = await pickBotPet(context, pets);
        if (!mounted || petId == null) return;
        setState(() => _loadingIcon = true);
        input = {'kind': 'host', 'petId': petId};
      } else {
        final file = await openFile(
          acceptedTypeGroups: const [
            XTypeGroup(
              label: 'PNG, WebP, JPEG',
              extensions: ['png', 'webp', 'jpg', 'jpeg'],
              uniformTypeIdentifiers: [
                'public.png',
                'public.jpeg',
                'org.webmproject.webp',
              ],
              mimeTypes: ['image/png', 'image/webp', 'image/jpeg'],
            ),
          ],
        );
        if (file == null) return;
        if (await file.length() > 6 * 1024 * 1024) {
          throw const BotException('invalid_icon');
        }
        input = {'kind': kind, 'data': base64Encode(await file.readAsBytes())};
      }
      if (!mounted || !_canEdit(cubit)) return;
      final result = await cubit.send('preview', args: {'icon': input});
      if (!mounted) return;
      final artwork = BotArtwork(
        base64Decode(result['data'] as String),
        animated: result['kind'] == 'pet',
      );
      setState(() {
        _preview = artwork;
        // Save the selected bytes even if the host pet changes after preview.
        _icon = kind == 'host'
            ? {'kind': 'pet', 'data': result['data']}
            : input;
      });
    } catch (e) {
      if (mounted) {
        setState(() => _error = e is BotException ? e.code : 'invalid_icon');
      }
    } finally {
      if (mounted) setState(() => _loadingIcon = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final cubit = context.watch<BotCubit>();
    final state = cubit.state;
    final bot = widget.bot;
    final projects = state.projects;
    final provider = providerFromRaw(_provider);
    final query = _search.text.trim().toLowerCase();
    final matches = query.isEmpty
        ? projects
        : projects
              .where(
                (project) =>
                    project.name.toLowerCase().contains(query) ||
                    project.roots.any(
                      (root) => root.toLowerCase().contains(query),
                    ),
              )
              .toList();
    final selected = projects
        .map((p) => p.id)
        .where(_selected.contains)
        .toSet();
    final removed =
        bot != null && bot.projectIds.any((id) => !selected.contains(id));
    final enabled = !_saving && !_loadingIcon && _canEdit(cubit);
    final live = bot == null ? null : state.bot(bot.id);
    final deferred =
        bot != null &&
        live != null &&
        (live.busy || live.calling) &&
        (_model != bot.model || _effort != bot.effort);
    final error = !state.visible || _bridgeId != cubit.bridgeId
        ? 'disconnected'
        : !state.loaded
        ? state.error
        : !_canEdit(cubit)
        ? state.error ?? 'version_conflict'
        : _error;
    final labelStyle = TextStyle(color: botSecondaryText(context));
    final avatar = Tooltip(
      message: l.botIcon,
      child: InkWell(
        key: const ValueKey('bot_icon'),
        customBorder: const CircleBorder(),
        onTap: enabled ? _pick : null,
        child: BotActionAvatar(
          size: 66,
          badge: Icons.edit_rounded,
          child: _loadingIcon
              ? const Center(child: CircularProgressIndicator.adaptive())
              : (bot != null && _icon == null) || _preview != null
              ? BotAvatar(
                  bot: _icon == null ? bot : null,
                  preview: _preview,
                  showStatus: false,
                  size: 66,
                )
              : null,
        ),
      ),
    );
    final name = TextField(
      key: const ValueKey('bot_name'),
      controller: _name,
      maxLength: 60,
      textInputAction: TextInputAction.done,
      decoration: InputDecoration(
        labelText: l.botName,
        labelStyle: labelStyle,
        counterText: '',
        border: const OutlineInputBorder(),
      ),
    );
    return Scaffold(
      appBar: AppBar(
        leading: const CloseButton(),
        title: Text(bot == null ? l.botCreate : l.botEdit),
        actions: [
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: _name,
            builder: (context, name, _) => TextButton(
              key: const ValueKey('bot_save'),
              onPressed: enabled && name.text.trim().isNotEmpty ? _save : null,
              child: _saving
                  ? const SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(l.save),
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 620),
            child: Column(
              children: [
                if (removed)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      vertical: 8,
                      horizontal: 20,
                    ),
                    child: Text(
                      l.botForgetProject,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
                if (error != null)
                  Padding(
                    padding: const EdgeInsets.all(12),
                    child: BotErrorBanner(
                      error,
                      retry: state.error == null ? null : cubit.refresh,
                    ),
                  ),
                Expanded(
                  child: ListView(
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
                    children: [
                      Row(
                        children: [
                          avatar,
                          const SizedBox(width: 16),
                          Expanded(child: name),
                        ],
                      ),
                      BotSection(l.botProvider),
                      if (bot == null)
                        BotProviderSelector(
                          value: _provider,
                          onChanged: (provider) => setState(() {
                            _provider = provider;
                            _model = '';
                            _effort = '';
                            _error = null;
                          }),
                        )
                      else
                        Row(
                          children: [
                            ProviderIcon(
                              provider,
                              color: providerStyleFor(
                                context,
                                provider,
                              ).foreground,
                              size: 16,
                            ),
                            const SizedBox(width: 6),
                            Text(bot.providerName),
                          ],
                        ),
                      const SizedBox(height: 12),
                      BotModelPicker(
                        key: ValueKey(provider),
                        provider: provider,
                        model: _model,
                        effort: _effort,
                        canSetEffort: state.canSetEffort,
                        onChanged: enabled
                            ? (model, effort) => setState(() {
                                _model = model;
                                _effort = effort;
                                _error = null;
                              })
                            : null,
                      ),
                      if (deferred)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(
                            l.botModelDeferred,
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ),
                      if (bot != null && bot.notes.isNotEmpty)
                        _BotMemory(
                          notes: bot.notes,
                          projects: projects,
                          initiallyExpanded: widget.showMemory,
                          removed: _forget,
                          onToggle: !enabled
                              ? null
                              : (id) => setState(() {
                                  if (!_forget.add(id)) _forget.remove(id);
                                }),
                        ),
                      BotSection(
                        selected.isEmpty
                            ? l.botProjects
                            : '${l.botProjects} · ${selected.length}',
                        trailing: TextButton.icon(
                          key: const ValueKey('bot_manage_projects'),
                          icon: const Icon(
                            Icons.create_new_folder_outlined,
                            size: 18,
                          ),
                          label: Text(l.manageProjects),
                          onPressed: !enabled
                              ? null
                              : () async {
                                  await showProjectManagerSheet(
                                    context: context,
                                    bridge: context.read<BridgeService>(),
                                    showHiddenDirectories: context
                                        .read<SettingsCubit>()
                                        .state
                                        .showHiddenDirectories,
                                  );
                                  if (mounted && _bridgeId == cubit.bridgeId) {
                                    await cubit.refresh();
                                  }
                                },
                        ),
                      ),
                      if (projects.length > 6 || _search.text.isNotEmpty) ...[
                        TextField(
                          key: const ValueKey('bot_project_search'),
                          controller: _search,
                          decoration: InputDecoration(
                            hintText: l.botSearchProjects,
                            hintStyle: labelStyle,
                            prefixIcon: const Icon(Icons.search, size: 20),
                            prefixIconColor: botSecondaryText(context),
                            suffixIcon: _search.text.isEmpty
                                ? null
                                : IconButton(
                                    key: const ValueKey(
                                      'bot_project_search_clear',
                                    ),
                                    tooltip: l.promptHistoryClearSearch,
                                    icon: const Icon(
                                      Icons.cancel_rounded,
                                      size: 18,
                                    ),
                                    color: botSecondaryText(context),
                                    onPressed: () => setState(_search.clear),
                                  ),
                            isDense: true,
                            contentPadding: const EdgeInsets.symmetric(
                              vertical: 12,
                            ),
                          ),
                          onChanged: (_) => setState(() {}),
                        ),
                        const SizedBox(height: 8),
                      ],
                      if (matches.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          child: Text(
                            projects.isEmpty
                                ? l.botProjectHint
                                : l.botNoProjectMatches,
                            textAlign: TextAlign.center,
                            style: TextStyle(color: botSecondaryText(context)),
                          ),
                        ),
                      for (final (index, project) in matches.indexed)
                        _ProjectOption(
                          key: ValueKey(project.id),
                          project: project,
                          first: index == 0,
                          last: index == matches.length - 1,
                          selected: _selected.contains(project.id),
                          onChanged: !enabled
                              ? null
                              : (checked) => setState(() {
                                  if (checked == true) {
                                    _selected.add(project.id);
                                  } else {
                                    _selected.remove(project.id);
                                  }
                                }),
                        ),
                      const SizedBox(height: 10),
                      if (selected.isEmpty)
                        Text(
                          l.botNoProjects,
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(color: botSecondaryText(context)),
                        ),
                      if (bot != null &&
                          !setEquals(selected, bot.projectIds.toSet()))
                        Text(
                          l.botScopeChange,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.tertiary,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _BotMemory extends StatelessWidget {
  const _BotMemory({
    required this.notes,
    required this.projects,
    required this.initiallyExpanded,
    required this.removed,
    required this.onToggle,
  });

  final List<BotNote> notes;
  final List<BotProject> projects;
  final bool initiallyExpanded;
  final Set<String> removed;
  final ValueChanged<String>? onToggle;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final secondary = botSecondaryText(context);
    final names = {for (final project in projects) project.id: project.name};
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Material(
        borderRadius: BorderRadius.circular(14),
        color: theme.colorScheme.surfaceContainerHigh,
        clipBehavior: Clip.antiAlias,
        child: ExpansionTile(
          key: const PageStorageKey('bot_memory'),
          initiallyExpanded: initiallyExpanded,
          shape: const Border(),
          collapsedShape: const Border(),
          tilePadding: const EdgeInsets.symmetric(horizontal: 14),
          leading: const Icon(Icons.auto_stories_outlined, size: 20),
          title: Text(
            '${l.botMemory} · ${notes.length - removed.length}',
            style: theme.textTheme.titleSmall,
          ),
          children: [
            for (final note in notes) ...[
              const Divider(height: 1, thickness: .5, indent: 14),
              ListTile(
                key: ValueKey('bot_note_${note.id}'),
                contentPadding: const EdgeInsetsDirectional.only(
                  start: 14,
                  end: 4,
                ),
                title: Text(
                  note.id == 'role'
                      ? l.botRole
                      : names[note.projectId] ?? l.botMemory,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: secondary,
                  ),
                ),
                subtitle: Text(
                  note.text,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: removed.contains(note.id)
                        ? secondary
                        : theme.colorScheme.onSurface,
                    decoration: removed.contains(note.id)
                        ? TextDecoration.lineThrough
                        : null,
                  ),
                ),
                trailing: IconButton(
                  tooltip: removed.contains(note.id)
                      ? MaterialLocalizations.of(context).cancelButtonLabel
                      : l.delete,
                  color: removed.contains(note.id)
                      ? theme.colorScheme.primary
                      : secondary,
                  icon: Icon(
                    removed.contains(note.id)
                        ? Icons.undo
                        : Icons.delete_outline,
                    size: 20,
                  ),
                  onPressed: onToggle == null ? null : () => onToggle!(note.id),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ProjectOption extends StatelessWidget {
  const _ProjectOption({
    super.key,
    required this.project,
    required this.first,
    required this.last,
    required this.selected,
    required this.onChanged,
  });

  final BotProject project;
  final bool first, last, selected;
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
                child: Text(project.name, style: theme.textTheme.titleSmall),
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
                        for (final root in project.roots) _ProjectRoot(root),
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

/// Start at the folder name. The fade hints that the path can scroll back.
class _ProjectRoot extends StatelessWidget {
  const _ProjectRoot(this.root);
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
        root,
        style: Theme.of(context).textTheme.bodySmall
            ?.copyWith(color: botSecondaryText(context)),
      ),
    ),
  );
}
