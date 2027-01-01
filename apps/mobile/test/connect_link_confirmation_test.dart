import 'dart:async';
import 'dart:convert';

import 'package:ccpocket/features/session_list/session_list_screen.dart';
import 'package:ccpocket/features/session_list/state/session_list_cubit.dart';
import 'package:ccpocket/features/settings/state/settings_cubit.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/models/machine.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/providers/bridge_cubits.dart';
import 'package:ccpocket/providers/machine_manager_cubit.dart';
import 'package:ccpocket/services/bridge_endpoint_probe.dart';
import 'package:ccpocket/services/bridge_service.dart';
import 'package:ccpocket/services/connection_url_parser.dart';
import 'package:ccpocket/services/draft_service.dart';
import 'package:ccpocket/services/in_app_review_service.dart';
import 'package:ccpocket/services/machine_manager_service.dart';
import 'package:ccpocket/services/revenuecat_service.dart';
import 'package:ccpocket/services/ssh_bridge_tunnel_service.dart';
import 'package:ccpocket/services/support_banner_service.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'pairing/fake_pairing_bridge.dart';

/// Records connection attempts instead of opening a WebSocket.
class _RecordingBridgeService extends BridgeService {
  final connectUrls = <String>[];

  @override
  void connect(String url) => connectUrls.add(url);
}

class _RecordingTunnelService extends SshBridgeTunnelService {
  _RecordingTunnelService(super.machineManager);

  int closeAllCalls = 0;

  @override
  Future<void> closeAll() async => closeAllCalls++;

  @override
  Future<void> closeAllExcept(String machineId) async {}
}

/// Health probe of the machine list: answers without any HTTP request.
class _UnreachableProbe extends BridgeEndpointProbe {
  @override
  Future<BridgeEndpointProbeResult> probe({
    required String host,
    required int port,
    required BridgeConnectionMode mode,
    Duration timeout = const Duration(seconds: 3),
  }) async => const BridgeEndpointProbeResult.unreachable();
}

class _FakeRevenueCatService extends RevenueCatService {
  _FakeRevenueCatService()
    : super(publicApiKey: '', platform: TargetPlatform.iOS) {
    supporterState.value = const SupporterState.inactive();
    catalogState.value = const SupportCatalogState.unavailable();
  }
}

const _dialog = ValueKey('external_connect_dialog');
const _cancelButton = ValueKey('external_connect_cancel_button');
const _connectButton = ValueKey('external_connect_confirm_button');
const _replaceKeyButton = ValueKey('external_connect_replace_key_button');
const _replaceKeyDialog = ValueKey('external_connect_replace_key_dialog');
const _replaceKeyConfirmButton = ValueKey(
  'external_connect_replace_key_confirm_button',
);
const _addressInput = ValueKey('quick_connect_input');
const _pasteButton = ValueKey('quick_connect_paste_button');
const _addressSubmitButton = ValueKey('quick_connect_submit_button');

/// The user's own Bridge: saved, and the auto-connect target.
const _ownHost = '10.0.0.5';
const _ownUrl = 'ws://10.0.0.5:8765';

/// The host a link from outside names. Nothing is sent to it: every HTTP
/// request of the app is answered by [_Harness.run]'s fake client.
const _linkHost = '203.0.113.7';
const _linkUrl = 'ws://203.0.113.7:8798';

/// A machine the user saved as secure-only, with a stored API key.
const _savedHost = 'bridge.example.com';

class _Harness {
  final bridge = _RecordingBridgeService();
  final notifier = ValueNotifier<ConnectionParams?>(null);

  /// Every `package:http` request the app made.
  final requests = <Uri>[];
  String? clipboard;

  /// Answers `/pair/*`; the Bridge then also says that it needs a key.
  FakePairingBridge? pairing;

  /// Hosts that answer `/health` over HTTP only.
  final withoutTls = <String>{};

  late final SharedPreferences prefs;
  late final MachineManagerService machines;
  late final _RecordingTunnelService tunnels;

