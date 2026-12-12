import 'dart:convert';

import 'package:ccpocket/features/bots/bot_client.dart';
import 'package:ccpocket/features/bots/bot_models.dart';
import 'package:ccpocket/features/bots/state/bot_cubit.dart';
import 'package:ccpocket/features/bots/state/bot_state.dart';
import 'package:ccpocket/features/workspace/state/workspace_navigation_cubit.dart';
import 'package:ccpocket/features/workspace/state/workspace_navigation_state.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/services/bridge_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test(
    'bot request transport id can change without changing the operation',
    () {
      final action = {
        'op': 'execute',
        'botId': 'b',
        'operationId': botId(),
        'action': {'kind': 'supplement', 'targetId': 't', 'prompt': 'add this'},
      };
      final first = jsonDecode(
        ClientMessage.botRequest(botId(), action).toJson(),
      );
      final second = jsonDecode(
        ClientMessage.botRequest(botId(), action).toJson(),
      );
      expect(first['type'], 'bot_request');
      expect(first['requestId'], isNot(second['requestId']));
      expect(first['command'], second['command']);
      expect(first['requestId'], isNot(first['command']['operationId']));
      final result = ServerMessage.fromJson({
        'type': 'bot_response',
        'requestId': first['requestId'],
        'botId': 'b',
        'error': 'supplement_refused',
      }) as BotResponseMessage;
      expect(result.botId, 'b');
      expect(result.requestId, first['requestId']);
      expect(result.error, 'supplement_refused');
      expect(result.result, isNull);
      final update = ServerMessage.fromJson({
        'type': 'bot_update',
        'botId': 'b',
        'callId': 'call-1',
        'reason': 'call_ended',
      }) as BotUpdateMessage;
      expect(update.callId, 'call-1');
      expect(update.botId, 'b');
      expect(update.reason, 'call_ended');
    },
  );

  test('worker origin is optional and survives a display name change', () {
    final session = <String, dynamic>{
      'id': 'worker',
      'projectPath': '/project',
    };
    expect(SessionInfo.fromJson(session).botOrigin, isNull);
    final worker = SessionInfo.fromJson({
      ...session,
      'botOrigin': {'botId': 'b', 'operationId': 'op', 'name': 'Renamed'},
    });
    expect(worker.botOrigin!.name, 'Renamed');
    expect(worker.botOrigin!.operationId, 'op');
    expect(worker.botOrigin!.deleted, isFalse);
    final deleted = SessionInfo.fromJson({
      ...session,
      'botOrigin': {'botId': 'b', 'operationId': 'op', 'deleted': true},
    });
    expect(deleted.botOrigin!.deleted, isTrue);
    expect(deleted.botOrigin!.name, isNull);
  });

  test(
    'origin navigation targets the exact request and clears on another overlay',
    () {
      final navigation = WorkspaceNavigationCubit();
      addTearDown(navigation.close);
      navigation.openOverlay(
        WorkspaceCenterOverlay.bots,
        botId: 'b',
        botOperationId: 'request',
      );
      final entry = navigation.state.overlayEntry;
      expect(navigation.state.botOperationId, 'request');
      navigation.openOverlay(WorkspaceCenterOverlay.bots, botId: 'b');
      expect(navigation.state.overlayEntry, greaterThan(entry));
      expect(navigation.state.botOperationId, isNull);
      navigation.openOverlay(WorkspaceCenterOverlay.settings);
      expect(navigation.state.botId, isNull);
    },
  );

  test(
    'offline bot actions never enter reconnect queues or outgoing chat logs',
    () async {
      final bridge = BridgeService();
      addTearDown(bridge.dispose);
      final outgoing = <ClientMessage>[];
      bridge.onOutgoingMessage = outgoing.add;
      final client = BotClient(bridge);
      addTearDown(client.dispose);
      bridge.send(
        ClientMessage.botRequest('request', {'op': 'chat', 'text': 'private'}),
      );
      expect(bridge.debugQueuedMessageTypes, isNot(contains('bot_request')));
      expect(outgoing, isEmpty);
      await expectLater(
        client.request({'op': 'list'}),
        throwsA(
          isA<BotException>().having((it) => it.code, 'reason', 'disconnected'),
        ),
      );
    },
  );

  test('device display requires a capability, remembers explicit hiding and tab order', () async {
    final prefs = await SharedPreferences.getInstance();
    final bridge = BridgeService();
    addTearDown(bridge.dispose);
    final cubit = BotCubit(bridge, prefs, () => {});
    expect(cubit.state.display, BotDisplay.hidden);
    cubit.setDisplay(BotDisplay.tabs);
    expect(cubit.state.visible, isFalse);
    cubit.selectTab(true);
    cubit.setFirst(true);
    final supported = cubit.state.copyWith(supported: true);
    expect(supported.showTabs(false), isTrue);
    expect(supported.showTabs(true), isFalse);
    expect(supported.botsSelected, isTrue);
    cubit.setDisplay(BotDisplay.hidden);
    await cubit.close();
    final restored = BotCubit(bridge, prefs, () => {});
    addTearDown(restored.close);
    expect(restored.state.display, BotDisplay.hidden);
    expect(restored.state.botsFirst, isTrue);
    expect(restored.state.botsSelected, isFalse);
  });

  test('reports arriving in a live list notify once without replaying initial unread snapshots', () {
    BotState snapshot(String? unread) => BotState(
      display: BotDisplay.stories,
      supported: true,
      loaded: true,
      bots: [
        BotProfile({
          'id': 'a',
          'version': 1,
          'name': 'A',
          'provider': 'codex',
          'unread': ?unread,
          'reportSessionId': 'worker',
        }),
      ],
    );
    final live = snapshot('new');
    expect(live.newReportsSince(const BotState()), isEmpty);
    expect(
      live.newReportsSince(live.copyWith(display: BotDisplay.hidden)),
      isEmpty,
    );
    expect(live.newReportsSince(snapshot('new')), isEmpty);
    expect(snapshot(null).newReportsSince(live), isEmpty);
    expect(
      live.newReportsSince(snapshot('old')).single.reportSessionId,
      'worker',
    );
    expect(live.newReportsSince(snapshot(null)).single.name, 'A');
  });

  test('same-named sessions keep distinct labels and each proposal is a separate state', () {
    BotSource source(String id) => BotSource({
      'sessionId': id,
      'name': 'Review',
      'projectName': 'App',
      'provider': 'codex',
      'checkedAt': 1,
    });
    expect(source('a').uniqueLabel, isNot(source('b').uniqueLabel));
    final noProjects = BotProfile({
      'id': 'a',
      'version': 1,
      'provider': 'codex',
      'name': 'A',
    });
    final withProjects = BotState(
      projects: [
        BotProject({
          'id': 'x',
          'name': 'one',
          'roots': ['/one'],
        }),
      ],
    );
    expect(withProjects.assigned(noProjects), isEmpty);
    for (final status in [
      'starting',
      'queued',
      'sent',
      'deferred',
      'done',
      'proposed',
      'failure',
      'unknown',
    ]) {
      final operation = BotOperation({
        'id': 'op',
        'action': {'kind': 'send'},
        'status': status,
        'createdAt': 1,
        'updatedAt': 2,
      });
      expect(
        operation.waiting,
        ['starting', 'queued', 'sent', 'deferred'].contains(status),
      );
      expect(operation.pending, operation.waiting || status == 'proposed');
    }
  });
}
