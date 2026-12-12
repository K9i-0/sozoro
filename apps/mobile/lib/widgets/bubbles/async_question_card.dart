import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../features/chat_session/state/chat_session_cubit.dart';
import '../../features/chat_session/state/chat_session_state.dart';
import '../../l10n/app_localizations.dart';
import '../../models/messages.dart';
import '../../utils/request_user_input.dart';
import 'ask_user_question_widget.dart';

/// An ordinary chat entry. No approval state or composer replacement.
class AsyncQuestionCard extends StatefulWidget {
  final String itemId;
  final Map<String, dynamic> input;
  final String fallback;
  const AsyncQuestionCard({
    super.key,
    required this.itemId,
    required this.input,
    required this.fallback,
  });

  factory AsyncQuestionCard.fromTool(
    String id,
    String question,
    String? options,
  ) {
    final labels =
        options
            ?.split('\n')
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty)
            .toSet() ??
        <String>{};
    return AsyncQuestionCard(
      itemId: id,
      input: {
        'questions': [
          {
            'id': '0',
            'question': question,
            'options': [
              for (final label in labels) {'label': label},
            ],
          },
        ],
      },
      fallback: [question, for (final label in labels) '- $label'].join('\n'),
    );
  }

  @override
  State<AsyncQuestionCard> createState() => _AsyncQuestionCardState();
}

class _AsyncQuestionCardState extends State<AsyncQuestionCard> {
  int _attempt = 0;

  @override
  Widget build(BuildContext context) {
    final cubit = context.read<ChatSessionCubit?>();
    if (cubit == null) return SelectableText(widget.fallback);
    final questions = requestUserInputQuestions(widget.input);
    if (questions.isEmpty) return SelectableText(widget.fallback);
    final intro = widget.input['intro'];
    final key = 'async:${cubit.sessionId}:${widget.itemId}';
    final answered = context.select<ChatSessionCubit, bool>((c) {
      for (final entry in c.state.entries.reversed) {
        if (entry is ServerChatEntry &&
            entry.message is AssistantServerMessage) {
          final msg = entry.message as AssistantServerMessage;
          if ((msg.messageUuid ?? msg.message.id) == widget.itemId ||
              msg.message.content.whereType<ToolUseContent>().any(
                (t) => t.id == widget.itemId,
              )) {
            break;
          }
        }
        if (entry is UserChatEntry &&
            entry.text.startsWith('> ${questions.first['question']}\n\n')) {
          return true;
        }
      }
      return false;
    });
    if (answered) return SelectableText(widget.fallback);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (intro is String && intro.isNotEmpty) SelectableText(intro),
          AskUserQuestionWidget(
            key: ValueKey('$key:$_attempt'),
            toolUseId: '$key:$_attempt',
            input: widget.input,
            agentName: cubit.provider?.label ?? 'Claude',
            maxHeight: MediaQuery.sizeOf(context).height * .65,
            onAnswer: (_, result) async {
              final sent = await cubit.answerAsyncQuestions(questions, result);
              if (!mounted || !context.mounted || sent) return;
              setState(() => _attempt++);
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text(AppLocalizations.of(context).retry)),
              );
            },
          ),
        ],
      ),
    );
  }
}

/// Older Codex versions expect an RPC answer until the server resolves it.
class OptionalCodexQuestion extends StatelessWidget {
  final PermissionRequestMessage request;
  const OptionalCodexQuestion({super.key, required this.request});

  @override
  Widget build(BuildContext context) {
    final cubit = context.read<ChatSessionCubit?>();
    if (cubit == null || !cubit.isCodex) return const SizedBox.shrink();
    final active = context.select<ChatSessionCubit, String?>(
      (c) => c.state.inlineQuestionId,
    );
    if (active != request.toolUseId) return const SizedBox.shrink();
    return AskUserQuestionWidget(
      toolUseId: request.toolUseId,
      input: request.input,
      agentName: 'Codex',
      onAnswer: cubit.answer,
      maxHeight: MediaQuery.sizeOf(context).height * .65,
    );
  }
}
