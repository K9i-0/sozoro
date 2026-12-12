import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import 'bot_avatar.dart';
import 'bot_client.dart';
import 'bot_models.dart';
import 'bot_ui.dart';
import 'state/bot_cubit.dart';

Future<void> editBot(
  BuildContext context, {
  BotProfile? existing,
  String? provider,
}) async {
  final cubit = context.read<BotCubit>();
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
  final id = await Navigator.of(context).push<String>(
    MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => BotEditor(bot: existing, provider: provider),
    ),
  );
  if (id == null) return;
  await cubit.refresh();
  if (existing == null && context.mounted) openBots(context, id: id);
}

class BotEditor extends StatefulWidget {
  const BotEditor({super.key, this.bot, this.provider});
  final BotProfile? bot;
  final String? provider;
  @override
  State<BotEditor> createState() => _BotEditorState();
}

class _BotEditorState extends State<BotEditor> {
  late final _name = TextEditingController(text: widget.bot?.name);
  late final _model = TextEditingController(text: widget.bot?.model);
  late final _role = TextEditingController(text: widget.bot?.role);
  late final _memory = TextEditingController(text: widget.bot?.memory);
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
    for (final controller in [_name, _model, _role, _memory]) {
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
          'config': {
            'name': _name.text.trim(),
            'model': _model.text.trim(),
            'role': _role.text,
            'memory': _memory.text,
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
    final kind = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      builder: (context) => SafeArea(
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
        final petId = await showModalBottomSheet<String>(
          context: context,
          showDragHandle: true,
          useSafeArea: true,
          builder: (context) => SafeArea(
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final pet in pets)
                  ListTile(
                    leading: const Icon(Icons.pets),
                    title: Text(pet['name'] as String),
                    subtitle: Text(pet['id'] as String),
                    onTap: () => Navigator.pop(context, pet['id'] as String),
                  ),
              ],
            ),
          ),
        );
        if (petId == null) return;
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
    final enabled = !_saving && !_loadingIcon && _canEdit(cubit);
    final error = !state.visible || _bridgeId != cubit.bridgeId
        ? 'disconnected'
        : !state.loaded
        ? state.error
        : !_canEdit(cubit)
        ? state.error ?? 'version_conflict'
        : _error;
    return Scaffold(
      appBar: AppBar(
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
                      Center(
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
                                    child: Center(
                                      child:
                                          CircularProgressIndicator.adaptive(),
                                    ),
                                  )
                                else
                                  BotAvatar(
                                    bot: _icon == null ? bot : null,
                                    preview: _preview,
                                    size: 76,
                                  ),
                                const SizedBox(height: 8),
                                Text(
                                  l.botIcon,
                                  style: TextStyle(
                                    color: Theme.of(context)
                                        .colorScheme
                                        .primary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      TextField(
                        key: const ValueKey('bot_name'),
                        controller: _name,
                        maxLength: 60,
                        textInputAction: TextInputAction.next,
                        decoration: InputDecoration(
                          labelText: l.botName,
                          counterText: '',
                          border: const OutlineInputBorder(),
                        ),
                      ),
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
                      BotSection(l.botProjects),
                      if (projects.isEmpty) Text(l.botProjectHint),
                      for (final project in projects)
                        CheckboxListTile(
                          key: ValueKey('bot_project_${project.id}'),
                          contentPadding: EdgeInsets.zero,
                          title: Text(project.name),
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
                      for (final (key, controller, label, hint, length) in [
                        ('role', _role, l.botRole, l.botRoleHint, 12000),
                        (
                          'memory',
                          _memory,
                          l.botMemory,
                          l.botMemoryHint,
                          24000,
                        ),
                      ]) ...[
                        const SizedBox(height: 18),
                        TextField(
                          key: ValueKey('bot_$key'),
                          controller: controller,
                          minLines: 3,
                          maxLines: 8,
                          maxLength: length,
                          decoration: InputDecoration(
                            labelText: label,
                            hintText: hint,
                            alignLabelWithHint: true,
                            counterText: '',
                            border: const OutlineInputBorder(),
                          ),
                        ),
                      ],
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
