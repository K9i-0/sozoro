import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:xterm2/xterm.dart' hide TerminalState;

import '../../../models/messages.dart';
import '../../../services/bridge_service.dart';
import 'terminal_state.dart';

const _terminalWireMessageTypes = <String>{
  'terminal_list',
  'terminal_open',
  'terminal_attach',
  'terminal_detach',
  'terminal_input',
  'terminal_resize',
  'terminal_close',
};

/// Minimal gateway over [BridgeService] so [TerminalCubit] can be unit tested
/// without mocking WebSockets.
abstract class TerminalBridgeGateway {
  Stream<ServerMessage> get messages;
  Stream<BridgeConnectionState> get connectionStatus;
  bool get isConnected;
  bool get supportsTerminal;
  String? get bridgeVersion;
  void send(ClientMessage message);
}

class BridgeServiceTerminalGateway implements TerminalBridgeGateway {
  BridgeServiceTerminalGateway(this._bridge);

  final BridgeService _bridge;

  @override
  Stream<ServerMessage> get messages => _bridge.messages;

  @override
  Stream<BridgeConnectionState> get connectionStatus =>
      _bridge.connectionStatus;

  @override
  bool get isConnected => _bridge.isConnected;

  @override
  bool get supportsTerminal => _bridge.supportsTerminal;

  @override
  String? get bridgeVersion => _bridge.bridgeVersion;

  @override
  void send(ClientMessage message) => _bridge.send(message);
}

/// Applies mobile virtual modifier state (`Ctrl` / `Alt`) to text input.
String applyTerminalModifiers(
  String text, {
  required bool ctrl,
  required bool alt,
}) {
  if (!ctrl && !alt) return text;
  if (text.isEmpty) return text;

  final buffer = StringBuffer();
  for (final codeUnit in text.codeUnits) {
    var mapped = codeUnit;
    if (ctrl) {
      if (codeUnit >= 0x61 && codeUnit <= 0x7A) {
        // 'a'..'z' -> 0x01..0x1A
        mapped = codeUnit - 0x60;
      } else if (codeUnit >= 0x40 && codeUnit <= 0x5F) {
        // '@'..'_' -> 0x00..0x1F
        mapped = codeUnit - 0x40;
      } else if (codeUnit == 0x20) {
        mapped = 0x00;
      } else if (codeUnit == 0x3F) {
        mapped = 0x7F;
      }
    }
    if (alt) {
      buffer.writeCharCode(0x1B);
    }
    buffer.writeCharCode(mapped);
  }
  return buffer.toString();
}

TerminalFailureKind terminalFailureFromCode(String? code) {
  return switch (code) {
    'terminal_disabled' => TerminalFailureKind.disabled,
    'terminal_unavailable' => TerminalFailureKind.unavailable,
    'terminal_not_allowed' => TerminalFailureKind.notAllowed,
    'terminal_limit_reached' => TerminalFailureKind.limitReached,
    _ => TerminalFailureKind.failed,
  };
}

class TerminalCubit extends Cubit<TerminalState> {
  TerminalCubit({
    required this._gateway,
    String? projectPath,
    String? sessionId,
  }) : super(TerminalState(projectPath: projectPath, sessionId: sessionId)) {
    _messageSub = _gateway.messages.listen(_onServerMessage);
    _connectionSub = _gateway.connectionStatus.listen(_onConnectionChanged);
  }

  factory TerminalCubit.fromBridge(
    BridgeService bridge, {
    String? projectPath,
    String? sessionId,
  }) {
    return TerminalCubit(
      gateway: BridgeServiceTerminalGateway(bridge),
      projectPath: projectPath,
      sessionId: sessionId,
    );
  }

  final TerminalBridgeGateway _gateway;
  final Map<String, Terminal> _terminals = {};
  final Map<String, ({int cols, int rows})> _lastSentSizes = {};
  final Set<String> _attachedIds = {};

