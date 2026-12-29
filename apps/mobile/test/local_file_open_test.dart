import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ccpocket/features/file_browser/file_browser_view.dart';
import 'package:ccpocket/features/file_peek/file_peek_sheet.dart';
import 'package:ccpocket/features/file_peek/local_file_actions.dart';
import 'package:ccpocket/features/file_peek/state/local_bridge_locality_cubit.dart';
import 'package:ccpocket/features/file_peek/state/local_bridge_locality_state.dart';
import 'package:ccpocket/features/file_peek/widgets/external_open_button.dart';
import 'package:ccpocket/features/file_peek/widgets/finder_reveal_button.dart';
import 'package:ccpocket/features/settings/state/settings_cubit.dart';
import 'package:ccpocket/features/settings/widgets/local_file_open_settings_tile.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/models/local_file_open_mode.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/models/protocol_version.dart';
import 'package:ccpocket/services/bridge_service.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:ccpocket/widgets/markdown/ccpocket_markdown.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_kit/markdown_kit.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeBridge extends BridgeService {
  final responses = StreamController<ServerMessage>.broadcast();
  final statusController = StreamController<BridgeConnectionState>.broadcast();
  final sessionListController = StreamController<List<SessionInfo>>.broadcast();
  final fileContentController =
      StreamController<FileContentMessage>.broadcast();
  final fileListController = StreamController<List<String>>.broadcast();

  final List<Map<String, dynamic>> sentMessages = [];
  Completer<Map<String, dynamic>>? nextSent;
  bool connected = true;
  int epoch = 1;
  ProtocolCompatibility? compatibility = ProtocolCompatibility.fromBridgeJson({
    'minimumProtocolVersion': 1,
    'protocolVersion': 1,
  });
  void Function(Map<String, dynamic> json)? onSend;

  @override
  Stream<ServerMessage> get messages => responses.stream;
  @override
  Stream<BridgeConnectionState> get connectionStatus => statusController.stream;
  @override
  Stream<List<SessionInfo>> get sessionList => sessionListController.stream;
  @override
  Stream<FileContentMessage> get fileContent => fileContentController.stream;
  @override
  Stream<List<String>> get fileList => fileListController.stream;
  @override
  bool get isConnected => connected;
  @override
  int get connectionEpoch => epoch;
  @override
  ProtocolCompatibility? get protocolCompatibility => compatibility;

  @override
  void send(ClientMessage message) {
    final json = jsonDecode(message.toJson()) as Map<String, dynamic>;
    sentMessages.add(json);
    if (nextSent != null && !nextSent!.isCompleted) {
      nextSent!.complete(json);
    }
    onSend?.call(json);
  }

  @override
  void dispose() {
    responses.close();
    statusController.close();
    sessionListController.close();
    fileContentController.close();
    fileListController.close();
    super.dispose();
  }
}

class _FixedLocalityCubit extends LocalBridgeLocalityCubit {
  _FixedLocalityCubit(super.bridge, LocalBridgeLocality locality)
    : super(isMacOS: () => false) {
    emit(LocalBridgeLocalityState(locality: locality, checkedEpoch: 1));
  }
}

Future<void> _expectClosed(int port) async {
  await expectLater(
    Socket.connect(
      InternetAddress.loopbackIPv4,
      port,
      timeout: const Duration(milliseconds: 500),
    ),
    throwsA(isA<SocketException>()),
  );
}

Future<SettingsCubit> _createSettingsCubit({
  LocalFileOpenMode mode = LocalFileOpenMode.externalApp,
}) async {
  SharedPreferences.setMockInitialValues({'local_file_open_mode': mode.name});
  final prefs = await SharedPreferences.getInstance();
  return SettingsCubit(prefs);
}

