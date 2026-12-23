import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ccpocket/features/session_list/state/recent_session_filters.dart';
import 'package:ccpocket/features/session_list/state/session_list_cubit.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/services/bridge_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

Map<String, dynamic> _session(String id, {String provider = 'claude'}) => {
  'sessionId': id,
  'provider': provider,
  'projectPath': '/tmp/project',
};

class _Harness {
  _Harness._(this.server, this.bridge);

  final HttpServer server;
  final BridgeService bridge;
  final requests = <Map<String, dynamic>>[];
  final _socket = Completer<WebSocket>();
  final _requestWaiters = <int, Completer<void>>{};

  static Future<_Harness> start({List<String> capabilities = const []}) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final harness = _Harness._(server, BridgeService());
    server.transform(WebSocketTransformer()).listen((socket) {
      socket.add(
        jsonEncode({
          'type': 'session_list',
          'sessions': <Object>[],
          'bridgeInstanceId': 'bridge-test',
          'protocolCapabilities': capabilities,
        }),
      );
      if (!harness._socket.isCompleted) harness._socket.complete(socket);
      socket.listen((data) {
        final json = jsonDecode(data as String) as Map<String, dynamic>;
        if (json['type'] != 'list_recent_sessions') return;
        harness.requests.add(json);
        harness._requestWaiters.remove(harness.requests.length)?.complete();
      });
    });
    harness.bridge.connect('ws://127.0.0.1:${server.port}');
    await harness.bridge.connectionStatus.firstWhere(
      (state) => state == BridgeConnectionState.connected,
    );
    await harness._socket.future;
    return harness;
  }

  Future<Map<String, dynamic>> nextRequest() async {
    final index = requests.length + 1;
    final waiter = _requestWaiters.putIfAbsent(index, Completer<void>.new);
    await waiter.future.timeout(const Duration(seconds: 1));
    return requests[index - 1];
  }

  Future<List<RecentSession>> respond(
    Map<String, dynamic> request, {
    required List<Map<String, dynamic>> sessions,
    List<Map<String, dynamic>>? pinnedSessions,
    bool hasMore = true,
  }) async {
    final update = bridge.recentSessionsStream.first;
    (await _socket.future).add(
      jsonEncode({
        'type': 'recent_sessions',
        'sessions': sessions,
        'hasMore': hasMore,
        'pinnedSessions': ?pinnedSessions,
        'offset': request['offset'],
        'requestScope': request['requestScope'],
        'projectPath': ?request['projectPath'],
        'requestId': request['requestId'],
      }),
    );
    return update.timeout(const Duration(seconds: 1));
  }

  Future<void> stopped(String sessionId) async {
    (await _socket.future).add(
      jsonEncode({
        'type': 'result',
        'subtype': 'stopped',
        'sessionId': sessionId,
      }),
    );
  }

  Future<void> announce(List<String> capabilities) async {
    (await _socket.future).add(
      jsonEncode({
        'type': 'session_list',
        'sessions': <Object>[],
        'bridgeInstanceId': 'bridge-test',
        'protocolCapabilities': capabilities,
      }),
    );
  }

  Future<void> close() async {
    bridge.disconnect();
    if (_socket.isCompleted) await (await _socket.future).close();
    await server.close(force: true);
    bridge.dispose();
  }
}

