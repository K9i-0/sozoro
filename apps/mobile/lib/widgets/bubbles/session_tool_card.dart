import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../features/bots/state/bot_cubit.dart';
import '../../features/chat_session/state/chat_session_cubit.dart';
import '../../l10n/app_localizations.dart';
import '../../models/messages.dart';
import '../../providers/bridge_cubits.dart';
import '../../router/open_running_session.dart';
import '../../theme/app_spacing.dart';
import '../../theme/app_theme.dart';
import '../../theme/provider_style.dart';
import '../../utils/session_mentions.dart';
import '../../utils/session_tools.dart';
import 'bot_sender_names.dart';

/// A call of a session messaging tool: the message this agent sent to
/// another session, or a note that it looked at the other sessions, read
/// one of them, postponed a reply, or started or stopped a worker.
class SessionToolCard extends StatefulWidget {
  final String name;
  final Map<String, dynamic> input;

  /// Finds the result of the call, which names the worker it started.
  final String? toolUseId;

  const SessionToolCard({
    super.key,
    required this.name,
    required this.input,
    this.toolUseId,
  });

  @override
  State<SessionToolCard> createState() => _SessionToolCardState();
}

class _SessionToolCardState extends State<SessionToolCard> {
  static const _collapsedLines = 6;
  bool _expanded = false;

  /// The running session the message went to, when it can be told.
  SessionInfo? _recipient(BuildContext context, String to) {
    final wanted = to.trim().replaceFirst(RegExp(r'^@'), '');
    final trailingId = RegExp(r'\(([A-Za-z0-9-]+)\)\s*$')
        .firstMatch(wanted)
        ?.group(1);
    final sessions =
        context.read<ActiveSessionsCubit?>()?.state ?? const <SessionInfo>[];
    final byId = [
      for (final session in sessions)
        if (session.id == wanted || session.id == trailingId) session,
    ];
    if (byId.length == 1) return byId.single;
    final byName = [
      for (final session in sessions)
        if (sessionMentionLabel(session).toLowerCase() == wanted.toLowerCase())
          session,
    ];
    return byName.length == 1 ? byName.single : null;
  }

  /// Open the worker this `start_worker` call started. The result has its id;
  /// a filtered chat does not get the result, so the name has to do there.
  void _openWorker(BuildContext context) {
    final entries =
        context.read<ChatSessionCubit?>()?.state.loadedEntries ??
        const <ChatEntry>[];
    String? id;
    for (final entry in entries.reversed) {
      if (entry
          case ServerChatEntry(
            message: ToolResultMessage(:final toolUseId, :final content),
          )
          when toolUseId == widget.toolUseId) {
        id = RegExp(r'^Started the worker ".*" \(id ([A-Za-z0-9-]+);')
            .firstMatch(content.trimLeft())
            ?.group(1);
        break;
      }
    }
    final name = widget.input['name']?.toString() ?? '';
    final session = _recipient(context, id ?? name);
    openRunningSession(
      context,
      sessionId: session?.id ?? id ?? '',
      provider: providerFromRaw(
        session?.provider ?? widget.input['provider']?.toString(),
      ).value,
      goneMessage: AppLocalizations.of(context).sessionWorkerGone,
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);

    if (isSessionWorkerCompleteToolName(widget.name)) {
      return _SessionToolLine(
        key: const ValueKey('session_worker_complete_tool'),
        icon: Icons.task_alt,
        text: l.sessionWorkerComplete,
      );
    }
    if (isSessionStopWorkerToolName(widget.name)) {
      final target = widget.input['session']?.toString() ?? '';
      final session = _recipient(context, target);
      return _SessionToolLine(
        key: const ValueKey('session_stop_worker_tool'),
        icon: Icons.stop_circle_outlined,
        text: l.sessionStoppedWorker(
          session == null
              ? target.trim().replaceFirst(RegExp(r'^@'), '')
              : sessionMentionLabel(session),
        ),
      );
    }
    if (isSessionStartWorkerToolName(widget.name)) {
      final name = widget.input['name']?.toString().trim() ?? '';
      final provider = Provider.fromValue(
        widget.input['provider']?.toString().trim().toLowerCase(),
      );
      final accent = provider == null
          ? theme.colorScheme.primary
          : providerStyleFor(context, provider).foreground;
      return _messageCard(
        key: const ValueKey('session_start_worker_tool'),
        headerKey: const ValueKey('session_start_worker_open'),
        accent: accent,
        icon: provider == null
            ? Icon(Icons.lan_outlined, size: 14, color: accent)
            : ProviderIcon(provider, size: 14, color: accent),
        title: name.isEmpty
            ? l.sessionStartedWorkerUnnamed
            : l.sessionStartedWorker(name),
        message: widget.input['prompt']?.toString() ?? '',
        onTap: () => _openWorker(context),
      );
    }
    if (isSessionListToolName(widget.name)) {
      return _SessionToolLine(
        key: const ValueKey('session_list_tool'),
        icon: Icons.groups_outlined,
        text: l.sessionListChecked,
      );
    }
    if (isSessionReplyLaterToolName(widget.name)) {
      return _SessionToolLine(
        key: const ValueKey('session_reply_later_tool'),
        icon: Icons.schedule_send_outlined,
        text: l.sessionReplyPostponed,
      );
    }
    if (isSessionReadToolName(widget.name)) {
      final target = widget.input['session']?.toString() ?? '';
      final session = _recipient(context, target);
      return _SessionToolLine(
        key: const ValueKey('session_read_tool'),
        icon: Icons.visibility_outlined,
        text: l.sessionReadChecked(
          session == null
              ? target.trim().replaceFirst(RegExp(r'^@'), '')
              : sessionMentionLabel(session),
        ),
        onTap: session == null
            ? null
            : () => openRunningSession(
                context,
                sessionId: session.id,
                provider: providerFromRaw(session.provider).value,
              ),
      );
    }

    final to = widget.input['to']?.toString() ?? '';
    final message = widget.input['message']?.toString() ?? '';
    final target = to.trim().replaceFirst(RegExp(r'^@'), '');
    final botName =
        context.select<BotCubit?, String?>((cubit) {
          final name = cubit?.state.bot(target)?.name.trim();
          return name == null || name.isEmpty ? null : name;
        }) ??
        BotSenderNames.lookup(context, target);
    // A session can have the Bot's id as its nickname. Never link to it.
    final session = _recipient(context, to);
    final recipient = botName == null || session?.id == target ? session : null;
    final name = recipient == null
        ? botName ?? target
        : sessionMentionLabel(recipient);
    final accent = recipient == null
        ? theme.colorScheme.primary
        : providerStyleFor(
            context,
            providerFromRaw(recipient.provider),
          ).foreground;
    return _messageCard(
      key: const ValueKey('session_send_tool'),
      headerKey: const ValueKey('session_send_recipient'),
      accent: accent,
      icon: Icon(Icons.send_outlined, size: 14, color: accent),
      title: l.sessionSendTo(name),
      note: widget.input['expect_reply'] == false ? l.sessionSendNoReply : null,
      message: message,
      onTap: recipient == null
          ? null
          : () => openRunningSession(
              context,
              sessionId: recipient.id,
              provider: providerFromRaw(recipient.provider).value,
            ),
    );
  }

