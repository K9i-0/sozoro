import 'package:freezed_annotation/freezed_annotation.dart';

import '../../../models/messages.dart';

part 'terminal_state.freezed.dart';

enum TerminalFailureKind {
  unsupportedBridge,
  disabled,
  unavailable,
  notAllowed,
  limitReached,
  disconnected,
  failed,
}

enum TerminalModifierMode { off, armed, locked }

@freezed
abstract class TerminalState with _$TerminalState {
  const factory TerminalState({
    String? projectPath,
    String? sessionId,
    @Default(<TerminalSummary>[]) List<TerminalSummary> terminals,
    String? activeTerminalId,
    @Default(false) bool isLoading,
    @Default(false) bool isOpening,
    TerminalFailureKind? failureKind,
    String? errorMessage,
    @Default(TerminalModifierMode.off) TerminalModifierMode ctrlMode,
    @Default(TerminalModifierMode.off) TerminalModifierMode altMode,
  }) = _TerminalState;
}
