import 'dart:async';
import 'dart:convert';

import 'package:ccpocket/features/terminal/state/terminal_cubit.dart';
import 'package:ccpocket/features/terminal/state/terminal_state.dart';
import 'package:ccpocket/features/terminal/terminal_screen.dart';
import 'package:ccpocket/features/terminal/widgets/terminal_accessory_bar.dart';
import 'package:ccpocket/features/terminal/widgets/terminal_error_view.dart';
import 'package:ccpocket/features/terminal/widgets/terminal_tab_bar.dart';
import 'package:ccpocket/features/terminal/widgets/terminal_view_pane.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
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
    sent.add(message);
  }

  Future<void> dispose() async {
    await messageController.close();
    await connectionController.close();
  }
}

Map<String, dynamic> _decode(ClientMessage message) =>
    jsonDecode(message.toJson()) as Map<String, dynamic>;

TerminalSummary _summary(
  String id, {
  String title = 'zsh · sozoro',
  bool exited = false,
  int? exitCode,
}) {
  return TerminalSummary(
    terminalId: id,
    cwd: '/tmp/sozoro',
    shell: '/bin/zsh',
    title: title,
    cols: 80,
    rows: 24,
    createdAt: '2026-12-06T00:00:00.000Z',
    exited: exited,
    exitCode: exitCode,
  );
}

Widget _wrapApp(Widget child, {ThemeData? theme, Size? surfaceSize}) {
  final app = MaterialApp(
    theme: theme ?? AppTheme.darkTheme,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    locale: const Locale('en'),
    home: child,
  );
  if (surfaceSize == null) return app;
  return MediaQuery(
    data: MediaQueryData(size: surfaceSize),
    child: app,
  );
}

