import 'package:ccpocket/models/messages.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('worker notifications follow the choice of this device', () {
    const quiet = ['session_completed', 'goal_complete', 'goal_progress'];
    const urgent = [
      'approval_required',
      'ask_user_question',
      'session_failed',
      'goal_blocked',
      'goal_budget_limited',
      'goal_usage_limited',
    ];
    for (final event in [...quiet, ...urgent]) {
      expect(WorkerNotifications.all.allows(event), isTrue);
      expect(WorkerNotifications.off.allows(event), isFalse);
      expect(
        WorkerNotifications.attention.allows(event),
        urgent.contains(event),
        reason: event,
      );
    }
    expect(WorkerNotifications.parse(null), WorkerNotifications.all);
    expect(WorkerNotifications.parse('someday'), WorkerNotifications.all);
    expect(WorkerNotifications.parse('off'), WorkerNotifications.off);
  });

  test('reads who started a worker', () {
    SessionInfo session(Map<String, dynamic> extra) => SessionInfo.fromJson({
      'id': 'w',
      'provider': 'codex',
      'projectPath': '/work/app',
      ...extra,
    });
    expect(session({}).isWorker, isFalse);
    expect(
      session({
        'botOrigin': {'botId': 'b', 'operationId': 'o'},
      }).isWorker,
      isTrue,
    );
    final byBot = session({
      'workerOrigin': {'kind': 'bot', 'botId': 'b', 'operationId': 'o'},
    }).workerOrigin!;
    expect(byBot.bot!.botId, 'b');
    expect(byBot.parentProvider, isNull);

    final ended = session({
      'workerOrigin': {
        'kind': 'session',
        'provider': 'claude',
        'conversationId': 'c',
        'name': 'Parent',
      },
    }).copyWith(status: 'idle').workerOrigin!;
    expect(ended.parentProvider, Provider.claude);
    expect(ended.parentSessionId, isNull);
    expect(ended.parentConversationId, 'c');
    expect(ended.parentName, 'Parent');

    // A kind this app does not know must not break the list.
    expect(
      session({
        'workerOrigin': {'kind': 'someday'},
      }).workerOrigin,
      isNull,
    );

    final recent = RecentSession.fromJson({
      'sessionId': 's',
      'projectPath': '/work/app',
      'workerOrigin': {'kind': 'session', 'provider': 'codex'},
    });
    expect(recent.copyWithName(name: 'x').isWorker, isTrue);
  });
}
