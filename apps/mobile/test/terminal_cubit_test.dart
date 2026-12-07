import 'dart:async';
import 'dart:convert';

import 'package:ccpocket/features/terminal/state/terminal_cubit.dart';
import 'package:ccpocket/features/terminal/state/terminal_state.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xterm2/xterm.dart' hide TerminalState;

class _FakeTerminalGateway implements TerminalBridgeGateway {
  final messageController = StreamController<ServerMessage>.broadcast();
  final connectionController =
      StreamController<BridgeConnectionState>.broadcast();
  final sent = <ClientMessage>[];

  @override
  bool isConnected = true;

  @override
  bool supportsTerminal = true;

  @override
  bool isProtocolReady = true;

  @override
  Stream<ServerMessage> get messages => messageController.stream;

  @override
  Stream<BridgeConnectionState> get connectionStatus =>
      connectionController.stream;

  @override
  void send(ClientMessage message) {
    // Like BridgeService: terminal traffic sent before the Bridge has
    // announced its protocol is dropped, not queued.
    if (!isConnected || !isProtocolReady) return;
    sent.add(message);
  }

  void negotiate({bool terminal = true}) {
    isProtocolReady = true;
    supportsTerminal = terminal;
    messageController.add(const SessionListMessage(sessions: []));
  }

  void reconnect() {
    isConnected = true;
    isProtocolReady = false;
    supportsTerminal = false;
    connectionController.add(BridgeConnectionState.connected);
  }

  Future<void> dispose() async {
    await messageController.close();
    await connectionController.close();
  }
}

Map<String, dynamic> _decode(ClientMessage message) {
  return jsonDecode(message.toJson()) as Map<String, dynamic>;
}

TerminalSummary _summary(
  String id, {
  bool exited = false,
  int? exitCode,
  String cwd = '/tmp/project',
}) {
  return TerminalSummary(
    terminalId: id,
    cwd: cwd,
    shell: '/bin/zsh',
    title: 'zsh · project',
    cols: 80,
    rows: 24,
    createdAt: '2026-12-06T00:00:00.000Z',
    exited: exited,
    exitCode: exitCode,
  );
}

