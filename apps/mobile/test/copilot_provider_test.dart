import 'dart:async';
import 'dart:convert';

import 'package:ccpocket/features/chat_session/session_handoff.dart';
import 'package:ccpocket/features/chat_session/state/chat_session_cubit.dart';
import 'package:ccpocket/features/chat_session/state/streaming_state_cubit.dart';
import 'package:ccpocket/features/git/state/commit_cubit.dart';
import 'package:ccpocket/features/git/widgets/commit_bottom_sheet.dart';
import 'package:ccpocket/features/session_list/session_list_screen.dart';
import 'package:ccpocket/features/settings/models/settings_catalog.dart';
import 'package:ccpocket/features/settings/sections/agents_settings_section.dart';
import 'package:ccpocket/features/settings/state/settings_cubit.dart';
import 'package:ccpocket/features/settings/state/settings_state.dart';
import 'package:ccpocket/features/settings/widgets/usage_section.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/models/new_session_tab.dart';
import 'package:ccpocket/services/bridge_service.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:ccpocket/utils/acp_strings.dart';
import 'package:ccpocket/widgets/acp_model_options_panel.dart';
import 'package:ccpocket/widgets/bubbles/error_bubble.dart';
import 'package:ccpocket/widgets/fitting_segments.dart';
import 'package:ccpocket/widgets/new_session_sheet.dart';
import 'package:ccpocket/widgets/rename_session_dialog.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web_socket/testing.dart';
import 'package:web_socket/web_socket.dart';
import 'package:web_socket_channel/adapter_web_socket_channel.dart';

const _copilotBridge = [
  'acp_providers_v1',
  'copilot_v1',
  'input_delivery_v1',
  'session_messaging_v1',
];

/// The app side of a connection whose Bridge side the test plays.
class _Peer {
  _Peer() {
    bridge = BridgeService(
      channelFactory: (_) {
        final (client, server) = fakes();
        _socket = server;
        server.events.listen((event) {
          if (event is TextDataReceived) {
            sent.add(jsonDecode(event.text) as Map<String, dynamic>);
          }
        });
        return AdapterWebSocketChannel(client);
      },
    )..connect('ws://127.0.0.1:8766');
  }

  late final BridgeService bridge;
  late WebSocket _socket;
  final sent = <Map<String, dynamic>>[];

  List<Map<String, dynamic>> of(String type) =>
      sent.where((m) => m['type'] == type).toList();

  void push(Map<String, Object?> message) =>
      _socket.sendText(jsonEncode(message));

  Future<void> drop() async {
    await _socket.close();
    await pumpEventQueue();
  }

  Future<void> announce(
    List<String> capabilities, {
    List<Map<String, Object?>> sessions = const [],
  }) async {
    _socket.sendText(
      jsonEncode({
        'type': 'session_list',
        'sessions': sessions,
        'protocolVersion': 1,
        'minimumProtocolVersion': 1,
        'protocolCapabilities': capabilities,
      }),
    );
    await pumpEventQueue();
  }
}

/// Finds the Copilot CLI while the settings are open.
class _DetectingBridge extends BridgeService {
  final _lists = StreamController<List<SessionInfo>>.broadcast();
  bool detected = false;

  @override
  Stream<List<SessionInfo>> get sessionList => _lists.stream;

  @override
  bool supportsProvider(Provider provider) =>
      provider == Provider.copilot ? detected : !provider.isOptional;

  void publishSessionList() => _lists.add(const []);

  @override
  void dispose() {
    _lists.close();
    super.dispose();
  }
}

class _UsageBridge extends BridgeService {
  @override
  bool get isConnected => true;

  @override
  void send(ClientMessage message) {}

  @override
  UsageResultMessage get lastUsageResult => UsageResultMessage(
    providers: [
      UsageInfo.fromJson({
        'provider': 'copilot',
        'fiveHour': null,
        'sevenDay': null,
        'month': {
          'utilization': 25,
          'resetsAt': DateTime.now()
              .add(const Duration(days: 12))
              .toUtc()
              .toIso8601String(),
        },
      }),
    ],
  );
}

class _HandoffBridge extends BridgeService {
  final handedOver = <ClientMessage>[];
  bool takesFolders = false;

  @override
  bool providerSupports(Provider provider, ProviderFeature feature) =>
      takesFolders || super.providerSupports(provider, feature);

  @override
  void send(ClientMessage message) {
    if (message.type == 'handoff_session') handedOver.add(message);
  }

  @override
  bool get supportsSessionHandoff => true;

  @override
  bool supportsProvider(Provider provider) => true;

