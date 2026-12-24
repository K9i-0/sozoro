part of 'bot_cubit.dart';

/// A snapshot of exactly what the user reviewed. Never resolve a selection by
/// position, worker name, or tool id alone (different runtimes reuse ids).
class WorkerApproval {
  WorkerApproval._(
    this.botId,
    this.worker,
    this.session,
    this.request,
    this._generation,
    this._epoch,
  );
  final String botId;
  final BotSource worker;
  final SessionInfo session;
  final PermissionRequestMessage request;
  final int _generation, _epoch;

  String get name {
    final live = session.name?.trim();
    return live == null || live.isEmpty ? worker.name : live;
  }

  bool matches(WorkerApproval other) =>
      _generation == other._generation &&
      _epoch == other._epoch &&
      botId == other.botId &&
      worker.id == other.worker.id &&
      worker.provider == other.worker.provider &&
      worker.conversationId == other.worker.conversationId &&
      worker.projectId == other.worker.projectId &&
      session.botOrigin?.operationId == other.session.botOrigin?.operationId &&
      session.projectPath == other.session.projectPath &&
      session.worktreePath == other.session.worktreePath &&
      request.toolUseId == other.request.toolUseId &&
      request.toolName == other.request.toolName &&
      const DeepCollectionEquality().equals(
        request.input,
        other.request.input,
      ) &&
      const DeepCollectionEquality().equals(
        request.autoReview?.raw,
        other.request.autoReview?.raw,
      );
}

enum WorkerDecision { approve, reject, answer }

extension BotWorkerApprovals on BotCubit {
  List<WorkerApproval> workerApprovals(String botId) {
    final live = bridge;
    final thread = state.threads[botId];
    final bot = state.bot(botId);
    if (isClosed ||
        live is! BridgeService ||
        !live.isConnected ||
        !state.ready ||
        !state.loaded ||
        thread == null ||
        bot == null ||
        thread.bot.id != botId ||
        thread.bot.version != bot.version) {
      return const [];
    }
    final sessions = {for (final s in live.sessions) s.id: s};
    final result = <WorkerApproval>[];
    for (final target in thread.targets) {
      if (!target.owned ||
          target.id.isEmpty ||
          !const {'codex', 'antigravity', 'claude'}.contains(target.provider) ||
          !bot.projectIds.contains(target.projectId)) {
        continue;
      }
      final session = sessions[target.id];
      final origin = session?.botOrigin;
      final request = session?.pendingPermission;
      if (session == null ||
          request == null ||
          request.toolUseId.isEmpty ||
          origin == null ||
          origin.deleted ||
          origin.botId != botId ||
          session.provider != target.provider ||
          session.claudeSessionId != target.conversationId ||
          (session.workspace?.projectId != null &&
              session.workspace?.projectId != target.projectId) ||
          (session.status != 'waiting_approval' &&
              !(request.toolName == 'AskUserQuestion' &&
                  request.input['isBlocking'] == false)) ||
          live.respondedToolUseIds(session.id).contains(request.toolUseId)) {
        continue;
      }
      result.add(
        WorkerApproval._(
          botId,
          target,
          session,
          request,
          _generation,
          live.connectionEpoch,
        ),
      );
    }
    return result;
  }

  /// This is the app user's decision, never a Bot command or chat message.
  bool respondToWorker(
    WorkerApproval reviewed,
    WorkerDecision decision, {
    String? answer,
  }) {
    final live = bridge;
    if (live is! BridgeService ||
        !workerApprovals(reviewed.botId).any(reviewed.matches)) {
      return false;
    }
    final request = reviewed.request;
    final sessionId = reviewed.worker.id;
    final id = request.toolUseId;
    if (request.isToolSuggestion) return false;
    final response = switch (decision) {
      WorkerDecision.answer when request.usesAskUserUi && answer != null =>
        ClientMessage.answer(id, answer, sessionId: sessionId),
      WorkerDecision.approve
          when !request.usesAskUserUi && request.canApprove =>
        ClientMessage.approve(id, sessionId: sessionId),
      WorkerDecision.reject when !request.usesAskUserUi && request.canDecline =>
        ClientMessage.reject(id, sessionId: sessionId),
      _ => null,
    };
    return response != null && live.sendLiveToolResponse(response);
  }
}