  StreamSubscription<ServerMessage>? _messageSub;
  StreamSubscription<BridgeConnectionState>? _connectionSub;
  int _requestSeq = 0;
  String? _pendingListRequestId;
  String? _pendingOpenRequestId;
  String? _pendingAttachRequestId;
  String? _pendingCloseRequestId;
  int _viewportCols = 80;
  int _viewportRows = 24;
  bool _autoOpenIfEmpty = false;
  bool _suppressOutputModifierTransform = false;

  Terminal? get activeTerminal {
    final id = state.activeTerminalId;
    if (id == null) return null;
    return _terminals[id];
  }

  TerminalSummary? get activeSummary {
    final id = state.activeTerminalId;
    if (id == null) return null;
    for (final item in state.terminals) {
      if (item.terminalId == id) return item;
    }
    return null;
  }

  String _nextRequestId(String prefix) {
    _requestSeq += 1;
    return 'term_${prefix}_${DateTime.now().microsecondsSinceEpoch}_$_requestSeq';
  }

  void updateViewportSize(int cols, int rows) {
    final safeCols = cols.clamp(2, 500);
    final safeRows = rows.clamp(1, 200);
    _viewportCols = safeCols;
    _viewportRows = safeRows;
  }

  void updateContext({String? projectPath, String? sessionId}) {
    if (projectPath == state.projectPath && sessionId == state.sessionId) {
      return;
    }
    emit(state.copyWith(projectPath: projectPath, sessionId: sessionId));
  }

  bool _guardBridgeReady() {
    if (!_gateway.isConnected) {
      emit(
        state.copyWith(
          isLoading: false,
          isOpening: false,
          failureKind: TerminalFailureKind.disconnected,
          errorMessage: null,
        ),
      );
      return false;
    }
    if (_gateway.bridgeVersion != null && !_gateway.supportsTerminal) {
      emit(
        state.copyWith(
          isLoading: false,
          isOpening: false,
          failureKind: TerminalFailureKind.unsupportedBridge,
          errorMessage: null,
        ),
      );
      return false;
    }
    return true;
  }

  /// Loads existing terminals for the current project (or all when no project
  /// is selected) and automatically attaches or opens one when empty.
  void loadOrOpen({bool autoOpenIfEmpty = true}) {
    if (!_guardBridgeReady()) return;
    _autoOpenIfEmpty = autoOpenIfEmpty;
    final requestId = _nextRequestId('list');
    _pendingListRequestId = requestId;
    emit(
      state.copyWith(isLoading: true, failureKind: null, errorMessage: null),
    );
    _gateway.send(
      ClientMessage.terminalList(
        requestId: requestId,
        projectPath: state.projectPath,
      ),
    );
  }

  void openNewTerminal({String? projectPath}) {
    if (!_guardBridgeReady()) return;
    final requestId = _nextRequestId('open');
    _pendingOpenRequestId = requestId;
    emit(
      state.copyWith(isOpening: true, failureKind: null, errorMessage: null),
    );
    _gateway.send(
      ClientMessage.terminalOpen(
        requestId: requestId,
        projectPath: projectPath ?? state.projectPath,
        sessionId: state.sessionId,
        cols: _viewportCols,
        rows: _viewportRows,
      ),
    );
  }

  void selectTerminal(String terminalId) {
    if (!_guardBridgeReady()) return;
    final alreadyActive =
        state.activeTerminalId == terminalId &&
        _attachedIds.contains(terminalId);
    if (alreadyActive && _terminals.containsKey(terminalId)) {
      return;
    }
    final requestId = _nextRequestId('attach');
    _pendingAttachRequestId = requestId;
    emit(
      state.copyWith(
        activeTerminalId: terminalId,
        isLoading: true,
        failureKind: null,
        errorMessage: null,
      ),
    );
    _gateway.send(
      ClientMessage.terminalAttach(
        requestId: requestId,
        terminalId: terminalId,
        cols: _viewportCols,
        rows: _viewportRows,
      ),
    );
  }