  @override
  List<SessionInfo> get sessions => [
    for (final (id, roots) in [
      ('one-folder', <String>[]),
      ('extra-folder', ['/api']),
    ])
      SessionInfo.fromJson({
        'id': id,
        'provider': 'codex',
        'projectPath': '/repo',
        'status': 'idle',
        'createdAt': '2026-12-01T00:00:00Z',
        'lastActivityAt': '2026-12-01T00:00:00Z',
        'codexSettings': {'additionalWritableRoots': roots},
      }),
  ];
}

Future<SettingsCubit> _settings(
  Map<String, Object> saved, [
  BridgeService? bridge,
]) async {
  SharedPreferences.setMockInitialValues(saved);
  final cubit = SettingsCubit(
    await SharedPreferences.getInstance(),
    bridgeService: bridge,
  );
  addTearDown(cubit.close);
  return cubit;
}

typedef _Resolution = ({SessionLinkResolutionStatus status, String? sessionId});

Widget _app(Widget child) => MaterialApp(
  theme: AppTheme.lightTheme,
  localizationsDelegates: appLocalizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  locale: const Locale('en'),
  home: Scaffold(body: child),
);

void main() {
  late _Peer peer;
  late BridgeService bridge;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    peer = _Peer();
    bridge = peer.bridge;
    await pumpEventQueue();
  });
  tearDown(() => bridge.dispose());

  group('the switch in settings', () {
    test('is off until turned on, and then stays on', () async {
      final fresh = await _settings({});
      expect(fresh.state.isProviderEnabled(Provider.copilot), isFalse);
      expect(fresh.state.isProviderEnabled(Provider.antigravity), isTrue);

      // Changing another agent must not turn it on.
      fresh.setAgentEnabled(Provider.antigravity, false);
      expect(fresh.state.isProviderEnabled(Provider.copilot), isFalse);

      final prefs = await SharedPreferences.getInstance();
      final second = SettingsCubit(prefs);
      addTearDown(second.close);
      expect(second.state.isProviderEnabled(Provider.copilot), isFalse);
      second.setAgentEnabled(Provider.copilot, true);

      final third = SettingsCubit(prefs);
      addTearDown(third.close);
      expect(third.state.isProviderEnabled(Provider.copilot), isTrue);
    });

    test('the settings list it only when it is detected or on', () {
      List<Provider> listed({
        required bool detected,
        List<Provider> enabled = const [Provider.claude],
      }) => listedAgents(
        enabled: enabled,
        isDetected: (agent) => agent == Provider.copilot && detected,
      );

      expect(listed(detected: false), isNot(contains(Provider.copilot)));
      expect(listed(detected: false), contains(Provider.antigravity));
      expect(listed(detected: true), contains(Provider.copilot));
      expect(
        listed(detected: false, enabled: [Provider.copilot]),
        contains(Provider.copilot),
      );
    });

    test('decides whether the Bridge is asked about Copilot at all', () async {
      final settings = await _settings({}, bridge);
      bridge.setPinnedRecentSessions([
        (provider: 'copilot', sessionId: 'pinned-copilot'),
        (provider: 'claude', sessionId: 'pinned-claude'),
      ]);
      final changes = <Provider>[];
      final sub = bridge.providerAvailabilityChanged.listen(changes.add);
      addTearDown(sub.cancel);

      Future<Map<String, dynamic>> listRequest() async {
        bridge.switchFilter();
        await pumpEventQueue();
        return peer.of('list_recent_sessions').last;
      }

      await peer.announce(_copilotBridge);
      expect(bridge.supportsProvider(Provider.copilot), isTrue);
      expect(bridge.offersProvider(Provider.copilot), isFalse);
      expect(
        settings.state.visibleSessionTabs(bridge.availableOptionalProviders),
        isNot(contains(Provider.copilot)),
      );
      expect(peer.of('get_provider_catalog'), isEmpty);
      expect(changes, isEmpty);
      var request = await listRequest();
      expect(request['includeProviders'], anyOf(isNull, isEmpty));
      expect(jsonEncode(request), isNot(contains('pinned-copilot')));
      expect(jsonEncode(request), contains('pinned-claude'));

      settings.setAgentEnabled(Provider.copilot, true);
      await pumpEventQueue();
      expect(changes, [Provider.copilot]);
      expect(bridge.offersProvider(Provider.copilot), isTrue);
      expect(
        settings.state.visibleSessionTabs(bridge.availableOptionalProviders),
        contains(Provider.copilot),
      );
      expect(peer.of('get_provider_catalog').single['provider'], 'copilot');
      request = await listRequest();
      expect(request['includeProviders'], ['copilot']);
      expect(jsonEncode(request), contains('pinned-copilot'));

      settings.setAgentEnabled(Provider.copilot, false);
      await pumpEventQueue();
      expect(changes, [Provider.copilot, Provider.copilot]);
      request = await listRequest();
      expect(request['includeProviders'], anyOf(isNull, isEmpty));
    });

    test('turning it off leaves nothing to start or resume', () async {
      final settings = await _settings({
        'settings_show_copilot_tab': true,
      }, bridge);
      Map<String, Object?> row(String provider) => {
        'sessionId': '$provider-1',
        'provider': provider,
        'firstPrompt': 'Hello',
        'created': '2026-12-01T00:00:00Z',
        'modified': '2026-12-01T00:00:00Z',
        'gitBranch': 'main',
        'projectPath': '/repo',
        'isSidechain': false,
      };
      await peer.announce(_copilotBridge);
      bridge.switchFilter();
      await pumpEventQueue();
      final request = peer.of('list_recent_sessions').last;
      peer.push({
        for (final key in ['requestId', 'requestScope'])
          if (request[key] != null) key: request[key],
        'type': 'recent_sessions',
        'sessions': [row('copilot'), row('claude')],
        'hasMore': false,
      });
      await pumpEventQueue();
      List<String?> listed() =>
          bridge.recentSessions.map((s) => s.provider).toList();
      expect(listed(), ['copilot', 'claude']);

      await peer.drop();
      expect(bridge.isConnected, isFalse);
      for (final provider in ['copilot', 'claude']) {
        bridge.resumeSession('$provider-1', '/repo', provider: provider);
      }
      await pumpEventQueue();
      List<String?> queued() =>
          bridge.offlinePendingActions.map((a) => a.provider).toList();
      expect(queued(), ['copilot', 'claude']);
      expect(bridge.canStartOrQueueSession(Provider.copilot), isTrue);

      settings.setAgentEnabled(Provider.copilot, false);
      await pumpEventQueue();
      expect(bridge.canStartOrQueueSession(Provider.copilot), isFalse);
      expect(bridge.canStartOrQueueSession(Provider.claude), isTrue);
      expect(listed(), isNot(contains('copilot')));
      expect(queued(), ['claude']);
    });

    test('turning it off withdraws all that would launch it', () async {
      final settings = await _settings({
        'settings_show_copilot_tab': true,
      }, bridge);
      for (final message in [
        ClientMessage.handoffSession('s1', target: Provider.copilot),
        ClientMessage.getProviderCatalog(Provider.copilot, requestId: 'c1'),
        ClientMessage.resolveSessionLink(
          requestId: 'l1',
          sessionId: 'stored-1',
          provider: 'copilot',
        ),
        ClientMessage.handoffSession('s2', target: Provider.codex),
      ]) {
        bridge.send(message);
      }
      expect(
        bridge.debugQueuedMessageTypes,
        containsAll(['get_provider_catalog', 'resolve_session_link']),
      );

      settings.setAgentEnabled(Provider.copilot, false);
      await pumpEventQueue();
      expect(
        bridge.debugQueuedMessageTypes.where((type) => type != 'get_pins'),
        ['handoff_session'],
      );
    });

    test('turning it off ends the wait for its models', () async {
      final settings = await _settings({
        'settings_show_copilot_tab': true,
      }, bridge);
      await peer.announce(_copilotBridge);
      final requestId = peer.of('get_provider_catalog').single['requestId'];
      final results = <ProviderCatalogMessage>[];
      final sub = bridge
          .providerCatalogResultsFor(Provider.copilot)
          .listen(results.add);
      addTearDown(sub.cancel);

      settings.setAgentEnabled(Provider.copilot, false);
      await pumpEventQueue();
      expect(results.single.requestId, requestId);
      expect(results.single.error, 'provider_unavailable');

      settings.setAgentEnabled(Provider.copilot, true);
      await pumpEventQueue();
      expect(peer.of('get_provider_catalog'), hasLength(2));
    });

    test('a link is not looked up again after it was turned off', () async {
      final settings = await _settings({
        'settings_show_copilot_tab': true,
      }, bridge);
      await peer.announce(_copilotBridge);
      final result = bridge.resolveSessionLink('stored-1', provider: 'copilot');
      await pumpEventQueue();
      expect(peer.of('resolve_session_link'), hasLength(1));

      settings.setAgentEnabled(Provider.copilot, false);
      await peer.drop();
      await pumpEventQueue();
      await peer.announce(_copilotBridge);
      expect(
        (await result).resolution?.status,
        SessionLinkResolutionStatus.unavailable,
      );
      expect(peer.of('resolve_session_link'), hasLength(1));
    });

    test('a start that was on its way is not repeated once off', () async {
      final settings = await _settings({
        'settings_show_copilot_tab': true,
      }, bridge);
      await peer.announce(_copilotBridge);
      for (final provider in ['copilot', 'claude']) {
        bridge.resumeSession('$provider-1', '/repo', provider: provider);
      }
      await pumpEventQueue();
      expect(peer.of('resume_session'), hasLength(2));

      settings.setAgentEnabled(Provider.copilot, false);
      await peer.drop();
      expect(bridge.offlinePendingActions.map((a) => a.provider), ['claude']);
    });

    test('a start is withdrawn while the queue is being sent', () async {
      final settings = await _settings({
        'settings_show_copilot_tab': true,
      }, bridge);
      for (final provider in ['copilot', 'claude']) {
        bridge.resumeSession('$provider-1', '/repo', provider: provider);
      }
      await pumpEventQueue();
      bool isQueued() =>
          bridge.debugQueuedMessageTypes.contains('resume_session');
      expect(isQueued(), isTrue);

      final announced = peer.announce(_copilotBridge);
      // The queue is taken over for sending, then saved, then sent.
      await bridge.sessionList.first;
      while (isQueued()) {
        await Future<void>.microtask(() {});
      }
      settings.setAgentEnabled(Provider.copilot, false);
      await announced;
      expect(peer.of('resume_session').map((message) => message['provider']), [
        'claude',
      ]);
    });

    test('a start saved by an earlier run is not sent once off', () async {
      SharedPreferences.setMockInitialValues({});
      final earlier = _Peer();
      earlier.bridge.setEnabledOptInProviders({Provider.copilot});
      for (final provider in ['copilot', 'claude']) {
        earlier.bridge.resumeSession(
          '$provider-1',
          '/repo',
          provider: provider,
        );
      }
      await pumpEventQueue();
      earlier.bridge.dispose();

      final later = _Peer();
      addTearDown(later.bridge.dispose);
      await pumpEventQueue();
      expect(later.bridge.offlinePendingActions, hasLength(2));
      await later.announce(_copilotBridge);
      expect(later.of('resume_session').map((message) => message['provider']), [
        'claude',
      ]);
    });

    test('a link finds only its running sessions while it is off', () async {
      Future<_Resolution> resolve(String id) async {
        final result = await bridge.resolveSessionLink(id, provider: 'copilot');
        final message = result.resolution!;
        return (status: message.status, sessionId: message.bridgeSessionId);
      }

      // Tapped before the first session list of the connection.
      final running = resolve('stored-1');
      await pumpEventQueue();
      await peer.announce(
        _copilotBridge,
        sessions: [
          {
            'id': 'bridge-1',
            'provider': 'copilot',
            'projectPath': '/repo',
            'claudeSessionId': 'stored-1',
            'status': 'idle',
            'createdAt': '2026-12-01T00:00:00Z',
            'lastActivityAt': '2026-12-01T00:00:00Z',
            'gitBranch': 'main',
            'lastMessage': '',
          },
        ],
      );
      const live = (
        status: SessionLinkResolutionStatus.live,
        sessionId: 'bridge-1',
      );
      expect(await running, live);
      expect(await resolve('bridge-1'), live);
      expect(await resolve('stored-2'), (
        status: SessionLinkResolutionStatus.unavailable,
        sessionId: null,
      ));
      expect(peer.of('resolve_session_link'), isEmpty);
    });

    test('its pins are kept from a Bridge that predates it', () async {
      await _settings({'settings_show_copilot_tab': true}, bridge);
      bridge.setPinnedRecentSessions([
        (provider: 'copilot', sessionId: 'pinned-copilot'),
        (provider: 'claude', sessionId: 'pinned-claude'),
      ]);
      Future<String> pinRequests() async {
        bridge.requestPins(
          seedSessions: [
            for (final provider in ['copilot', 'claude'])
              (
                provider: provider,
                sessionId: 'pinned-$provider',
                projectPath: '/repo',
              ),
          ],
          seedProjects: ['/repo'],
        );
        bridge.switchFilter();
        await pumpEventQueue();
        return jsonEncode([
          peer.of('get_pins').last,
          peer.of('list_recent_sessions').last,
        ]);
      }

      await peer.announce(['acp_providers_v1', 'pins_v1']);
      final old = await pinRequests();
      expect(old, isNot(contains('pinned-copilot')));
      expect('pinned-claude'.allMatches(old), hasLength(2));

      await peer.announce([..._copilotBridge, 'pins_v1']);
      expect('pinned-copilot'.allMatches(await pinRequests()), hasLength(2));
    });

    test('settings name it only while the Bridge detects it', () async {
      final settings = await _settings({'settings_show_copilot_tab': true});
      List<Provider> named({required bool detected}) => detectedAgents(
        settings.state.enabledSessionTabs,
        isDetected: (agent) => agent != Provider.copilot || detected,
      );
      expect(named(detected: true), contains(Provider.copilot));
      expect(named(detected: false), isNot(contains(Provider.copilot)));
      expect(named(detected: false), contains(Provider.antigravity));
      expect(detectedAgents([Provider.copilot], isDetected: (_) => false), [
        Provider.copilot,
      ]);

      // Reordering the others keeps its place.
      settings.setNewSessionTabs([
        Provider.copilot,
        Provider.claude,
        Provider.codex,
      ]);
      settings.setNewSessionTabs([Provider.codex, Provider.claude]);
      expect(settings.state.newSessionTabs.first, Provider.copilot);
    });

    test('a saved choice reaches the Bridge service on start', () async {
      await _settings({'settings_show_copilot_tab': true}, bridge);
      await peer.announce(_copilotBridge);
      expect(bridge.offersProvider(Provider.copilot), isTrue);
      expect(peer.of('get_provider_catalog'), hasLength(1));

      await peer.announce(['acp_providers_v1']);
      expect(bridge.offersProvider(Provider.copilot), isFalse);
    });

    testWidgets('appears on a narrow phone when the CLI is detected', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final fake = _DetectingBridge();
      addTearDown(fake.dispose);
      final settings = await _settings({}, fake);
      await tester.pumpWidget(
        RepositoryProvider<BridgeService>.value(
          value: fake,
          child: BlocProvider.value(
            value: settings,
            child: _app(
              SingleChildScrollView(
                child: BlocBuilder<SettingsCubit, SettingsState>(
                  builder: (context, state) => AgentsSettingsSection(
                    state: state,
                    visibility: const SettingsVisibility(hasBridgeUrl: true),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final copilot = find.byKey(const ValueKey('enabled_agent_copilot'));
      expect(copilot, findsNothing);
      expect(find.textContaining('Copilot'), findsNothing);

      fake.detected = true;
      fake.publishSessionList();
      await tester.pumpAndSettle();
      expect(copilot, findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(copilot);
      await tester.pumpAndSettle();
      expect(settings.state.isProviderEnabled(Provider.copilot), isTrue);
      expect(settings.state.isProviderEnabled(Provider.claude), isTrue);

      final renamed = find.textContaining('Codex / Copilot');
      expect(renamed, findsOneWidget);

      // The order of the tabs names it for as long as the CLI is there.
      final named = find.textContaining(', Copilot');
      expect(named, findsOneWidget);
      fake.detected = false;
      fake.publishSessionList();
      await tester.pumpAndSettle();
      expect(named, findsNothing);
      expect(renamed, findsNothing);
      expect(copilot, findsOneWidget);
    });
  });

  testWidgets('a session with extra folders is handed over to it only if the '
      'Bridge adds them', (tester) async {
    final fake = _HandoffBridge();
    addTearDown(fake.dispose);
    final settings = await _settings({'settings_show_copilot_tab': true}, fake);
    late BuildContext context;
    await tester.pumpWidget(
      RepositoryProvider<BridgeService>.value(
        value: fake,
        child: BlocProvider.value(
          value: settings,
          child: _app(
            Builder(
              builder: (inner) {
                context = inner;
                return const SizedBox();
              },
            ),
          ),
        ),
      ),
    );
    List<Provider> targets(String id) =>
        sessionHandoffTargets(context, sessionId: id, current: Provider.codex);
    expect(targets('one-folder'), contains(Provider.copilot));
    expect(targets('extra-folder'), isNot(contains(Provider.copilot)));
    expect(targets('extra-folder'), contains(Provider.claude));
    fake.takesFolders = true;
    expect(targets('extra-folder'), contains(Provider.copilot));
  });

  testWidgets('is not handed a session once it was turned off', (tester) async {
    final fake = _HandoffBridge();
    addTearDown(fake.dispose);
    final settings = await _settings({'settings_show_copilot_tab': true}, fake);
    await tester.pumpWidget(
      RepositoryProvider<BridgeService>.value(
        value: fake,
        child: BlocProvider.value(
          value: settings,
          child: _app(
            Builder(
              builder: (context) => TextButton(
                onPressed: () => handoffSessionFromScreen(
                  context,
                  sessionId: 'one-folder',
                  source: Provider.codex,
                ),
                child: const Text('Hand over'),
              ),
            ),
          ),
        ),
      ),
    );
    Future<void> handOver({required bool turnOff}) async {
      await tester.tap(find.text('Hand over'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('handoff_target_copilot')));
      await tester.pump();
      if (turnOff) settings.setAgentEnabled(Provider.copilot, false);
      await tester.tap(find.byKey(const ValueKey('handoff_confirm_button')));
      await tester.pump(const Duration(seconds: 1));
    }

    await handOver(turnOff: false);
    expect(fake.handedOver, hasLength(1));
    await tester.pump(const Duration(seconds: 10));
    await handOver(turnOff: true);
    expect(fake.handedOver, hasLength(1));
    await tester.pump(const Duration(seconds: 10));
  });

  test('its plan usage is asked for only while it is on', () async {
    final settings = await _settings({}, bridge);
    await peer.announce(_copilotBridge);
    Future<Object?> asked([void Function()? action]) async {
      action?.call();
      await pumpEventQueue();
      return peer.of('get_usage').last['includeProviders'];
    }

    expect(await asked(bridge.requestUsage), isNull);
    // The switch asks anew, so that the usage appears or goes at once, also
    // when the first answer is still to come.
    expect(
      await asked(() => settings.setAgentEnabled(Provider.copilot, true)),
      ['copilot'],
    );
    expect(
      await asked(() => settings.setAgentEnabled(Provider.copilot, false)),
      isNull,
    );
    expect(peer.of('get_usage'), hasLength(3));
  });

  test('a usage request that waits to be sent follows the switch', () async {
    final settings = await _settings({
      'settings_show_copilot_tab': true,
    }, bridge);
    bridge.requestUsage();
    bridge.requestUsage(refreshAntigravity: true);
    settings.setAgentEnabled(Provider.copilot, false);
    await peer.announce(_copilotBridge);
    await pumpEventQueue();
    final request = peer.of('get_usage').single;
    expect(request['includeProviders'], isNull);
    expect(request['refreshAntigravity'], isTrue);
  });

  test('a switch while waiting messages are sent asks once', () async {
    // Sending takes several steps; the switch can come between any of them.
    for (var step = 0; step < 30; step++) {
      final peer = _Peer();
      addTearDown(peer.bridge.dispose);
      await pumpEventQueue();
      peer.bridge.requestUsage();
      final asked = <Object?>[];
      peer.bridge.sessionList.first.then((_) async {
        for (var i = 0; i < step; i++) {
          await null;
        }
        peer.bridge.onOutgoingMessage = (message) {
          final request = jsonDecode(message.toJson()) as Map<String, dynamic>;
          if (request['type'] == 'get_usage') {
            asked.add(request['includeProviders']);
          }
        };
        peer.bridge.setEnabledOptInProviders({Provider.copilot});
      }).ignore();
      await peer.announce(_copilotBridge);
      await pumpEventQueue();
      expect(asked, [
        ['copilot'],
      ], reason: 'step $step');
    }
  });

  test('its plan usage goes with the switch, late answers included', () async {
    final settings = await _settings({}, bridge);
    await peer.announce(_copilotBridge);
    final shown = <List<String>>[];
    final usage = bridge.usageResults.listen(
      (message) => shown.add([for (final p in message.providers) p.provider]),
    );
    addTearDown(usage.cancel);
    Future<void> answer() async {
      peer.push({
        'type': 'usage_result',
        'providers': [
          {'provider': 'claude'},
          {'provider': 'copilot'},
        ],
      });
      await pumpEventQueue();
    }

    settings.setAgentEnabled(Provider.copilot, true);
    await answer();
    expect(shown, [
      ['claude', 'copilot'],
    ]);
    settings.setAgentEnabled(Provider.copilot, false);
    await pumpEventQueue();
    expect(shown.last, ['claude']);
    await answer();
    expect(shown.last, ['claude']);
    settings.setAgentEnabled(Provider.copilot, true);
    await answer();
    expect(shown.last, contains('copilot'));
    await peer.drop();
    settings.setAgentEnabled(Provider.copilot, false);
    await pumpEventQueue();
    expect(shown.last, ['claude']);
  });

  for (final embedded in [true, false]) {
    testWidgets('the month of its plan is shown (embedded: $embedded)', (
      tester,
    ) async {
      final fake = _UsageBridge();
      addTearDown(fake.dispose);
      final settings = await _settings({'settings_show_copilot_tab': true});
      await tester.pumpWidget(
        _app(
          BlocProvider.value(
            value: settings,
            child: UsageSection(bridgeService: fake, embedded: embedded),
          ),
        ),
      );
      final month = find.byKey(const ValueKey('usage_month_window'));
      Finder inMonth(String text) =>
          find.descendant(of: month, matching: find.textContaining(text));
      expect(inMonth(embedded ? '1mo' : '1 month'), findsOneWidget);
      expect(
        inMonth(
          settings.state.usageDisplayMode == UsageDisplayMode.used
              ? '25%'
              : '75%',
        ),
        findsOneWidget,
      );
      expect(find.text('Copilot'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  test(
    'remembers what the Bridge can do with Copilot while disconnected',
    () async {
      bool takesFolders() => bridge.providerSupports(
        Provider.copilot,
        ProviderFeature.extraDirectories,
      );
      await peer.announce(_copilotBridge);
      expect(takesFolders(), isFalse);
      expect(
        bridge.providerSupports(
          Provider.claude,
          ProviderFeature.extraDirectories,
        ),
        isTrue,
      );
      await peer.announce([..._copilotBridge, 'copilot_folders_v1']);
      expect(takesFolders(), isTrue);
      await peer.drop();
      expect(bridge.isConnected, isFalse);
      expect(takesFolders(), isTrue);
      // Nothing is known about another Bridge yet.
      bridge.connect('ws://127.0.0.1:8767');
      expect(takesFolders(), isFalse);
    },
  );

  test('a lost connection keeps whether the Bridge reports the cost', () async {
    await peer.announce(_copilotBridge);
    expect(bridge.supportsSessionUsage, isFalse);
    await peer.announce([..._copilotBridge, 'session_usage_v1']);
    expect(bridge.supportsSessionUsage, isTrue);
    await peer.drop();
    expect(bridge.isConnected, isFalse);
    expect(bridge.supportsSessionUsage, isTrue);
    bridge.connect('ws://127.0.0.1:8767');
    expect(bridge.supportsSessionUsage, isFalse);
  });

  test('a stored session is renamed only by a Bridge that can', () async {
    bool canRename(String provider) => bridge.canRenameStored(
      RecentSession.fromJson({
        'sessionId': 'abc-123',
        'provider': provider,
        'projectPath': '/repo',
      }),
    );
    await peer.announce(_copilotBridge);
    expect(canRename('copilot'), isFalse);
    expect(canRename('codex'), isTrue);
    expect(canRename('later_cli'), isTrue);
    await peer.announce([..._copilotBridge, 'copilot_rename_v1']);
    expect(canRename('copilot'), isTrue);
  });

  testWidgets('a name can only be cleared where the CLI allows it', (
    tester,
  ) async {
    late BuildContext context;
    await tester.pumpWidget(
      _app(
        Builder(
          builder: (inner) {
            context = inner;
            return const SizedBox();
          },
        ),
      ),
    );
    for (final (provider, canClear) in [('copilot', false), ('codex', true)]) {
      final result = showRenameSessionDialog(
        context,
        currentName: 'Old',
        provider: provider,
      );
      await tester.pumpAndSettle();
      final save = find.byType(FilledButton);
      await tester.enterText(find.byType(TextField), ' ');
      await tester.pump();
      expect(tester.widget<FilledButton>(save).enabled, canClear);
      await tester.enterText(find.byType(TextField), 'New');
      await tester.pump();
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(await result, 'New');
    }
  });

  group('a chat', () {
    Future<ChatSessionCubit> chat() async {
      await peer.announce(
        _copilotBridge,
        sessions: [
          {
            'id': 's1',
            'provider': 'copilot',
            'status': 'running',
            'projectPath': '/repo',
          },
        ],
      );
      final streaming = StreamingStateCubit();
      addTearDown(streaming.close);
      final cubit = ChatSessionCubit(
        sessionId: 's1',
        provider: Provider.copilot,
        bridge: bridge,
        streamingCubit: streaming,
      );
      addTearDown(cubit.close);
      await pumpEventQueue();
      return cubit;
    }

    test('offers what the Bridge can do with Copilot', () async {
      final cubit = await chat();
      expect(cubit.supportsAcpSettings, isTrue);
      expect(cubit.usesInputQueue, isTrue);
      expect(cubit.supportsInputDeliveryChoice, isTrue);
      expect(cubit.supportsRewind, isFalse);
      expect(cubit.supportsFork, isFalse);
      expect(cubit.supportsTailFork, isFalse);
      expect(cubit.supportsMediaAttachments, isFalse);
      expect(cubit.supportsSandboxToggle, isFalse);
      // Its agent has no tool to message another session with.
      expect(bridge.supportsSessionMessaging, isTrue);
      expect(cubit.supportsSessionMessaging, isFalse);
    });

    test('texts name Copilot and leave the other agents alone', () async {
      final l = await AppLocalizations.delegate.load(const Locale('en'));
      expect(acpMessagePlaceholder(l, Provider.copilot), 'Message Copilot...');
      expect(acpAutoModeDescription(l, Provider.copilot), contains('Copilot'));
      expect(
        acpMessagePlaceholder(l, Provider.antigravity),
        l.antigravityMessagePlaceholder,
      );
      for (final provider in [Provider.claude, Provider.codex]) {
        expect(acpMessagePlaceholder(l, provider), isNull);
        expect(acpAutoModeDescription(l, provider), isNull);
      }
    });

    test('effort starts at none', () {
      expect(sortAcpThoughtLevels(['high', 'low', 'none', 'xhigh']), [
        'none',
        'low',
        'high',
        'xhigh',
      ]);
      expect(acpThoughtLevelLabel('none'), 'None');
    });

    testWidgets('errors say how to sign in or install the CLI', (tester) async {
      for (final (code, title, hint) in [
        ('copilot_auth_required', 'Copilot Sign-In Required', 'copilot login'),
        ('copilot_cli_not_found', 'Copilot CLI Not Installed', 'Install the'),
      ]) {
        await tester.pumpWidget(
          _app(
            ErrorBubble(
              message: ErrorMessage(message: 'It failed', errorCode: code),
            ),
          ),
        );
        expect(find.text(title), findsOneWidget);
        expect(find.textContaining(hint), findsOneWidget);
      }
    });
  });

  testWidgets('the commit sheet asks for a message', (tester) async {
    final cubit = CommitCubit(
      bridge: bridge,
      projectPath: '/repo',
      sessionId: 's1',
      canAutoGenerate: false,
    );
    addTearDown(cubit.close);
    await tester.pumpWidget(
      _app(
        BlocProvider.value(
          value: cubit,
          child: Builder(
            builder: (context) => TextButton(
              onPressed: () => showCommitBottomSheet(context),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('auto_generate_switch')), findsNothing);
    final field = tester.widget<TextField>(
      find.byKey(const ValueKey('commit_message_field')),
    );
    expect(field.enabled, isTrue);
    cubit.reset();
    expect(cubit.state.autoGenerate, isFalse);
  });

  test('a start keeps the chosen mode while the modes are unknown', () {
    Object? modeOf(List<PermissionMode>? available) => (jsonDecode(
      sessionStartMessage(
        NewSessionParams(
          projectPath: '/repo',
          provider: Provider.copilot,
          acpPermissionMode: PermissionMode.plan,
        ),
        autoRename: false,
        supportsAcpProviders: true,
        acpPermissionModes: available,
        requestId: 'r1',
      ).toJson(),
    ) as Map)['permissionMode'];
    expect(modeOf(null), 'plan');
    expect(modeOf([PermissionMode.plan]), 'plan');
    expect(modeOf([PermissionMode.defaultMode]), isNull);
  });

  test('a start asks for a generated name', () {
    Object? askedFor(bool autoRename) => (jsonDecode(
      sessionStartMessage(
        NewSessionParams(projectPath: '/repo', provider: Provider.copilot),
        autoRename: autoRename,
        supportsAcpProviders: true,
        requestId: 'r1',
      ).toJson(),
    ) as Map)['autoRename'];
    expect(askedFor(true), isTrue);
    expect(askedFor(false), isNull);
  });

  test('a stored session can be continued in a terminal', () {
    final session = RecentSession.fromJson({
      'sessionId': 'abc-123',
      'provider': 'copilot',
      'projectPath': '/repo',
    });
    expect(
      buildResumeCommand(session),
      "cd '/repo' && copilot --resume 'abc-123'",
    );
  });

  group('FittingSegments', () {
    Widget segments({
      required double width,
      required Set<int> selected,
      required ValueChanged<Set<int>> onChanged,
      bool multi = true,
    }) => _app(
      Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: width,
          child: FittingSegments<int>(
            multiSelectionEnabled: multi,
            options: [
              for (var i = 0; i < 4; i++)
                (value: i, label: 'Agent $i', labelKey: ValueKey('agent_$i')),
            ],
            selected: selected,
            onSelectionChanged: onChanged,
          ),
        ),
      ),
    );

    testWidgets('one row when it fits, chips when it does not', (tester) async {
      await tester.pumpWidget(
        segments(width: 700, selected: {0}, onChanged: (_) {}),
      );
      expect(find.byType(SegmentedButton<int>), findsOneWidget);
      await tester.pumpWidget(
        segments(width: 280, selected: {0}, onChanged: (_) {}),
      );
      expect(find.byType(SegmentedButton<int>), findsNothing);
      expect(find.byType(FilterChip), findsNWidgets(4));
      expect(tester.takeException(), isNull);
    });

    testWidgets('chips are announced as one choice of a group', (tester) async {
      final semantics = tester.ensureSemantics();
      for (final multi in [true, false]) {
        await tester.pumpWidget(
          segments(width: 280, selected: {0}, multi: multi, onChanged: (_) {}),
        );
        expect(
          tester.getSemantics(find.byKey(const ValueKey('agent_0'))),
          isSemantics(
            label: 'Agent 0',
            isButton: true,
            isSelected: true,
            isInMutuallyExclusiveGroup: !multi,
          ),
        );
      }
      semantics.dispose();
    });

    testWidgets('chips select like segments do', (tester) async {
      Set<int>? changed;
      Future<Set<int>?> tap(
        int i,
        Set<int> selected, {
        bool multi = true,
      }) async {
        changed = null;
        await tester.pumpWidget(
          segments(
            width: 280,
            selected: selected,
            multi: multi,
            onChanged: (value) => changed = value,
          ),
        );
        await tester.tap(find.byKey(ValueKey('agent_$i')));
        return changed;
      }

      expect(await tap(1, {0}), {0, 1});
      expect(await tap(0, {0, 1}), {1});
      expect(await tap(0, {0}), isNull); // the last one stays
      expect(await tap(2, {0}, multi: false), {2});
      expect(await tap(0, {0}, multi: false), isNull);
    });
  });
}
