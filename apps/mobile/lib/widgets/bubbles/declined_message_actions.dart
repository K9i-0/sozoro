import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../features/chat_session/session_handoff.dart';
import '../../features/chat_session/state/chat_session_cubit.dart';
import '../../features/chat_session/widgets/session_mode_bar.dart';
import '../../l10n/app_localizations.dart';
import '../../models/messages.dart';
import '../../models/model_picker_style.dart';
import '../app_toast.dart';
import '../model_picker.dart';

/// What the user can do after the model declined their message: edit it,
/// send it to another model, or hand the session over to another agent.
class DeclinedMessageActions extends StatelessWidget {
  const DeclinedMessageActions({super.key, required this.refusal});

  final ErrorMessage refusal;

  @override
  Widget build(BuildContext context) {
    final cubit = context.watch<ChatSessionCubit?>();
    final entry = cubit?.declinedMessage(refusal);
    if (cubit == null || entry == null) return const SizedBox.shrink();
    final l = AppLocalizations.of(context);
    final targets = sessionHandoffTargets(
      context,
      sessionId: cubit.sessionId,
      current: cubit.effectiveProvider,
    );
    final style = OutlinedButton.styleFrom(
      visualDensity: VisualDensity.compact,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      textStyle: const TextStyle(fontSize: 13),
    );
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Wrap(
        spacing: 6,
        runSpacing: 4,
        children: [
          if (_canResend(cubit, entry))
            OutlinedButton.icon(
              style: style,
              key: const ValueKey('declined_edit_button'),
              onPressed: () => _edit(context, cubit, entry),
              icon: const Icon(Icons.edit_outlined, size: 16),
              label: Text(l.edit),
            ),
          if (_canResend(cubit, entry) && canPickSessionModel(cubit))
            OutlinedButton.icon(
              style: style,
              key: const ValueKey('declined_model_button'),
              onPressed: () => _switchModel(context, cubit, entry),
              icon: const Icon(Icons.auto_awesome_outlined, size: 16),
              label: Text(l.switchModel),
            ),
          if (targets.isNotEmpty)
            OutlinedButton.icon(
              style: style,
              key: const ValueKey('declined_handoff_button'),
              onPressed: () => _handOff(context, cubit, entry, targets),
              icon: const Icon(Icons.swap_horiz, size: 16),
              label: Text(l.handoffConfirmAction),
            ),
        ],
      ),
    );
  }

  static bool _canResend(ChatSessionCubit cubit, UserChatEntry entry) =>
      cubit.supportsMessageEdit
      ? entry.isEditable
      : cubit.isAcp && entry.imageCount == 0 && entry.attachments.isEmpty;

  // The card goes away when it is scrolled out of view. What was started from
  // it goes on, so this uses the context of the screen.

  Future<void> _edit(
    BuildContext context,
    ChatSessionCubit cubit,
    UserChatEntry entry,
  ) async {
    final screen = Scaffold.of(context).context;
    final text = await _confirm(screen, cubit, entry.text);
    if (text == null || !screen.mounted) return;
    await _resend(screen, cubit, entry, text);
  }

  Future<void> _switchModel(
    BuildContext context,
    ChatSessionCubit cubit,
    UserChatEntry entry,
  ) async {
    final screen = Scaffold.of(context).context;
    final model = await pickSessionModel(context, cubit);
    if (model == null || !screen.mounted || cubit.isClosed) return;
    String? text = entry.text;
    final agreed = cubit.resendStopsWork;
    if (agreed) text = await _confirm(screen, cubit, text);
    if (text == null) return;
    final switched =
        cubit.declinedMessage(refusal) != null &&
        await cubit.switchModel(model);
    if (!screen.mounted || cubit.isClosed) return;
    if (!switched) return _notSent(screen, cubit, entry, text);
    // Work may have started before the model was changed.
    if (!agreed && cubit.resendStopsWork) {
      text = await _confirm(screen, cubit, text);
      if (text == null) return;
    }
    if (screen.mounted) await _resend(screen, cubit, entry, text);
  }

  /// The text to send, from a dialog that also says whether sending it stops
  /// running work. It asks again if such work started meanwhile.
  Future<String?> _confirm(
    BuildContext screen,
    ChatSessionCubit cubit,
    String text,
  ) async {
    while (true) {
      final stopsWork = cubit.resendStopsWork;
      final edited = await showDialog<String>(
        context: screen,
        builder: (_) => _EditDialog(text: text, stopsWork: stopsWork),
      );
      if (edited == null || !screen.mounted || cubit.isClosed) return null;
      if (stopsWork || !cubit.resendStopsWork) return edited;
      text = edited;
    }
  }

  Future<void> _resend(
    BuildContext screen,
    ChatSessionCubit cubit,
    UserChatEntry entry,
    String text,
  ) async {
    final sent = await cubit.resendDeclined(refusal, text);
    if (!sent && screen.mounted && !cubit.isClosed) {
      _notSent(screen, cubit, entry, text);
    }
  }

  void _notSent(
    BuildContext screen,
    ChatSessionCubit cubit,
    UserChatEntry entry,
    String text,
  ) {
    // The dialog is closed, so what was written there would be lost.
    if (text != entry.text) cubit.returnToComposer(text);
    AppToast.of(screen)
        .show(AppLocalizations.of(screen).declinedMessageNotSent);
  }

  Future<void> _handOff(
    BuildContext context,
    ChatSessionCubit cubit,
    UserChatEntry entry,
    List<Provider> targets,
  ) async {
    final screen = Scaffold.of(context).context;
    Provider? target = targets.length == 1 ? targets.single : null;
    if (target == null) {
      await showModelPicker<Provider>(
        context: context,
        style: ModelPickerStyle.bottomSheet,
        title: AppLocalizations.of(context).handoffConfirmAction,
        values: targets,
        selected: null,
        label: (provider) => provider.label,
        optionKey: (provider) => 'declined_handoff_${provider.value}',
        onSelected: (provider) => target = provider,
      );
    }
    final chosen = target;
    if (chosen == null || !screen.mounted || cubit.isClosed) return;
    await handoffSessionFromScreen(
      screen,
      sessionId: cubit.sessionId,
      source: cubit.effectiveProvider,
      target: chosen,
      instruction: entry.text,
    );
  }
}

class _EditDialog extends StatefulWidget {
  const _EditDialog({required this.text, required this.stopsWork});

  final String text;
  final bool stopsWork;

  @override
  State<_EditDialog> createState() => _EditDialogState();
}

class _EditDialogState extends State<_EditDialog> {
  late final _controller = TextEditingController(text: widget.text);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(l.editMessage),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              key: const ValueKey('declined_edit_field'),
              controller: _controller,
              autofocus: true,
              minLines: 1,
              maxLines: 8,
              textInputAction: TextInputAction.newline,
            ),
            if (widget.stopsWork) ...[
              const SizedBox(height: 12),
              Text(l.sendingStopsRunningWork),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l.cancel),
        ),
        ValueListenableBuilder(
          valueListenable: _controller,
          builder: (context, value, _) => FilledButton(
            key: const ValueKey('declined_send_button'),
            onPressed: value.text.trim().isEmpty
                ? null
                : () => Navigator.pop(context, value.text),
            child: Text(l.send),
          ),
        ),
      ],
    );
  }
}
