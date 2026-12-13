import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../theme/provider_style.dart';
import 'bot_avatar.dart';
import 'bot_models.dart';
import 'bot_ui.dart';

/// Identity on the bot list card.
class BotIdentity extends StatelessWidget {
  const BotIdentity({super.key, required this.bot});

  final BotProfile bot;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l = AppLocalizations.of(context);
    final provider = providerFromRaw(bot.provider);
    final secondary = botSecondaryText(context);
    final small = theme.textTheme.labelSmall?.copyWith(
      color: secondary,
      fontSize: 12,
      letterSpacing: 0,
    );
    return Row(
      children: [
        ExcludeSemantics(child: BotAvatar(bot: bot, size: 48)),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                bot.name,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 2),
              Row(
                children: [
                  ProviderIcon(
                    provider,
                    size: 13,
                    color: providerStyleFor(context, provider).foreground,
                  ),
                  const SizedBox(width: 4),
                  Flexible(
                    child: LayoutBuilder(
                      builder: (context, bounds) {
                        final roomForProvider =
                            bounds.maxWidth >=
                            MediaQuery.textScalerOf(context)
                                .scale(bot.isCodex ? 112 : 144);
                        return Text.rich(
                          TextSpan(
                            text: roomForProvider
                                ? '${bot.providerName}  ·  '
                                : null,
                            children: [
                              TextSpan(
                                text: bot.activityLabel(l),
                                style: TextStyle(
                                  color: bot.activityColor(context),
                                ),
                              ),
                            ],
                          ),
                          style: small,
                          semanticsLabel: [
                            bot.providerName,
                            bot.statusDescription(l),
                          ].join(', '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        );
                      },
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Centered independently of the back, call and menu buttons.
class BotChatIdentity extends StatelessWidget {
  const BotChatIdentity({super.key, required this.bot, this.avatarWrapper});

  final Widget Function(Widget avatar)? avatarWrapper;

  final BotProfile bot;

  static double _size(BuildContext context) {
    final media = MediaQuery.of(context);
    return media.size.height - media.viewInsets.bottom < 500 ? 48 : 64;
  }

  static double height(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    return _size(context) +
        20 +
        scaler.scale(16) * 1.35 +
        scaler.scale(12) * 1.25;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l = AppLocalizations.of(context);
    final avatar = ExcludeSemantics(
      child: BotAvatar(bot: bot, size: _size(context)),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          avatarWrapper?.call(avatar) ?? avatar,
          const SizedBox(height: 6),
          Semantics(
            header: true,
            child: Text(
              bot.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleMedium?.copyWith(
                fontSize: 16,
                height: 1.35,
                letterSpacing: 0,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(height: 1),
          Text(
            bot.activityLabel(l),
            semanticsLabel: bot.statusDescription(l),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelSmall?.copyWith(
              fontSize: 12,
              height: 1.25,
              letterSpacing: 0,
              color: bot.activityColor(context),
              fontWeight: bot.active ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
        ],
      ),
    );
  }
}
