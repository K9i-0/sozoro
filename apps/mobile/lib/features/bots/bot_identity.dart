import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../theme/provider_style.dart';
import 'bot_avatar.dart';
import 'bot_models.dart';
import 'bot_ui.dart';

/// The same provider mark and status line on the card and in the chat header.
class BotIdentity extends StatelessWidget {
  const BotIdentity({super.key, required this.bot, this.compact = false});

  final BotProfile bot;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l = AppLocalizations.of(context);
    final provider = providerFromRaw(bot.provider);
    final secondary = botSecondaryText(context);
    final status = botStatus(l, bot);
    final statusColor = bot.error != null
        ? theme.colorScheme.error
        : bot.needsAttention
        ? theme.colorScheme.primary
        : secondary;
    final small = theme.textTheme.labelSmall?.copyWith(
      color: secondary,
      fontSize: compact ? 11 : 12,
      letterSpacing: 0,
    );
    return Row(
      children: [
        ExcludeSemantics(
          child: BotAvatar(bot: bot, size: compact ? 36 : 48),
        ),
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
                    size: compact ? 12 : 13,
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
                                text: status,
                                style: TextStyle(color: statusColor),
                              ),
                            ],
                          ),
                          style: small,
                          semanticsLabel: [
                            bot.providerName,
                            status,
                            if (bot.calling) l.botConnected,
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
