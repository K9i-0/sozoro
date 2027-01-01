import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../../../models/messages.dart';
import '../../../widgets/app_spinner.dart';
import '../state/chat_session_cubit.dart';
import '../state/chat_session_state.dart';

/// Whether the chat has nothing to show because its messages are on their way.
bool isChatHistoryLoading(ChatSessionState state) =>
    !state.historyLoaded &&
    !state.sessionUnavailable &&
    !state.loadedEntries.any(
      (entry) => entry is! ServerChatEntry || entry.message is! SystemMessage,
    );

/// Covers an empty chat until the Bridge has sent its messages.
class ChatHistoryLoading extends StatelessWidget {
  const ChatHistoryLoading({super.key});

  @override
  Widget build(BuildContext context) =>
      context.select(
        (ChatSessionCubit cubit) => isChatHistoryLoading(cubit.state),
      )
      ? const _DelayedSpinner()
      : const SizedBox.shrink();
}

/// Most chats are there at once. Only a longer wait needs an explanation.
class _DelayedSpinner extends StatefulWidget {
  const _DelayedSpinner();

  @override
  State<_DelayedSpinner> createState() => _DelayedSpinnerState();
}

class _DelayedSpinnerState extends State<_DelayedSpinner> {
  late final Timer _timer;
  bool _visible = false;

  @override
  void initState() {
    super.initState();
    _timer = Timer(const Duration(milliseconds: 250), () {
      setState(() => _visible = true);
    });
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_visible) return const SizedBox.shrink();
    final theme = Theme.of(context);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        spacing: 12,
        children: [
          const AppSpinner(size: 28, strokeWidth: 3),
          Text(
            AppLocalizations.of(context).loading,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}