Widget _wrapApp({
  required Widget child,
  SettingsCubit? settingsCubit,
  LocalBridgeLocalityCubit? localityCubit,
}) {
  Widget content = Scaffold(body: child);
  final providers = <BlocProvider<dynamic>>[
    if (settingsCubit != null)
      BlocProvider<SettingsCubit>.value(value: settingsCubit),
    if (localityCubit != null)
      BlocProvider<LocalBridgeLocalityCubit>.value(value: localityCubit),
  ];
  if (providers.isNotEmpty) {
    content = MultiBlocProvider(providers: providers, child: content);
  }
  return MaterialApp(
    locale: const Locale('en'),
    theme: AppTheme.lightTheme,
    localizationsDelegates: appLocalizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: content,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});

  group('isDefaultExternalOpenPath', () {
    test('returns true for safe document extensions', () {
      for (final path in [
        'docs/report.html',
        'docs/page.HTM',
        'out/spec.pdf',
        'data/table.csv',
        'data/table.tsv',
        'docs/notes.doc',
        'docs/notes.docx',
        'docs/sheet.xls',
        'docs/sheet.xlsx',
        'docs/deck.ppt',
        'docs/deck.pptx',
        'docs/text.rtf',
        'docs/open.odt',
        'docs/open.ods',
        'docs/open.odp',
        'docs/apple.pages',
        'docs/apple.numbers',
        'docs/apple.key',
        'docs/apple.keyx',
        'books/guide.epub',
        'design/mock.psd',
        'design/logo.ai',
        'design/ui.sketch',
      ]) {
        expect(isDefaultExternalOpenPath(path), isTrue, reason: path);
      }
    });

    test('returns false for line-suffixed paths, code, media, and scripts', () {
      for (final path in [
        'docs/report.html:42',
        'docs/report.html:42:3',
        'lib/main.dart',
        'src/app.ts',
        'README.md',
        'assets/photo.png',
        'assets/demo.mp4',
        'scripts/run.sh',
        'scripts/open.command',
        '.html',
        '.env',
        'Makefile',
      ]) {
        expect(isDefaultExternalOpenPath(path), isFalse, reason: path);
      }
      expect(hasFileLineSuffix('docs/report.html:42:3'), isTrue);
      expect(stripFileLineSuffix('docs/report.html:42:3'), 'docs/report.html');
    });
  });

  group('LocalBridgeLocalityCubit', () {
    test('probes once after connected and compatible negotiation, then resets on disconnect/epoch change', () async {
      final bridge = _FakeBridge()
        ..connected = false
        ..compatibility = null;
      final cubit = LocalBridgeLocalityCubit(bridge, isMacOS: () => true);
      addTearDown(bridge.dispose);
      addTearDown(cubit.close);

      // Disconnected/incompatible does not probe.
      expect(bridge.sentMessages, isEmpty);

      bridge.connected = true;
      bridge.statusController.add(BridgeConnectionState.connected);
      await pumpEventQueue();
      expect(bridge.sentMessages, isEmpty);

      // Compatible sessionList triggers one check_local_bridge probe.
      bridge.compatibility = ProtocolCompatibility.fromBridgeJson({
        'minimumProtocolVersion': 1,
        'protocolVersion': 1,
      });
      bridge.nextSent = Completer<Map<String, dynamic>>();
      bridge.sessionListController.add(const []);
      final req1 = await bridge.nextSent!.future;
      expect(req1['type'], 'check_local_bridge');
      expect(cubit.state.locality, LocalBridgeLocality.checking);

      // Verify loopback proof works and closes after completion.
      final socket = await Socket.connect(
        InternetAddress.loopbackIPv4,
        req1['proofPort'] as int,
      );
      expect(
        await socket.cast<List<int>>().transform(ascii.decoder).join(),
        req1['proofToken'],
      );
      socket.destroy();

      bridge.responses.add(
        LocalBridgeCheckResultMessage(
          requestId: req1['requestId'] as String,
          isLocal: true,
          platform: 'darwin',
        ),
      );
      await pumpEventQueue();
      expect(cubit.state.locality, LocalBridgeLocality.localMac);
      expect(cubit.isLocalMac, isTrue);
      await _expectClosed(req1['proofPort'] as int);

      // Repeated sessionList on same epoch does not re-probe.
      bridge.sessionListController.add(const []);
      await pumpEventQueue();
      expect(bridge.sentMessages.length, 1);

      // Disconnect resets to unknown.
      bridge.connected = false;
      bridge.statusController.add(BridgeConnectionState.disconnected);
      await pumpEventQueue();
      expect(cubit.state.locality, LocalBridgeLocality.unknown);
      expect(cubit.state.checkedEpoch, isNull);

      // Reconnect with new epoch re-probes.
      bridge.connected = true;
      bridge.epoch = 2;
      bridge.nextSent = Completer<Map<String, dynamic>>();
      bridge.statusController.add(BridgeConnectionState.connected);
      final req2 = await bridge.nextSent!.future;
      bridge.responses.add(
        LocalBridgeCheckResultMessage(
          requestId: req2['requestId'] as String,
          isLocal: true,
          platform: 'linux',
        ),
      );
      await pumpEventQueue();
      expect(cubit.state.locality, LocalBridgeLocality.remote);
      await _expectClosed(req2['proofPort'] as int);
    });

    test(
      'handles unsupported_message and timeout and cleans up socket',
      () async {
        final bridgeUnsupported = _FakeBridge();
        bridgeUnsupported.onSend = (req) {
          bridgeUnsupported.responses.add(
            const ErrorMessage(
              message: 'check_local_bridge',
              errorCode: 'unsupported_message',
            ),
          );
        };
        final cubitUnsupported = LocalBridgeLocalityCubit(
          bridgeUnsupported,
          isMacOS: () => true,
        );
        final locality = await cubitUnsupported.ensureChecked();
        expect(locality, LocalBridgeLocality.unsupported);
        await _expectClosed(
          bridgeUnsupported.sentMessages.single['proofPort'] as int,
        );
        await cubitUnsupported.close();
        bridgeUnsupported.dispose();

        final bridgeTimeout = _FakeBridge();
        final cubitTimeout = LocalBridgeLocalityCubit(
          bridgeTimeout,
          isMacOS: () => true,
          timeout: const Duration(milliseconds: 25),
        );
        final timedOut = await cubitTimeout.ensureChecked();
        expect(timedOut, LocalBridgeLocality.unknown);
        expect(cubitTimeout.state.checkedEpoch, isNull);
        await _expectClosed(
          bridgeTimeout.sentMessages.single['proofPort'] as int,
        );
        // Transient timeout stays retryable on the same epoch.
        bridgeTimeout.onSend = (req) {
          bridgeTimeout.responses.add(
            LocalBridgeCheckResultMessage(
              requestId: req['requestId'] as String,
              isLocal: true,
              platform: 'darwin',
            ),
          );
        };
        expect(
          await cubitTimeout.ensureChecked(),
          LocalBridgeLocality.localMac,
        );
        expect(bridgeTimeout.sentMessages.length, 2);
        await cubitTimeout.close();
        bridgeTimeout.dispose();

        // Fail closed when isLocal is true but platform is omitted.
        final bridgeNoPlatform = _FakeBridge();
        bridgeNoPlatform.onSend = (req) {
          bridgeNoPlatform.responses.add(
            LocalBridgeCheckResultMessage(
              requestId: req['requestId'] as String,
              isLocal: true,
            ),
          );
        };
        final cubitNoPlatform = LocalBridgeLocalityCubit(
          bridgeNoPlatform,
          isMacOS: () => true,
        );
        expect(
          await cubitNoPlatform.ensureChecked(),
          LocalBridgeLocality.remote,
        );
        await cubitNoPlatform.close();
        bridgeNoPlatform.dispose();
      },
    );
  });

  group('openFileLocally', () {
    test(
      'handles success and error responses and always closes socket',
      () async {
        final bridge = _FakeBridge();
        addTearDown(bridge.dispose);

        // Success
        bridge.onSend = (req) {
          expect(req['type'], 'open_file_local');
          expect(req['projectPath'], '/project');
          expect(req['filePath'], 'docs/index.html');
          bridge.responses.add(
            FileOpenResultMessage(requestId: req['requestId'] as String),
          );
        };
        expect(
          await openFileLocally(
            bridge: bridge,
            projectPath: '/project',
            filePath: 'docs/index.html',
          ),
          isNull,
        );
        await _expectClosed(bridge.sentMessages.last['proofPort'] as int);

        // unsafe_file_type, not_local_mac, bridge_update_required
        for (final expected in [
          'unsafe_file_type',
          'not_local_mac',
          'bridge_update_required',
        ]) {
          bridge.onSend = (req) {
            bridge.responses.add(
              expected == 'bridge_update_required'
                  ? const ErrorMessage(
                      message: 'open_file_local',
                      errorCode: 'unsupported_message',
                    )
                  : FileOpenResultMessage(
                      requestId: req['requestId'] as String,
                      errorCode: expected,
                    ),
            );
          };
          expect(
            await openFileLocally(
              bridge: bridge,
              projectPath: '/project',
              filePath: 'docs/index.html',
            ),
            expected,
          );
          await _expectClosed(bridge.sentMessages.last['proofPort'] as int);
        }
      },
    );
  });

  group('openFilePeek routing', () {
    testWidgets(
      'externalApp mode opens safe docs externally and flips with alt',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        try {
          final bridge = _FakeBridge();
          bridge.onSend = (req) {
            if (req['type'] == 'open_file_local') {
              bridge.responses.add(
                FileOpenResultMessage(requestId: req['requestId'] as String),
              );
            }
          };
          final settings = await _createSettingsCubit(
            mode: LocalFileOpenMode.externalApp,
          );
          final locality = _FixedLocalityCubit(
            bridge,
            LocalBridgeLocality.localMac,
          );
          late BuildContext capturedContext;
          await tester.pumpWidget(
            _wrapApp(
              settingsCubit: settings,
              localityCubit: locality,
              child: Builder(
                builder: (context) {
                  capturedContext = context;
                  return const Text('home');
                },
              ),
            ),
          );

          // HTML -> external open.
          await tester.runAsync(
            () => openFilePeek(
              capturedContext,
              bridge: bridge,
              projectPath: '/project',
              filePath: 'docs/index.html',
              projectFiles: const ['docs/index.html', 'lib/main.dart'],
              alternateModifier: false,
            ),
          );
          expect(bridge.sentMessages.last['type'], 'open_file_local');
          expect(find.byType(FileBrowserView), findsNothing);

          // Alt + Dart -> external open.
          bridge.sentMessages.clear();
          await tester.runAsync(
            () => openFilePeek(
              capturedContext,
              bridge: bridge,
              projectPath: '/project',
              filePath: 'lib/main.dart',
              projectFiles: const ['lib/main.dart'],
              alternateModifier: true,
            ),
          );
          expect(bridge.sentMessages.last['type'], 'open_file_local');
          expect(bridge.sentMessages.last['filePath'], 'lib/main.dart');

          // Alt + HTML -> in-app preview.
          bridge.sentMessages.clear();
          final altHtmlPreview = openFilePeek(
            capturedContext,
            bridge: bridge,
            projectPath: '/project',
            filePath: 'docs/index.html',
            projectFiles: const ['docs/index.html'],
            alternateModifier: true,
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 600));
          expect(
            bridge.sentMessages.where((m) => m['type'] == 'open_file_local'),
            isEmpty,
          );
          expect(find.byType(FileBrowserView), findsOneWidget);
          Navigator.of(capturedContext).pop();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 600));
          unawaited(altHtmlPreview);
          unawaited(locality.close());
          unawaited(settings.close());
          bridge.dispose();
          await tester.pump();
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );

    testWidgets('line-suffixed HTML opens preview', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      try {
        final bridge = _FakeBridge();
        final settings = await _createSettingsCubit(
          mode: LocalFileOpenMode.externalApp,
        );
        final locality = _FixedLocalityCubit(
          bridge,
          LocalBridgeLocality.localMac,
        );
        late BuildContext capturedContext;
        await tester.pumpWidget(
          _wrapApp(
            settingsCubit: settings,
            localityCubit: locality,
            child: Builder(
              builder: (context) {
                capturedContext = context;
                return const Text('home');
              },
            ),
          ),
        );

        // Line-suffixed HTML opens in-app preview by default.
        final lineHtmlPreview = openFilePeek(
          capturedContext,
          bridge: bridge,
          projectPath: '/project',
          filePath: 'docs/index.html:12',
          projectFiles: const ['docs/index.html'],
          alternateModifier: false,
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        expect(
          bridge.sentMessages.where((m) => m['type'] == 'open_file_local'),
          isEmpty,
        );
        expect(find.byType(FileBrowserView), findsOneWidget);
        Navigator.of(capturedContext).pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        unawaited(lineHtmlPreview);
        unawaited(locality.close());
        unawaited(settings.close());
        bridge.dispose();
        await tester.pump();
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('falls back to FilePeek sheet on unsafe_file_type', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      try {
        final bridge = _FakeBridge();
        final fallbackSent = Completer<void>();
        bridge.onSend = (req) {
          if (req['type'] == 'open_file_local') {
            bridge.responses.add(
              FileOpenResultMessage(
                requestId: req['requestId'] as String,
                errorCode: 'unsafe_file_type',
              ),
            );
            if (!fallbackSent.isCompleted) fallbackSent.complete();
          }
        };
        final settings = await _createSettingsCubit(
          mode: LocalFileOpenMode.externalApp,
        );
        final locality = _FixedLocalityCubit(
          bridge,
          LocalBridgeLocality.localMac,
        );
        late BuildContext capturedContext;
        await tester.pumpWidget(
          _wrapApp(
            settingsCubit: settings,
            localityCubit: locality,
            child: Builder(
              builder: (context) {
                capturedContext = context;
                return const Text('home');
              },
            ),
          ),
        );

        final fallbackFuture = openFilePeek(
          capturedContext,
          bridge: bridge,
          projectPath: '/project',
          filePath: 'docs/index.html',
          projectFiles: const ['docs/index.html'],
          alternateModifier: false,
        );
        await tester.runAsync(() async {
          await fallbackSent.future;
          await Future<void>.delayed(const Duration(milliseconds: 30));
        });
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        expect(
          find.text(
            'This file type cannot be opened externally for safety reasons.',
          ),
          findsOneWidget,
        );
        expect(find.byType(FileBrowserView), findsOneWidget);
        Navigator.of(capturedContext).pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        unawaited(fallbackFuture);
        unawaited(locality.close());
        unawaited(settings.close());
        bridge.dispose();
        await tester.pump();
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('inAppPreview mode previews HTML and flips with alt', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      try {
        final bridge = _FakeBridge();
        bridge.onSend = (req) {
          if (req['type'] == 'open_file_local') {
            bridge.responses.add(
              FileOpenResultMessage(requestId: req['requestId'] as String),
            );
          }
        };
        final settings = await _createSettingsCubit(
          mode: LocalFileOpenMode.inAppPreview,
        );
        final locality = _FixedLocalityCubit(
          bridge,
          LocalBridgeLocality.localMac,
        );
        late BuildContext capturedContext;
        await tester.pumpWidget(
          _wrapApp(
            settingsCubit: settings,
            localityCubit: locality,
            child: Builder(
              builder: (context) {
                capturedContext = context;
                return const Text('home');
              },
            ),
          ),
        );

        await tester.runAsync(
          () => openFilePeek(
            capturedContext,
            bridge: bridge,
            projectPath: '/project',
            filePath: 'docs/index.html',
            projectFiles: const ['docs/index.html'],
            alternateModifier: true,
          ),
        );
        expect(bridge.sentMessages.last['type'], 'open_file_local');

        bridge.sentMessages.clear();
        final inAppPreviewFuture = openFilePeek(
          capturedContext,
          bridge: bridge,
          projectPath: '/project',
          filePath: 'docs/index.html',
          projectFiles: const ['docs/index.html'],
          alternateModifier: false,
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        expect(find.byType(FileBrowserView), findsOneWidget);
        Navigator.of(capturedContext).pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        unawaited(inAppPreviewFuture);
        unawaited(locality.close());
        unawaited(settings.close());
        bridge.dispose();
        await tester.pump();
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('ask mode shows dialog and remote opens preview directly', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      try {
        final bridge = _FakeBridge();
        final askSent = Completer<void>();
        bridge.onSend = (req) {
          if (req['type'] == 'open_file_local') {
            bridge.responses.add(
              FileOpenResultMessage(requestId: req['requestId'] as String),
            );
            if (!askSent.isCompleted) askSent.complete();
          }
        };
        final settings = await _createSettingsCubit(
          mode: LocalFileOpenMode.ask,
        );
        final locality = _FixedLocalityCubit(
          bridge,
          LocalBridgeLocality.localMac,
        );
        late BuildContext capturedContext;
        await tester.pumpWidget(
          _wrapApp(
            settingsCubit: settings,
            localityCubit: locality,
            child: Builder(
              builder: (context) {
                capturedContext = context;
                return const Text('home');
              },
            ),
          ),
        );

        final askFuture = openFilePeek(
          capturedContext,
          bridge: bridge,
          projectPath: '/project',
          filePath: 'docs/index.html',
          projectFiles: const ['docs/index.html'],
          alternateModifier: false,
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('local_file_open_ask_external_button')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('local_file_open_ask_preview_button')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('local_file_open_ask_reveal_button')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const ValueKey('local_file_open_ask_external_button')),
        );
        await tester.pump();
        await tester.runAsync(() async {
          await askSent.future;
          await Future<void>.delayed(const Duration(milliseconds: 30));
        });
        unawaited(askFuture);
        expect(bridge.sentMessages.last['type'], 'open_file_local');

        final remote = _FixedLocalityCubit(bridge, LocalBridgeLocality.remote);
        bridge.sentMessages.clear();
        await tester.pumpWidget(
          _wrapApp(
            settingsCubit: settings,
            localityCubit: remote,
            child: Builder(
              builder: (context) {
                capturedContext = context;
                return const Text('home');
              },
            ),
          ),
        );
        final remotePreviewFuture = openFilePeek(
          capturedContext,
          bridge: bridge,
          projectPath: '/project',
          filePath: 'docs/index.html',
          projectFiles: const ['docs/index.html'],
          alternateModifier: false,
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        expect(
          bridge.sentMessages.where((m) => m['type'] == 'open_file_local'),
          isEmpty,
        );
        expect(find.byType(FileBrowserView), findsOneWidget);
        Navigator.of(capturedContext).pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        unawaited(remotePreviewFuture);
        unawaited(locality.close());
        unawaited(remote.close());
        unawaited(settings.close());
        bridge.dispose();
        await tester.pump();
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  });

  group('Widgets', () {
    testWidgets('ExternalOpenButton and FinderRevealButton respect locality', (
      tester,
    ) async {
      final bridge = _FakeBridge();
      final openErrSent = Completer<void>();
      bridge.onSend = (req) {
        bridge.responses.add(
          FileOpenResultMessage(
            requestId: req['requestId'] as String,
            errorCode: 'unsafe_file_type',
          ),
        );
        if (!openErrSent.isCompleted) openErrSent.complete();
      };
      final remote = _FixedLocalityCubit(bridge, LocalBridgeLocality.remote);
      final localMac = _FixedLocalityCubit(
        bridge,
        LocalBridgeLocality.localMac,
      );
      addTearDown(bridge.dispose);
      addTearDown(remote.close);
      addTearDown(localMac.close);

      await tester.pumpWidget(
        _wrapApp(
          localityCubit: remote,
          child: Row(
            children: [
              ExternalOpenButton(
                bridge: bridge,
                projectPath: '/project',
                filePath: 'docs/index.html',
              ),
              FinderRevealButton(
                bridge: bridge,
                projectPath: '/project',
                filePath: 'docs/index.html',
              ),
            ],
          ),
        ),
      );
      expect(
        find.byKey(const ValueKey('file_peek_open_external_button')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('file_peek_reveal_finder_button')),
        findsNothing,
      );

      await tester.pumpWidget(
        _wrapApp(
          localityCubit: localMac,
          child: Row(
            children: [
              ExternalOpenButton(
                bridge: bridge,
                projectPath: '/project',
                filePath: 'docs/index.html',
              ),
              FinderRevealButton(
                bridge: bridge,
                projectPath: '/project',
                filePath: 'docs/index.html',
              ),
            ],
          ),
        ),
      );
      expect(
        find.byKey(const ValueKey('file_peek_open_external_button')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('file_peek_reveal_finder_button')),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(const ValueKey('file_peek_open_external_button')),
      );
      await tester.runAsync(() async {
        await openErrSent.future;
        await Future<void>.delayed(const Duration(milliseconds: 30));
      });
      await tester.pumpAndSettle();
      expect(
        find.text(
          'This file type cannot be opened externally for safety reasons.',
        ),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('LocalFileOpenSettingsTile saves selected mode', (
      tester,
    ) async {
      final settings = await _createSettingsCubit();
      addTearDown(settings.close);

      await tester.pumpWidget(
        _wrapApp(
          settingsCubit: settings,
          child: const LocalFileOpenSettingsTile(),
        ),
      );

      await tester.tap(
        find.byKey(const ValueKey('local_file_open_settings_button')),
      );
      await tester.pumpAndSettle();
      expect(
        find.text('HTML opened in an external browser executes JavaScript.'),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(const ValueKey('local_file_open_mode_field')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ask every time').last);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('local_file_open_save_button')),
      );
      await tester.pumpAndSettle();

      expect(settings.state.localFileOpenMode, LocalFileOpenMode.ask);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('local_file_open_mode'), 'ask');
    });

    testWidgets(
      'HtmlPreviewExternalOpenBanner displays notice and triggers action',
      (tester) async {
        var opened = false;
        await tester.pumpWidget(
          _wrapApp(
            child: HtmlPreviewExternalOpenBanner(
              onOpenExternal: () => opened = true,
            ),
          ),
        );
        expect(
          find.byKey(const ValueKey('file_peek_html_open_external_bar')),
          findsOneWidget,
        );
        expect(
          find.text(
            'Scripts and external resources are disabled in this preview.',
          ),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const ValueKey('file_peek_html_open_external_button')),
        );
        await tester.pump();
        expect(opened, isTrue);
      },
    );

    testWidgets(
      'hitTestFilePathAtGlobal and right-click target file links but not plain text',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        try {
          String? menuFilePath;
          final controller = MarkdownSelectionController();
          addTearDown(controller.dispose);
          late BuildContext capturedContext;

          await tester.pumpWidget(
            _wrapApp(
              child: CcpocketSelectionScope(
                controller: controller,
                onFileLinkContextMenu: (filePath, _) => menuFilePath = filePath,
                child: Builder(
                  builder: (context) {
                    capturedContext = context;
                    return CcpocketMarkdown(
                      data: 'See `docs/index.html` and plain words.',
                      knownPathSuffixes: const {'docs/index.html'},
                      onFileTap: (_) {},
                    );
                  },
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final paragraphBox = tester.renderObject<RenderSelectableParagraph>(
            find.bySubtype<RichText>().first,
          );
          final text = paragraphBox.baseText.toPlainText();
          final fileStart = text.indexOf('docs/index.html');
          final fileBoxes = paragraphBox.getBoxesForSelection(
            TextSelection(
              baseOffset: fileStart,
              extentOffset: fileStart + 'docs/index.html'.length,
            ),
          );
          final fileCenter = paragraphBox.localToGlobal(
            fileBoxes.first.toRect().center,
          );

          final plainStart = text.indexOf('plain');
          final plainBoxes = paragraphBox.getBoxesForSelection(
            TextSelection(
              baseOffset: plainStart,
              extentOffset: plainStart + 'plain'.length,
            ),
          );
          final plainCenter = paragraphBox.localToGlobal(
            plainBoxes.first.toRect().center,
          );

          expect(
            hitTestFilePathAtGlobal(capturedContext, fileCenter),
            'docs/index.html',
          );
          expect(hitTestFilePathAtGlobal(capturedContext, plainCenter), isNull);

          // Secondary click on file link calls onFileLinkContextMenu.
          final linkGesture = await tester.startGesture(
            fileCenter,
            kind: PointerDeviceKind.mouse,
            buttons: kSecondaryMouseButton,
          );
          await linkGesture.up();
          await tester.pumpAndSettle();
          expect(menuFilePath, 'docs/index.html');
          expect(controller.hasSelection, isFalse);

          // Secondary click with 10px drift (within kTouchSlop) still opens
          // file link context menu without triggering word selection.
          menuFilePath = null;
          final driftGesture = await tester.startGesture(
            fileCenter,
            kind: PointerDeviceKind.mouse,
            buttons: kSecondaryMouseButton,
          );
          await driftGesture.moveBy(const Offset(10, 0));
          await driftGesture.up();
          await tester.pumpAndSettle();
          expect(menuFilePath, 'docs/index.html');
          expect(controller.hasSelection, isFalse);

          // Cancelled secondary pointer does not call onFileLinkContextMenu.
          menuFilePath = null;
          final cancelGesture = await tester.startGesture(
            fileCenter,
            kind: PointerDeviceKind.mouse,
            buttons: kSecondaryMouseButton,
          );
          await cancelGesture.cancel();
          await tester.pumpAndSettle();
          expect(menuFilePath, isNull);

          // Secondary click on plain text does not call onFileLinkContextMenu.
          menuFilePath = null;
          final plainGesture = await tester.startGesture(
            plainCenter,
            kind: PointerDeviceKind.mouse,
            buttons: kSecondaryMouseButton,
          );
          await plainGesture.up();
          await tester.pumpAndSettle();
          expect(menuFilePath, isNull);
          await tester.pumpWidget(const SizedBox());
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );
  });
}
