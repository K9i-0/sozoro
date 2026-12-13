import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import 'bot_icon.dart';
import 'bot_models.dart';
import 'bot_ui.dart';

Future<String?> pickBotIconSource(BuildContext context) =>
    _picker(context, const _IconSources());

Future<String?> pickBotPet(BuildContext context, List<BotJson> pets) =>
    _picker(context, _PetGrid(pets: pets));

Future<String?> _picker(BuildContext context, Widget child) {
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

class _IconSources extends StatelessWidget {
  const _IconSources();
  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return SafeArea(
      child: ListView(
        shrinkWrap: true,
        children: [
          for (final (key, icon, name) in [
            ('host', Icons.pets_rounded, l.botHostPet),
            ('pet', Icons.grid_view_rounded, l.botPetFile),
            ('image', Icons.image_outlined, l.botPhoto),
            ('default', null, l.botDefault),
          ])
            ListTile(
              key: ValueKey('bot_icon_$key'),
              leading: icon == null ? const BotIcon(BotGlyph.bot) : Icon(icon),
              title: Text(name),
              subtitle: key == 'pet' ? Text(l.botPetHint) : null,
              onTap: () => Navigator.pop(context, key),
            ),
        ],
      ),
    );
  }
}

class _PetGrid extends StatelessWidget {
  const _PetGrid({required this.pets});
  final List<BotJson> pets;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final labelSize = MediaQuery.textScalerOf(context).scale(12);
    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
            child: Text(
              AppLocalizations.of(context).botHostPet,
              style: theme.textTheme.titleMedium,
            ),
          ),
          Flexible(
            child: GridView.builder(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 156 * (labelSize / 12).clamp(1, 2),
                mainAxisExtent: 90 + labelSize * 1.4,
                crossAxisSpacing: 8,
                mainAxisSpacing: 8,
              ),
              itemCount: pets.length,
              itemBuilder: (context, index) {
                final pet = pets[index];
                final id = pet['id'] as String;
                final name = pet['name'] as String;
                final thumb = pet['thumbnail'] as String?;
                return Tooltip(
                  message: name == id ? name : '$name ($id)',
                  child: Material(
                    color: theme.colorScheme.surfaceContainerHigh,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                      side: BorderSide(
                        color: theme.colorScheme.outlineVariant,
                        width: .6,
                      ),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      key: ValueKey('bot_pet_$id'),
                      onTap: () => Navigator.pop(context, id),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          SizedBox.square(
                            dimension: 60,
                            child: thumb == null
                                ? Icon(
                                    Icons.pets_rounded,
                                    color: botSecondaryText(context),
                                  )
                                : Image.memory(
                                    base64Decode(thumb),
                                    fit: BoxFit.contain,
                                  ),
                          ),
                          const SizedBox(height: 6),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            child: Text(
                              name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelMedium,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
