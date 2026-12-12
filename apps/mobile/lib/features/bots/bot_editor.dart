import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../services/bridge_service.dart';
import '../projects/widgets/project_manager_sheet.dart';
import '../settings/state/settings_cubit.dart';
import 'bot_avatar.dart';
import 'bot_client.dart';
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
  late final _model = TextEditingController(text: widget.bot?.model);
  String _query = '';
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
    for (final controller in [_name, _model]) {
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
            'model': _model.text.trim(),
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

  Future<String?> _picker(Widget child) {
    if (wideBotLayout(context)) {
      return showDialog<String>(
        context: context,
        builder: (_) => Dialog(
          clipBehavior: Clip.antiAlias,
          constraints: const BoxConstraints(maxWidth: 420, maxHeight: 580),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: child,
          ),
        ),
      );
    }
    return showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      builder: (_) => child,
    );
  }

  Future<void> _pick() async {
    final l = AppLocalizations.of(context);
    final cubit = context.read<BotCubit>();
    final kind = await _picker(
      SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            for (final (key, icon, name) in [
              ('host', Icons.pets_rounded, l.botHostPet),
              ('pet', Icons.grid_view_rounded, l.botPetFile),
              ('image', Icons.image_outlined, l.botPhoto),
              ('default', Icons.smart_toy_outlined, l.botDefault),
            ])
              ListTile(
                key: ValueKey('bot_icon_$key'),
                leading: Icon(icon),
                title: Text(name),
                subtitle: key == 'pet' ? Text(l.botPetHint) : null,
                onTap: () => Navigator.pop(context, key),
              ),
          ],
        ),
      ),
    );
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
        final petId = await _picker(
          SafeArea(
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final pet in pets)
                  ListTile(
                    leading: SizedBox.square(
                      dimension: 56,
                      child: pet['thumbnail'] == null
                          ? const Icon(Icons.pets)
                          : Image.memory(
                              base64Decode(pet['thumbnail'] as String),
                              fit: BoxFit.contain,
                            ),
                    ),
                    title: Text(pet['name'] as String),
                    subtitle: Text(pet['id'] as String),
                    onTap: () => Navigator.pop(context, pet['id'] as String),
                  ),
              ],
            ),
          ),
        );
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
    final selected = projects
        .map((p) => p.id)
        .where(_selected.contains)
        .toSet();
    final removed =
        bot != null && bot.projectIds.any((id) => !selected.contains(id));
    final enabled = !_saving && !_loadingIcon && _canEdit(cubit);
    final error = !state.visible || _bridgeId != cubit.bridgeId
        ? 'disconnected'
        : !state.loaded
        ? state.error
        : !_canEdit(cubit)
        ? state.error ?? 'version_conflict'
        : _error;
    final wide = wideBotLayout(context);
    final avatar = Center(
      child: InkWell(
        key: const ValueKey('bot_icon'),
        borderRadius: BorderRadius.circular(16),
        onTap: enabled ? _pick : null,
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Column(
            children: [
              if (_loadingIcon)
                const SizedBox.square(
                  dimension: 60,
                  child: Center(child: CircularProgressIndicator.adaptive()),
                )
              else
                BotAvatar(
                  bot: _icon == null ? bot : null,
                  preview: _preview,
                  size: wide ? 58 : 76,
                ),
              const SizedBox(height: 8),
              Text(
                l.botIcon,
                style: TextStyle(color: Theme.of(context).colorScheme.primary),
              ),
            ],
          ),
        ),
      ),
    );
    final name = TextField(
      key: const ValueKey('bot_name'),
      controller: _name,
      maxLength: 60,
      textInputAction: TextInputAction.next,
      decoration: InputDecoration(
        labelText: l.botName,
        counterText: '',
        border: const OutlineInputBorder(),
      ),
    );
    return Scaffold(
      appBar: AppBar(
        leading: const CloseButton(),
        title: Text(bot == null ? l.botCreate : l.botEdit),
        actions: [
          TextButton(
            key: const ValueKey('bot_save'),
            onPressed: enabled ? _save : null,
            child: _saving
                ? const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(l.save),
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
                      if (wide)
                        Row(
                          children: [
                            avatar,
                            const SizedBox(width: 20),
                            Expanded(child: name),
                          ],
                        )
                      else ...[
                        avatar,
                        const SizedBox(height: 16),
                        name,
                      ],
                      BotSection(l.botProvider),
                      if (bot == null)
                        SegmentedButton<String>(
                          segments: const [
                            ButtonSegment(value: 'codex', label: Text('Codex')),
                            ButtonSegment(
                              value: 'antigravity',
                              label: Text('Antigravity'),
                            ),
                          ],
                          selected: {_provider},
                          onSelectionChanged: (set) => setState(() {
                            _provider = set.first;
                            _model.clear();
                          }),
                        )
                      else
                        Text(bot.providerName),
                      const SizedBox(height: 22),
                      TextField(
                        key: const ValueKey('bot_model'),
                        controller: _model,
                        maxLength: 160,
                        autocorrect: false,
                        decoration: InputDecoration(
                          labelText: l.model,
                          hintText: l.botDefault,
                          counterText: '',
                          border: const OutlineInputBorder(),
                        ),
                      ),
                      if (bot != null && bot.notes.isNotEmpty)
                        ExpansionTile(
                          initiallyExpanded: widget.showMemory,
                          tilePadding: EdgeInsets.zero,
                          leading: const Icon(Icons.auto_stories_outlined),
                          title: Text(
                            '${l.botMemory} · ${bot.notes.length - _forget.length}',
                          ),
                          children: [
                            for (final note in bot.notes)
                              ListTile(
                                key: ValueKey('bot_note_${note.id}'),
                                contentPadding: EdgeInsets.zero,
                                title: Text(
                                  note.id == 'role'
                                      ? l.botRole
                                      : projects
                                                .where(
                                                  (p) => p.id == note.projectId,
                                                )
                                                .firstOrNull
                                                ?.name ??
                                            l.botMemory,
                                ),
                                subtitle: Text(
                                  note.text,
                                  style: TextStyle(
                                    decoration: _forget.contains(note.id)
                                        ? TextDecoration.lineThrough
                                        : null,
                                  ),
                                ),
                                trailing: IconButton(
                                  tooltip: _forget.contains(note.id)
                                      ? MaterialLocalizations.of(context)
                                            .cancelButtonLabel
                                      : l.delete,
                                  icon: Icon(
                                    _forget.contains(note.id)
                                        ? Icons.undo
                                        : Icons.delete_outline,
                                  ),
                                  onPressed: !enabled
                                      ? null
                                      : () => setState(() {
                                          if (!_forget.add(note.id)) {
                                            _forget.remove(note.id);
                                          }
                                        }),
                                ),
                              ),
                          ],
                        ),
                      BotSection(
                        l.botProjects,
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
                      if (projects.length > 6 || _query.isNotEmpty)
                        TextField(
                          key: const ValueKey('bot_project_search'),
                          decoration: InputDecoration(
                            hintText: l.search,
                            prefixIcon: const Icon(Icons.search),
                            isDense: true,
                          ),
                          onChanged: (q) =>
                              setState(() => _query = q.trim().toLowerCase()),
                        ),
                      if (projects.isEmpty) Text(l.botProjectHint),
                      for (final project in projects)
                        if (_query.isEmpty ||
                            [
                              project.name,
                              ...project.roots,
                            ].any((v) => v.toLowerCase().contains(_query)))
                          CheckboxListTile(
                            key: ValueKey('bot_project_${project.id}'),
                            contentPadding: EdgeInsets.zero,
                            title: Text(project.name),
                            secondary: Icon(
                              project.folder
                                  ? Icons.folder_outlined
                                  : Icons.folder_copy_outlined,
                              size: 20,
                            ),
                            subtitle: Text(
                              project.roots.join('\n'),
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                            ),
                            value: _selected.contains(project.id),
                            onChanged: (checked) => setState(() {
                              if (checked == true) {
                                _selected.add(project.id);
                              } else {
                                _selected.remove(project.id);
                              }
                            }),
                          ),
                      if (selected.isEmpty)
                        Text(
                          l.botNoProjects,
                          style: Theme.of(context).textTheme.bodySmall,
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