List<String> _ids(List<RecentSession> sessions) =>
    sessions.map((s) => '${s.provider}:${s.sessionId}').toList();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('after a session stops', () {
    test('refreshes the first page and keeps the loaded pages', () async {
      final harness = await _Harness.start();
      final bridge = harness.bridge;
      bridge.switchFilter(provider: 'claude', searchQuery: 'q');
      await harness.respond(
        await harness.nextRequest(),
        sessions: [_session('a'), _session('b')],
      );
      bridge.loadMoreRecentSessions();
      await harness.respond(
        await harness.nextRequest(),
        sessions: [_session('c')],
        hasMore: false,
      );

      await harness.stopped('s1');
      final refresh = await harness.nextRequest();
      expect(refresh['offset'], 0);
      expect(refresh['provider'], 'claude');
      expect(refresh['searchQuery'], 'q');
      final visible = await harness.respond(
        refresh,
        sessions: [_session('new'), _session('a')],
      );
      expect(_ids(visible), ['claude:new', 'claude:a', 'claude:b', 'claude:c']);
      expect(bridge.recentSessionsHasMore, isFalse);
      expect(bridge.lastRecentSessionsKeptPages, isTrue);
      expect(bridge.recentSessionsPagingOffset, 4);

      await harness.close();
    });

    test('asks again when a first page is already on its way', () async {
      final harness = await _Harness.start();
      final bridge = harness.bridge;
      bridge.switchFilter(provider: 'claude');
      await harness.respond(
        await harness.nextRequest(),
        sessions: [_session('claude-row')],
      );
      bridge.switchFilter(provider: 'codex');
      final beforeStop = await harness.nextRequest();

      await harness.stopped('s1');
      final refresh = await harness.nextRequest();
      expect(refresh['provider'], 'codex');
      expect(refresh['requestId'], isNot(beforeStop['requestId']));
      // It takes the place of the filter switch, so old rows must go.
      final visible = await harness.respond(
        refresh,
        sessions: [_session('x', provider: 'codex')],
      );
      expect(_ids(visible), ['codex:x']);

      await harness.close();
    });

    test('an explicit reload sharing the request replaces the list', () async {
      final harness = await _Harness.start();
      final bridge = harness.bridge;
      bridge.switchFilter();
      await harness.respond(
        await harness.nextRequest(),
        sessions: [_session('gone')],
      );
      await harness.stopped('s1');
      final refresh = await harness.nextRequest();
      bridge.switchFilter();
      final visible = await harness.respond(
        refresh,
        sessions: [_session('new')],
      );
      expect(_ids(visible), ['claude:new']);

      await harness.close();
    });

    test('requests nothing before the list was ever requested', () async {
      final harness = await _Harness.start();
      final stopped = harness.bridge.stoppedSessions.first;
      await harness.stopped('s1');
      await stopped;
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(harness.requests, isEmpty);

      await harness.close();
    });
  });

  test('sends pinned sessions with first list pages only', () async {
    final harness = await _Harness.start();
    final bridge = harness.bridge;
    bridge.setPinnedRecentSessions(const [
      (provider: 'codex', sessionId: 'x1'),
      (provider: 'claude', sessionId: 'c1'),
    ]);

    bridge.switchFilter(provider: 'claude');
    final first = await harness.nextRequest();
    expect(first['offset'], 0);
    expect(first['pinnedSessions'], [
      {'provider': 'claude', 'sessionId': 'c1'},
      {'provider': 'codex', 'sessionId': 'x1'},
    ]);
    await harness.respond(first, sessions: [_session('page-1')]);

    bridge.loadMoreRecentSessions();
    final more = await harness.nextRequest();
    expect(more['offset'], 1);
    expect(more.containsKey('pinnedSessions'), isFalse);

    await harness.close();
  });

  test('re-sends an identical filter request when pins change', () async {
    final harness = await _Harness.start();
    final bridge = harness.bridge;

    bridge.switchFilter(searchQuery: 'q');
    final withoutPins = await harness.nextRequest();
    expect(withoutPins.containsKey('pinnedSessions'), isFalse);

    bridge.setPinnedRecentSessions(const [
      (provider: 'claude', sessionId: 'c1'),
    ]);
    bridge.switchFilter(searchQuery: 'q');
    final withPins = await harness.nextRequest();
    expect(withPins['pinnedSessions'], [
      {'provider': 'claude', 'sessionId': 'c1'},
    ]);

    await harness.close();
  });

  test('publishes pinned extras deduped, keeps them across pages and drops unpinned', () async {
    final harness = await _Harness.start();
    final bridge = harness.bridge;
    bridge.setPinnedRecentSessions(const [
      (provider: 'claude', sessionId: 'page-1'),
      (provider: 'claude', sessionId: 'old-pin'),
      (provider: 'codex', sessionId: 'codex-pin'),
    ]);

    bridge.switchFilter();
    final first = await harness.nextRequest();
    var visible = await harness.respond(
      first,
      sessions: [_session('page-1'), _session('page-2')],
      pinnedSessions: [
        _session('page-1'),
        _session('old-pin'),
        _session('codex-pin', provider: 'codex'),
      ],
    );
    expect(_ids(visible), [
      'claude:page-1',
      'claude:page-2',
      'claude:old-pin',
      'codex:codex-pin',
    ]);
    expect(bridge.isPinnedRecentExtra(visible[2]), isTrue);
    expect(bridge.isPinnedRecentExtra(visible[0]), isFalse);

    // Offsets count loaded page sessions only.
    bridge.loadMoreRecentSessions();
    final more = await harness.nextRequest();
    expect(more['offset'], 2);
    visible = await harness.respond(
      more,
      sessions: [_session('page-3'), _session('old-pin')],
    );
    expect(_ids(visible), [
      'claude:page-1',
      'claude:page-2',
      'claude:page-3',
      'claude:old-pin',
      'codex:codex-pin',
    ]);
    // Loaded through a page now, so it counts toward the offset.
    expect(bridge.isPinnedRecentExtra(visible[3]), isFalse);

    // Unpinning is local: no replay of the last response, and the extra
    // is dropped with the next published update.
    final emissions = <List<RecentSession>>[];
    final sub = bridge.recentSessionsStream.listen(emissions.add);
    bridge.setPinnedRecentSessions(const [
      (provider: 'claude', sessionId: 'page-1'),
      (provider: 'claude', sessionId: 'old-pin'),
    ]);
    await Future<void>.delayed(Duration.zero);
    expect(emissions, isEmpty);
    expect(bridge.isPinnedRecentExtra(visible[4]), isTrue);
    bridge.loadMoreRecentSessions();
    final afterUnpin = await harness.nextRequest();
    expect(afterUnpin['offset'], 4);
    visible = await harness.respond(afterUnpin, sessions: [_session('page-5')]);
    expect(_ids(visible), [
      'claude:page-1',
      'claude:page-2',
      'claude:page-3',
      'claude:old-pin',
      'claude:page-5',
    ]);
    await sub.cancel();

    // A new first page without pinnedSessions (older Bridge) resets extras.
    bridge.switchFilter(provider: 'claude');
    final refreshed = await harness.nextRequest();
    visible = await harness.respond(refreshed, sessions: [_session('page-1')]);
    expect(_ids(visible), ['claude:page-1']);

    await harness.close();
  });

  test('parses pinnedSessions from recent_sessions', () {
    final message = ServerMessage.fromJson({
      'type': 'recent_sessions',
      'sessions': [_session('page')],
      'pinnedSessions': [_session('pin', provider: 'codex')],
    });
    expect(message, isA<RecentSessionsMessage>());
    final recent = message as RecentSessionsMessage;
    expect(recent.pinnedSessions?.single.sessionId, 'pin');
    expect(recent.pinnedSessions?.single.provider, 'codex');

    final legacy = ServerMessage.fromJson({
      'type': 'recent_sessions',
      'sessions': [],
    }) as RecentSessionsMessage;
    expect(legacy.pinnedSessions, isNull);
  });

  test('origin filter pages all providers and survives project requests and changes', () async {
    final harness = await _Harness.start(
      capabilities: const [
        'recent_sessions_filters_v1',
        'recent_session_origin_v1',
        'antigravity_v1',
      ],
    );
    addTearDown(harness.close);
    final bridge = harness.bridge;
    bridge.switchFilter(
      searchQuery: 'test',
      extraFilters: const RecentSessionsExtraFilters(
        sessionOrigin: 'worker',
        originBotId: 'id1',
        searchContent: true,
      ),
    );
    final first = await harness.nextRequest();
    expect(first['sessionOrigin'], 'worker');
    expect(first['originBotId'], 'id1');
    expect(first['searchContent'], true);
    await harness.respond(
      first,
      sessions: [
        _session('c', provider: 'codex'),
        _session('a', provider: 'antigravity'),
      ],
    );
    bridge.loadMoreRecentSessions(
      projectPath: '/tmp/project',
      offset: 2,
      requestScope: 'project',
    );
    final project = await harness.nextRequest();
    expect(project['originBotId'], 'id1');
    await harness.respond(project, sessions: [_session('extra')]);
    bridge.loadMoreRecentSessions();
    final next = await harness.nextRequest();
    expect(next['offset'], 2);
    expect(next['originBotId'], 'id1');
    for (final id in ['id2', 'id3']) {
      bridge.switchFilter(
        extraFilters: RecentSessionsExtraFilters(
          sessionOrigin: 'worker',
          originBotId: id,
        ),
      );
      final changed = await harness.nextRequest();
      expect(changed['originBotId'], id);
      expect(changed['offset'], 0);
    }
  });

  test(
    'old bridges omit origin and request a refresh on late support',
    () async {
      final harness = await _Harness.start(
        capabilities: const ['recent_sessions_filters_v1'],
      );
      addTearDown(harness.close);
      harness.bridge.switchFilter(
        extraFilters: const RecentSessionsExtraFilters(
          sessionOrigin: 'worker',
          originBotId: 'abc',
          pinnedOnly: true,
        ),
      );
      final first = await harness.nextRequest();
      expect(first['pinnedOnly'], true);
      expect(first.containsKey('originBotId'), false);
      expect(first.containsKey('sessionOrigin'), false);
      final announced = harness.bridge.recentSessionFiltersAvailable.first;
      await harness.announce(const [
        'recent_sessions_filters_v1',
        'recent_session_origin_v1',
      ]);
      await announced.timeout(const Duration(seconds: 1));
    },
  );

  test('asks the Bridge to leave out hidden projects unless shown', () async {
    final harness = await _Harness.start(
      capabilities: const ['hidden_projects_v1'],
    );
    addTearDown(harness.close);
    harness.bridge.switchFilter();
    final first = await harness.nextRequest();
    expect(first['excludeHiddenProjects'], true);

    harness.bridge.showHiddenProjects = true;
    harness.bridge.switchFilter();
    final shown = await harness.nextRequest();
    expect(shown.containsKey('excludeHiddenProjects'), false);
  });

  test('old bridges get no excludeHiddenProjects', () async {
    final harness = await _Harness.start();
    addTearDown(harness.close);
    harness.bridge.switchFilter();
    final first = await harness.nextRequest();
    expect(first.containsKey('excludeHiddenProjects'), false);
  });

  group('recent_sessions_filters_v1', () {
    const extra = RecentSessionsExtraFilters(
      projectKeys: ['/tmp/a', 'project:p1'],
      modifiedAfter: '2026-11-01T00:00:00.000Z',
      modifiedBefore: '2026-11-02T00:00:00.000Z',
      dateField: 'created',
      pinnedOnly: true,
      pinnedProjectKeys: ['project:fav'],
      searchContent: true,
    );

    test('sends extra filters when the Bridge advertises them', () async {
      final harness = await _Harness.start(
        capabilities: const ['recent_sessions_filters_v1'],
      );
      final bridge = harness.bridge;
      bridge.setPinnedRecentSessions(const [
        (provider: 'claude', sessionId: 'c1'),
      ]);
      bridge.switchFilter(searchQuery: 'q', extraFilters: extra);
      final first = await harness.nextRequest();
      expect(first['projectFilters'], [
        {'projectPath': '/tmp/a'},
        {'projectId': 'p1', 'workspaceKind': 'project'},
      ]);
      expect(first['modifiedAfter'], '2026-11-01T00:00:00.000Z');
      expect(first['modifiedBefore'], '2026-11-02T00:00:00.000Z');
      expect(first['dateField'], 'created');
      expect(first['pinnedOnly'], isTrue);
      expect(first['pinnedProjects'], [
        {'projectId': 'fav', 'workspaceKind': 'project'},
      ]);
      expect(first['searchContent'], isTrue);
      await harness.respond(
        first,
        sessions: [_session('a'), _session('b')],
        hasMore: true,
      );

      // Later pages and project-scoped pages keep the filters; pinned only
      // keeps sending the pins because they define the result set.
      bridge.loadMoreRecentSessions();
      final next = await harness.nextRequest();
      expect(next['offset'], 2);
      expect(next['modifiedAfter'], '2026-11-01T00:00:00.000Z');
      expect(next['pinnedSessions'], [
        {'provider': 'claude', 'sessionId': 'c1'},
      ]);
      expect(next['projectFilters'], isNotNull);
      await harness.respond(next, sessions: const [], hasMore: false);

      bridge.loadMoreRecentSessions(
        projectPath: '/tmp/a',
        offset: 1,
        requestScope: 'project',
      );
      final project = await harness.nextRequest();
      expect(project['projectPath'], '/tmp/a');
      expect(project.containsKey('projectFilters'), isFalse);
      expect(project['dateField'], 'created');
      expect(project['pinnedOnly'], isTrue);
      expect(project['searchContent'], isTrue);
      await harness.close();
    });

    test('omits extra filters for Bridges without the capability', () async {
      final harness = await _Harness.start();
      harness.bridge.switchFilter(extraFilters: extra);
      final first = await harness.nextRequest();
      for (final key in [
        'projectFilters',
        'modifiedAfter',
        'modifiedBefore',
        'dateField',
        'pinnedOnly',
        'pinnedProjects',
        'searchContent',
      ]) {
        expect(first.containsKey(key), isFalse, reason: key);
      }
      await harness.close();
    });

    test('parses searchMatch on recent sessions', () {
      final session = RecentSession.fromJson({
        ..._session('m1'),
        'searchMatch': {'field': 'content', 'snippet': 'hello world'},
      });
      expect(session.searchMatch?.field, RecentSessionSearchField.content);
      expect(session.searchMatch?.snippet, 'hello world');
      expect(
        RecentSession.fromJson({
          ..._session('m2'),
          'searchMatch': {'field': 'unknown'},
        }).searchMatch,
        isNull,
      );
      expect(
        session.copyWithName(name: 'n').searchMatch?.field,
        RecentSessionSearchField.content,
      );
    });
  });

  group('recent filter delivery', () {
    test('resolves the period when each request is sent', () async {
      final harness = await _Harness.start(
        capabilities: const ['recent_sessions_filters_v1'],
      );
      var calls = 0;
      harness.bridge.switchFilter(
        extraFilters: RecentSessionsExtraFilters(
          resolveDateRange: () {
            calls++;
            return (after: 'after-$calls', before: null);
          },
        ),
      );
      final first = await harness.nextRequest();
      expect(first['modifiedAfter'], 'after-1');
      expect(first.containsKey('modifiedBefore'), isFalse);
      await harness.respond(first, sessions: [_session('a')]);
      harness.bridge.loadMoreRecentSessions();
      final next = await harness.nextRequest();
      expect(next['modifiedAfter'], 'after-2');
      await harness.close();
    });

    test('caps project filters at the Bridge limit', () async {
      final harness = await _Harness.start(
        capabilities: const ['recent_sessions_filters_v1'],
      );
      harness.bridge.switchFilter(
        extraFilters: RecentSessionsExtraFilters(
          projectKeys: [for (var i = 0; i < 150; i++) '/p$i'],
          pinnedOnly: true,
          pinnedProjectKeys: [for (var i = 0; i < 150; i++) '/f$i'],
        ),
      );
      final request = await harness.nextRequest();
      expect(request['projectFilters'], hasLength(recentProjectFilterLimit));
      expect(request['pinnedProjects'], hasLength(recentProjectFilterLimit));
      await harness.close();
    });

    test('announces filters once a reconnecting Bridge reports them', () async {
      final harness = await _Harness.start();
      var announced = 0;
      final sub = harness.bridge.recentSessionFiltersAvailable.listen(
        (_) => announced++,
      );
      harness.bridge.switchFilter(
        extraFilters: const RecentSessionsExtraFilters(pinnedOnly: true),
      );
      final request = await harness.nextRequest();
      expect(request.containsKey('pinnedOnly'), isFalse);

      await harness.announce(const ['recent_sessions_filters_v1']);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(announced, 1);
      // Only once per dropped request.
      await harness.announce(const ['recent_sessions_filters_v1']);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(announced, 1);
      await sub.cancel();
      await harness.close();
    });

    test('supersedes a pre-capability queued list request when session_list announces filters', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final requests = <Map<String, dynamic>>[];
      final sockets = <WebSocket>[];
      final socketReady = Completer<WebSocket>();
      server.transform(WebSocketTransformer()).listen((socket) {
        sockets.add(socket);
        if (!socketReady.isCompleted) socketReady.complete(socket);
        socket.listen((data) {
          final json = jsonDecode(data as String) as Map<String, dynamic>;
          if (json['type'] == 'list_recent_sessions') {
            requests.add(json);
          }
        });
      });

      final bridge = BridgeService();
      final cubit = SessionListCubit(bridge: bridge);
      await Future<void>.delayed(Duration.zero);

      final connected = bridge.connectionStatus.firstWhere(
        (state) => state == BridgeConnectionState.connected,
      );
      bridge.connect('ws://127.0.0.1:${server.port}');
      await connected.timeout(const Duration(seconds: 2));
      final socket = await socketReady.future.timeout(
        const Duration(seconds: 2),
      );

      // Before session_list arrives, capabilities are empty so the request
      // is queued without extra filters.
      cubit.setDateFilter(const RecentDateFilter(RecentDatePreset.today));
      expect(requests, isEmpty);

      // Bridge sends initial session_list announcing recent_sessions_filters_v1.
      socket.add(
        jsonEncode({
          'type': 'session_list',
          'sessions': <Object>[],
          'bridgeInstanceId': 'bridge-cap-test',
          'protocolCapabilities': ['recent_sessions_filters_v1'],
        }),
      );
      await Future<void>.delayed(const Duration(milliseconds: 150));

      // Only the replacement request with the date filter should reach Bridge.
      expect(requests, hasLength(1));
      expect(requests.single['modifiedAfter'], isNotNull);

      await cubit.close();
      bridge.disconnect();
      for (final s in sockets) {
        unawaited(s.close());
      }
      await server.close(force: true);
      bridge.dispose();
    });

    test(
      'switchFilter drops late project-scoped responses from previous filters',
      () async {
        final harness = await _Harness.start(
          capabilities: const ['recent_sessions_filters_v1'],
        );
        harness.bridge.switchFilter();
        final initial = await harness.nextRequest();
        await harness.respond(
          initial,
          sessions: [_session('s1')],
          hasMore: true,
        );

        harness.bridge.loadMoreRecentSessions(
          projectPath: '/tmp/project',
          offset: 1,
          requestScope: 'project',
        );
        final projectReq = await harness.nextRequest();
        expect(projectReq['requestScope'], 'project');

        // User changes filter before the project page comes back.
        harness.bridge.switchFilter(provider: 'codex');
        final filteredReq = await harness.nextRequest();
        expect(filteredReq['provider'], 'codex');

        // Late project response from the previous filter must be ignored.
        final emissions = <List<RecentSession>>[];
        final sub = harness.bridge.recentSessionsStream.listen(emissions.add);
        (await harness._socket.future).add(
          jsonEncode({
            'type': 'recent_sessions',
            'sessions': [_session('stale-project-row')],
            'hasMore': false,
            'projectPath': '/tmp/project',
            'offset': 1,
            'requestScope': 'project',
            'requestId': projectReq['requestId'],
          }),
        );
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(emissions, isEmpty);

        await harness.respond(
          filteredReq,
          sessions: [_session('codex-row', provider: 'codex')],
          hasMore: false,
        );
        expect(_ids(harness.bridge.recentSessions), ['codex:codex-row']);

        await sub.cancel();
        await harness.close();
      },
    );

    test('disconnect and reconnect keeps SessionListCubit in initial loading until new response arrives', () async {
      final harness = await _Harness.start(
        capabilities: const ['recent_sessions_filters_v1'],
      );
      final cubit = SessionListCubit(bridge: harness.bridge);
      await Future<void>.delayed(Duration.zero);

      cubit.refresh();
      final first = await harness.nextRequest();
      await harness.respond(first, sessions: [_session('s1')]);
      await Future<void>.delayed(Duration.zero);
      expect(cubit.state.isInitialLoading, isFalse);
      expect(cubit.state.sessions, hasLength(1));

      // Real disconnect + resetFilters sequence from SessionListScreen.
      harness.bridge.disconnect();
      cubit.resetFilters();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(cubit.state.sessions, isEmpty);
      expect(cubit.state.isInitialLoading, isTrue);

      await cubit.close();
      await harness.close();
    });
  });
}
