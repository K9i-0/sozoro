import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:intl/intl.dart';

import '../../../l10n/app_localizations.dart';
import '../../../models/messages.dart';
import '../state/chat_session_cubit.dart';

/// Shows the steer/queue choice for a message sent while the agent works.
Future<InputDelivery?> showInputDeliverySheet(
  BuildContext context, {
  required InputDelivery defaultDelivery,
}) {
  final l = AppLocalizations.of(context);
  final options = [defaultDelivery, defaultDelivery.other];
  return showModalBottomSheet<InputDelivery>(
    context: context,
    builder: (sheetContext) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final delivery in options)
            ListTile(
              key: ValueKey('input_delivery_${delivery.value}_option'),
              leading: Icon(
                delivery == InputDelivery.steer
                    ? Icons.subdirectory_arrow_left
                    : Icons.schedule_send_outlined,
              ),
              title: Text(
                delivery == InputDelivery.steer ? l.sendAsSteer : l.sendAsQueue,
              ),
              subtitle: Text(
                delivery == InputDelivery.steer
                    ? l.inputDeliverySteerDescription
                    : l.inputDeliveryQueueDescription,
              ),
              trailing: delivery == defaultDelivery
                  ? const Icon(Icons.check, size: 20)
                  : null,
              onTap: () {
                HapticFeedback.selectionClick();
                Navigator.pop(sheetContext, delivery);
              },
            ),
          const SizedBox(height: 8),
        ],
      ),
    ),
  );
}

/// Queue panel bound to the current [ChatSessionCubit].
class SessionQueuedInputPanel extends StatelessWidget {
  const SessionQueuedInputPanel({
    super.key,
    required this.item,
    required this.inputController,
  });

  final QueuedInputItem item;
  final TextEditingController inputController;

  @override
  Widget build(BuildContext context) {
    final isOffline = ChatSessionCubit.isOfflineQueuedInput(item);
    final isDeliveryPending = ChatSessionCubit.isDeliveryPendingQueuedInput(
      item,
    );
    final cubit = context.read<ChatSessionCubit>();
    final hasMedia = item.imageCount > 0 || item.attachments.isNotEmpty;
    return QueuedInputPanel(
      item: item,
      isOfflinePending: isOffline,
      isDeliveryPending: isDeliveryPending,
      onSteer: isOffline || isDeliveryPending
          ? null
          : () => cubit.steerQueuedInput(item),
      // Moving only the text to the composer would discard the files.
      // An in-flight send cannot be changed until the Bridge queues it.
      onEdit: hasMedia
          ? null
          : () => moveQueuedInputToComposer(
              inputController: inputController,
              item: item,
              cancelQueuedInput: () => cubit.cancelQueuedInput(item),
            ),
      onUpdateText: !hasMedia || isDeliveryPending
          ? null
          : (text) {
              if (cubit.state.queuedInput?.itemId == item.itemId) {
                cubit.updateQueuedInput(item, text);
              }
            },
      onCancel: () => cubit.cancelQueuedInput(item),
    );
  }
}

@visibleForTesting
void moveQueuedInputToComposer({
  required TextEditingController inputController,
  required QueuedInputItem item,
  required VoidCallback cancelQueuedInput,
}) {
  cancelQueuedInput();
  inputController.value = TextEditingValue(
    text: item.text,
    selection: TextSelection.collapsed(offset: item.text.length),
  );
}

class QueuedInputPanel extends StatelessWidget {
  const QueuedInputPanel({
    super.key,
    required this.item,
    required this.onSteer,
    required this.onEdit,
    required this.onCancel,
    this.onUpdateText,
    this.isOfflinePending = false,
    this.isDeliveryPending = false,
  });

  final QueuedInputItem item;
  final VoidCallback? onSteer;
  final VoidCallback? onEdit;
  final VoidCallback? onCancel;
  final ValueChanged<String>? onUpdateText;
  final bool isOfflinePending;
  final bool isDeliveryPending;

