import 'dart:async';

import 'package:flutter/widgets.dart'
    show AppLifecycleListener, FocusManager, WidgetsBinding;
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

  /// The Bridge has announced its protocol and capabilities for the current
  /// connection. Until then requests are dropped and [supportsTerminal] says
  /// nothing about the Bridge.
  bool get isProtocolReady;
  bool get supportsTerminal;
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
  bool get isProtocolReady =>
      _bridge.protocolCompatibility?.isCompatible ?? false;

  @override
  bool get supportsTerminal => _bridge.supportsTerminal;

  @override
  void send(ClientMessage message) => _bridge.send(message);
}

/// Applies mobile virtual modifier state (`Ctrl` / `Alt`) to one typed
/// character.
///
/// Anything longer is a paste or committed IME text and is returned as is:
/// turning every letter of a pasted line into a control code would run parts
/// of it as commands.
String applyTerminalModifiers(
  String text, {
  required bool ctrl,
  required bool alt,
}) {
  if (!ctrl && !alt) return text;
  if (text.runes.length != 1) return text;

  var mapped = text;
  if (ctrl && text.length == 1) {
    final codeUnit = text.codeUnitAt(0);
    int? control;
    if (codeUnit >= 0x61 && codeUnit <= 0x7A) {
      // 'a'..'z' -> 0x01..0x1A
      control = codeUnit - 0x60;
    } else if (codeUnit >= 0x40 && codeUnit <= 0x5F) {
      // '@'..'_' -> 0x00..0x1F
      control = codeUnit - 0x40;
    } else if (codeUnit == 0x20) {
      control = 0x00;
    } else if (codeUnit == 0x2F) {
      // Ctrl+/ is undo in readline and many editors.
      control = 0x1F;
    } else if (codeUnit == 0x3F) {
      control = 0x7F;
    }
    if (control != null) mapped = String.fromCharCode(control);
  }
  return alt ? '\x1b$mapped' : mapped;
}

/// Reports are short; the longest lists the tab stops of a wide terminal.
const _terminalQueryReplyMaxLength = 4096;

/// The reports the emulator sends back when a program asks about the
/// terminal, one per call. Each has a fixed shape made of digits, hex digits
/// and a few punctuation marks, and no control character other than the ESC
/// of its introducer and terminator. Keep in sync with `isTerminalQueryReply`
/// in the Bridge's `terminal-manager.ts`.
final _terminalQueryReplyPatterns = <RegExp>[
  // Device attributes (DA1, DA2), device status, cursor position.
  RegExp(r'^\x1b\[[?>][0-9;]*c$'),
  RegExp(r'^\x1b\[\??[0-9;]*[nR]$'),
  // Mode state (DECRPM), keyboard protocol flags.
  RegExp(r'^\x1b\[\??[0-9;]*\$y$'),
  RegExp(r'^\x1b\[\?[0-9]*u$'),
  // Text area, cell and window size, macro space.
  RegExp(r'^\x1b\[[0-9;]*t$'),
  RegExp(r'^\x1b\[[0-9;]*"w$'),
  RegExp(r'^\x1b\[[0-9;]*\*\{$'),
  // Focus state, sent when a program turns focus reporting on.
  RegExp(r'^\x1b\[[IO]$'),
  // Unit ID (DA3), emulator name and version (XTVERSION).
  RegExp(r'^\x1bP!\|[0-9A-Fa-f]*\x1b\\$'),
  RegExp(r'^\x1bP>\|[0-9A-Za-z ._()+-]{0,64}\x1b\\$'),
  // Setting (DECRQSS), terminfo capability in hex (XTGETTCAP).
  RegExp(r'^\x1bP[01]\$r(?:[<=>?]?[0-9:;]*[ -/]{0,2}[@-~])?\x1b\\$'),
  RegExp(r'^\x1bP[01]\+r[0-9A-Fa-f]*(?:=[0-9A-Fa-f]*)?\x1b\\$'),
  // Rectangle checksum, terminal state, cursor information, tab stops.
  RegExp(r'^\x1bP[0-9]*!~[0-9A-Fa-f]*\x1b\\$'),
  RegExp(r'^\x1bP1\$s\x1b\\$'),
  RegExp(r'^\x1bP1\$u[0-9;@-O]*\x1b\\$'),
  RegExp(r'^\x1bP2\$u[0-9/]*\x1b\\$'),
  // Palette and dynamic colours (OSC 4, 5, 10-19), iTerm2 cell size.
  RegExp(
    r'^\x1b\][0-9]+(?:;[0-9]+)?;rgb:[0-9A-Fa-f]{1,4}/[0-9A-Fa-f]{1,4}/[0-9A-Fa-f]{1,4}\x1b\\$',
  ),
  RegExp(r'^\x1b\]1337;ReportCellSize=[0-9.;]*\x1b\\$'),
];

