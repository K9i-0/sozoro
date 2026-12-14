import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../features/chat_session/async_question_answers.dart';
import '../../features/chat_session/state/chat_session_cubit.dart';
import '../../features/chat_session/state/chat_session_state.dart';
import '../../features/session_transcript/state/session_transcript_cubit.dart';
import '../../l10n/app_localizations.dart';
import '../../models/messages.dart';
import '../../theme/app_spacing.dart';
import '../../utils/request_user_input.dart';
import '../markdown/ccpocket_markdown.dart';
import 'ask_user_question_widget.dart';
import 'question_answer_transcript_bubble.dart';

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
      key: ValueKey(id),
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
  String? _submitting;

  @override
  Widget build(BuildContext context) {
    const margin = EdgeInsets.symmetric(
      horizontal: AppSpacing.bubbleMarginH,
      vertical: AppSpacing.bubbleMarginV,
    );
    final questions = requestUserInputQuestions(widget.input);
    if (questions.isEmpty) {
      return Padding(
        padding: margin,
        child: CcpocketMarkdown(data: widget.fallback),
      );
    }
    // The read-only route can show questions from well before the live
    // window. It must never take answers from, or send them to, the live chat.
    final history = context.read<SessionTranscriptCubit?>();
    final cubit = history == null ? context.read<ChatSessionCubit?>() : null;
    var match = noAsyncAnswer;
    if (history != null) {
      match = context.select<SessionTranscriptCubit, AsyncAnswerMatch>(
        (c) => findAsyncAnswer(
          c.state.entries,
          widget.itemId,
          widget.input,
          questions,
        ),
      );
    } else if (cubit != null) {
      match = context.select<ChatSessionCubit, AsyncAnswerMatch>(
        (c) => c.asyncAnswerFor(widget.itemId, widget.input, questions),
      );
    }
    final quote = match.quote ?? _submitting;
    final intro = widget.input['intro'];
    final key = 'async:${cubit?.sessionId}:${widget.itemId}:$_attempt';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (intro is String && intro.isNotEmpty)
          Padding(
            padding: margin,
            child: CcpocketMarkdown(data: intro),
          ),
        if (quote != null || cubit == null || match.superseded)
          QuestionAnswerTranscriptBubble(
            transcript: asyncQuestionTranscript(questions, quote),
            showAnswered: quote != null,
          )
        else
          Padding(
            padding: margin,
            child: AskUserQuestionWidget(
              key: ValueKey(key),
              toolUseId: key,
              input: widget.input,
              inline: true,
              agentName: cubit.provider?.label ?? 'Claude',
              maxHeight: MediaQuery.sizeOf(context).height * .65,
              onAnswer: (_, result) async {
                final id = widget.itemId;
                setState(
                  () => _submitting = formatAsyncAnswer(questions, result),
                );
                final sent = await cubit.answerAsyncQuestions(
                  questions,
                  result,
                );
                if (!mounted || !context.mounted || widget.itemId != id) return;
                setState(() {
                  _submitting = null;
                  if (!sent) _attempt++;
                });
                if (!sent) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text(AppLocalizations.of(context).retry)),
                  );
                }
              },
            ),
          ),
      ],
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
