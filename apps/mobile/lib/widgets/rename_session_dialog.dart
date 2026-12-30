import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../models/provider_descriptor.dart';

/// Shows a dialog to rename a session. Returns the new name, empty string
/// to clear the name, or null if cancelled. A [provider] that cannot clear
/// names gets no empty one.
Future<String?> showRenameSessionDialog(
  BuildContext context, {
  String? currentName,
  String? provider,
}) async {
  final canClear = Provider.fromValue(provider)?.clearsNames ?? true;
  final l = AppLocalizations.of(context);
  final controller = TextEditingController(text: currentName ?? '');
  // Select all text for easy replacement
  controller.selection = TextSelection(
    baseOffset: 0,
    extentOffset: controller.text.length,
  );

  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(l.renameSession),
      content: TextField(
        controller: controller,
        autofocus: true,
        decoration: InputDecoration(
          hintText: l.sessionNameHint,
          suffixIcon: IconButton(
            icon: const Icon(Icons.clear, size: 18),
            tooltip: l.clearName,
            onPressed: () => controller.clear(),
          ),
        ),
        onSubmitted: (v) {
          if (canClear || v.trim().isNotEmpty) Navigator.pop(ctx, v);
        },
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: Text(l.cancel)),
        ValueListenableBuilder(
          valueListenable: controller,
          builder: (_, value, child) => FilledButton(
            onPressed: canClear || value.text.trim().isNotEmpty
                ? () => Navigator.pop(ctx, value.text)
                : null,
            child: child,
          ),
          child: Text(l.save),
        ),
      ],
    ),
  );
}
