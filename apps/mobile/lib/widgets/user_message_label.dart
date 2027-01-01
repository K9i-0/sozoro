import '../l10n/app_localizations.dart';
import '../models/messages.dart';

/// What the user wrote, or else what they attached.
String userMessageLabel(UserChatEntry message, AppLocalizations l) {
  if (message.writtenText.isNotEmpty) return message.writtenText;
  if (message.attachments.isNotEmpty) {
    return message.attachments.map((file) => file.name).join(', ');
  }
  final hasImages =
      message.imageCount > 0 ||
      message.imageBytesList.isNotEmpty ||
      message.imageUrls.isNotEmpty;
  return hasImages ? l.imageAttached : '';
}