void main() {
  group('TerminalErrorView', () {
    testWidgets(
      'shows update prompt, command box, copies command, and hides retry for unsupportedBridge',
      (tester) async {
        String? copiedText;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, (call) async {
              if (call.method == 'Clipboard.setData') {
                final args = call.arguments as Map<dynamic, dynamic>;
                copiedText = args['text'] as String?;
              }
              return null;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, null);
        });

        await tester.pumpWidget(
          _wrapApp(
            Scaffold(
              body: TerminalErrorView(
                kind: TerminalFailureKind.unsupportedBridge,
                onRetry: () {},
              ),
            ),
          ),
        );

        expect(
          find.byKey(const ValueKey('terminal_error_unsupportedBridge')),
          findsOneWidget,
        );
        final icon = tester.widget<Icon>(find.byIcon(Icons.system_update_alt));
        expect(icon.size, 40);
        expect(find.text('Bridge update required'), findsOneWidget);
        expect(find.text(kTerminalBridgeUpdateCommand), findsOneWidget);
        expect(
          find.byKey(const ValueKey('terminal_retry_button')),
          findsNothing,
        );

        await tester.tap(
          find.byKey(const ValueKey('terminal_copy_command_button')),
        );
        await tester.pump();
        expect(copiedText, kTerminalBridgeUpdateCommand);
        // Drain AppToast timer cleanly before test teardown.
        await tester.pump(const Duration(seconds: 4));
      },
    );

    testWidgets('hides retry button and command box for disabled', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrapApp(
          Scaffold(
            body: TerminalErrorView(
              kind: TerminalFailureKind.disabled,
              onRetry: () {},
            ),
          ),
        ),
      );

      expect(
        find.byKey(const ValueKey('terminal_error_disabled')),
        findsOneWidget,
      );
      expect(find.text('Terminal is disabled'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('terminal_copy_command_button')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('terminal_retry_button')), findsNothing);
    });

    testWidgets('shows doctor command and retry button for unavailable', (
      tester,
    ) async {
      var retried = false;
      await tester.pumpWidget(
        _wrapApp(
          Scaffold(
            body: TerminalErrorView(
              kind: TerminalFailureKind.unavailable,
              message: 'spawn-helper missing +x',
              onRetry: () => retried = true,
            ),
          ),
        ),
      );

      expect(
        find.byKey(const ValueKey('terminal_error_unavailable')),
        findsOneWidget,
      );
      expect(find.text(kTerminalBridgeDoctorCommand), findsOneWidget);
      expect(find.text('spawn-helper missing +x'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('terminal_retry_button')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('terminal_retry_button')));
      expect(retried, isTrue);
    });
  });

  group('TerminalAccessoryBar', () {
    testWidgets('dispatches modifier toggles, virtual keys, and symbols', (
      tester,
    ) async {
      var ctrlToggles = 0;
      var altToggles = 0;
      final virtualKeys = <TerminalKey>[];
      final rawTexts = <String>[];
      final controlChars = <String>[];
      var pasted = false;
      var hidden = false;

      await tester.pumpWidget(
        _wrapApp(
          Scaffold(
            body: TerminalAccessoryBar(
              ctrlMode: TerminalModifierMode.locked,
              altMode: TerminalModifierMode.off,
              onToggleCtrl: () => ctrlToggles += 1,
              onToggleAlt: () => altToggles += 1,
              onVirtualKey: virtualKeys.add,
              onRawText: rawTexts.add,
              onControlChar: controlChars.add,
              onPaste: () => pasted = true,
              onHideKeyboard: () => hidden = true,
            ),
          ),
        ),
      );

      expect(
        find.byKey(const ValueKey('terminal_accessory_bar')),
        findsOneWidget,
      );
      // Locked Ctrl displays a lock icon inside the toggle.
      expect(find.byIcon(Icons.lock), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('terminal_key_ctrl_toggle')));
      await tester.tap(find.byKey(const ValueKey('terminal_key_alt_toggle')));
      await tester.tap(find.byKey(const ValueKey('terminal_key_esc_button')));
      await tester.tap(find.byKey(const ValueKey('terminal_key_tab_button')));
      await tester.tap(
        find.byKey(const ValueKey('terminal_key_ctrl_c_button')),
      );
      await tester.tap(find.byKey(const ValueKey('terminal_key_up_button')));
      await tester.ensureVisible(
        find.byKey(const ValueKey('terminal_key_pipe_button')),
      );
      await tester.tap(find.byKey(const ValueKey('terminal_key_pipe_button')));
      await tester.ensureVisible(
        find.byKey(const ValueKey('terminal_key_paste_button')),
      );
      await tester.tap(find.byKey(const ValueKey('terminal_key_paste_button')));
      await tester.ensureVisible(
        find.byKey(const ValueKey('terminal_key_hide_keyboard_button')),
      );
      await tester.tap(
        find.byKey(const ValueKey('terminal_key_hide_keyboard_button')),
      );

      expect(ctrlToggles, 1);
      expect(altToggles, 1);
      expect(virtualKeys, [
        TerminalKey.escape,
        TerminalKey.tab,
        TerminalKey.arrowUp,
      ]);
      expect(controlChars, ['c']);
      expect(rawTexts, ['|']);
      expect(pasted, isTrue);
      expect(hidden, isTrue);
    });
  });

  group('TerminalTabBar', () {
    testWidgets('shows tabs, exited indicator, restart, and close pane', (
      tester,
    ) async {
      String? selectedId;
      String? closedId;
      var newTabTapped = false;
      var restarted = false;
      var paneClosed = false;

      await tester.pumpWidget(
        _wrapApp(
          Scaffold(
            body: TerminalTabBar(
              terminals: [
                _summary('t1', title: 'zsh · app', exited: true, exitCode: 0),
                _summary('t2', title: 'bash · api'),
              ],
              activeTerminalId: 't1',
              isOpening: false,
              embedded: true,
              onSelectTab: (id) => selectedId = id,
              onCloseTab: (id) => closedId = id,
              onNewTab: () => newTabTapped = true,
              onRestart: () => restarted = true,
              onClose: () => paneClosed = true,
            ),
          ),
        ),
      );

      expect(find.byKey(const ValueKey('terminal_tab_t1')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('terminal_tab_exited_t1')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('terminal_restart_button')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('terminal_close_pane_button')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('terminal_tab_t2')));
      await tester.tap(find.byKey(const ValueKey('terminal_close_tab_t2')));
      await tester.tap(find.byKey(const ValueKey('terminal_restart_button')));
      await tester.tap(find.byKey(const ValueKey('terminal_new_tab_button')));
      await tester.tap(
        find.byKey(const ValueKey('terminal_close_pane_button')),
      );

      expect(selectedId, 't2');
      expect(closedId, 't2');
      expect(restarted, isTrue);
      expect(newTabTapped, isTrue);
      expect(paneClosed, isTrue);
    });
  });

  group('TerminalScreen', () {
    late _FakeTerminalGateway gateway;
    late TerminalCubit cubit;

    setUp(() {
      gateway = _FakeTerminalGateway();
      cubit = TerminalCubit(gateway: gateway, projectPath: '/tmp/sozoro');
    });

    tearDown(() async {
      await cubit.close();
      await gateway.dispose();
    });

    Future<void> openActiveTerminal(WidgetTester tester) async {
      cubit.openNewTerminal();
      final openReq = gateway.sent.last;
      gateway.messageController.add(
        TerminalOpenResultMessage(
          requestId: _decode(openReq)['requestId'] as String,
          terminal: _summary('term_1'),
        ),
      );
      await tester.pump();
    }

    testWidgets(
      'renders full Scaffold with AppBar when embedded is false and dispatches accessory bar input',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await openActiveTerminal(tester);

        await tester.pumpWidget(
          _wrapApp(
            BlocProvider<TerminalCubit>.value(
              value: cubit,
              child: const TerminalScreen(
                projectPath: '/tmp/sozoro',
                embedded: false,
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.byKey(const ValueKey('terminal_scaffold')), findsOneWidget);
        expect(find.byType(AppBar), findsOneWidget);
        expect(find.byType(TerminalViewPane), findsOneWidget);
        expect(find.byType(TerminalAccessoryBar), findsOneWidget);
        expect(
          find.byKey(const ValueKey('terminal_new_tab_button')),
          findsOneWidget,
        );

        // Toggle Ctrl and dispatch ^C via the accessory bar.
        await tester.tap(
          find.byKey(const ValueKey('terminal_key_ctrl_toggle')),
        );
        await tester.pump();
        expect(cubit.state.ctrlMode, TerminalModifierMode.armed);

        await tester.tap(
          find.byKey(const ValueKey('terminal_key_ctrl_c_button')),
        );
        await tester.pump();
        expect(cubit.state.ctrlMode, TerminalModifierMode.off);
        expect(gateway.sent.last.type, 'terminal_input');
        expect(_decode(gateway.sent.last)['data'], '\x03');
        // Let the resize debounce fire before the tree is torn down.
        await tester.pump(const Duration(milliseconds: 100));
      },
    );

    testWidgets(
      'renders compact embedded pane without AppBar and forwards onClose',
      (tester) async {
        tester.view.physicalSize = const Size(1200, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await openActiveTerminal(tester);
        var closed = false;

        await tester.pumpWidget(
          _wrapApp(
            BlocProvider<TerminalCubit>.value(
              value: cubit,
              child: TerminalScreen(
                projectPath: '/tmp/sozoro',
                embedded: true,
                onClose: () => closed = true,
              ),
            ),
            theme: AppTheme.lightTheme,
          ),
        );
        await tester.pump();

        expect(
          find.byKey(const ValueKey('terminal_embedded_pane')),
          findsOneWidget,
        );
        expect(find.byType(AppBar), findsNothing);
        expect(find.byType(TerminalTabBar), findsOneWidget);
        expect(find.byType(TerminalViewPane), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey('terminal_close_pane_button')),
        );
        expect(closed, isTrue);
        // Let the resize debounce fire before the tree is torn down.
        await tester.pump(const Duration(milliseconds: 100));
      },
    );

    testWidgets('shows unsupportedBridge error UI inside TerminalScreen', (
      tester,
    ) async {
      gateway.supportsTerminal = false;
      cubit.loadOrOpen();

      await tester.pumpWidget(
        _wrapApp(
          BlocProvider<TerminalCubit>.value(
            value: cubit,
            child: const TerminalScreen(embedded: true),
          ),
        ),
      );
      await tester.pump();

      expect(
        find.byKey(const ValueKey('terminal_error_unsupportedBridge')),
        findsOneWidget,
      );
      expect(find.text(kTerminalBridgeUpdateCommand), findsOneWidget);
      expect(find.byType(TerminalAccessoryBar), findsNothing);
    });

    testWidgets('reports focus changes via onFocusChanged', (tester) async {
      await openActiveTerminal(tester);
      final focusEvents = <bool>[];

      await tester.pumpWidget(
        _wrapApp(
          BlocProvider<TerminalCubit>.value(
            value: cubit,
            child: TerminalScreen(
              embedded: true,
              onFocusChanged: focusEvents.add,
            ),
          ),
        ),
      );
      await tester.pump();

      expect(focusEvents, contains(true));

      // Removing the screen reports focus lost so desktop shortcuts re-enable.
      await tester.pumpWidget(_wrapApp(const SizedBox.shrink()));
      await tester.pump();
      expect(focusEvents.last, isFalse);
      // Let the resize debounce fire before the tree is torn down.
      await tester.pump(const Duration(milliseconds: 100));
    });
  });
}
