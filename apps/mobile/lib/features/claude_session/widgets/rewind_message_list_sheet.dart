import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../../../models/messages.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/app_spinner.dart';
import '../../../widgets/user_message_label.dart';
import '../../chat_session/state/older_history.dart';

/// Bottom sheet that lists all user messages as a message history.
///
/// Provides two actions per message:
/// - Tap message → [onScrollToMessage] (scroll chat to that position)
/// - Tap rewind icon → [onRewindMessage] (only for messages with UUID)
///
/// The list has only the messages loaded so far. [onLoadOlder] adds the ones
/// before them, and [onReload] those of a [DroppedHistoryRowMessage] among the
/// [messages].
class UserMessageHistorySheet extends StatelessWidget {
  final List<ChatEntry> messages;
  final void Function(UserChatEntry message) onScrollToMessage;
  final void Function(UserChatEntry message)? onRewindMessage;
  final OlderHistoryStatus olderHistory;
  final VoidCallback? onLoadOlder;
  final void Function(int pageStart)? onReload;

  const UserMessageHistorySheet({
    super.key,
    required this.messages,
    required this.onScrollToMessage,
    this.onRewindMessage,
    this.olderHistory = OlderHistoryStatus.idle,
    this.onLoadOlder,
    this.onReload,
  });

  @override
  Widget build(BuildContext context) {
    final appColors = Theme.of(context).extension<AppColors>()!;
    final colorScheme = Theme.of(context).colorScheme;
    final hasOlder = onLoadOlder != null;
    final count = messages.whereType<UserChatEntry>().length;
    final isComplete = !hasOlder && count == messages.length;

    return DraggableScrollableSheet(
      initialChildSize: 0.6,
      minChildSize: 0.3,
      maxChildSize: 0.9,
      expand: false,
      builder: (context, scrollController) {
        return Column(
          children: [
            // Drag handle
            Padding(
              padding: const EdgeInsets.only(top: 8, bottom: 4),
              child: Center(
                child: Container(
                  width: 32,
                  height: 4,
                  decoration: BoxDecoration(
                    color: colorScheme.outlineVariant,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
            ),

            // Title
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: Row(
                children: [
                  Icon(Icons.history, size: 20, color: colorScheme.primary),
                  const SizedBox(width: 8),
                  Text(
                    'Message History',
                    style: Theme.of(context).textTheme.titleMedium
                        ?.copyWith(fontWeight: FontWeight.w600),
                  ),
                  const Spacer(),
                  Text(
                    '$count${isComplete ? '' : '+'} '
                    'message${count == 1 && isComplete ? '' : 's'}',
                    style: Theme.of(context).textTheme.bodySmall
                        ?.copyWith(color: appColors.subtleText),
                  ),
                ],
              ),
            ),

            const Divider(height: 1),

            // Message list
            if (messages.isEmpty && !hasOlder)
              Expanded(
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.chat_bubble_outline,
                        size: 48,
                        color: appColors.subtleText,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        'No messages yet',
                        style: Theme.of(context).textTheme.bodyMedium
                            ?.copyWith(color: appColors.subtleText),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Messages will appear here after Claude processes them',
                        style: Theme.of(context).textTheme.bodySmall
                            ?.copyWith(color: appColors.subtleText),
                        textAlign: TextAlign.center,
                      ),
                    ],
                  ),
                ),
              )
            else
              Expanded(
                child: ListView.separated(
                  controller: scrollController,
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  itemCount: messages.length + (hasOlder ? 1 : 0),
                  separatorBuilder: (_, _) =>
                      const Divider(height: 1, indent: 56),
                  itemBuilder: (context, index) {
                    if (index == messages.length) {
                      return _LoadOlderTile(
                        key: const ValueKey('message_history_load_older'),
                        status: olderHistory,
                        onLoad: onLoadOlder,
                      );
                    }
                    // Show newest first
                    final msg = messages[messages.length - 1 - index];
                    if (msg is! UserChatEntry) {
                      final page =
                          (msg as ServerChatEntry).message
                              as DroppedHistoryRowMessage;
                      return _LoadOlderTile(
                        key: ValueKey('message_history_gap_${page.pageStart}'),
                        status: olderHistory,
                        onLoad: () => onReload?.call(page.pageStart),
                      );
                    }
                    final canRewind =
                        onRewindMessage != null && msg.messageUuid != null;
                    return _MessageTile(
                      message: msg,
                      index: isComplete ? count - index : null,
                      canRewind: canRewind,
                      onTap: () {
                        Navigator.of(context).pop();
                        onScrollToMessage(msg);
                      },
                      onRewind: canRewind
                          ? () {
                              Navigator.of(context).pop();
                              onRewindMessage!(msg);
                            }
                          : null,
                    );
                  },
                ),
              ),
          ],
        );
      },
    );
  }
}

class _LoadOlderTile extends StatelessWidget {
  const _LoadOlderTile({super.key, required this.status, required this.onLoad});

  final OlderHistoryStatus status;
  final VoidCallback? onLoad;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final loading =
        status == OlderHistoryStatus.loadingOlder ||
        status == OlderHistoryStatus.reloading;
    final failed =
        status == OlderHistoryStatus.failedOlder ||
        status == OlderHistoryStatus.failedReload;
    return ListTile(
      dense: true,
      enabled: !loading,
      leading: SizedBox.square(
        dimension: 32,
        child: Center(
          child: loading
              ? const AppSpinner(size: 16, strokeWidth: 2)
              : Icon(failed ? Icons.refresh : Icons.expand_more, size: 18),
        ),
      ),
      title: Text(failed ? l.transcriptLoadFailed : l.transcriptLoadOlder),
      onTap: onLoad,
    );
  }
}

class _MessageTile extends StatelessWidget {
  final UserChatEntry message;

  /// Null while it is not known how many messages come before.
  final int? index;
  final bool canRewind;
  final VoidCallback onTap;
  final VoidCallback? onRewind;

  const _MessageTile({
    required this.message,
    required this.index,
    this.canRewind = true,
    required this.onTap,
    this.onRewind,
  });

  @override
  Widget build(BuildContext context) {
    final appColors = Theme.of(context).extension<AppColors>()!;
    final colorScheme = Theme.of(context).colorScheme;

    final timeStr = _formatTime(message.timestamp);

    return ListTile(
      dense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
      leading: CircleAvatar(
        radius: 16,
        backgroundColor: colorScheme.surfaceContainerHigh,
        child: index == null
            ? Icon(
                Icons.chat_bubble_outline,
                size: 14,
                color: appColors.subtleText,
              )
            : Text(
                '#$index',
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: appColors.subtleText,
                  fontWeight: FontWeight.w600,
                ),
              ),
      ),
      title: Text(
        userMessageLabel(message, AppLocalizations.of(context)),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: Theme.of(context).textTheme.bodySmall,
      ),
      subtitle: Text(
        timeStr,
        style: Theme.of(context).textTheme.labelSmall
            ?.copyWith(color: appColors.subtleText),
      ),
      trailing: canRewind
          ? IconButton(
              icon: Icon(Icons.history, size: 18, color: colorScheme.primary),
              tooltip: AppLocalizations.of(context).rewindToHere,
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
              onPressed: onRewind,
            )
          : null,
      onTap: onTap,
    );
  }

  String _formatTime(DateTime dt) {
    final h = dt.hour.toString().padLeft(2, '0');
    final m = dt.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }
}