void main() {
  group('applyTerminalModifiers', () {
    test('maps Ctrl+a..z to ASCII control codes', () {
      expect(applyTerminalModifiers('c', ctrl: true, alt: false), '\x03');
      expect(applyTerminalModifiers('d', ctrl: true, alt: false), '\x04');
      expect(applyTerminalModifiers('z', ctrl: true, alt: false), '\x1a');
    });

    test('leaves pasted and committed IME text alone', () {
      expect(applyTerminalModifiers('rm', ctrl: true, alt: false), 'rm');
      expect(applyTerminalModifiers('あい', ctrl: false, alt: true), 'あい');
      expect(applyTerminalModifiers('😀', ctrl: false, alt: true), '\x1b😀');
      expect(applyTerminalModifiers('/', ctrl: true, alt: false), '\x1f');
    });

    test('prefixes Alt characters with ESC', () {
      expect(applyTerminalModifiers('b', ctrl: false, alt: true), '\x1bb');
      expect(applyTerminalModifiers('c', ctrl: true, alt: true), '\x1b\x03');
    });
  });

  group('TerminalCubit', () {
    late _FakeTerminalGateway gateway;
    late TerminalCubit cubit;

    setUp(() {
      gateway = _FakeTerminalGateway();
      cubit = TerminalCubit(gateway: gateway, projectPath: '/tmp/project');
    });

    tearDown(() async {
      await cubit.close();
      await gateway.dispose();
    });

    test('shows unsupportedBridge when connected to an older Bridge', () {
      gateway.supportsTerminal = false;

      cubit.loadOrOpen();

      expect(cubit.state.failureKind, TerminalFailureKind.unsupportedBridge);
      expect(gateway.sent, isEmpty);
    });

    test('detects unsupported_message for terminal_* wire types', () async {
      cubit.loadOrOpen();
      expect(gateway.sent.single.type, 'terminal_list');

      gateway.messageController.add(
        const ErrorMessage(
          message: 'terminal_list',
          errorCode: 'unsupported_message',
        ),
      );
      await Future<void>.delayed(Duration.zero);

      expect(cubit.state.failureKind, TerminalFailureKind.unsupportedBridge);
      expect(cubit.state.isLoading, isFalse);
    });

    test(
      'lists empty terminals and auto-opens one, then streams I/O',
      () async {
        cubit.loadOrOpen();
        final listReq = gateway.sent.last;
        expect(listReq.type, 'terminal_list');

        gateway.messageController.add(
          TerminalListResultMessage(
            requestId: _decode(listReq)['requestId'] as String,
            terminals: const [],
          ),
        );
        await Future<void>.delayed(Duration.zero);

        final openReq = gateway.sent.last;
        expect(openReq.type, 'terminal_open');

        gateway.messageController.add(
          TerminalOpenResultMessage(
            requestId: _decode(openReq)['requestId'] as String,
            terminal: _summary('term_1'),
          ),
        );
        await Future<void>.delayed(Duration.zero);

        expect(cubit.state.activeTerminalId, 'term_1');
        expect(cubit.state.terminals, hasLength(1));
        expect(cubit.activeTerminal, isNotNull);

        // Output from Bridge writes into xterm2 Terminal buffer
        gateway.messageController.add(
          const TerminalOutputMessage(terminalId: 'term_1', data: 'hello\r\n'),
        );
        await Future<void>.delayed(Duration.zero);
        expect(
          cubit.activeTerminal!.buffer.lines[0].getText(),
          contains('hello'),
        );

        // Virtual Ctrl (armed) applies once and resets to off
        cubit.toggleCtrl();
        expect(cubit.state.ctrlMode, TerminalModifierMode.armed);
        cubit.sendRawText('c');
        expect(cubit.state.ctrlMode, TerminalModifierMode.off);
        expect(gateway.sent.last.type, 'terminal_input');
        expect(_decode(gateway.sent.last)['data'], '\x03');

        // Virtual key sends escape sequence
        cubit.sendVirtualKey(TerminalKey.arrowUp);
        expect(gateway.sent.last.type, 'terminal_input');
        expect(_decode(gateway.sent.last)['data'], '\x1b[A');

        // Armed Ctrl + virtual arrow key does not corrupt the escape sequence
        cubit.toggleCtrl();
        expect(cubit.state.ctrlMode, TerminalModifierMode.armed);
        cubit.sendVirtualKey(TerminalKey.arrowUp);
        expect(cubit.state.ctrlMode, TerminalModifierMode.off);
        expect(gateway.sent.last.type, 'terminal_input');
        expect(_decode(gateway.sent.last)['data'], '\x1b[1;5A');
      },
    );

    test('maps terminal_disabled and terminal_unavailable errors', () async {
      cubit.openNewTerminal();
      final reqId = _decode(gateway.sent.last)['requestId'] as String;

      gateway.messageController.add(
        TerminalOpenResultMessage(
          requestId: reqId,
          error: 'disabled',
          errorCode: 'terminal_disabled',
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(cubit.state.failureKind, TerminalFailureKind.disabled);

      cubit.openNewTerminal();
      final reqId2 = _decode(gateway.sent.last)['requestId'] as String;
      gateway.messageController.add(
        TerminalOpenResultMessage(
          requestId: reqId2,
          error: 'missing prebuild',
          errorCode: 'terminal_unavailable',
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(cubit.state.failureKind, TerminalFailureKind.unavailable);
    });

    test('detaches on close without killing the remote PTY', () async {
      cubit.openNewTerminal();
      final reqId = _decode(gateway.sent.last)['requestId'] as String;
      gateway.messageController.add(
        TerminalOpenResultMessage(
          requestId: reqId,
          terminal: _summary('term_9'),
        ),
      );
      await Future<void>.delayed(Duration.zero);

      await cubit.close();
      expect(gateway.sent.last.type, 'terminal_detach');
      expect(_decode(gateway.sent.last)['terminalId'], 'term_9');
    });

    Future<void> pump() => Future<void>.delayed(Duration.zero);

    String lastRequestId() => _decode(gateway.sent.last)['requestId'] as String;

    Future<void> openTerminal(String id, {int cols = 80, int rows = 24}) async {
      cubit.openNewTerminal();
      gateway.messageController.add(
        TerminalOpenResultMessage(
          requestId: lastRequestId(),
          terminal: _summary(id).copyWith(cols: cols, rows: rows),
        ),
      );
      await pump();
    }

    test(
      're-attaches once the Bridge has negotiated after a reconnect',
      () async {
        cubit.loadOrOpen();
        gateway.messageController.add(
          TerminalListResultMessage(
            requestId: lastRequestId(),
            terminals: [_summary('term_2')],
            projectCwd: '/tmp/project',
          ),
        );
        await pump();
        gateway.messageController.add(
          TerminalAttachResultMessage(
            requestId: lastRequestId(),
            terminalId: 'term_2',
            terminal: _summary('term_2'),
          ),
        );
        await pump();

        gateway.isConnected = false;
        gateway.connectionController.add(BridgeConnectionState.disconnected);
        await pump();
        expect(cubit.state.failureKind, TerminalFailureKind.disconnected);

        // The socket is open but capabilities are not known yet: nothing may
        // be sent, and the Bridge must not be reported as too old.
        gateway.sent.clear();
        gateway.reconnect();
        await pump();
        expect(gateway.sent, isEmpty);
        expect(cubit.state.failureKind, isNull);
        expect(cubit.state.isLoading, isTrue);

        gateway.negotiate();
        await pump();
        expect(gateway.sent.single.type, 'terminal_list');
        gateway.messageController.add(
          TerminalListResultMessage(
            requestId: lastRequestId(),
            terminals: [_summary('term_2')],
          ),
        );
        await pump();
        expect(gateway.sent.last.type, 'terminal_attach');
        expect(_decode(gateway.sent.last)['terminalId'], 'term_2');
      },
    );

    test('reports an old Bridge only after negotiation says so', () async {
      gateway.isProtocolReady = false;
      gateway.supportsTerminal = false;
      cubit.loadOrOpen();
      expect(cubit.state.failureKind, isNull);

      gateway.negotiate(terminal: false);
      await pump();
      expect(cubit.state.failureKind, TerminalFailureKind.unsupportedBridge);

      // After the Bridge is updated, the next connection recovers.
      gateway.reconnect();
      await pump();
      gateway.negotiate();
      await pump();
      expect(cubit.state.failureKind, isNull);
      expect(gateway.sent.last.type, 'terminal_list');
    });

    test('fails with a retry when the Bridge does not answer', () async {
      final impatient = TerminalCubit(
        gateway: gateway,
        responseTimeout: const Duration(milliseconds: 10),
      );
      addTearDown(impatient.close);
      impatient.loadOrOpen();
      expect(impatient.state.isLoading, isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(impatient.state.isLoading, isFalse);
      expect(impatient.state.failureKind, TerminalFailureKind.failed);
    });

    test('replay does not answer terminal queries to the live shell', () async {
      cubit.selectTerminal('term_3');
      final requestId = lastRequestId();
      gateway.sent.clear();
      gateway.messageController.add(
        TerminalAttachResultMessage(
          requestId: requestId,
          terminalId: 'term_3',
          terminal: _summary('term_3').copyWith(cols: 120, rows: 40),
          // Device attributes and cursor position queries from the past.
          replayData: 'prompt \x1b[c\x1b[6n',
        ),
      );
      await pump();

      expect(cubit.activeTerminal!.viewWidth, 120);
      expect(cubit.activeTerminal!.viewHeight, 40);
      expect(gateway.sent.where((m) => m.type == 'terminal_input'), isEmpty);

      // Live output is still answered.
      gateway.messageController.add(
        const TerminalOutputMessage(terminalId: 'term_3', data: '\x1b[6n'),
      );
      await pump();
      expect(gateway.sent.last.type, 'terminal_input');
      // Marked as the emulator's own answer, so the Bridge does not take it
      // for typing; what the user types carries no mark.
      expect(_decode(gateway.sent.last)['reply'], isTrue);
      cubit.activeTerminal!.textInput('a');
      expect(_decode(gateway.sent.last)['data'], 'a');
      expect(_decode(gateway.sent.last).containsKey('reply'), isFalse);
    });

    test('switches between attached tabs without re-attaching', () async {
      await openTerminal('term_a');
      await openTerminal('term_b');
      final first = cubit.activeTerminal;
      gateway.sent.clear();

      cubit.selectTerminal('term_a');
      expect(cubit.state.activeTerminalId, 'term_a');
      expect(gateway.sent.where((m) => m.type == 'terminal_attach'), isEmpty);

      // Output for the tab in the background keeps landing in its buffer.
      gateway.messageController.add(
        const TerminalOutputMessage(terminalId: 'term_b', data: 'bg\r\n'),
      );
      await pump();
      cubit.selectTerminal('term_b');
      expect(identical(cubit.activeTerminal, first), isTrue);
      expect(cubit.activeTerminal!.buffer.lines[0].getText(), contains('bg'));
    });

    test(
      'drops a tab another client closed and moves to its neighbour',
      () async {
        await openTerminal('term_a');
        await openTerminal('term_b');

        gateway.messageController.add(
          const TerminalExitMessage(terminalId: 'term_b', closed: true),
        );
        await pump();
        expect(cubit.state.terminals.map((t) => t.terminalId), ['term_a']);
        expect(cubit.state.activeTerminalId, 'term_a');

        // A shell that merely exited keeps its tab so the output can be read.
        gateway.messageController.add(
          const TerminalExitMessage(terminalId: 'term_a', exitCode: 0),
        );
        await pump();
        expect(cubit.state.terminals.single.exited, isTrue);
      },
    );

    test(
      'keeps the terminal in view when another one cannot be opened',
      () async {
        await openTerminal('term_a');
        final failures = <TerminalOpenFailure>[];
        final sub = cubit.openFailures.listen(failures.add);

        cubit.openNewTerminal();
        gateway.messageController.add(
          TerminalOpenResultMessage(
            requestId: lastRequestId(),
            error: 'limit',
            errorCode: 'terminal_limit_reached',
          ),
        );
        await pump();
        await sub.cancel();

        expect(cubit.state.failureKind, isNull);
        expect(cubit.state.isOpening, isFalse);
        expect(cubit.state.activeTerminalId, 'term_a');
        expect(failures.single.kind, TerminalFailureKind.limitReached);
      },
    );

    test(
      'opens a shell in this project when only other projects have one',
      () async {
        cubit.loadOrOpen();
        gateway.messageController.add(
          TerminalListResultMessage(
            requestId: lastRequestId(),
            terminals: [_summary('term_other', cwd: '/tmp/other')],
            projectCwd: '/tmp/project',
          ),
        );
        await pump();
        expect(gateway.sent.last.type, 'terminal_open');
        // The other project's terminal is still offered as a tab.
        expect(cubit.state.terminals.single.terminalId, 'term_other');
      },
    );

    test('restart keeps the new shell active', () async {
      cubit.loadOrOpen();
      gateway.messageController.add(
        TerminalListResultMessage(
          requestId: lastRequestId(),
          terminals: [
            _summary('term_dead', exited: true, exitCode: 1),
            _summary('term_other'),
          ],
        ),
      );
      await pump();
      cubit.selectTerminal('term_dead');
      gateway.messageController.add(
        TerminalAttachResultMessage(
          requestId: lastRequestId(),
          terminalId: 'term_dead',
          terminal: _summary('term_dead', exited: true, exitCode: 1),
        ),
      );
      await pump();

      cubit.restartActiveTerminal();
      final open = gateway.sent.lastWhere((m) => m.type == 'terminal_open');
      final close = gateway.sent.lastWhere((m) => m.type == 'terminal_close');
      gateway.sent.clear();
      gateway.messageController.add(
        TerminalCloseResultMessage(
          requestId: _decode(close)['requestId'] as String,
          terminalId: 'term_dead',
        ),
      );
      await pump();
      expect(gateway.sent.where((m) => m.type == 'terminal_attach'), isEmpty);
      gateway.messageController.add(
        TerminalOpenResultMessage(
          requestId: _decode(open)['requestId'] as String,
          terminal: _summary('term_new'),
        ),
      );
      await pump();
      expect(cubit.state.activeTerminalId, 'term_new');
    });

    test('modifiers apply to a typed character, not to pasted text', () async {
      await openTerminal('term_a');
      cubit.toggleCtrl();
      cubit.toggleCtrl();
      expect(cubit.state.ctrlMode, TerminalModifierMode.locked);

      cubit.activeTerminal!.paste('make deploy');
      expect(_decode(gateway.sent.last)['data'], 'make deploy');

      cubit.activeTerminal!.textInput('c');
      expect(_decode(gateway.sent.last)['data'], '\x03');
    });

    test('claims the shared PTY size back when this client is used', () async {
      await openTerminal('term_a', cols: 120, rows: 40);
      gateway.sent.clear();
      cubit.reassertActiveSize();
      expect(gateway.sent.single.type, 'terminal_resize');
      expect(_decode(gateway.sent.single)['cols'], 120);
      expect(_decode(gateway.sent.single)['rows'], 40);
    });

    test(
      'suspendAllForBackground detaches active PTY and resumeAllFromBackground '
      're-attaches cleanly',
      () async {
        await openTerminal('term_a');
        gateway.sent.clear();

        TerminalCubit.suspendAllForBackground();
        expect(cubit.isSuspendedForBackground, isTrue);
        expect(gateway.sent.map((m) => m.type), ['terminal_detach']);
        expect(_decode(gateway.sent.single)['terminalId'], 'term_a');

        // Reconnect events while suspended must not re-attach prematurely.
        gateway.sent.clear();
        gateway.connectionController.add(BridgeConnectionState.connected);
        await pump();
        expect(gateway.sent, isEmpty);

        // Resuming while connected immediately re-attaches the active terminal.
        TerminalCubit.resumeAllFromBackground();
        await pump();
        expect(cubit.isSuspendedForBackground, isFalse);
        expect(gateway.sent.map((m) => m.type), ['terminal_attach']);
        expect(_decode(gateway.sent.single)['terminalId'], 'term_a');
      },
    );
  });
}
