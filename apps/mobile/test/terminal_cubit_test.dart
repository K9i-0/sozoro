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
  String? bridgeVersion = '1.132.0';

  @override
  Stream<ServerMessage> get messages => messageController.stream;

  @override
  Stream<BridgeConnectionState> get connectionStatus =>
      connectionController.stream;

  @override
  void send(ClientMessage message) {
    sent.add(message);
  }

  Future<void> dispose() async {
    await messageController.close();
    await connectionController.close();
  }
}

Map<String, dynamic> _decode(ClientMessage message) {
  return jsonDecode(message.toJson()) as Map<String, dynamic>;
}

TerminalSummary _summary(String id, {bool exited = false, int? exitCode}) {
  return TerminalSummary(
    terminalId: id,
    cwd: '/tmp/project',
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
      gateway.bridgeVersion = '1.131.0';

      cubit.loadOrOpen();

      expect(cubit.state.failureKind, TerminalFailureKind.unsupportedBridge);
      expect(gateway.sent, isEmpty);
    });

    test('detects unsupported_message for terminal_* wire types', () async {
      gateway.bridgeVersion = null;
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

    test('re-attaches after disconnect and reconnect', () async {
      cubit.openNewTerminal();
      final reqId = _decode(gateway.sent.last)['requestId'] as String;
      gateway.messageController.add(
        TerminalOpenResultMessage(
          requestId: reqId,
          terminal: _summary('term_2'),
        ),
      );
      await Future<void>.delayed(Duration.zero);

      gateway.isConnected = false;
      gateway.connectionController.add(BridgeConnectionState.disconnected);
      await Future<void>.delayed(Duration.zero);
      expect(cubit.state.failureKind, TerminalFailureKind.disconnected);

      gateway.isConnected = true;
      gateway.connectionController.add(BridgeConnectionState.connected);
      await Future<void>.delayed(Duration.zero);
      expect(gateway.sent.last.type, 'terminal_attach');
      expect(_decode(gateway.sent.last)['terminalId'], 'term_2');
    });
  });
}