  Future<void> _editText(BuildContext context) async {
    final l = AppLocalizations.of(context);
    var draft = item.text;
    final edited = await showDialog<String>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: Text(l.editMessage),
          content: TextFormField(
            initialValue: item.text,
            autofocus: true,
            minLines: 1,
            maxLines: 6,
            onChanged: (value) => setState(() => draft = value),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(l.cancel),
            ),
            FilledButton(
              onPressed: draft.trim().isEmpty || draft == item.text
                  ? null
                  : () => Navigator.pop(context, draft),
              child: Text(l.save),
            ),
          ],
        ),
      ),
    );
    if (context.mounted && edited != null) onUpdateText?.call(edited);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final l = AppLocalizations.of(context);
    final preview = [
      if (item.text.isNotEmpty) item.text,
      for (final file in item.attachments) file.name,
    ].join('\n');
    final imageLabel = item.imageCount > 0
        ? ' · ${l.queuedInputImageCount(item.imageCount)}'
        : '';
    final retryAt = DateTime.tryParse(item.retryAt ?? '')?.toLocal();
    final title = isOfflinePending
        ? '${l.queuedInputForReconnect}$imageLabel'
        : isDeliveryPending
        ? '${l.queuedInputPendingDelivery}$imageLabel'
        : retryAt != null
        ? '${l.queuedInputForUsageLimit(DateFormat.Md(Localizations.localeOf(context).toString()).add_Hm().format(retryAt))}$imageLabel'
        : item.waitingForUsageLimit
        ? '${l.queuedInputWaitingForUsageLimit}$imageLabel'
        : '${l.queuedInputForNextTurn}$imageLabel';

    return Material(
      key: const ValueKey('codex_queue_panel'),
      color: cs.surfaceContainerHighest,
      child: SafeArea(
        top: false,
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(Icons.schedule, size: 18, color: cs.primary),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      style: textTheme.labelMedium?.copyWith(
                        color: cs.onSurfaceVariant,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Tooltip(
                      message: preview,
                      waitDuration: const Duration(milliseconds: 500),
                      child: SelectionArea(
                        child: Text(
                          preview,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: textTheme.bodyMedium?.copyWith(
                            color: cs.onSurface,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              _QueuedInputCopyButton(
                key: const ValueKey('codex_queue_copy_button'),
                textToCopy: item.text,
              ),
              if (!isDeliveryPending &&
                  retryAt == null &&
                  !item.waitingForUsageLimit)
                IconButton(
                  key: const ValueKey('codex_queue_steer_button'),
                  tooltip: l.tooltipSteerQueuedMessage,
                  icon: const Icon(Icons.subdirectory_arrow_left, size: 20),
                  onPressed: onSteer,
                ),
              IconButton(
                key: const ValueKey('codex_queue_edit_button'),
                tooltip: onUpdateText == null
                    ? l.tooltipMoveQueuedMessageToInput
                    : l.editMessage,
                icon: const Icon(Icons.edit_outlined, size: 20),
                onPressed: onUpdateText == null
                    ? onEdit
                    : () => _editText(context),
              ),
              IconButton(
                key: const ValueKey('codex_queue_cancel_button'),
                tooltip: l.tooltipCancelQueuedMessage,
                icon: const Icon(Icons.close, size: 20),
                onPressed: onCancel,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _QueuedInputCopyButton extends StatefulWidget {
  const _QueuedInputCopyButton({super.key, required this.textToCopy});

  final String textToCopy;

  @override
  State<_QueuedInputCopyButton> createState() => _QueuedInputCopyButtonState();
}

class _QueuedInputCopyButtonState extends State<_QueuedInputCopyButton> {
  Timer? _resetTimer;
  var _copied = false;

  @override
  void dispose() {
    _resetTimer?.cancel();
    super.dispose();
  }

  void _copy() {
    unawaited(Clipboard.setData(ClipboardData(text: widget.textToCopy)));
    _resetTimer?.cancel();
    setState(() => _copied = true);
    _resetTimer = Timer(const Duration(milliseconds: 1500), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return IconButton(
      tooltip: _copied ? l.copied : l.copy,
      icon: Icon(_copied ? Icons.check : Icons.copy_outlined, size: 18),
      onPressed: widget.textToCopy.isEmpty ? null : _copy,
    );
  }
}
