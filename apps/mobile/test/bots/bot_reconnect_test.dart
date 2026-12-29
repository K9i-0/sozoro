import 'dart:convert';

import 'package:ccpocket/features/bots/bot_chat.dart';
import 'package:ccpocket/features/bots/bot_client.dart';
import 'package:ccpocket/features/bots/bot_list.dart';
import 'package:ccpocket/features/bots/bot_models.dart';
import 'package:ccpocket/features/bots/bot_ui.dart';
import 'package:ccpocket/features/bots/state/bot_cubit.dart';
import 'package:ccpocket/features/session_list/widgets/session_reconnect_banner.dart';
import 'package:ccpocket/features/settings/sections/bot_settings_section.dart';
import 'package:ccpocket/features/settings/widgets/settings_tiles.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/services/bridge_service.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web_socket/testing.dart';
import 'package:web_socket/web_socket.dart';
import 'package:web_socket_channel/adapter_web_socket_channel.dart';

const _bot = {'id': 'b', 'name': 'Mugi', 'version': 1, 'provider': 'codex'};

/// Split transport, capabilities, list and detail replies so that every frame
/// during a background resume can be inspected with the real Bridge service.
class _Fixture {
  late WebSocket peer;
  final requests = <String, BotJson>{};
  final fileRequests = <BotJson>[];
  final reports = <BotProfile>[];
  late final bridge = BridgeService(
    channelFactory: (_) {
      final (client, server) = fakes();
      peer = server;
      server.events.listen((event) {
        if (event is! TextDataReceived) return;
        final data = jsonDecode(event.text) as BotJson;
        if (data['type'] == 'list_files') fileRequests.add(data);
        if (data['type'] != 'bot_request') return;
        final op = data['command']['op'] as String;
        requests[op] = data;
        if (op == 'notifications') reply(op, {});
      });
      return AdapterWebSocketChannel(client);
    },
  );
  late final BotCubit cubit;

  void announce({
    String id = 'home',
    bool supportsBots = true,
    bool correlation = false,
    bool claudeWorkers = false,
    bool copilot = false,
  }) {
    peer.sendText(
      jsonEncode({
        'type': 'session_list',
        'bridgeInstanceId': id,
        'protocolCapabilities': [
          if (supportsBots) 'bots_v1',
          if (supportsBots && id == 'home') 'bot_order_v1',
          if (supportsBots && id == 'home') 'bot_worker_defaults_v1',
          if (claudeWorkers && !supportsBots) 'bot_worker_defaults_v1',
          if (claudeWorkers) 'bot_claude_workers_v1',
          if (copilot) 'copilot_sozoro_tools_v1',
          if (correlation) 'project_request_correlation_v1',
        ],
        'sessions': [],
      }),
    );
  }

  void reply(String op, BotJson result, {String? error}) {
    final request = requests.remove(op)!;
    peer.sendText(
      jsonEncode({
        'type': 'bot_response',
        'requestId': request['requestId'],
        'botId': request['command']['botId'],
        if (error == null) 'result': result else 'error': error,
      }),
    );
  }

  BotJson? failure;
  List<BotJson> operations = const [];
  void detail(String text) => reply('get', {
    'bot': profile,
    'operations': operations,
    'messages': [
      for (var i = 0; i < 35; i++)
        {'id': 'post-$i', 'at': i, 'role': 'reply', 'text': '$text $i'},
      ?failure,
    ],
  });

  BotJson profile = _bot;

  Future<void> mount(
    WidgetTester tester, {
    bool list = false,
    bool stories = false,
    bool settings = false,
    VoidCallback? onOpenLocalBridge,
  }) async {
    SharedPreferences.setMockInitialValues({'bot_display_v1': 'tabs'});
    cubit = BotCubit(
      bridge,
      await SharedPreferences.getInstance(),
      () =>
          bridge.protocolCompatibility == null ? null : bridge.botCapabilities,
      bridgeIdentity: () => bridge.promptHistoryBridgeId,
    )..onReport = reports.add;
    addTearDown(() async {
      await cubit.close();
      bridge.dispose();
    });
    bridge.connect('ws://example.invalid:8766');
    await tester.pump();
    announce();
    await tester.pump();
    reply('list', {
      'bots': [profile],
      if (settings) 'workerDefaults': BotWorkerSettings.empty.toDefaultsJson(0),
    });
    await tester.pump();
    await tester.pumpWidget(
      RepositoryProvider.value(
        value: bridge,
        child: BlocProvider.value(
          value: cubit,
          child: MaterialApp(
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: const [Locale('en')],
            theme: AppTheme.lightTheme,
            home: settings
                ? Scaffold(
                    body: SingleChildScrollView(
                      child: BotSettingsSection(
                        onOpenLocalBridge: onOpenLocalBridge,
                      ),
                    ),
                  )
                : stories
                ? const Scaffold(body: BotStories(embedded: true))
                : list
                ? const Scaffold(
                    body: BotTabContent(usageSummary: SizedBox.shrink()),
                  )
                : BotChatScreen(id: 'b', onBack: () {}),
          ),
        ),
      ),
    );
    if (!list && !stories && !settings) {
      detail('Before');
      await tester.pump();
    }
    await tester.pumpAndSettle();
  }

