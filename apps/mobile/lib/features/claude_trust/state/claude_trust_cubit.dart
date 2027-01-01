import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:freezed_annotation/freezed_annotation.dart';

import '../../../models/claude_project_trust.dart';
import '../../../models/messages.dart';
import '../../../services/bridge_service.dart';

part 'claude_trust_cubit.freezed.dart';

/// Sends the message [build] makes for a new request id and waits for its
/// answer. Null when the Bridge does not answer in time, or when [epoch] is no
/// longer the current connection: then nothing is sent, or its answer is not
/// taken from another Bridge.
Future<ClaudeProjectTrustMessage?> requestClaudeProjectTrust(
  BridgeService bridge,
  ClientMessage Function(String requestId) build, {
  required int epoch,
  required Duration timeout,
}) async {
  final requestId = bridge.createProjectRequestId('claude-trust');
  final answer = Completer<ClaudeProjectTrustMessage?>();
  final subscription = bridge.messages.listen((message) {
    if (answer.isCompleted || bridge.connectionEpoch != epoch) return;
    switch (message) {
      case ClaudeProjectTrustMessage() when message.requestId == requestId:
        answer.complete(message);
      case ErrorMessage(requestId: final id, message: final error)
          when id == requestId:
        answer.complete(
          ClaudeProjectTrustMessage(requestId: requestId, error: error),
        );
      default:
    }
  });
  try {
    if (!bridge.sendOnConnection(build(requestId), epoch: epoch)) return null;
    return await answer.future.timeout(timeout, onTimeout: () => null);
  } finally {
    unawaited(subscription.cancel());
  }
}

enum ClaudeTrustFailure {
  /// The files changed after they were shown; the state has the new review.
  contentChanged,
  noResponse,

  /// The review came over a connection that is gone, maybe of another Bridge.
  connectionChanged,

  /// The Bridge gave a reason, in [ClaudeTrustViewState.errorDetail].
  refused,
}

@freezed
abstract class ClaudeTrustViewState with _$ClaudeTrustViewState {
  const factory ClaudeTrustViewState({
    required ClaudeProjectReview review,
    @Default(false) bool busy,
    ClaudeTrustFailure? failure,
    String? errorDetail,

    /// The project is trusted now.
    @Default(false) bool trusted,

    /// The running session already uses the project settings.
    @Default(false) bool reloaded,
  }) = _ClaudeTrustViewState;
}

/// Shows one review and records the user's approval of it.
class ClaudeTrustCubit extends Cubit<ClaudeTrustViewState> {
  ClaudeTrustCubit({
    required this.bridge,
    required this.target,
    required this.epoch,
    required ClaudeProjectReview review,
  }) : super(ClaudeTrustViewState(review: review));

  final BridgeService bridge;
  final ClaudeTrustTarget target;

  /// The [BridgeService.connectionEpoch] the review was received on.
  final int epoch;

  Future<void> trust() async {
    if (state.busy || state.trusted || !state.review.canTrust) return;
    final review = state.review;
    emit(ClaudeTrustViewState(review: review, busy: true));
    final answer = await requestClaudeProjectTrust(
      bridge,
      (requestId) => ClientMessage.trustClaudeProject(
        target,
        fingerprint: review.fingerprint,
        requestId: requestId,
      ),
      epoch: epoch,
      timeout: const Duration(seconds: 15),
    );
    if (isClosed) return;
    final current = answer?.review;
    emit(switch (answer) {
      null => ClaudeTrustViewState(
        review: review,
        failure: bridge.isConnected && bridge.connectionEpoch == epoch
            ? ClaudeTrustFailure.noResponse
            : ClaudeTrustFailure.connectionChanged,
      ),
      _ when current == null => ClaudeTrustViewState(
        review: review,
        failure: ClaudeTrustFailure.refused,
        errorDetail: answer.error,
      ),
      _ when current.state == ClaudeTrustState.trusted => ClaudeTrustViewState(
        review: review,
        trusted: true,
        reloaded: answer.reloaded,
      ),
      _ => ClaudeTrustViewState(
        review: current,
        failure: ClaudeTrustFailure.contentChanged,
      ),
    });
  }
}