  void closeTerminal(String terminalId) {
    if (!_gateway.isConnected) return;
    final requestId = _nextRequestId('close');
    _pendingCloseRequestId = requestId;
    _gateway.send(
      ClientMessage.terminalClose(requestId: requestId, terminalId: terminalId),
    );
  }

  void restartActiveTerminal() {
    final current = activeSummary;
    final cwd = current?.cwd ?? state.projectPath;
    if (current != null && current.exited) {
      closeTerminal(current.terminalId);
    }
    openNewTerminal(projectPath: cwd);
  }

  void toggleCtrl() {
    final next = switch (state.ctrlMode) {
      TerminalModifierMode.off => TerminalModifierMode.armed,
      TerminalModifierMode.armed => TerminalModifierMode.locked,
      TerminalModifierMode.locked => TerminalModifierMode.off,
    };
    emit(state.copyWith(ctrlMode: next));
  }

  void toggleAlt() {
    final next = switch (state.altMode) {
      TerminalModifierMode.off => TerminalModifierMode.armed,
      TerminalModifierMode.armed => TerminalModifierMode.locked,
      TerminalModifierMode.locked => TerminalModifierMode.off,
    };
    emit(state.copyWith(altMode: next));
  }

  void _consumeArmedModifiers() {
    final nextCtrl = state.ctrlMode == TerminalModifierMode.armed
        ? TerminalModifierMode.off
        : state.ctrlMode;
    final nextAlt = state.altMode == TerminalModifierMode.armed
        ? TerminalModifierMode.off
        : state.altMode;
    if (nextCtrl != state.ctrlMode || nextAlt != state.altMode) {
      emit(state.copyWith(ctrlMode: nextCtrl, altMode: nextAlt));
    }
  }

  void sendVirtualKey(TerminalKey key) {
    final term = activeTerminal;
    if (term == null) return;
    final ctrl = state.ctrlMode != TerminalModifierMode.off;
    final alt = state.altMode != TerminalModifierMode.off;
    _suppressOutputModifierTransform = true;
    try {
      term.keyInput(key, ctrl: ctrl, alt: alt);
    } finally {
      _suppressOutputModifierTransform = false;
    }
    _consumeArmedModifiers();
  }

  void sendRawText(String text) {
    final id = state.activeTerminalId;
    if (id == null || !_gateway.isConnected) return;
    final transformed = applyTerminalModifiers(
      text,
      ctrl: state.ctrlMode != TerminalModifierMode.off,
      alt: state.altMode != TerminalModifierMode.off,
    );
    _gateway.send(
      ClientMessage.terminalInput(terminalId: id, data: transformed),
    );
    _consumeArmedModifiers();
  }

  void sendControlChar(String char) {
    final id = state.activeTerminalId;
    if (id == null || !_gateway.isConnected || char.isEmpty) return;
    final data = applyTerminalModifiers(char[0], ctrl: true, alt: false);
    _gateway.send(ClientMessage.terminalInput(terminalId: id, data: data));
    _consumeArmedModifiers();
  }

  Terminal _createTerminalInstance(String terminalId) {
    final term = Terminal(maxLines: 10000);
    term.onOutput = (data) {
      if (!_gateway.isConnected) return;
      final ctrl = state.ctrlMode != TerminalModifierMode.off;
      final alt = state.altMode != TerminalModifierMode.off;
      final shouldTransform =
          !_suppressOutputModifierTransform &&
          (ctrl || alt) &&
          !data.startsWith('\x1b');
      final payload = shouldTransform
          ? applyTerminalModifiers(data, ctrl: ctrl, alt: alt)
          : data;
      _gateway.send(
        ClientMessage.terminalInput(terminalId: terminalId, data: payload),
      );
      if (shouldTransform) {
        _consumeArmedModifiers();
      }
    };
    term.onResize = (w, h, pw, ph) {
      updateViewportSize(w, h);
      if (!_gateway.isConnected) return;
      final previous = _lastSentSizes[terminalId];
      if (previous != null && previous.cols == w && previous.rows == h) return;
      _lastSentSizes[terminalId] = (cols: w, rows: h);
      _gateway.send(
        ClientMessage.terminalResize(terminalId: terminalId, cols: w, rows: h),
      );
    };
    return term;
  }