/// Whether [data] is a report that may go back to the shell as the
/// emulator's own answer to a query in the output.
///
/// The emulator answers whatever the output asks, and output is not trusted:
/// a file shown with `cat` or the output of a remote command can ask too. It
/// answers some queries with text the output chose (the window title to
/// `CSI 21 t`, an iTerm2 variable, the bytes of the preferred supplemental
/// set), which the shell would then read as typing. Only reports with a fixed
/// shape pass.
bool isTerminalQueryReply(String data) {
  if (data.length > _terminalQueryReplyMaxLength) return false;
  return _terminalQueryReplyPatterns.any((pattern) => pattern.hasMatch(data));
}

typedef TerminalOpenFailure = ({TerminalFailureKind kind, String? message});

const _resizeDebounce = Duration(milliseconds: 80);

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
  static final Set<TerminalCubit> _activeInstances = {};

  /// Detaches PTY streams on all active terminal cubits before background
  /// suspension so the Bridge stops streaming terminal output immediately.
  static void suspendAllForBackground() {
    for (final cubit in _activeInstances.toList()) {
      cubit.suspendForBackground();
    }
  }

  /// Resumes all active terminal cubits after returning to the foreground.
  static void resumeAllFromBackground() {
    for (final cubit in _activeInstances.toList()) {
      cubit.resumeFromBackground();
    }
  }

  TerminalCubit({
    required this._gateway,
    String? projectPath,
    String? sessionId,
    this._responseTimeout = const Duration(seconds: 15),
  }) : super(TerminalState(projectPath: projectPath, sessionId: sessionId)) {
    _activeInstances.add(this);
    _messageSub = _gateway.messages.listen(_onServerMessage);
    _connectionSub = _gateway.connectionStatus.listen(_onConnectionChanged);
    _initLifecycleListener();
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

  /// How long a list, open or attach may go unanswered.
  final Duration _responseTimeout;
  final Map<String, Terminal> _terminals = {};
  final Map<String, ({int cols, int rows})> _lastSentSizes = {};
  final Set<String> _attachedIds = {};

  StreamSubscription<ServerMessage>? _messageSub;
  StreamSubscription<BridgeConnectionState>? _connectionSub;
  AppLifecycleListener? _lifecycleListener;
  final _openFailures = StreamController<TerminalOpenFailure>.broadcast();
  Timer? _responseTimer;
  Timer? _resizeTimer;
  bool _suspendedForBackground = false;
  String? _suspendedActiveTerminalId;

  bool get isSuspendedForBackground => _suspendedForBackground;

  void _initLifecycleListener() {
    try {
      _lifecycleListener = AppLifecycleListener(
        binding: WidgetsBinding.instance,
        onPause: _handleAppPaused,
      );
    } on Object {
      // No WidgetsBinding initialized in pure Dart unit tests.
    }
  }

  void _handleAppPaused() {
    if (isClosed || _terminals.isEmpty) return;
    // Unfocusing stops xterm2's periodic cursor blink timer while paused.
    FocusManager.instance.primaryFocus?.unfocus();
  }

  void suspendForBackground() {
    if (isClosed || _suspendedForBackground) return;
    _suspendedForBackground = true;
    _suspendedActiveTerminalId = state.activeTerminalId;
    _responseTimer?.cancel();
    _responseTimer = null;
    _resizeTimer?.cancel();
    _resizeTimer = null;
    _afterNegotiation = null;
    detachAll();
  }

  void resumeFromBackground() {
    if (isClosed || !_suspendedForBackground) return;
    _suspendedForBackground = false;
    final targetId = _suspendedActiveTerminalId ?? state.activeTerminalId;
    _suspendedActiveTerminalId = null;
    if ((!_started && targetId == null) || !_gateway.isConnected) return;
    if (targetId != null &&
        _gateway.isProtocolReady &&
        _gateway.supportsTerminal) {
      selectTerminal(targetId);
    } else if (_started) {
      loadOrOpen();
    }
  }

  /// What to run once the Bridge has announced its capabilities.
  void Function()? _afterNegotiation;
  bool _started = false;
  int _requestSeq = 0;
  String? _pendingListRequestId;
  String? _pendingOpenRequestId;
  String? _pendingAttachRequestId;
  String? _pendingCloseRequestId;
  bool _viewportKnown = false;

  /// Set while output from the Bridge is written to an emulator: anything it
  /// sends back meanwhile is its own answer to a query, not the user typing.
  bool _writingRemoteOutput = false;
  int _viewportCols = 80;
  int _viewportRows = 24;
  bool _autoOpenIfEmpty = false;
  bool _suppressOutputModifierTransform = false;

  /// Set while replayed output is written: the emulator answers terminal
  /// queries found in it, and those answers must not reach the live shell.
  bool _muteTerminalOutput = false;

  /// A new terminal could not be opened while others are still usable. The
  /// screen reports it without replacing the terminal in view.
  Stream<TerminalOpenFailure> get openFailures => _openFailures.stream;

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
    _viewportKnown = true;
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

  /// Returns whether a request can be sent now. While the connection is still
  /// negotiating, [retry] runs once the Bridge has announced its capabilities.
  bool _guardBridgeReady(void Function() retry) {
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
    if (!_gateway.isProtocolReady) {
      _afterNegotiation = retry;
      emit(
        state.copyWith(isLoading: true, failureKind: null, errorMessage: null),
      );
      _startResponseTimer();
      return false;
    }
    if (!_gateway.supportsTerminal) {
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

  void _startResponseTimer() {
    _responseTimer?.cancel();
    _responseTimer = Timer(_responseTimeout, _onResponseTimeout);
  }

  void _settleResponseTimer() {
    if (_pendingListRequestId == null &&
        _pendingOpenRequestId == null &&
        _pendingAttachRequestId == null &&
        _afterNegotiation == null) {
      _responseTimer?.cancel();
      _responseTimer = null;
    }
  }

  void _onResponseTimeout() {
    _responseTimer = null;
    if (isClosed) return;
    final wasOpening = _pendingOpenRequestId != null;
    _pendingListRequestId = null;
    _pendingOpenRequestId = null;
    _pendingAttachRequestId = null;
    // Keep waiting for a slow negotiation: the request runs when it ends.
    if (wasOpening && activeTerminal != null) {
      emit(state.copyWith(isLoading: false, isOpening: false));
      _openFailures.add((kind: TerminalFailureKind.failed, message: null));
      return;
    }
    emit(
      state.copyWith(
        isLoading: false,
        isOpening: false,
        failureKind: TerminalFailureKind.failed,
        errorMessage: null,
      ),
    );
  }

  /// Loads existing terminals for the current project (or all when no project
  /// is selected) and automatically attaches or opens one when empty.
  void loadOrOpen({bool autoOpenIfEmpty = true}) {
    _started = true;
    if (!_guardBridgeReady(
      () => loadOrOpen(autoOpenIfEmpty: autoOpenIfEmpty),
    )) {
      return;
    }
    _autoOpenIfEmpty = autoOpenIfEmpty;
    final requestId = _nextRequestId('list');
    _pendingListRequestId = requestId;
    emit(
      state.copyWith(isLoading: true, failureKind: null, errorMessage: null),
    );
    _startResponseTimer();
    _gateway.send(
      ClientMessage.terminalList(
        requestId: requestId,
        projectPath: state.projectPath,
      ),
    );
  }

  void openNewTerminal({String? projectPath}) {
    if (!_guardBridgeReady(() => openNewTerminal(projectPath: projectPath))) {
      return;
    }
    final requestId = _nextRequestId('open');
    _pendingOpenRequestId = requestId;
    emit(
      state.copyWith(isOpening: true, failureKind: null, errorMessage: null),
    );
    _startResponseTimer();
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
    if (!_guardBridgeReady(() => selectTerminal(terminalId))) return;
    // A terminal this client is still attached to keeps receiving output in
    // the background, so its buffer is current: switch without a round trip
    // (re-attaching would rebuild it from the Bridge's shorter replay).
    if (_attachedIds.contains(terminalId) &&
        _terminals.containsKey(terminalId)) {
      _pendingAttachRequestId = null;
      _settleResponseTimer();
      final switched = state.activeTerminalId != terminalId;
      if (state.activeTerminalId != terminalId ||
          state.isLoading ||
          state.failureKind != null) {
        emit(
          state.copyWith(
            activeTerminalId: terminalId,
            isLoading: false,
            failureKind: null,
            errorMessage: null,
          ),
        );
      }
      // Another client may have resized the shared PTY meanwhile.
      if (switched) _sendSize(terminalId, force: true);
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
    _startResponseTimer();
    _gateway.send(
      ClientMessage.terminalAttach(
        requestId: requestId,
        terminalId: terminalId,
        // Before the first layout the size is a guess; leave the PTY alone.
        cols: _viewportKnown ? _viewportCols : null,
        rows: _viewportKnown ? _viewportRows : null,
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
    // Open first: while the open is pending, closing the old tab does not
    // move the selection to a neighbour.
    openNewTerminal(projectPath: cwd);
    if (current != null && current.exited) {
      closeTerminal(current.terminalId);
    }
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
    if (isClosed) return;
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
      if (_muteTerminalOutput || !_gateway.isConnected) return;
      if (_writingRemoteOutput) {
        // The output decides what is asked; it must not decide what is typed.
        if (!isTerminalQueryReply(data)) return;
        _gateway.send(
          ClientMessage.terminalInput(
            terminalId: terminalId,
            data: data,
            reply: true,
          ),
        );
        return;
      }
      final ctrl = state.ctrlMode != TerminalModifierMode.off;
      final alt = state.altMode != TerminalModifierMode.off;
      final payload = _suppressOutputModifierTransform
          ? data
          : applyTerminalModifiers(data, ctrl: ctrl, alt: alt);
      _gateway.send(
        ClientMessage.terminalInput(terminalId: terminalId, data: payload),
      );
      if (!identical(payload, data)) {
        _consumeArmedModifiers();
      }
    };
    term.onResize = (w, h, pw, ph) {
      updateViewportSize(w, h);
      // Dragging the pane edge or the keyboard animation changes the size on
      // every frame; each resize makes the shell redraw its prompt.
      _resizeTimer?.cancel();
      _resizeTimer = Timer(_resizeDebounce, () => _sendSize(terminalId));
    };
    return term;
  }

  void _sendSize(String terminalId, {bool force = false}) {
    final term = _terminals[terminalId];
    if (term == null || isClosed || !_gateway.isConnected) return;
    if (!_attachedIds.contains(terminalId)) return;
    final size = (cols: term.viewWidth, rows: term.viewHeight);
    if (!force && _lastSentSizes[terminalId] == size) return;
    _lastSentSizes[terminalId] = size;
    _gateway.send(
      ClientMessage.terminalResize(
        terminalId: terminalId,
        cols: size.cols.clamp(2, 500),
        rows: size.rows.clamp(1, 200),
      ),
    );
  }

  /// Sends this client's size for the active terminal again. A PTY shared
  /// with another device keeps the size of whoever resized it last, so the
  /// client that is being used claims it back.
  void reassertActiveSize() {
    final id = state.activeTerminalId;
    if (id != null) _sendSize(id, force: true);
  }

  void _replaceTerminal(String terminalId, Terminal next) {
    _terminals.remove(terminalId)?.dispose();
    _terminals[terminalId] = next;
  }

  void _onConnectionChanged(BridgeConnectionState connection) {
    if (isClosed) return;
    if (connection == BridgeConnectionState.connected) {
      if (!_started || _suspendedForBackground) return;
      // Capabilities arrive after the socket opens; list again then. That
      // re-attaches the active terminal (replaying what was missed), drops
      // terminals that are gone and picks up ones opened elsewhere.
      _attachedIds.clear();
      loadOrOpen();
      return;
    }
    if (connection == BridgeConnectionState.disconnected) {
      _pendingListRequestId = null;
      _pendingOpenRequestId = null;
      _pendingAttachRequestId = null;
      _pendingCloseRequestId = null;
      _afterNegotiation = null;
      _responseTimer?.cancel();
      _responseTimer = null;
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
      case SessionListMessage():
        // Sent by the Bridge once per connection after negotiation, and
        // again on session changes (when nothing is waiting).
        final resume = _afterNegotiation;
        if (resume != null && _gateway.isProtocolReady) {
          _afterNegotiation = null;
          _settleResponseTimer();
          resume();
        }
      case ErrorMessage(:final errorCode, :final message)
          when errorCode == 'unsupported_message' &&
              _terminalWireMessageTypes.contains(message):
        _pendingListRequestId = null;
        _pendingOpenRequestId = null;
        _pendingAttachRequestId = null;
        _pendingCloseRequestId = null;
        _settleResponseTimer();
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
        if (_attachedIds.contains(message.terminalId)) {
          _writingRemoteOutput = true;
          try {
            _terminals[message.terminalId]?.write(message.data);
          } finally {
            _writingRemoteOutput = false;
          }
        }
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
    _settleResponseTimer();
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
    final listedIds = {for (final t in list) t.terminalId};
    for (final id in _terminals.keys.toList()) {
      if (listedIds.contains(id)) continue;
      _terminals.remove(id)?.dispose();
      _attachedIds.remove(id);
      _lastSentSizes.remove(id);
    }
    final activeId = state.activeTerminalId;
    final activeExists = activeId != null && listedIds.contains(activeId);
    emit(
      state.copyWith(
        terminals: list,
        isLoading: false,
        activeTerminalId: activeExists ? activeId : null,
      ),
    );

    if (activeExists) {
      selectTerminal(activeId);
      return;
    }
    // The pane lists every terminal on the Bridge. Prefer a live shell in
    // this session's project; without one, start it there.
    final projectCwd = msg.projectCwd ?? state.projectPath;
    final live = list.where((t) => !t.exited);
    final inProject = projectCwd == null
        ? live
        : live.where((t) => t.cwd == projectCwd);
    if (inProject.isNotEmpty) {
      selectTerminal(inProject.first.terminalId);
    } else if (_autoOpenIfEmpty) {
      openNewTerminal();
    } else if (list.isNotEmpty) {
      selectTerminal(
        live.isNotEmpty ? live.first.terminalId : list.first.terminalId,
      );
    }
  }

  void _handleOpenResult(TerminalOpenResultMessage msg) {
    if (msg.requestId != _pendingOpenRequestId) return;
    _pendingOpenRequestId = null;
    _settleResponseTimer();
    final terminal = msg.terminal;
    if (msg.error != null || msg.errorCode != null || terminal == null) {
      final kind = terminalFailureFromCode(msg.errorCode);
      final keepsCurrentTerminal =
          activeTerminal != null &&
          (kind == TerminalFailureKind.limitReached ||
              kind == TerminalFailureKind.notAllowed ||
              kind == TerminalFailureKind.failed);
      if (keepsCurrentTerminal) {
        emit(state.copyWith(isOpening: false, isLoading: false));
        _openFailures.add((kind: kind, message: msg.error));
        return;
      }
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

    final term = _createTerminalInstance(terminal.terminalId);
    term.resize(terminal.cols, terminal.rows);
    _replaceTerminal(terminal.terminalId, term);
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
    if (msg.requestId != _pendingAttachRequestId) {
      // The answer to an attach that was replaced by a newer one. The Bridge
      // subscribed this client all the same; undo that, or output for a
      // terminal nobody shows keeps arriving.
      if (msg.terminal != null && !_attachedIds.contains(msg.terminalId)) {
        _gateway.send(ClientMessage.terminalDetach(terminalId: msg.terminalId));
      }
      return;
    }
    _pendingAttachRequestId = null;
    _settleResponseTimer();
    final summary = msg.terminal;
    if (msg.error != null || msg.errorCode != null || summary == null) {
      if (msg.errorCode == 'terminal_not_found') {
        // Gone on the Bridge (closed elsewhere, evicted, or the Bridge
        // restarted). Drop the tab; start a fresh shell if it was the last.
        emit(state.copyWith(isLoading: false));
        _removeTerminal(msg.terminalId);
        if (state.terminals.isEmpty) openNewTerminal();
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
    // Full-screen programs position the cursor absolutely: replay at the size
    // the output was produced for, not the emulator's 80x24 default.
    term.resize(summary.cols, summary.rows);
    final replay = msg.replayData;
    if (replay != null && replay.isNotEmpty) {
      _muteTerminalOutput = true;
      try {
        term.write(replay);
      } finally {
        _muteTerminalOutput = false;
      }
    }
    _replaceTerminal(summary.terminalId, term);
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
    if (msg.closed) {
      _removeTerminal(msg.terminalId);
      return;
    }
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
    // "Not found" means it is already gone; any other error means it is not.
    if (msg.errorCode != null && msg.errorCode != 'terminal_not_found') return;
    _removeTerminal(msg.terminalId);
  }

  /// Drops a terminal that no longer exists on the Bridge and moves to the
  /// neighbouring tab when it was the active one.
  void _removeTerminal(String terminalId) {
    _terminals.remove(terminalId)?.dispose();
    _attachedIds.remove(terminalId);
    _lastSentSizes.remove(terminalId);
    final index = state.terminals.indexWhere((t) => t.terminalId == terminalId);
    if (index < 0 && state.activeTerminalId != terminalId) return;
    final remaining = state.terminals
        .where((t) => t.terminalId != terminalId)
        .toList();
    String? nextActive = state.activeTerminalId;
    if (nextActive == terminalId) {
      nextActive = remaining.isEmpty
          ? null
          : remaining[index.clamp(0, remaining.length - 1)].terminalId;
    }
    emit(state.copyWith(terminals: remaining, activeTerminalId: nextActive));
    // A terminal being opened becomes the active one when it arrives.
    if (_pendingOpenRequestId != null) return;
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
    _activeInstances.remove(this);
    _lifecycleListener?.dispose();
    detachAll();
    _responseTimer?.cancel();
    _resizeTimer?.cancel();
    _afterNegotiation = null;
    await _messageSub?.cancel();
    await _connectionSub?.cancel();
    await _openFailures.close();
    for (final term in _terminals.values) {
      term.dispose();
    }
    _terminals.clear();
    _lastSentSizes.clear();
    return super.close();
  }
}
