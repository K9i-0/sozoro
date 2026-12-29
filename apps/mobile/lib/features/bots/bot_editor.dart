import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../services/bridge_service.dart';
import '../../theme/provider_style.dart';
import 'bot_advanced_settings.dart';
import 'bot_avatar.dart';
import 'bot_client.dart';
import 'bot_icon_picker.dart';
import 'bot_model_picker.dart';
import 'bot_models.dart';
import 'bot_project_picker.dart';
import 'bot_ui.dart';
import 'state/bot_cubit.dart';
import 'worker_policy_section.dart';

Future<void> editBot(
  BuildContext context, {
  BotProfile? existing,
  String? provider,
  bool showMemory = false,
  bool showPersona = false,
  bool selectProjects = false,
}) async {
  final cubit = context.read<BotCubit>();
  final bridgeId = cubit.bridgeId;
  await cubit.refresh();
  if (!context.mounted || bridgeId != cubit.bridgeId || !cubit.state.ready) {
    return;
  }
  Set<String>? initialProjects;
  if (existing != null) {
    await cubit.load(existing.id);
    if (!context.mounted || bridgeId != cubit.bridgeId || !cubit.state.ready) {
      return;
    }
    final detail = cubit.state.threads[existing.id];
    if (detail == null) {
      botFeedback(context, BotException(cubit.state.error ?? 'bot_not_found'));
      return;
    }
    existing = detail.bot;
    if (selectProjects) {
      final current = existing.projectIds.toSet();
      initialProjects = await showBotProjectPicker(
        context: context,
        selectedIds: current,
      );
      if (!context.mounted ||
          bridgeId != cubit.bridgeId ||
          !cubit.state.ready ||
          initialProjects == null ||
          setEquals(current, initialProjects)) {
        return;
      }
    }
  }
  if (!context.mounted) return;
  final id = await showBotEditor<String>(
    context,
    BotEditor(
      bot: existing,
      provider: provider,
      showMemory: showMemory,
      showPersona: showPersona,
      initialProjects: initialProjects,
    ),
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
    this.showPersona = false,
    this.initialProjects,
  });
  final bool showMemory;
  final bool showPersona;
  final Set<String>? initialProjects;
  final BotProfile? bot;
  final String? provider;
  @override
  State<BotEditor> createState() => _BotEditorState();
}

class _BotEditorState extends State<BotEditor> {
  late final _name = TextEditingController(text: widget.bot?.name);
  late final _persona = TextEditingController(text: widget.bot?.persona ?? '');
  late final _personaFocus = FocusNode();
  final _personaKey = GlobalKey();
  final _projectsKey = GlobalKey();
  late String _model = widget.bot?.model ?? '';
  late String _effort = widget.bot?.effort ?? '';
  late String _permissionMode = widget.bot?.permissionMode ?? '';
  late BotWorkerSettings _workerSettings =
      widget.bot?.workerSettings ?? BotWorkerSettings.empty;
  final _forget = <String>{};