  void _onConnectionChanged(BridgeConnectionState connection) {
    if (isClosed) return;
    if (connection == BridgeConnectionState.connected) {
      if (state.activeTerminalId != null) {
        // Re-attach the active terminal after reconnect to replay missed output.
        _attachedIds.clear();
        selectTerminal(state.activeTerminalId!);
      } else if (state.failureKind == TerminalFailureKind.disconnected) {
        loadOrOpen(autoOpenIfEmpty: true);
      }
      return;
    }
    if (connection == BridgeConnectionState.disconnected) {
      _pendingListRequestId = null;
      _pendingOpenRequestId = null;
      _pendingAttachRequestId = null;
      _pendingCloseRequestId = null;
      _attachedIds.clear();
      emit(
        state.copyWith(
          isLoading: false,
          isOpening: false,
          failureKind: TerminalFailureKind.disconnected,
        ),
      );
    }
  }

  void _onServerMessage(ServerMessage message) {
    if (isClosed) return;
    switch (message) {
      case ErrorMessage(:final errorCode, :final message)
          when errorCode == 'unsupported_message' &&
              _terminalWireMessageTypes.contains(message):
        _pendingListRequestId = null;
        _pendingOpenRequestId = null;
        _pendingAttachRequestId = null;
        _pendingCloseRequestId = null;
        emit(
          state.copyWith(
            isLoading: false,
            isOpening: false,
            failureKind: TerminalFailureKind.unsupportedBridge,
            errorMessage: null,
          ),
        );
      case TerminalListResultMessage():
        _handleListResult(message);
      case TerminalOpenResultMessage():
        _handleOpenResult(message);
      case TerminalAttachResultMessage():
        _handleAttachResult(message);
      case TerminalOutputMessage():
        _terminals[message.terminalId]?.write(message.data);
      case TerminalExitMessage():
        _handleExit(message);
      case TerminalCloseResultMessage():
        _handleCloseResult(message);
      default:
        break;
    }
  }

  void _handleListResult(TerminalListResultMessage msg) {
    if (msg.requestId != _pendingListRequestId) return;
    _pendingListRequestId = null;
    if (msg.error != null || msg.errorCode != null) {
      emit(
        state.copyWith(
          isLoading: false,
          failureKind: terminalFailureFromCode(msg.errorCode),
          errorMessage: msg.error,
        ),
      );
      return;
    }

    final list = msg.terminals;
    emit(state.copyWith(terminals: list, isLoading: false));

    if (list.isEmpty) {
      if (_autoOpenIfEmpty) {
        openNewTerminal();
      }
      return;
    }

    final activeExists =
        state.activeTerminalId != null &&
        list.any((t) => t.terminalId == state.activeTerminalId);
    final target = activeExists
        ? state.activeTerminalId!
        : (list
              .firstWhere((t) => !t.exited, orElse: () => list.first)
              .terminalId);
    selectTerminal(target);
  }

  void _handleOpenResult(TerminalOpenResultMessage msg) {
    if (msg.requestId != _pendingOpenRequestId) return;
    _pendingOpenRequestId = null;
    final terminal = msg.terminal;
    if (msg.error != null || msg.errorCode != null || terminal == null) {
      emit(
        state.copyWith(
          isOpening: false,
          isLoading: false,
          failureKind: terminalFailureFromCode(msg.errorCode),
          errorMessage: msg.error,
        ),
      );
      return;
    }

    _terminals[terminal.terminalId] = _createTerminalInstance(
      terminal.terminalId,
    );
    _attachedIds.add(terminal.terminalId);
    _lastSentSizes[terminal.terminalId] = (
      cols: terminal.cols,
      rows: terminal.rows,
    );
    final updated = [
      ...state.terminals.where((t) => t.terminalId != terminal.terminalId),
      terminal,
    ];
    emit(
      state.copyWith(
        terminals: updated,
        activeTerminalId: terminal.terminalId,
        isOpening: false,
        isLoading: false,
        failureKind: null,
        errorMessage: null,
      ),
    );
  }