  Future<void> suspend(WidgetTester tester) async {
    bridge.suspendForBackground();
    await tester.pump();
    await tester.pump();
  }

  Future<void> resume(WidgetTester tester) async {
    bridge.resumeFromBackground();
    await tester.pump();
    await tester.pump();
  }
}

void main() {
  final input = find.byKey(const ValueKey('bot_chat_input'));
  final send = find.byKey(const ValueKey('bot_send'));
  final notice = find.byType(SessionReconnectBanner);
  final error = find.byType(BotErrorBanner);

  testWidgets(
    'display stays editable when Bridge bots are disabled and shared settings work before the first bot',
    (tester) async {
      var opened = false;
      final f = _Fixture();
      await f.mount(
        tester,
        settings: true,
        onOpenLocalBridge: () => opened = true,
      );
      f.cubit.setDisplay(BotDisplay.hidden);
      f.announce(supportsBots: false);
      await tester.pumpAndSettle();
      final defaults = find.byKey(const ValueKey('bot_worker_defaults'));
      expect(tester.widget<SettingsNavTile>(defaults).onTap, isNull);
      await tester.tap(find.byKey(const ValueKey('bot_local_bridge')));
      expect(opened, isTrue);
      await tester.tap(find.byKey(const ValueKey('bot_display')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('bot_display_stories')));
      await tester.pumpAndSettle();
      expect(f.cubit.state.display, BotDisplay.stories);
      expect(f.requests.containsKey('list'), isFalse);
      f.announce();
      await tester.pump();
      await tester.pump();
      f.reply('list', {
        'firstBot': true,
        'bots': <BotJson>[],
        'workerDefaults': BotWorkerSettings.empty.toDefaultsJson(0),
      });
      await tester.pumpAndSettle();
      expect(f.cubit.firstBot, isTrue);
      expect(tester.widget<SettingsNavTile>(defaults).onTap, isNotNull);
      expect(find.byKey(const ValueKey('bot_local_bridge')), findsNothing);
    },
  );

  for (final supportsBots in [false, true]) {
    testWidgets(
      'edits the shared worker settings while bots are ${supportsBots ? 'hidden' : 'off'}',
      (tester) async {
        final f = _Fixture();
        await f.mount(tester, settings: true);
        f.cubit.setDisplay(BotDisplay.hidden);
        await tester.pump();
        f.announce(
          supportsBots: supportsBots,
          claudeWorkers: true,
          copilot: true,
        );
        await tester.pumpAndSettle();
        expect(f.cubit.state.canUseCopilot, isTrue);
        final tile = find.byKey(const ValueKey('bot_worker_defaults'));
        await tester.tap(tile);
        await tester.pump();
        final shared = {
          ...BotWorkerSettings.empty.toDefaultsJson(
            3,
            f.cubit.state.workerProviders,
          ),
          'autoCloseWorkers': true,
        };
        f.reply('workerDefaults', {'workerDefaults': shared});
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('bot_defaults_auto_close')));
        await tester.pump();
        await tester.tap(
          find.byKey(const ValueKey('bot_worker_defaults_save')),
        );
        await tester.pump();
        final sent = f.requests['setWorkerDefaults']!['command'];
        expect(sent['workerDefaults'], {...shared, 'autoCloseWorkers': false});
        f.reply('setWorkerDefaults', {
          'workerDefaults': {
            ...shared,
            'version': 4,
            'autoCloseWorkers': false,
          },
        });
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('bot_worker_defaults_save')),
          findsNothing,
        );
        expect(f.cubit.state.workerDefaults?.version, 4);
        expect(f.requests.containsKey('list'), isFalse);

        // Another device saves. The next edit starts from its version.
        f.peer.sendText(
          jsonEncode({
            'type': 'bot_update',
            'botId': '',
            'reason': 'worker_defaults',
          }),
        );
        await tester.pump();
        await tester.pump();
        f.reply('workerDefaults', {
          'workerDefaults': {...shared, 'version': 5},
        });
        await tester.pumpAndSettle();
        expect(f.cubit.state.workerDefaults?.version, 5);
      },
    );
  }

  testWidgets(
    'settings tracks shared changes, opens the same order editor and drops unsupported defaults on reconnect',
    (tester) async {
      final f = _Fixture();
      await f.mount(tester, settings: true);
      final order = find.byKey(const ValueKey('bot_reorder'));
      final defaults = find.byKey(const ValueKey('bot_worker_defaults'));
      final original = f.cubit.bridgeId!;
      expect(tester.widget<SettingsNavTile>(order).onTap, isNull);
      expect(tester.widget<SettingsNavTile>(defaults).onTap, isNotNull);
      expect(f.cubit.state.workerDefaults?.version, 0);
      f.peer.sendText(
        jsonEncode({
          'type': 'bot_update',
          'botId': '',
          'reason': 'worker_defaults',
        }),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      const shared = BotWorkerSettings(
        codex: BotWorkerProviderSettings(
          model: 'gpt-a',
          effort: 'low',
          permissionMode: 'default',
        ),
      );
      final response = {
        'bots': [
          _bot,
          {..._bot, 'id': 'a', 'name': 'Sora'},
        ],
        'workerDefaults': shared.toDefaultsJson(1),
      };
      f.reply('list', response);
      await tester.pumpAndSettle();
      expect(f.cubit.state.workerDefaults, (
        version: 1,
        settings: shared,
        autoCloseWorkers: null,
      ));
      await expectLater(
        f.cubit.saveWorkerDefaults(original, 0, shared),
        throwsA(
          isA<BotException>().having((e) => e.code, 'code', 'version_conflict'),
        ),
      );
      expect(f.requests.containsKey('setWorkerDefaults'), isFalse);
      await tester.tap(order);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('bot_drag_b')), findsOneWidget);
      expect(find.byKey(const ValueKey('bot_drag_a')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('bot_order_done')));
      await tester.pumpAndSettle();

      await f.suspend(tester);
      await f.resume(tester);
      f.announce(id: 'other');
      await tester.pump();
      await tester.pump();
      f.reply('list', response);
      await tester.pumpAndSettle();
      expect(f.cubit.state.workerDefaults, isNull);
      expect(tester.widget<SettingsNavTile>(order).onTap, isNull);
      expect(tester.widget<SettingsNavTile>(defaults).onTap, isNull);
      await expectLater(
        f.cubit.saveWorkerDefaults(original, 1, shared),
        throwsA(
          isA<BotException>().having((e) => e.code, 'code', 'disconnected'),
        ),
      );
      expect(f.requests.containsKey('setWorkerDefaults'), isFalse);
    },
  );

  testWidgets(
    'drag sends a move and follows Bridge order across refresh and reconnect',
    (tester) async {
      final f = _Fixture();
      await f.mount(tester, list: true);
      final menu = find.byKey(const ValueKey('bot_order_menu'));
      expect(menu, findsNothing);
      Iterable<String> ids() => f.cubit.state.bots.map((b) => b.id);
      Future<void> snapshot(String order, {String? bridge}) async {
        if (bridge != null) {
          await f.suspend(tester);
          await f.resume(tester);
          f.announce(id: bridge);
        } else {
          f.cubit.refresh();
        }
        await tester.pump();
        await tester.pump();
        f.reply('list', {
          'bots': [
            for (final id in order.split('')) {..._bot, 'id': id, 'name': id},
          ],
        });
        await tester.pumpAndSettle();
      }

      await f.cubit.prefs.setStringList('bot_order_v1:home', ['a', 'b']);
      await snapshot('ba');
      expect(ids(), ['b', 'a']);
      await tester.tap(menu);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Reorder bots'));
      await tester.pumpAndSettle();
      // A different client reorders while this drag is in progress.
      final interrupted = await tester.startGesture(
        tester.getCenter(find.byKey(const ValueKey('bot_drag_b'))),
      );
      await interrupted.moveBy(const Offset(0, 32));
      await tester.pump();
      await snapshot('ab');
      await interrupted.moveBy(const Offset(0, 20));
      await interrupted.up();
      await tester.pumpAndSettle();
      expect(f.requests.containsKey('reorder'), isFalse);
      expect(ids(), ['a', 'b']);
      await snapshot('ba');

      final drag = await tester.startGesture(
        tester.getCenter(find.byKey(const ValueKey('bot_drag_b'))),
      );
      await tester.pump();
      for (var i = 0; i < 6; i++) {
        await drag.moveBy(const Offset(0, 10));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await tester.pumpAndSettle();
      await drag.up();
      await tester.pumpAndSettle();
      expect(ids(), ['a', 'b']);
      expect(f.requests['reorder']!['command'], {
        'op': 'reorder',
        'botId': 'b',
        'beforeId': null,
      });
      f.reply('reorder', {});
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('bot_order_done')));
      await tester.pumpAndSettle();

      await snapshot('cbad');
      expect(ids(), ['c', 'b', 'a', 'd']);
      await snapshot('dac');
      expect(ids(), ['d', 'a', 'c']);
      await snapshot('dca', bridge: 'other');
      expect(ids(), ['d', 'c', 'a']);
      expect(menu, findsNothing);
      await snapshot('acd', bridge: 'home');
      expect(menu, findsOneWidget);
      expect(ids(), ['a', 'c', 'd']);
      final failed = f.cubit.reorderBots(
        f.cubit.bridgeId!,
        f.cubit.state.bots,
        2,
        0,
      );
      final rejected = expectLater(failed, throwsA(isA<BotException>()));
      await tester.pump();
      expect(f.requests['reorder']!['command']['beforeId'], 'a');
      f.reply('reorder', {}, error: 'bot_not_found');
      await tester.pump();
      await rejected;
      expect(ids(), ['a', 'c', 'd']);
      f.bridge.disconnect();
      await tester.pump();
    },
  );

  testWidgets(
    'worker dismissal refreshes summaries and cards across reconnect',
    (tester) async {
      const op = {
        'id': 'req',
        'status': 'unknown',
        'createdAt': 80,
        'updatedAt': 81,
        'action': {'kind': 'send', 'prompt': 'Review'},
      };
      final f = _Fixture()
        ..profile = {
          ..._bot,
          'workerIssueId': 'req',
          'workerIssueStatus': 'unknown',
        }
        ..operations = [
          {...op, 'workerIssueToken': 'snapshot'},
        ];
      await f.mount(tester);
      final mark = find.text('Mark as resolved');
      await tester.tap(mark.first);
      await tester.pump();
      expect(f.requests['dismissIssue']!['command'], {
        'op': 'dismissIssue',
        'botId': 'b',
        'operationId': 'req',
        'token': 'snapshot',
      });
      expect(f.cubit.state.bot('b')!.hasIssue, isTrue);
      f.reply('dismissIssue', {});
      f.profile = _bot;
      f.operations = [
        {...op, 'issueDismissed': true},
      ];
      await tester.pump();
      for (final reconnect in [false, true]) {
        if (reconnect) {
          await f.suspend(tester);
          await f.resume(tester);
          f.announce();
          await tester.pump();
        } else {
          await tester.pump(const Duration(milliseconds: 150));
        }
        f.reply('list', {
          'bots': [_bot],
        });
        await tester.pump();
        f.detail('After');
        await tester.pumpAndSettle();
        expect(f.cubit.state.bot('b')!.needsAttention, isFalse);
        expect(mark, findsNothing);
        expect(find.text('Resolved'), findsOneWidget);
        expect(f.requests, isEmpty);
      }
    },
  );

  testWidgets(
    'shows an interruption once inline and marks the visible post read',
    (tester) async {
      final f = _Fixture()
        ..profile = {
          ..._bot,
          'error': 'interrupted',
          'errorId': 'stop',
          'unread': 'stop',
        }
        ..failure = {
          'id': 'stop',
          'role': 'failure',
          'at': 40,
          'text': 'interrupted',
          'interruptedReason': 'bridge_restart',
        };
      await f.mount(tester);
      expect(error, findsNothing);
      expect(
        find.textContaining(
          'Interrupted by Bridge restart',
          findRichText: true,
        ),
        findsOneWidget,
      );
      final icon = find.descendant(
        of: find.byKey(const ValueKey('bot_item_stop')),
        matching: find.byIcon(Icons.error_outline_rounded),
      );
      expect(
        tester.widget<Icon>(icon).color,
        Theme.of(tester.element(icon)).colorScheme.error,
      );
      expect(f.requests['read']?['command']['messageId'], 'stop');
      f.reply('read', {});
      await tester.pump();
    },
  );

  for (final (code, reason, message) in [
    ('interrupted', 'bridge_restart', 'Interrupted by Bridge restart'),
    ('interrupted', 'bot_disabled', 'Interrupted when the bot was disabled'),
    ('interrupted', null, 'Interrupted.'),
    ('agent_failed', null, 'No answer from the bot'),
  ]) {
    testWidgets(
      'shows bot failure in chat without a failure post: $code $reason',
      (tester) async {
        final f = _Fixture()
          ..profile = {..._bot, 'error': code, 'interruptedReason': reason};
        await f.mount(tester);
        expect(
          find.descendant(of: error, matching: find.textContaining(message)),
          findsOneWidget,
        );
        if (code == 'interrupted') {
          expect(find.textContaining('Check the chat'), findsOneWidget);
        }
        expect(
          find.descendant(of: error, matching: find.byType(TextButton)),
          findsNothing,
        );
      },
    );
  }

  testWidgets(
    'project changes wait for a slow list and chat despite update notifications',
    (tester) async {
      final f = _Fixture();
      await f.mount(tester);
      final changed = {
        ..._bot,
        'version': 2,
        'projectIds': ['weather'],
      };
      void notify() =>
          f.peer.sendText(jsonEncode({'type': 'bot_update', 'botId': 'b'}));
      notify();
      await tester.pump();
      var complete = false;
      final refresh = f.cubit.refresh().then((_) => complete = true);
      await tester.pump();
      final firstList = f.requests['list']!['requestId'];
      await tester.pump(const Duration(milliseconds: 200));
      expect(f.requests['list']!['requestId'], firstList);
      notify();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(f.requests['list']!['requestId'], firstList);
      f.reply('list', {
        'bots': [changed],
        'projects': [
          {
            'id': 'weather',
            'name': 'Weather',
            'roots': ['/weather'],
          },
        ],
      });
      await tester.pump();
      notify();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(f.requests.keys, ['get']);
      expect(complete, isFalse);
      f.reply('get', {'bot': changed});
      await tester.pump();
      await refresh;
      final state = f.cubit.state;
      expect(state.assigned(state.threads['b']!.bot).single.id, 'weather');
      await tester.pump(const Duration(milliseconds: 150));
      expect(f.requests.keys, ['list']);
      f.reply('list', {
        'bots': [changed],
      });
      await tester.pump();
      f.reply('get', {'bot': changed});
      await tester.pumpAndSettle();
      expect(f.requests, isEmpty);
    },
  );

  testWidgets(
    'updates during a slow restore do not starve the current snapshot',
    (tester) async {
      final f = _Fixture();
      await f.mount(tester);
      await f.suspend(tester);
      await f.resume(tester);
      f.announce();
      await tester.pump();
      f.reply('list', {
        'bots': [_bot],
      });
      await tester.pump();
      for (var i = 0; i < 3; i++) {
        f.peer.sendText(jsonEncode({'type': 'bot_update', 'botId': 'b'}));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));
      }
      expect(f.requests.keys, ['get']);
      f.detail('Restored');
      await tester.pump();
      expect(f.cubit.state.ready, isTrue);
      await tester.pump(const Duration(milliseconds: 150));
      expect(f.requests.keys, ['list']);
      f.reply('list', {
        'bots': [_bot],
      });
      await tester.pump();
      f.detail('Updated');
      await tester.pumpAndSettle();
      expect(f.cubit.state.threads['b']!.posts.first.text, 'Updated 0');
    },
  );

  testWidgets(
    'an interrupted submission keeps the draft and warns only after restore',
    (tester) async {
      final f = _Fixture();
      await f.mount(tester);
      await tester.enterText(input, 'Check before retry');
      await tester.pump();
      await tester.tap(send);
      await tester.pump();
      final sent = f.requests.remove('chat')!;
      await f.suspend(tester);
      await f.resume(tester);
      expect(error, findsNothing);
      f.announce();
      await tester.pump();
      f.reply('list', {
        'bots': [_bot],
      });
      await tester.pump();
      f.detail('Restored');
      await tester.pumpAndSettle();
      expect(find.text('Check before retry'), findsOneWidget);
      expect(find.text('Reconnect to Bridge.'), findsNothing);
      expect(
        find.text('No response. Check the request before retrying.'),
        findsOneWidget,
      );
      expect(f.requests, isEmpty);
      await tester.tap(send);
      await tester.pump();
      expect(f.requests['chat']!['command'], sent['command']);
      f.reply('chat', {});
      await tester.pump();
    },
  );

  testWidgets(
    'a disconnect and reconnect in one event loop keep the same draft',
    (tester) async {
      final f = _Fixture();
      await f.mount(tester);
      final element = tester.element(input);
      f.bridge.suspendForBackground();
      await f.resume(tester);
      expect(tester.element(input), same(element));
      expect(error, findsNothing);
      f.announce();
      await tester.pump();
      f.reply('list', {
        'bots': [_bot],
      });
      await tester.pump();
      f.detail('After');
      await tester.pumpAndSettle();
      expect(tester.element(input), same(element));
      expect(notice, findsNothing);
    },
  );

  testWidgets('a failed recovery is retryable from the stories row', (
    tester,
  ) async {
    final f = _Fixture();
    await f.mount(tester, stories: true);
    await f.suspend(tester);
    await f.resume(tester);
    f.announce();
    await tester.pump();
    f.reply('list', {}, error: 'timeout');
    await tester.pumpAndSettle();
    expect(error, findsOneWidget);
    await tester.tap(find.text('Retry'));
    await tester.pump();
    f.reply('list', {'bots': []});
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('bot_first')), findsOneWidget);
    expect(f.cubit.state.ready, isTrue);
  });

  testWidgets(
    'keeps the chat, draft and scroll through a slow resume and waits for fresh data',
    (tester) async {
      final f = _Fixture();
      await f.mount(tester);
      await tester.enterText(input, 'Still drafting');
      await tester.pump();
      final composer = tester.element(input);
      final timeline = find.byKey(const ValueKey(('bot_timeline', 'b')));
      final controller = tester.widget<ListView>(timeline).controller!;
      controller.jumpTo(280);
      await tester.pump();

      void expectSnapshot() {
        expect(error, findsNothing);
        expect(find.byType(BotScreenUnavailable), findsNothing);
        expect(tester.element(input), same(composer));
        expect(find.text('Still drafting'), findsOneWidget);
        expect(controller.offset, 280);
        expect(f.cubit.bridgeId, 'home');
      }

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await f.suspend(tester);
      await tester.pump(const Duration(seconds: 2));
      expectSnapshot();
      expect(notice, findsNothing);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await f.resume(tester);
      await tester.pump(const Duration(milliseconds: 350));
      expectSnapshot();
      expect(notice, findsNothing);
      await tester.pump(const Duration(milliseconds: 60));
      expect(notice, findsOneWidget);
      expectSnapshot();

      f.announce();
      await tester.pump();
      f.reply('list', {
        'bots': [
          {..._bot, 'unread': 'post-34'},
        ],
      });
      await tester.pump();
      expectSnapshot();
      expect(f.cubit.state.ready, isFalse);
      await tester.tap(send);
      await tester.pump();
      expect(f.requests.keys, ['get']);
      await expectLater(
        f.cubit.send('reset', id: 'b'),
        throwsA(isA<BotException>()),
      );
      f.detail('After');
      await tester.pumpAndSettle();
      expectSnapshot();
      expect(notice, findsNothing);
      expect(f.cubit.state.ready, isTrue);
      expect(f.reports, isEmpty);
      expect(f.cubit.state.threads['b']!.posts.first.text, 'After 0');
      await tester.tap(send);
      await tester.pump();
      expect(f.requests['chat']!['command']['text'], 'Still drafting');
      f.reply('chat', {});
      await tester.pump();
    },
  );

  testWidgets(
    'keeps cards through fast retries and drops them on capability loss',
    (tester) async {
      final f = _Fixture();
      await f.mount(tester, list: true);
      final card = find.byKey(const ValueKey('bot_card_b'));
      final initial = tester.element(card);
      for (final supported in [true, false]) {
        await f.suspend(tester);
        expect(tester.element(card), same(initial));
        await f.resume(tester);
        await tester.pump(const Duration(milliseconds: 100));
        expect(tester.element(card), same(initial));
        expect(find.byKey(const ValueKey('bot_cards_loading')), findsNothing);
        expect(notice, findsNothing);
        expect(error, findsNothing);
        f.announce(supportsBots: supported);
        await tester.pump();
        if (supported) {
          f.reply('list', {
            'bots': [_bot],
          });
          await tester.pumpAndSettle();
          expect(notice, findsNothing);
          expect(tester.element(card), same(initial));
        }
      }
      await tester.pump();
      expect(card, findsNothing);
      expect(f.cubit.state.visible, isFalse);
      expect(f.cubit.state.bots, isEmpty);
    },
  );

  testWidgets('keeps failed refreshes retryable and removes deleted bots', (
    tester,
  ) async {
    final f = _Fixture();
    await f.mount(tester);
    await f.suspend(tester);
    await f.resume(tester);
    f.announce();
    await tester.pump();
    f.reply('list', {}, error: 'timeout');
    await tester.pumpAndSettle();
    expect(error, findsOneWidget);
    expect(notice, findsNothing);
    expect(input, findsOneWidget);
    await tester.tap(find.text('Retry'));
    await tester.pump();
    f.reply('list', {'bots': []});
    await tester.pumpAndSettle();
    expect(input, findsNothing);
    expect(find.text('Deleted bot'), findsOneWidget);
    expect(f.cubit.state.threads, isEmpty);
  });

  testWidgets(
    'live project files and pending legacy reads stay on the original socket',
    (tester) async {
      final f = _Fixture();
      await f.mount(tester);
      const root = '/shared';
      final bridge = f.bridge;
      bridge.requestProjectFileList(root, liveOnly: true);
      await tester.pump();
      expect(f.fileRequests.single['projectPath'], root);
      f.peer.sendText(
        jsonEncode({
          'type': 'file_list',
          'files': ['old.dart'],
        }),
      );
      await tester.pump();
      expect(bridge.currentFileListForProject(root), ['old.dart']);
      bridge.requestProjectFileList('/pending', liveOnly: true);
      bridge.requestProjectFileList('/queued', liveOnly: true);
      await tester.pump();
      expect(f.fileRequests, hasLength(2));
      await f.suspend(tester);
      expect(bridge.currentFileListForProject(root), isEmpty);
      bridge.requestProjectFileList('/offline', liveOnly: true);
      await f.resume(tester);
      bridge.requestProjectFileList('/before-handshake', liveOnly: true);
      f.announce(id: 'other', correlation: true);
      await tester.pump();
      await tester.pump();
      expect(bridge.currentFileListForProject(root), isEmpty);
      expect(f.fileRequests, hasLength(2));
      final id = bridge.requestProjectFileList(root, liveOnly: true);
      await tester.pump();
      expect(f.fileRequests.last['requestId'], id);
      expect(f.fileRequests, hasLength(3));
      f.peer.sendText(
        jsonEncode({
          'type': 'file_list',
          'projectPath': root,
          'requestId': id,
          'files': ['new.dart'],
        }),
      );
      await tester.pump();
      expect(bridge.currentFileListForProject(root), ['new.dart']);
      bridge.disconnect();
      await tester.pump();
    },
  );

  testWidgets(
    'does not expose a draft on another instance at the same address',
    (tester) async {
      final f = _Fixture();
      await f.mount(tester);
      await tester.enterText(input, 'Private draft');
      await f.suspend(tester);
      await f.resume(tester);
      f.announce(id: 'other');
      await tester.pump();
      await tester.pump();
      expect(f.cubit.state.threads, isEmpty);
      expect(find.text('Private draft'), findsNothing);
      f.reply('list', {
        'bots': [_bot],
      });
      await tester.pump();
      f.detail('Other');
      await tester.pumpAndSettle();
      expect(input, findsOneWidget);
      expect(find.text('Private draft'), findsNothing);
      expect(find.text('Before 34'), findsNothing);
      f.bridge.disconnect();
      await tester.pump();
      await tester.pump();
      expect(input, findsNothing);
      expect(f.cubit.state.threads, isEmpty);
      expect(f.cubit.state.restoring, isFalse);
    },
  );
}