  late String _provider = widget.bot?.provider ?? widget.provider ?? 'codex';
  late final _selected = <String>{
    ...?widget.initialProjects ?? widget.bot?.projectIds,
  };
  late final String? _bridgeId;
  late final int? _workerDefaultsVersion;
  late bool _autoCloseWorkers;
  late final bool _initialAutoCloseWorkers;
  late bool _assistant;
  bool _saving = false;
  @override
  void initState() {
    super.initState();
    _bridgeId = context.read<BotCubit>().bridgeId;
    final defaults = context.read<BotCubit>().state.workerDefaults;
    _workerDefaultsVersion = defaults?.version;
    _autoCloseWorkers = _initialAutoCloseWorkers =
        widget.bot?.autoCloseWorkers ?? defaults?.autoCloseWorkers ?? true;
    _assistant =
        widget.bot?.sozoroAssistant ?? context.read<BotCubit>().firstBot;
    if (widget.showPersona || widget.initialProjects != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final ctx =
            (widget.showPersona ? _personaKey : _projectsKey).currentContext;
        if (ctx != null) {
          Scrollable.ensureVisible(
            ctx,
            duration: const Duration(milliseconds: 220),
            alignment: 0.2,
          );
        }
        if (widget.showPersona &&
            context.read<BotCubit>().state.canSetPersona) {
          _personaFocus.requestFocus();
        }
      });
    }
  }

  bool _canEdit(BotCubit cubit) {
    final state = cubit.state;
    return state.ready &&
        state.loaded &&
        state.error == null &&
        _bridgeId == cubit.bridgeId &&
        _workerDefaultsVersion == state.workerDefaults?.version &&
        (widget.bot == null ||
            state.bot(widget.bot!.id)?.version == widget.bot!.version);
  }

  bool _loadingIcon = false;
  BotJson? _icon;
  BotArtwork? _preview;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _persona.dispose();
    _personaFocus.dispose();
    super.dispose();
  }

  Future<void> _selectProjects() async {
    final cubit = context.read<BotCubit>();
    if (!_canEdit(cubit)) return;
    final result = await showBotProjectPicker(
      context: context,
      selectedIds: _selected,
    );
    if (!mounted || result == null || !_canEdit(cubit)) return;
    setState(() {
      _selected
        ..clear()
        ..addAll(result);
      _error = null;
    });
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
          'workerDefaultsVersion': ?_workerDefaultsVersion,
          'icon': ?_icon,
          if (_forget.any((id) => id != 'role' && id != 'memory'))
            'forget': _forget.difference({'role', 'memory'}).toList(),
          'config': {
            'name': _name.text.trim(),
            'model': _model,
            if (cubit.state.canSetEffort) 'effort': _effort,
            if (cubit.state.canConfigurePermissions) ...{
              'permissionMode': _permissionMode,
              'workerSettings': _workerSettings.toJson(
                cubit.state.workerProviders,
              ),
            },
            if (cubit.state.canSetPersona) 'persona': _persona.text.trim(),
            'role': _forget.contains('role') ? '' : bot?.role ?? '',
            'memory': _forget.contains('memory') ? '' : bot?.memory ?? '',
            'provider': _provider,
            'projectIds': projects,
            // Left out, the bot keeps following the shared setting.
            if (cubit.state.canAutoCloseWorkers &&
                _autoCloseWorkers != _initialAutoCloseWorkers)
              'autoCloseWorkers': _autoCloseWorkers,
            'sozoroAssistant': _assistant,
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
        final petId = await pickBotPet(context, pets, (id, scope) async {
          final result = await cubit.send(
            'pets',
            args: {
              'thumbnail': {'petId': id, 'scope': scope},
            },
          );
          return result['thumbnail'] as String?;
        });
        if (!mounted || petId == null) return;
        setState(() => _loadingIcon = true);
        final scope = pets.firstWhere((pet) => pet['id'] == petId)['scope'];
        input = {'kind': 'host', 'petId': petId, 'scope': ?scope};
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
    final selectedProjects = projects
        .where((p) => _selected.contains(p.id))
        .toList();
    final selected = selectedProjects.map((p) => p.id).toSet();
    final removed =
        bot != null && bot.projectIds.any((id) => !selected.contains(id));
    final enabled = !_saving && !_loadingIcon && _canEdit(cubit);
    final live = bot == null ? null : state.bot(bot.id);
    final deferred =
        bot != null &&
        live != null &&
        (live.busy || live.calling) &&
        (_model != bot.model ||
            _effort != bot.effort ||
            _permissionMode != bot.permissionMode);
    final error = state.restoring
        ? state.error
        : !state.visible || _bridgeId != cubit.bridgeId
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
                if (state.restoring && state.error == null)
                  const BotReconnectNotice(),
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
                  child: SingleChildScrollView(
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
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
                            providers: state.botProviders,
                            onChanged: (provider) => setState(() {
                              _provider = provider;
                              _model = '';
                              _effort = '';
                              _permissionMode = '';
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
                        if (state.canSetPersona) ...[
                          BotSection(l.botPersona),
                          KeyedSubtree(
                            key: _personaKey,
                            child: TextField(
                              key: const ValueKey('bot_persona'),
                              controller: _persona,
                              focusNode: _personaFocus,
                              enabled: enabled,
                              minLines: 3,
                              maxLines: 8,
                              maxLength: 12000,
                              keyboardType: TextInputType.multiline,
                              textCapitalization: TextCapitalization.sentences,
                              decoration: InputDecoration(
                                hintText: l.botPersonaHint,
                                hintMaxLines: 4,
                                alignLabelWithHint: true,
                                border: const OutlineInputBorder(),
                              ),
                            ),
                          ),
                        ],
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
                          selectedProjects.isEmpty
                              ? l.botProjects
                              : '${l.botProjects} · ${selectedProjects.length}',
                          key: _projectsKey,
                          trailing: TextButton.icon(
                            key: const ValueKey('bot_select_projects'),
                            icon: const Icon(Icons.checklist_rounded, size: 18),
                            label: Text(l.selectDirectory),
                            onPressed: enabled ? _selectProjects : null,
                          ),
                        ),
                        if (selectedProjects.isEmpty)
                          _EmptyProjectsCard(
                            onTap: enabled ? _selectProjects : null,
                          )
                        else
                          _SelectedProjectsCard(
                            projects: selectedProjects,
                            onRemove: enabled
                                ? (id) => setState(() {
                                    _selected.remove(id);
                                    _error = null;
                                  })
                                : null,
                          ),
                        SwitchListTile.adaptive(
                          key: const ValueKey('bot_sozoro_assistant'),
                          contentPadding: EdgeInsets.zero,
                          title: Text(l.botAssistant),
                          subtitle: Text(l.botAssistantHint),
                          value: _assistant,
                          onChanged: enabled
                              ? (value) => setState(() => _assistant = value)
                              : null,
                        ),
                        if (state.canAutoCloseWorkers)
                          SwitchListTile.adaptive(
                            key: const ValueKey('bot_auto_close_workers'),
                            contentPadding: EdgeInsets.zero,
                            title: Text(l.botAutoCloseWorkers),
                            subtitle: Text(l.botAutoCloseWorkersHint),
                            value: _autoCloseWorkers,
                            onChanged: enabled
                                ? (value) =>
                                      setState(() => _autoCloseWorkers = value)
                                : null,
                          ),
                        if (state.canConfigurePermissions)
                          BotAdvancedSettings(
                            botProvider: provider,
                            botPermissionMode: _permissionMode,
                            workerSettings: _workerSettings,
                            workerDefaults: state.workerDefaults?.settings,
                            savedWorkerSettings: bot?.workerSettings,
                            canSetEffort: state.canSetEffort,
                            workerProviders: state.workerProviders,
                            enabled: enabled,
                            onBotPermissionChanged: (mode) => setState(() {
                              _permissionMode = mode;
                              _error = null;
                            }),
                            onWorkerSettingsChanged: (next) => setState(() {
                              _workerSettings = next;
                              _error = null;
                            }),
                          ),
                        if (bot != null &&
                            context
                                    .read<BridgeService?>()
                                    ?.supportsWorkerPolicy ==
                                true) ...[
                          const SizedBox(height: 12),
                          ListTile(
                            key: const ValueKey('bot_editor_worker_policy'),
                            contentPadding: EdgeInsets.zero,
                            leading: const Icon(Icons.rule_rounded),
                            title: const Text('この Bot のワーカーポリシー'),
                            subtitle: const Text('会話で保存された好み・禁止ツール・積極性を確認・編集'),
                            trailing: const Icon(Icons.chevron_right_rounded),
                            onTap: enabled
                                ? () => showBotEditor<void>(
                                    context,
                                    WorkerPolicyEditorSheet(
                                      scope: 'bot',
                                      scopeKey: bot.id,
                                      title: '${bot.name} のワーカーポリシー',
                                    ),
                                  )
                                : null,
                          ),
                        ],
                        if (bot != null &&
                            !setEquals(selected, bot.projectIds.toSet())) ...[
                          const SizedBox(height: 10),
                          Text(
                            l.botScopeChange,
                            style: TextStyle(
                              color: Theme.of(context).colorScheme.tertiary,
                            ),
                          ),
                        ],
                      ],
                    ),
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

class _EmptyProjectsCard extends StatelessWidget {
  const _EmptyProjectsCard({required this.onTap});

  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final secondary = botSecondaryText(context);
    return Material(
      color: theme.colorScheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: const ValueKey('bot_projects_empty'),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
          child: Row(
            children: [
              Icon(Icons.folder_outlined, color: secondary, size: 20),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  l.botNoProjects,
                  style: theme.textTheme.bodyMedium?.copyWith(color: secondary),
                ),
              ),
              const SizedBox(width: 8),
              Icon(Icons.chevron_right_rounded, color: secondary, size: 20),
            ],
          ),
        ),
      ),
    );
  }
}

