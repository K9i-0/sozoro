import 'dart:convert';

import '../../models/messages.dart';
import '../../utils/request_user_input.dart';
import '../../utils/session_tools.dart';

// Optional questions use ordinary quoted messages. Keep the formatter and
// reader together so loaded history and the live chat agree on the wire text.
String _quote(Map<String, dynamic> question) => "> ${question['question']}\n\n";

String formatAsyncAnswer(List<Map<String, dynamic>> questions, String result) {
  final answers = questions.length == 1
      ? {questions.first['id']: result}
      : (jsonDecode(result) as Map)['answers'] as Map;
  return [
    for (final q in questions)
      if (answers[q['id']] != null) '${_quote(q)}${answers[q['id']]}',
  ].join('\n\n');
}

List<String>? _parseAnswers(List<Map<String, dynamic>> questions, String text) {
  if (questions.isEmpty || !text.startsWith(_quote(questions.first))) {
    return null;
  }
  final values = <String>[];
  var start = 0;
  for (var i = 0; i < questions.length; i++) {
    start += _quote(questions[i]).length;
    final end = i == questions.length - 1
        ? text.length
        : text.indexOf('\n\n${_quote(questions[i + 1])}', start);
    if (end < start) return null;
    final value = text.substring(start, end).trim();
    if (value.isEmpty) return null;
    values.add(value);
    start = end + 2;
  }
  return values;
}

typedef AsyncAnswerMatch = ({String? quote, bool superseded});
const AsyncAnswerMatch noAsyncAnswer = (quote: null, superseded: false);

/// Associate the first complete answer with the nearest preceding question.
/// The provider supplies no answer id. This is for display only.
AsyncAnswerMatch findAsyncAnswer(
  List<ChatEntry> entries,
  String itemId,
  Map<String, dynamic> input,
  List<Map<String, dynamic>> questions, {
  Iterable<String> pending = const [],
}) {
  if (questions.isEmpty) return noAsyncAnswer;
  // Another form may start with all the same titles. Its additional quotes
  // belong to that form, not to the last free-text answer on this card.
  final longerForms = <List<Map<String, dynamic>>>[];
  bool matches(String text) =>
      _parseAnswers(questions, text) != null &&
      !longerForms.any((form) => _parseAnswers(form, text) != null);
  var found = false;
  for (final entry in entries) {
    if (entry is UserChatEntry) {
      if (found &&
          entry.status != MessageStatus.failed &&
          matches(entry.text)) {
        return (quote: entry.text, superseded: false);
      }
      continue;
    }
    if (entry case ServerChatEntry(message: final AssistantServerMessage msg)) {
      for (final block in msg.message.content) {
        final List<Map<String, dynamic>> other;
        final bool isOwn;
        if (block case TextContent(asyncInput: final data?)) {
          isOwn = itemId.isEmpty
              ? identical(data, input)
              : (msg.messageUuid ?? msg.message.id) == itemId;
          other = requestUserInputQuestions(data);
        } else if (block is ToolUseContent &&
            isAsyncQuestionToolName(block.name)) {
          isOwn = block.id == itemId;
          other = [block.input];
        } else {
          continue;
        }
        if (isOwn) {
          found = true;
          continue;
        }
        if (other.length < questions.length ||
            questions.asMap().entries.any(
              (q) => q.value['question'] != other[q.key]['question'],
            )) {
          continue;
        }
        if (other.length > questions.length) {
          longerForms.add(other);
        } else if (found) {
          return (quote: null, superseded: true);
        }
      }
    }
  }
  return (
    quote: found ? pending.where(matches).firstOrNull : null,
    superseded: false,
  );
}

/// Unlike approvals, these questions have only single choices and literal
/// free text. In particular, "Other" may itself be the user's entire answer.
QuestionAnswerTranscript asyncQuestionTranscript(
  List<Map<String, dynamic>> questions,
  String? quote,
) {
  final answers = quote == null ? null : _parseAnswers(questions, quote);
  final rows = <AnsweredQuestion>[];
  for (final (i, question) in questions.indexed) {
    final answer = answers?[i];
    final options = [
      for (final option in question['options'] as List? ?? const [])
        AnsweredQuestionOption(
          label: option['label'] as String,
          selected: option['label'] == answer,
        ),
    ];
    rows.add(
      AnsweredQuestion(
        question: question['question'] as String,
        options: options,
        freeTextAnswer: options.any((option) => option.selected)
            ? null
            : answer,
      ),
    );
  }
  return QuestionAnswerTranscript(
    questions: rows,
    plainText: quote ?? rows.map((row) => row.question).join('\n\n'),
  );
}
