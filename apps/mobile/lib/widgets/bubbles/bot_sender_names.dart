import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../../models/messages.dart';
import '../../utils/session_message.dart';

/// Display-only fallback for replies when the Bot list is unavailable.
/// Use the unfiltered history so a hidden assignment still labels its reply.
class BotSenderNames extends InheritedWidget {
  const BotSenderNames({super.key, required this.names, required super.child});

  final Map<String, String> names;

  static Map<String, String> fromEntries(List<ChatEntry> entries) {
    final names = <String, String>{};
    for (final entry in entries) {
      if (entry is! UserChatEntry) continue;
      final messages = SessionMessage.parseAll(entry.text);
      if (messages == null) continue;
      for (final message in messages) {
        final name = message.senderName.trim();
        if (message.botOperationId != null && name.isNotEmpty) {
          names[message.senderSessionId] = name;
        }
      }
    }
    return names;
  }

  static String? lookup(BuildContext context, String id) =>
      context.dependOnInheritedWidgetOfExactType<BotSenderNames>()?.names[id];

  @override
  bool updateShouldNotify(BotSenderNames oldWidget) =>
      !mapEquals(names, oldWidget.names);
}
