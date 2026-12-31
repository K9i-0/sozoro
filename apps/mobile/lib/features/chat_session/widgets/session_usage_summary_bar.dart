import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../../models/messages.dart';
import '../../claude_session/widgets/usage_summary_bar.dart';
import '../state/chat_session_cubit.dart';

/// [UsageSummaryBar] with the usage of the session in [ChatSessionCubit].
class SessionUsageSummaryBar extends StatelessWidget {
  const SessionUsageSummaryBar({super.key});

  @override
  Widget build(BuildContext context) {
    final data = context
        .select<
          ChatSessionCubit,
          ({
            List<ChatEntry> entries,
            double totalCost,
            Duration? totalDuration,
            AcpContextUsage? contextUsage,
            SessionCost? cost,
            double? aiCredits,
          })
        >(
          (cubit) => (
            entries: cubit.state.entries,
            // Only the loaded messages, so not next to what the Bridge says.
            totalCost: cubit.state.sessionUsage == null
                ? cubit.state.totalCost
                : 0,
            totalDuration: cubit.state.totalDuration,
            contextUsage:
                cubit.state.acpSettings?.contextUsage ??
                cubit.state.sessionUsage?.contextUsage,
            cost: cubit.state.sessionUsage?.cost,
            aiCredits: cubit.state.acpSettings?.aiCredits,
          ),
        );
    final tokenUsage = _collectTokenUsage(data.entries);
    final toolUsage = _collectToolUsage(data.entries);
    return UsageSummaryBar(
      totalCost: data.totalCost,
      totalDuration: data.totalDuration,
      inputTokens: tokenUsage.inputTokens,
      cachedInputTokens: tokenUsage.cachedInputTokens,
      outputTokens: tokenUsage.outputTokens,
      thoughtTokens: tokenUsage.thoughtTokens,
      toolCalls: toolUsage.toolCalls,
      fileEdits: toolUsage.fileEdits,
      contextUsed: data.contextUsage?.used,
      contextSize: data.contextUsage?.size,
      cost: data.cost,
      aiCredits: data.aiCredits,
    );
  }
}

({int inputTokens, int cachedInputTokens, int outputTokens, int thoughtTokens})
_collectTokenUsage(List<ChatEntry> entries) {
  var inputTokens = 0;
  var cachedInputTokens = 0;
  var outputTokens = 0;
  var thoughtTokens = 0;

  for (final entry in entries) {
    if (entry is! ServerChatEntry) continue;
    final msg = entry.message;
    if (msg is! ResultMessage) continue;
    inputTokens += msg.inputTokens ?? 0;
    cachedInputTokens += msg.cachedInputTokens ?? 0;
    outputTokens += msg.outputTokens ?? 0;
    thoughtTokens += msg.thoughtTokens ?? 0;
  }

  return (
    inputTokens: inputTokens,
    cachedInputTokens: cachedInputTokens,
    outputTokens: outputTokens,
    thoughtTokens: thoughtTokens,
  );
}

({int toolCalls, int fileEdits}) _collectToolUsage(List<ChatEntry> entries) {
  var toolCalls = 0;
  var fileEdits = 0;

  for (final entry in entries) {
    if (entry is! ServerChatEntry) continue;
    final msg = entry.message;
    if (msg is! ResultMessage) continue;
    toolCalls += msg.toolCalls ?? 0;
    fileEdits += msg.fileEdits ?? 0;
  }

  return (toolCalls: toolCalls, fileEdits: fileEdits);
}