  /// Text this agent gave another session, below a line saying which one.
  Widget _messageCard({
    required Key key,
    required Key headerKey,
    required Color accent,
    required Widget icon,
    required String title,
    String? note,
    required String message,
    required VoidCallback? onTap,
  }) {
    final theme = Theme.of(context);
    final appColors = theme.extension<AppColors>()!;
    final long =
        '\n'.allMatches(message).length >= _collapsedLines ||
        message.length > 400;
    final collapsed = long && !_expanded;
    final bodyStyle = theme.textTheme.bodyMedium?.copyWith(
      color: theme.colorScheme.onSurface,
    );

    return Container(
      key: key,
      margin: const EdgeInsets.symmetric(
        vertical: 4,
        horizontal: AppSpacing.bubbleMarginH,
      ),
      decoration: BoxDecoration(
        border: Border(left: BorderSide(color: accent, width: 3)),
      ),
      padding: const EdgeInsets.only(left: 10, top: 2, bottom: 2),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            key: headerKey,
            onTap: onTap,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                icon,
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: accent,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (note != null) ...[
                  const SizedBox(width: 8),
                  Text(
                    note,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: appColors.subtleText,
                    ),
                  ),
                ],
                if (onTap != null)
                  Icon(Icons.chevron_right, size: 16, color: accent),
              ],
            ),
          ),
          if (message.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4, right: 8),
              child: collapsed
                  ? Text(
                      message,
                      key: const ValueKey('session_send_body'),
                      maxLines: _collapsedLines,
                      overflow: TextOverflow.ellipsis,
                      style: bodyStyle,
                    )
                  : SelectableText(
                      message,
                      key: const ValueKey('session_send_body'),
                      style: bodyStyle,
                    ),
            ),
          if (long)
            InkWell(
              key: const ValueKey('session_send_expand'),
              onTap: () => setState(() => _expanded = !_expanded),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Icon(
                  _expanded ? Icons.expand_less : Icons.expand_more,
                  size: 18,
                  color: appColors.subtleText,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// A call that needs no more than a note that it happened.
class _SessionToolLine extends StatelessWidget {
  final IconData icon;
  final String text;
  final VoidCallback? onTap;

  const _SessionToolLine({
    super.key,
    required this.icon,
    required this.text,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final appColors = theme.extension<AppColors>()!;
    return Padding(
      padding: const EdgeInsets.symmetric(
        vertical: 4,
        horizontal: AppSpacing.bubbleMarginH,
      ),
      child: InkWell(
        onTap: onTap,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: appColors.subtleText),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: appColors.subtleText,
                ),
              ),
            ),
            if (onTap != null)
              Icon(Icons.chevron_right, size: 16, color: appColors.subtleText),
          ],
        ),
      ),
    );
  }
}
