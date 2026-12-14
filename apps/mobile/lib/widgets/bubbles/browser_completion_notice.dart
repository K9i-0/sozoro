import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../theme/app_spacing.dart';
import '../markdown/ccpocket_markdown.dart';

/// Codex puts a browser activity title in a standalone commentary message.
/// Leave examples, mixed content, unknown attributes and malformed text alone.
String? browserCompletionTitle(String text) {
  const prefix = '::browser-complete{title=';
  final body = text.trim();
  if (!body.startsWith('$prefix"') || !body.endsWith('"}')) return null;
  try {
    final title = jsonDecode(body.substring(prefix.length, body.length - 1));
    if (title is String &&
        title.trim().isNotEmpty &&
        !title.contains(RegExp(r'[\r\n]'))) {
      return title.trim();
    }
  } on FormatException {
    return null;
  }
  return null;
}

class BrowserCompletionNotice extends StatelessWidget {
  const BrowserCompletionNotice({
    super.key,
    required this.title,
    this.documentId,
    this.documentOrder = 0,
  });

  final String title;
  final String? documentId;
  final int documentOrder;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.bubbleMarginH,
        vertical: AppSpacing.bubbleMarginV,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(
              Icons.language_rounded,
              size: 18,
              color: colors.onSurfaceVariant,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        AppLocalizations.of(context).browserActivityCompleted,
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    Icon(Icons.check_rounded, color: colors.primary, size: 15),
                  ],
                ),
                const SizedBox(height: 2),
                CcpocketSelectableText(
                  title,
                  documentId: documentId != null
                      ? 'plain:$documentId:browser'
                      : null,
                  documentOrder: documentOrder,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: colors.onSurface,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