class _SelectedProjectsCard extends StatelessWidget {
  const _SelectedProjectsCard({required this.projects, required this.onRemove});

  final List<BotProject> projects;
  final ValueChanged<String>? onRemove;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          for (final (index, project) in projects.indexed) ...[
            if (index > 0) const Divider(height: 1, thickness: .5, indent: 50),
            _SelectedProjectRow(
              project: project,
              onRemove: onRemove == null ? null : () => onRemove!(project.id),
            ),
          ],
        ],
      ),
    );
  }
}

class _SelectedProjectRow extends StatelessWidget {
  const _SelectedProjectRow({required this.project, required this.onRemove});

  final BotProject project;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final secondary = botSecondaryText(context);
    return ListTileTheme.merge(
      horizontalTitleGap: 4,
      child: ListTile(
        key: ValueKey('bot_selected_project_${project.id}'),
        contentPadding: const EdgeInsetsDirectional.only(start: 14, end: 4),
        leading: Icon(
          project.folder ? Icons.folder_outlined : Icons.folder_copy_outlined,
          color: colors.primary,
          size: 20,
        ),
        title: Padding(
          padding: const EdgeInsets.only(left: 12),
          child: BotProjectLabel(project),
        ),
        subtitle: project.roots.isEmpty
            ? null
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final root in project.roots) BotProjectRoot(root),
                ],
              ),
        trailing: IconButton(
          key: ValueKey('bot_selected_project_remove_${project.id}'),
          tooltip: l.remove,
          icon: const Icon(Icons.close_rounded, size: 18),
          color: secondary,
          onPressed: onRemove,
        ),
      ),
    );
  }
}