  /// Runs [body] with a fake HTTP client that answers `/health` like a
  /// Bridge and records what was requested.
  static Future<void> run(Future<void> Function(_Harness h) body) {
    final h = _Harness();
    return http.runWithClient(
      () => body(h),
      () => MockClient((request) async {
        h.requests.add(request.url);
        final pairing = h.pairing;
        if (pairing != null && request.url.path.startsWith('/pair/')) {
          return pairing.handle(request);
        }
        final answers =
            request.url.path == '/health' &&
            !(request.url.scheme == 'https' &&
                h.withoutTls.contains(request.url.host));
        return answers
            ? http.Response(
                jsonEncode({
                  'status': 'ok',
                  if (pairing != null) 'auth': 'required',
                }),
                200,
              )
            : http.Response('', 404);
      }),
    );
  }

  Future<void> init({String? autoConnectUrl}) async {
    SharedPreferences.setMockInitialValues({'bridge_url': ?autoConnectUrl});
    prefs = await SharedPreferences.getInstance();
    machines = MachineManagerService(
      prefs,
      const FlutterSecureStorage(),
      endpointProbe: _UnreachableProbe(),
      versionHttpGet: (_) async => http.Response('', 404),
    );
    tunnels = _RecordingTunnelService(machines);
  }

  Future<Machine> saveOwnBridge() => machines.recordConnection(
    host: _ownHost,
    port: 8765,
    apiKey: 'own-key',
    useSsl: false,
    connectionMode: BridgeConnectionMode.standardOnly,
  );

  Future<Machine> saveSecureMachine() => machines.recordConnection(
    host: _savedHost,
    port: 8765,
    name: 'Office Mac',
    apiKey: 'stored-key',
    useSsl: true,
    connectionMode: BridgeConnectionMode.secureOnly,
  );

  Future<void> pump(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final reviewService = InAppReviewService(prefs: prefs);
    final supportBannerService = SupportBannerService(
      prefs: prefs,
      reviewService: reviewService,
    );
    final revenueCatService = _FakeRevenueCatService();
    final connectionCubit = ConnectionCubit(
      BridgeConnectionState.disconnected,
      bridge.connectionStatus,
    );
    final activeSessionsCubit = ActiveSessionsCubit(
      const [],
      bridge.sessionList,
    );
    final galleryCubit = GalleryCubit(const [], bridge.galleryStream);
    final fileListCubit = FileListCubit(const [], bridge.fileList);
    final projectHistoryCubit = ProjectHistoryCubit(
      const [],
      bridge.projectHistoryStream,
    );
    final workspaceProjectsCubit = WorkspaceProjectsCubit(
      bridge.projectsState,
      bridge.projectsStream,
    );
    final sessionListCubit = SessionListCubit(bridge: bridge);
    final machineManagerCubit = MachineManagerCubit(machines, null);
    final settingsCubit = SettingsCubit(prefs);
    addTearDown(() async {
      await settingsCubit.close();
      await machineManagerCubit.close();
      await sessionListCubit.close();
      await workspaceProjectsCubit.close();
      await projectHistoryCubit.close();
      await fileListCubit.close();
      await galleryCubit.close();
      await activeSessionsCubit.close();
      await connectionCubit.close();
      supportBannerService.dispose();
      reviewService.dispose();
      unawaited(revenueCatService.dispose());
      bridge.dispose();
      notifier.dispose();
    });

    await tester.pumpWidget(
      MultiRepositoryProvider(
        providers: [
          RepositoryProvider<BridgeService>.value(value: bridge),
          RepositoryProvider<SshBridgeTunnelService>.value(value: tunnels),
          RepositoryProvider<DraftService>.value(value: DraftService(prefs)),
          RepositoryProvider<RevenueCatService>.value(value: revenueCatService),
          RepositoryProvider<SupportBannerService>.value(
            value: supportBannerService,
          ),
        ],
        child: MultiBlocProvider(
          providers: [
            BlocProvider<ConnectionCubit>.value(value: connectionCubit),
            BlocProvider<ActiveSessionsCubit>.value(value: activeSessionsCubit),
            BlocProvider<GalleryCubit>.value(value: galleryCubit),
            BlocProvider<FileListCubit>.value(value: fileListCubit),
            BlocProvider<ProjectHistoryCubit>.value(value: projectHistoryCubit),
            BlocProvider<WorkspaceProjectsCubit>.value(
              value: workspaceProjectsCubit,
            ),
            BlocProvider<SessionListCubit>.value(value: sessionListCubit),
            BlocProvider<MachineManagerCubit>.value(value: machineManagerCubit),
            BlocProvider<SettingsCubit>.value(value: settingsCubit),
          ],
          child: MaterialApp(
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            locale: const Locale('en'),
            theme: AppTheme.darkTheme,
            home: SessionListScreen(
              deepLinkNotifier: notifier,
              clipboardReader: () async => clipboard,
            ),
          ),
        ),
      ),
    );
    await settle(tester);
  }

