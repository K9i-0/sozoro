import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../models/messages.dart';
import '../../../services/bridge_service.dart';
import 'antigravity_permissions_state.dart';

/// Loads and mutates shared Antigravity permission rules
/// (`~/.gemini/config/config.json`) and Bridge approval history.
class AntigravityPermissionsCubit extends Cubit<AntigravityPermissionsState> {
  static const requestTimeout = Duration(seconds: 20);

  final BridgeService bridge;
  final String? sessionId;
  final Duration timeout;

  String? _requestId;
  bool _pendingIsMutation = false;
  String? _pendingMutationSummary;
  Timer? _timer;
  late final StreamSubscription<ServerMessage> _sub;
  late final StreamSubscription<BridgeConnectionState> _connectionSub;

  AntigravityPermissionsCubit({
    required this.bridge,
    this.sessionId,
    this.timeout = requestTimeout,
  }) : super(const AntigravityPermissionsState()) {
    _sub = bridge.messages.listen(_onMessage);
    _connectionSub = bridge.connectionStatus.listen((status) {
      if (status == BridgeConnectionState.connected ||
          status == BridgeConnectionState.connecting) {
        return;
      }
      _fail(AntigravityPermissionsFailure.disconnected);
    });
    load();
  }

  void load() {
    _timer?.cancel();
    _pendingIsMutation = false;
    _pendingMutationSummary = null;
    emit(
      state.copyWith(
        loading: true,
        mutating: false,
        failure: null,
        failureMessage: '',
        actionError: null,
        lastMutationSummary: null,
      ),
    );
    if (!bridge.isConnected) {
      _requestId = null;
      emit(
        state.copyWith(
          loading: false,
          failure: AntigravityPermissionsFailure.disconnected,
        ),
      );
      return;
    }
    _requestId = bridge.requestAntigravityPermissions(sessionId: sessionId);
    _timer = Timer(timeout, () => _fail(AntigravityPermissionsFailure.timeout));
  }

  void addRule(AntigravityPermissionListType list, String rule) {
    final trimmed = rule.trim();
    if (trimmed.isEmpty || state.mutating) return;
    _startMutation(
      summary: trimmed,
      send: () => bridge.updateAntigravityPermission(
        action: 'add',
        list: list,
        rule: trimmed,
        sessionId: sessionId,
      ),
    );
  }

  void removeRule(AntigravityPermissionListType list, String rule) {
    final trimmed = rule.trim();
    if (trimmed.isEmpty || state.mutating) return;
    _startMutation(
      summary: null,
      send: () => bridge.updateAntigravityPermission(
        action: 'remove',
        list: list,
        rule: trimmed,
        sessionId: sessionId,
      ),
    );
  }

  void dismissHistory(String id) {
    if (id.isEmpty || state.mutating) return;
    _startMutation(
      summary: null,
      send: () => bridge.dismissAntigravityApprovalHistory(
        id: id,
        sessionId: sessionId,
      ),
    );
  }

  void clearHistory() {
    if (state.mutating) return;
    _startMutation(
      summary: null,
      send: () => bridge.dismissAntigravityApprovalHistory(
        clearAll: true,
        sessionId: sessionId,
      ),
    );
  }

  void clearActionFeedback() {
    if (state.actionError == null && state.lastMutationSummary == null) return;
    emit(state.copyWith(actionError: null, lastMutationSummary: null));
  }

  void _startMutation({
    required String? summary,
    required String Function() send,
  }) {
    _timer?.cancel();
    if (!bridge.isConnected) {
      emit(
        state.copyWith(
          mutating: false,
          failure: AntigravityPermissionsFailure.disconnected,
        ),
      );
      return;
    }
    _pendingIsMutation = true;
    _pendingMutationSummary = summary;
    emit(
      state.copyWith(
        mutating: true,
        actionError: null,
        lastMutationSummary: null,
      ),
    );
    _requestId = send();
    _timer = Timer(timeout, () => _fail(AntigravityPermissionsFailure.timeout));
  }

  void _onMessage(ServerMessage message) {
    switch (message) {
      case ErrorMessage(errorCode: 'unsupported_message', message: final text)
          when text == 'get_antigravity_permissions' ||
              text == 'update_antigravity_permission' ||
              text == 'dismiss_antigravity_approval_history':
        _fail(AntigravityPermissionsFailure.unsupported);
      case ErrorMessage(:final requestId?, message: final text)
          when requestId == _requestId:
        _fail(AntigravityPermissionsFailure.failed, text);
      case AntigravityPermissionsMessage(:final requestId, :final error?)
          when requestId == _requestId:
        _fail(AntigravityPermissionsFailure.failed, error);
      case AntigravityPermissionsMessage(
            :final requestId,
            :final configPath,
            :final permissions,
            :final history,
          )
          when requestId == _requestId:
        _timer?.cancel();
        _requestId = null;
        final summary = _pendingIsMutation ? _pendingMutationSummary : null;
        _pendingIsMutation = false;
        _pendingMutationSummary = null;
        if (isClosed) return;
        emit(
          state.copyWith(
            loading: false,
            mutating: false,
            configPath: configPath ?? state.configPath,
            permissions: permissions ?? state.permissions,
            history: history ?? state.history,
            failure: null,
            failureMessage: '',
            actionError: null,
            lastMutationSummary: summary,
          ),
        );
      default:
    }
  }

  void _fail(AntigravityPermissionsFailure failure, [String message = '']) {
    if (_requestId == null) return;
    _timer?.cancel();
    _requestId = null;
    final wasMutation = _pendingIsMutation;
    _pendingIsMutation = false;
    _pendingMutationSummary = null;
    if (isClosed) return;
    if (wasMutation &&
        failure == AntigravityPermissionsFailure.failed &&
        !state.loading) {
      // Keep the loaded rules visible and surface the mutation error inline.
      emit(
        state.copyWith(
          mutating: false,
          actionError: message.isEmpty ? 'Failed to update rule.' : message,
          lastMutationSummary: null,
        ),
      );
      return;
    }
    emit(
      state.copyWith(
        loading: false,
        mutating: false,
        failure: failure,
        failureMessage: message,
        lastMutationSummary: null,
      ),
    );
  }

  @override
  Future<void> close() async {
    await _sub.cancel();
    await _connectionSub.cancel();
    _timer?.cancel();
    return super.close();
  }
}