  void _handleAttachResult(TerminalAttachResultMessage msg) {
    if (msg.requestId != _pendingAttachRequestId) return;
    _pendingAttachRequestId = null;
    final summary = msg.terminal;
    if (msg.error != null || msg.errorCode != null || summary == null) {
      if (msg.errorCode == 'terminal_not_found') {
        final remaining = state.terminals
            .where((t) => t.terminalId != msg.terminalId)
            .toList();
        _terminals.remove(msg.terminalId);
        _attachedIds.remove(msg.terminalId);
        emit(
          state.copyWith(
            terminals: remaining,
            activeTerminalId: remaining.isEmpty
                ? null
                : remaining.first.terminalId,
            isLoading: false,
          ),
        );
        if (remaining.isEmpty) {
          openNewTerminal();
        } else {
          selectTerminal(remaining.first.terminalId);
        }
        return;
      }
      emit(
        state.copyWith(
          isLoading: false,
          failureKind: terminalFailureFromCode(msg.errorCode),
          errorMessage: msg.error,
        ),
      );
      return;
    }

    final term = _createTerminalInstance(summary.terminalId);
    final replay = msg.replayData;
    if (replay != null && replay.isNotEmpty) {
      term.write(replay);
    }
    _terminals[summary.terminalId] = term;
    _attachedIds.add(summary.terminalId);
    _lastSentSizes[summary.terminalId] = (
      cols: summary.cols,
      rows: summary.rows,
    );

    final updated = [
      for (final item in state.terminals)
        if (item.terminalId == summary.terminalId) summary else item,
      if (!state.terminals.any((t) => t.terminalId == summary.terminalId))
        summary,
    ];
    emit(
      state.copyWith(
        terminals: updated,
        activeTerminalId: summary.terminalId,
        isLoading: false,
        failureKind: null,
        errorMessage: null,
      ),
    );
  }

  void _handleExit(TerminalExitMessage msg) {
    final term = _terminals[msg.terminalId];
    if (term != null) {
      final codeSuffix = msg.exitCode != null ? ' (code ${msg.exitCode})' : '';
      term.write('\r\n\x1b[90m[Process exited$codeSuffix]\x1b[0m\r\n');
    }
    final updated = [
      for (final item in state.terminals)
        if (item.terminalId == msg.terminalId)
          item.copyWith(exited: true, exitCode: msg.exitCode)
        else
          item,
    ];
    emit(state.copyWith(terminals: updated));
  }

  void _handleCloseResult(TerminalCloseResultMessage msg) {
    if (_pendingCloseRequestId == msg.requestId) {
      _pendingCloseRequestId = null;
    }
    _terminals.remove(msg.terminalId);
    _attachedIds.remove(msg.terminalId);
    _lastSentSizes.remove(msg.terminalId);
    final remaining = state.terminals
        .where((t) => t.terminalId != msg.terminalId)
        .toList();
    final nextActive = state.activeTerminalId == msg.terminalId
        ? (remaining.isEmpty ? null : remaining.first.terminalId)
        : state.activeTerminalId;
    emit(state.copyWith(terminals: remaining, activeTerminalId: nextActive));
    if (nextActive != null && !_attachedIds.contains(nextActive)) {
      selectTerminal(nextActive);
    }
  }

  void detachAll() {
    if (!_gateway.isConnected) {
      _attachedIds.clear();
      return;
    }
    for (final id in _attachedIds.toList()) {
      _gateway.send(ClientMessage.terminalDetach(terminalId: id));
    }
    _attachedIds.clear();
  }

  @override
  Future<void> close() async {
    detachAll();
    await _messageSub?.cancel();
    await _connectionSub?.cancel();
    _terminals.clear();
    _lastSentSizes.clear();
    return super.close();
  }
}
