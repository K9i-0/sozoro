import 'package:freezed_annotation/freezed_annotation.dart';

import '../../../models/messages.dart';

part 'antigravity_permissions_state.freezed.dart';

/// Why Antigravity shared permission rules could not be loaded.
enum AntigravityPermissionsFailure {
  /// The connected Bridge predates `get_antigravity_permissions`.
  unsupported,

  /// No Bridge is connected, or the connection was lost.
  disconnected,

  /// The Bridge did not answer in time.
  timeout,

  /// Any other failure; see [AntigravityPermissionsState.failureMessage].
  failed,
}

@freezed
abstract class AntigravityPermissionsState with _$AntigravityPermissionsState {
  const factory AntigravityPermissionsState({
    @Default(true) bool loading,
    @Default(false) bool mutating,
    String? configPath,
    @Default(AntigravityPermissionLists())
    AntigravityPermissionLists permissions,
    @Default([]) List<AntigravityApprovalHistoryItem> history,
    AntigravityPermissionsFailure? failure,
    @Default('') String failureMessage,
    String? actionError,
    String? lastMutationSummary,
  }) = _AntigravityPermissionsState;
}
