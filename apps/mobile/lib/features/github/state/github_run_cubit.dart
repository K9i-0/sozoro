import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:freezed_annotation/freezed_annotation.dart';

import '../../../models/messages.dart';
import '../../../services/bridge_service.dart';
import 'github_list_cubit.dart';
import 'github_list_state.dart';

part 'github_run_cubit.freezed.dart';

@freezed
abstract class GitHubRunState with _$GitHubRunState {
  const factory GitHubRunState({
    /// The list row, shown while the job details load.
    required GitHubWorkflowRunSummary summary,
    @Default(true) bool loading,
    GitHubWorkflowRunDetail? detail,
    GitHubFailure? failure,
  }) = _GitHubRunState;
}

/// Jobs and steps of one GitHub Actions workflow run.
class GitHubRunCubit extends Cubit<GitHubRunState> {
  final BridgeService _bridge;
  final String projectPath;
  final Duration _timeout;
  late final StreamSubscription<ServerMessage> _sub;
  late final StreamSubscription<BridgeConnectionState> _connectionSub;
  String? _requestId;
  Timer? _timer;

  GitHubRunCubit({
    required BridgeService bridge,
    required this.projectPath,
    required GitHubWorkflowRunSummary summary,
    Duration timeout = GitHubListCubit.requestTimeout,
  }) : _bridge = bridge,
       _timeout = timeout,
       super(GitHubRunState(summary: summary)) {
    _sub = _bridge.messages.listen(_onMessage);
    _connectionSub = _bridge.connectionStatus.listen((status) {
      final requestId = _requestId;
      if (requestId == null ||
          status == BridgeConnectionState.connected ||
          status == BridgeConnectionState.connecting) {
        return;
      }
      _fail(requestId, _disconnected);
    });
    load();
  }

  static const _disconnected = GitHubFailure(
    kind: GitHubFailureKind.disconnected,
  );

  int get runId => state.summary.id;

  void load() {
    _timer?.cancel();
    final requestId = _bridge.requestGitHubRun(
      projectPath: projectPath,
      runId: runId,
    );
    _requestId = requestId;
    _timer = Timer(
      _timeout,
      () => _fail(
        requestId,
        const GitHubFailure(kind: GitHubFailureKind.timeout),
      ),
    );
    emit(state.copyWith(loading: true, failure: null));
    if (!_bridge.isConnected) _fail(requestId, _disconnected);
  }

  void _onMessage(ServerMessage message) {
    final requestId = _requestId;
    if (requestId == null) return;
    switch (message) {
      case GitHubRunResultMessage():
        if (message.requestId != requestId ||
            message.projectPath != projectPath ||
            message.runId != runId) {
          return;
        }
        final error = message.error;
        final run = message.run;
        if (error != null || run == null) {
          _fail(
            requestId,
            error == null
                ? const GitHubFailure(kind: GitHubFailureKind.failed)
                : GitHubFailure.fromError(error),
          );
          return;
        }
        _settle();
        emit(
          state.copyWith(
            loading: false,
            detail: run,
            summary: run.summary,
            failure: null,
          ),
        );
      case ErrorMessage(
        errorCode: 'unsupported_message',
        message: 'github_run',
      ):
        _fail(
          requestId,
          const GitHubFailure(kind: GitHubFailureKind.unsupported),
        );
      case ErrorMessage(requestId: final id?, message: final text)
          when id == requestId:
        _fail(
          requestId,
          GitHubFailure(kind: GitHubFailureKind.failed, message: text),
        );
      default:
        break;
    }
  }

  void _settle() {
    _timer?.cancel();
    _timer = null;
    _requestId = null;
  }

  void _fail(String requestId, GitHubFailure failure) {
    if (_requestId != requestId) return;
    _settle();
    if (isClosed) return;
    emit(state.copyWith(loading: false, failure: failure));
  }

  @override
  Future<void> close() async {
    _settle();
    await _sub.cancel();
    await _connectionSub.cancel();
    return super.close();
  }
}