  /// Lets pending work and dialog transitions finish. The screen can show
  /// an endless loading animation, so `pumpAndSettle` is not usable here.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> tap(WidgetTester tester, Key key) async {
    await tester.tap(find.byKey(key));
    await settle(tester);
  }

  /// Opens the one-field add-machine sheet of the desktop layout.
  Future<void> openAddMachineSheet(WidgetTester tester) async {
    final firstRun = find.byKey(
      const ValueKey('onboarding_manual_add_machine_button'),
    );
    // With saved machines the button is in the header of their list.
    final add = firstRun.evaluate().isEmpty ? find.text('Add') : firstRun;
    await tester.ensureVisible(add);
    await tester.tap(add);
    await settle(tester);
  }

  /// Types [text] into the add-machine sheet key by key. `enterText` sets
  /// the whole text at once, which is what a paste looks like.
  Future<void> typeAddress(WidgetTester tester, String text) async {
    for (var end = 1; end <= text.length; end++) {
      await tester.enterText(find.byKey(_addressInput), text.substring(0, end));
    }
  }

  Iterable<Uri> requestsTo(String host) =>
      requests.where((uri) => uri.host == host);

  /// The machine from [saveSecureMachine] is still secure-only, was never
  /// contacted in clear text, and has [apiKey] stored.
  Future<void> expectSecureMachineKeeps(
    Machine saved, {
    required String apiKey,
  }) async {
    final machine = machines.getMachine(saved.id)!;
    expect(machine.useSsl, isTrue);
    expect(machine.connectionMode, BridgeConnectionMode.secureOnly);
    expect(await machines.getApiKey(saved.id), apiKey);
    expect(
      requestsTo(_savedHost).where((uri) => uri.scheme == 'http'),
      isEmpty,
    );
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  group('connection parameters from outside the app', () {
    testWidgets('a link asks first: until it is accepted, and when it is '
        'declined, nothing is contacted, saved or disconnected', (tester) {
      return _Harness.run((h) async {
        await h.init(autoConnectUrl: _ownUrl);
        await h.saveOwnBridge();
        await h.pump(tester);
        // The app connected to the user's own Bridge on start.
        expect(h.bridge.connectUrls, ['$_ownUrl?token=own-key']);
        final machinesBefore = h.machines.currentMachines;

        Future<void> expectNothingChanged() async {
          expect(h.requestsTo(_linkHost), isEmpty);
          expect(h.bridge.connectUrls, ['$_ownUrl?token=own-key']);
          expect(h.tunnels.closeAllCalls, 0);
          expect(h.machines.currentMachines, machinesBefore);
          expect(
            await h.machines.getApiKey(machinesBefore.single.id),
            'own-key',
          );
          expect(h.prefs.getString('bridge_url'), _ownUrl);
        }

        h.notifier.value = ConnectionParams(
          serverUrl: _linkUrl,
          token: 'link-token',
        );
        await h.settle(tester);

        await expectNothingChanged();
        expect(h.notifier.value, isNull);
        expect(find.byKey(_dialog), findsOneWidget);
        expect(find.text('$_linkHost:8798'), findsOneWidget);
        expect(find.text('WS (Not encrypted)'), findsOneWidget);
        expect(find.textContaining('link-token'), findsNothing);

        await h.tap(tester, _cancelButton);

        await expectNothingChanged();
        expect(find.byKey(_dialog), findsNothing);
        expect(find.text('Server Unreachable'), findsNothing);
      });
    });

    testWidgets('accepting the confirmation pairs as before: the link the '
        'Bridge shows as a QR code connects, is saved and becomes the '
        'auto-connect target', (tester) {
      return _Harness.run((h) async {
        await h.init();
        await h.pump(tester);

        // Encoded as the Bridge does, parsed as the app parses what the OS
        // delivers when the QR code is scanned with the system camera.
        h.notifier.value = ConnectionUrlParser.parse(
          'ccpocket://connect?url=ws%3A%2F%2F203.0.113.7%3A8798'
          '&token=pairing-key',
        ) as ConnectionParams;
        await h.settle(tester);
        expect(h.requestsTo(_linkHost), isEmpty);
        expect(h.bridge.connectUrls, isEmpty);
        expect(h.machines.currentMachines, isEmpty);
        expect(find.byKey(_dialog), findsOneWidget);

        await h.tap(tester, _connectButton);

        expect(find.byKey(_dialog), findsNothing);
        expect(h.requestsTo(_linkHost).map((uri) => '$uri'), [
          'http://$_linkHost:8798/health',
        ]);
        expect(h.bridge.connectUrls, ['$_linkUrl?token=pairing-key']);
        final saved = h.machines.findByHostPort(_linkHost, 8798)!;
        expect(saved.connectionMode, BridgeConnectionMode.standardOnly);
        expect(await h.machines.getApiKey(saved.id), 'pairing-key');
        expect(h.prefs.getString('bridge_url'), _linkUrl);
      });
    });

    testWidgets('a link that arrives on a cold start waits for the answer, '
        'and declining it resumes auto-connect to the saved Bridge', (tester) {
      return _Harness.run((h) async {
        await h.init(autoConnectUrl: _ownUrl);
        await h.saveOwnBridge();
        h.notifier.value = ConnectionParams(
          serverUrl: _linkUrl,
          token: 'link-token',
        );
        await h.pump(tester);

        expect(h.requestsTo(_linkHost), isEmpty);
        expect(h.bridge.connectUrls, isEmpty);
        expect(find.byKey(_dialog), findsOneWidget);

        await h.tap(tester, _cancelButton);

        expect(h.requestsTo(_linkHost), isEmpty);
        expect(h.bridge.connectUrls, ['$_ownUrl?token=own-key']);
        expect(h.machines.currentMachines, hasLength(1));
        expect(h.prefs.getString('bridge_url'), _ownUrl);
      });
    });

    testWidgets('a link for a saved machine cannot replace its API key or '
        'lower its transport', (tester) {
      return _Harness.run((h) async {
        await h.init();
        final saved = await h.saveSecureMachine();
        await h.pump(tester);

        h.notifier.value = ConnectionParams(
          serverUrl: 'ws://$_savedHost:8765',
          token: 'other-key',
        );
        await h.settle(tester);

        await h.expectSecureMachineKeeps(saved, apiKey: 'stored-key');
        expect(find.byKey(_dialog), findsOneWidget);
        expect(find.textContaining('"Office Mac"'), findsWidgets);
        // A link opened from outside is never offered the replacement.
        expect(find.byKey(_replaceKeyButton), findsNothing);

        await h.tap(tester, _connectButton);

        await h.expectSecureMachineKeeps(saved, apiKey: 'stored-key');
        // The connection uses what was saved, not what the link asked for.
        expect(h.bridge.connectUrls, [
          'wss://$_savedHost:8765?token=stored-key',
        ]);
        expect(h.prefs.getString('bridge_url'), 'wss://$_savedHost:8765');
      });
    });

    testWidgets('a link that agrees with a saved machine connects as before '
        'and supplies a missing API key', (tester) {
      return _Harness.run((h) async {
        await h.init();
        final saved = await h.machines.recordConnection(
          host: _linkHost,
          port: 8798,
          useSsl: false,
          connectionMode: BridgeConnectionMode.standardOnly,
        );
        await h.pump(tester);

        h.notifier.value = ConnectionParams(
          serverUrl: _linkUrl,
          token: 'pairing-key',
        );
        await h.settle(tester);
        expect(await h.machines.getApiKey(saved.id), isNull);
        expect(find.byKey(_dialog), findsOneWidget);

        await h.tap(tester, _connectButton);

        expect(h.machines.currentMachines, hasLength(1));
        expect(
          h.machines.getMachine(saved.id)!.connectionMode,
          BridgeConnectionMode.standardOnly,
        );
        expect(await h.machines.getApiKey(saved.id), 'pairing-key');
        expect(h.bridge.connectUrls, ['$_linkUrl?token=pairing-key']);
      });
    });

    testWidgets('a ws:// link for a machine saved in automatic mode keeps '
        'that mode and supplies a missing API key', (tester) {
      return _Harness.run((h) async {
        await h.init();
        final saved = await h.machines.recordConnection(
          host: _linkHost,
          port: 8798,
        );
        expect(saved.connectionMode, BridgeConnectionMode.automatic);
        await h.pump(tester);

        h.notifier.value = ConnectionParams(
          serverUrl: _linkUrl,
          token: 'pairing-key',
        );
        await h.settle(tester);
        expect(
          h.machines.getMachine(saved.id)!.connectionMode,
          BridgeConnectionMode.automatic,
        );
        expect(find.byKey(_dialog), findsOneWidget);

        await h.tap(tester, _connectButton);
        // Automatic mode still warns before an API key is sent over WS; a
        // link can no longer switch that warning off.
        await tester.tap(find.text('Connect with WS'));
        await h.settle(tester);

        expect(
          h.machines.getMachine(saved.id)!.connectionMode,
          BridgeConnectionMode.automatic,
        );
        expect(await h.machines.getApiKey(saved.id), 'pairing-key');
        expect(h.bridge.connectUrls, ['$_linkUrl?token=pairing-key']);
      });
    });

    testWidgets('a copied link replaces a saved API key only after a second '
        'confirmation, and still cannot lower the transport', (tester) {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      return _Harness.run((h) async {
        await h.init();
        final saved = await h.saveSecureMachine();
        h.clipboard =
            'ccpocket://connect?url=ws://$_savedHost:8765&token=rotated-key';
        await h.pump(tester);
        const clipboardButton = ValueKey('clipboard_connect_button');
        await tester.ensureVisible(find.byKey(clipboardButton));

        await h.tap(tester, clipboardButton);
        await h.expectSecureMachineKeeps(saved, apiKey: 'stored-key');
        expect(h.bridge.connectUrls, isEmpty);
        expect(find.byKey(_dialog), findsOneWidget);

        // Declining the second confirmation changes nothing.
        await h.tap(tester, _replaceKeyButton);
        expect(find.byKey(_replaceKeyDialog), findsOneWidget);
        await tester.tap(
          find.descendant(
            of: find.byKey(_replaceKeyDialog),
            matching: find.text('Cancel'),
          ),
        );
        await h.settle(tester);
        await h.expectSecureMachineKeeps(saved, apiKey: 'stored-key');
        expect(h.bridge.connectUrls, isEmpty);

        await h.tap(tester, clipboardButton);
        await h.tap(tester, _replaceKeyButton);
        await h.tap(tester, _replaceKeyConfirmButton);

        await h.expectSecureMachineKeeps(saved, apiKey: 'rotated-key');
        expect(h.bridge.connectUrls, [
          'wss://$_savedHost:8765?token=rotated-key',
        ]);
        debugDefaultTargetPlatformOverride = null;
      });
    });

    testWidgets('a second link waits until the first has been answered', (
      tester,
    ) {
      return _Harness.run((h) async {
        await h.init();
        await h.pump(tester);

        h.notifier.value = ConnectionParams(serverUrl: _linkUrl);
        await h.settle(tester);
        h.notifier.value = ConnectionParams(
          serverUrl: 'ws://198.51.100.9:8799',
        );
        await h.settle(tester);

        expect(h.requests.where((uri) => uri.path == '/health'), isEmpty);
        expect(find.byKey(_dialog), findsOneWidget);
        expect(find.text('$_linkHost:8798'), findsOneWidget);
        expect(find.text('198.51.100.9:8799'), findsNothing);

        await h.tap(tester, _cancelButton);

        expect(find.byKey(_dialog), findsOneWidget);
        expect(find.text('$_linkHost:8798'), findsNothing);
        expect(find.text('198.51.100.9:8799'), findsOneWidget);

        await h.tap(tester, _cancelButton);

        expect(find.byKey(_dialog), findsNothing);
        expect(h.requests.where((uri) => uri.path == '/health'), isEmpty);
        expect(h.bridge.connectUrls, isEmpty);
        expect(h.machines.currentMachines, isEmpty);
      });
    });
  });

  group('the add-machine sheet of the desktop layout', () {
    setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.macOS);
    tearDown(() => debugDefaultTargetPlatformOverride = null);

    testWidgets('the paste button asks first, and a pasted link replaces a '
        'saved API key only after a second confirmation and cannot lower '
        'the transport', (tester) {
      return _Harness.run((h) async {
        await h.init();
        final saved = await h.saveSecureMachine();
        h.clipboard =
            'ccpocket://connect?url=ws://$_savedHost:8765&token=rotated-key';
        await h.pump(tester);
        await h.openAddMachineSheet(tester);

        await h.tap(tester, _pasteButton);

        await h.expectSecureMachineKeeps(saved, apiKey: 'stored-key');
        expect(h.bridge.connectUrls, isEmpty);
        expect(find.byKey(_dialog), findsOneWidget);
        expect(find.textContaining('"Office Mac"'), findsWidgets);
        expect(find.textContaining('rotated-key'), findsNothing);

        await h.tap(tester, _replaceKeyButton);
        await h.expectSecureMachineKeeps(saved, apiKey: 'stored-key');
        await h.tap(tester, _replaceKeyConfirmButton);

        await h.expectSecureMachineKeeps(saved, apiKey: 'rotated-key');
        expect(h.bridge.connectUrls, [
          'wss://$_savedHost:8765?token=rotated-key',
        ]);
        debugDefaultTargetPlatformOverride = null;
      });
    });

    testWidgets('a link pasted into the field is asked about as well and '
        'cannot lower a saved transport', (tester) {
      return _Harness.run((h) async {
        await h.init();
        final saved = await h.saveSecureMachine();
        await h.pump(tester);
        await h.openAddMachineSheet(tester);

        await tester.enterText(
          find.byKey(_addressInput),
          'ws://$_savedHost:8765',
        );
        await h.tap(tester, _addressSubmitButton);

        await h.expectSecureMachineKeeps(saved, apiKey: 'stored-key');
        expect(h.bridge.connectUrls, isEmpty);
        expect(find.byKey(_dialog), findsOneWidget);

        await h.tap(tester, _connectButton);

        await h.expectSecureMachineKeeps(saved, apiKey: 'stored-key');
        expect(h.bridge.connectUrls, [
          'wss://$_savedHost:8765?token=stored-key',
        ]);
        debugDefaultTargetPlatformOverride = null;
      });
    });

    testWidgets('a pasted address is not contacted before it is confirmed, '
        'and then connects like a typed one', (tester) {
      return _Harness.run((h) async {
        await h.init();
        h.clipboard = '$_linkHost:8798';
        await h.pump(tester);
        await h.openAddMachineSheet(tester);

        await h.tap(tester, _pasteButton);

        expect(h.requestsTo(_linkHost), isEmpty);
        expect(h.bridge.connectUrls, isEmpty);
        expect(h.machines.currentMachines, isEmpty);
        expect(find.byKey(_dialog), findsOneWidget);
        expect(find.text('$_linkHost:8798'), findsOneWidget);

        await h.tap(tester, _cancelButton);
        expect(h.requestsTo(_linkHost), isEmpty);
        expect(h.machines.currentMachines, isEmpty);

        await h.openAddMachineSheet(tester);
        await h.tap(tester, _pasteButton);
        await h.tap(tester, _connectButton);

        // No scheme was given, so the transport is probed, HTTPS first.
        expect(h.bridge.connectUrls, ['wss://$_linkHost:8798']);
        final added = h.machines.findByHostPort(_linkHost, 8798)!;
        expect(added.connectionMode, BridgeConnectionMode.automatic);
        expect(added.isFavorite, isTrue);
        debugDefaultTargetPlatformOverride = null;
      });
    });

    testWidgets('a pasted address whose probe finds only WS does not lower '
        'a saved transport: the saved configuration is used', (tester) {
      return _Harness.run((h) async {
        await h.init();
        // Automatic mode, TLS so far, not yet confirmed by a probe.
        await h.machines.addMachine(
          const Machine(id: 'unresolved', host: _savedHost, useSsl: true),
        );
        expect(h.machines.getMachine('unresolved')!.useSsl, isTrue);
        h.withoutTls.add(_savedHost);
        h.clipboard = '$_savedHost:8765';
        await h.pump(tester);
        await h.openAddMachineSheet(tester);

        await h.tap(tester, _pasteButton);
        expect(
          h.requestsTo(_savedHost).where((uri) => uri.scheme == 'http'),
          isEmpty,
        );
        expect(find.byKey(_dialog), findsOneWidget);
        await h.tap(tester, _connectButton);

        expect(h.machines.getMachine('unresolved')!.useSsl, isTrue);
        expect(h.bridge.connectUrls, ['wss://$_savedHost:8765']);
        debugDefaultTargetPlatformOverride = null;
      });
    });

    testWidgets('an address typed inside the app connects without the '
        'confirmation', (tester) {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      return _Harness.run((h) async {
        await h.init();
        await h.pump(tester);
        await h.openAddMachineSheet(tester);

        await h.typeAddress(tester, _linkUrl);
        await h.tap(tester, _addressSubmitButton);

        expect(find.byKey(_dialog), findsNothing);
        expect(h.bridge.connectUrls, [_linkUrl]);
        expect(h.machines.findByHostPort(_linkHost, 8798), isNotNull);
        expect(h.prefs.getString('bridge_url'), _linkUrl);
        debugDefaultTargetPlatformOverride = null;
      });
    });
  });

  group('pairing without an API key at hand', () {
    const pairingDialog = ValueKey('bridge_pairing_dialog');
    const codeText = ValueKey('bridge_pairing_code');
    const secret = 'FAaUKRUKvL8kTEwvssTEag';

    ConnectionParams scanned() =>
        ConnectionUrlParser.parse(
              '1*SOZORO*$secret*'
              '${base64Url.encode(utf8.encode(_linkUrl)).replaceAll('=', '')}',
              origin: ConnectionParamsOrigin.qrCode,
            )!
            as ConnectionParams;

    String shownCode(WidgetTester tester) =>
        tester.widget<Text>(find.byKey(codeText)).data!.replaceAll(' ', '');

    testWidgets('a one-time QR code connects without any question', (tester) {
      return _Harness.run((h) async {
        h.pairing = FakePairingBridge()..secret = secret;
        await h.init();
        await h.pump(tester);
        h.notifier.value = scanned();
        await h.settle(tester);

        expect(find.byType(AlertDialog), findsNothing);
        expect(h.bridge.connectUrls, ['$_linkUrl?token=paired-key']);
        final saved = h.machines.findByHostPort(_linkHost, 8798)!;
        expect(await h.machines.getApiKey(saved.id), 'paired-key');
        // The Bridge has shown that it never needs the key itself.
        expect(h.prefs.getStringList('bridge_key_proof_endpoints_v1'), [
          '$_linkHost:8798',
        ]);
      });
    });

    testWidgets('a used QR code goes on with a code', (tester) {
      return _Harness.run((h) async {
        final bridge = h.pairing = FakePairingBridge();
        await h.init();
        await h.pump(tester);
        h.notifier.value = scanned();
        await h.settle(tester);

        expect(shownCode(tester), bridge.code);
        expect(find.textContaining('already used'), findsOneWidget);
        // No manual entry: see BridgePairingDialog.
        expect(find.text('Enter an API key'), findsNothing);
        bridge.approved = true;
        await tester.pump(const Duration(seconds: 2));
        await h.settle(tester);
        expect(h.bridge.connectUrls, ['$_linkUrl?token=paired-key']);
      });
    });

    testWidgets('a QR code replaces a different stored key only when asked', (
      tester,
    ) {
      return _Harness.run((h) async {
        h.pairing = FakePairingBridge()..secret = secret;
        await h.init();
        final saved = await h.machines.recordConnection(
          host: _linkHost,
          port: 8798,
          apiKey: 'stored-key',
          useSsl: false,
          connectionMode: BridgeConnectionMode.standardOnly,
        );
        await h.pump(tester);
        h.notifier.value = scanned();
        await h.settle(tester);
        expect(find.byKey(_replaceKeyDialog), findsOneWidget);
        expect(await h.machines.getApiKey(saved.id), 'stored-key');

        await h.tap(tester, _replaceKeyConfirmButton);
        expect(await h.machines.getApiKey(saved.id), 'paired-key');
        expect(h.bridge.connectUrls, ['$_linkUrl?token=paired-key']);
      });
    });

    testWidgets('a QR code that an old or foreign server answers fails '
        'without asking for a key', (tester) {
      return _Harness.run((h) async {
        h.pairing = FakePairingBridge()..old = true;
        await h.init();
        await h.pump(tester);
        h.notifier.value = scanned();
        await h.settle(tester);
        expect(
          find.byKey(const ValueKey('bridge_pairing_error')),
          findsOneWidget,
        );
        expect(find.text('Enter an API key'), findsNothing);
        expect(h.machines.currentMachines, isEmpty);
      });
    });

    testWidgets('a link asks first, then shows a code until it is entered at '
        'the Bridge', (tester) {
      return _Harness.run((h) async {
        final bridge = h.pairing = FakePairingBridge();
        await h.init();
        await h.pump(tester);
        h.notifier.value = ConnectionParams(serverUrl: _linkUrl);
        await h.settle(tester);
        expect(bridge.paths, isEmpty);
        await h.tap(tester, _connectButton);

        expect(shownCode(tester), bridge.code);
        expect(find.textContaining('approve --port 8798'), findsOneWidget);
        expect(h.bridge.connectUrls, isEmpty);
        expect(h.machines.currentMachines, isEmpty);

        bridge.approved = true;
        await tester.pump(const Duration(seconds: 2));
        await h.settle(tester);
        expect(find.byKey(pairingDialog), findsNothing);
        expect(h.bridge.connectUrls, ['$_linkUrl?token=paired-key']);
      });
    });

    testWidgets('a link to a machine with a stored key uses that key', (
      tester,
    ) {
      return _Harness.run((h) async {
        final bridge = h.pairing = FakePairingBridge();
        await h.init();
        await h.saveOwnBridge();
        await h.pump(tester);
        h.notifier.value = ConnectionParams(serverUrl: _ownUrl);
        await h.settle(tester);
        await h.tap(tester, _connectButton);
        expect(bridge.paths, isEmpty);
        expect(h.bridge.connectUrls, ['$_ownUrl?token=own-key']);
      });
    });

    testWidgets('an older Bridge is connected to as before', (tester) {
      return _Harness.run((h) async {
        h.pairing = FakePairingBridge()..old = true;
        await h.init();
        await h.pump(tester);
        h.notifier.value = ConnectionParams(serverUrl: _linkUrl);
        await h.settle(tester);
        await h.tap(tester, _connectButton);
        expect(find.byKey(pairingDialog), findsNothing);
        expect(h.bridge.connectUrls, [_linkUrl]);
      });
    });

    testWidgets('refusal and a changed answer end the attempt', (tester) {
      return _Harness.run((h) async {
        final bridge = h.pairing = FakePairingBridge()..rejected = true;
        await h.init();
        await h.pump(tester);
        h.notifier.value = ConnectionParams(serverUrl: _linkUrl);
        await h.settle(tester);
        await h.tap(tester, _connectButton);
        await tester.pump(const Duration(seconds: 2));
        await h.settle(tester);
        expect(find.textContaining('refused'), findsOneWidget);

        bridge.dishonest = true;
        await h.tap(tester, const ValueKey('bridge_pairing_retry_button'));
        expect(find.textContaining('could not be verified'), findsOneWidget);
        expect(find.byKey(codeText), findsNothing);
        expect(find.text('Enter an API key'), findsNothing);

        await h.tap(tester, const ValueKey('bridge_pairing_cancel_button'));
        expect(h.bridge.connectUrls, isEmpty);
        expect(h.machines.currentMachines, isEmpty);
      });
    });
  });
}
