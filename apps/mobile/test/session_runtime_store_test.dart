import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/services/session_runtime_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('inactive history cache', () {
    const input = UserInputMessage(text: 'hi');
    const history = HistoryMessage(messages: [input]);
    test('default limits hold across hundreds of chats', () {
      final store = SessionRuntimeStore();
      for (var i = 0; i < 500; i++) {
        store.applyServerMessage('$i', history);
      }
      int retained() => store.sessionIds.where(store.isHistoryLoaded).length;
      expect(retained(), 50);
      expect(store.messages('450'), [input]);
      expect(store.messages('449'), isEmpty);
      final large = UserInputMessage(text: 'x' * (1024 * 1024));
      for (var i = 0; i < 50; i++) {
        store.applyServerMessage('large$i', HistoryMessage(messages: [large]));
      }
      expect(retained(), 31);
      store.handleMemoryPressure();
      expect(retained(), 0);
    });

    test('viewing promotes a session but live traffic does not', () {
      final store = SessionRuntimeStore(maxCachedSessions: 2);
      for (final id in ['a', 'b']) {
        store.applyServerMessage(id, history);
      }
      store.setObserved('a', true);
      store.setObserved('a', false);
      store.applyServerMessage('b', input);
      store.applyServerMessage('c', history);
      expect(store.messages('b'), isEmpty);
      expect(store.messages('a'), [input]);
      expect(store.messages('c'), [input]);
    });

    test('byte budget evicts the oldest and refunds removed entries', () {
      final store = SessionRuntimeStore(maxCacheBytes: 2000);
      for (final id in ['a', 'b', 'c']) {
        store.applyServerMessage(id, history);
      }
      expect(store.messages('a'), isEmpty);
      store.clearSession('b');
      store.applyServerMessage('d', history);
      expect(store.messages('c'), [input]);
      expect(store.messages('d'), [input]);
    });

    test('oversized past history cannot be replaced by a live suffix', () {
      final store = SessionRuntimeStore(maxSessionBytes: 2048);
      store.applyServerMessage(
        'a',
        PastHistoryMessage(
          claudeSessionId: 'x',
          messages: [
            PastMessage(
              role: 'assistant',
              content: [
                ToolUseContent(
                  id: 'id',
                  name: 'edit',
                  input: {'content': 'x' * 2000},
                ),
              ],
            ),
          ],
        ),
      );
      store.applyServerMessage('a', history);
      expect(store.pastHistory('a'), isNull);
      expect(store.isHistoryLoaded('a'), isFalse);
      store.setObserved('a', true);
      store.applyServerMessage('a', input, historySeq: 12);
      expect(store.messages('a'), isEmpty);
      store.applyServerMessage('a', history);
      expect(store.messages('a'), [input]);
      store.applyServerMessage(
        'a',
        ToolResultMessage(toolUseId: 'id', content: 'x' * 2000),
      );
      expect(store.messages('a'), hasLength(2));
      store.setObserved('a', false);
      expect(store.messages('a'), isEmpty);
    });

    test('memory pressure preserves open chats and non-history state', () {
      final store = SessionRuntimeStore();
      store.setExplorerHistory('a', currentPath: '/tmp', recentPeekedFiles: []);
      store.applyServerMessage('a', history);
      store.applyServerMessage('a', input, historySeq: 1);
      expect(store.cachedHistorySeq('a'), 1);
      store.setObserved('b', true);
      store.applyServerMessage('b', history);
      store.handleMemoryPressure();
      expect(store.messages('b'), [input]);
      expect(store.messages('a'), isEmpty);
      expect(store.cachedHistorySeq('a'), 0);
      expect(store.getExplorerHistory('a').currentPath, '/tmp');
    });
  });

  group('SessionRuntimeStore', () {
    test(
      'keeps the usage of a conversation that is resumed as a new session',
      () {
        final store = SessionRuntimeStore();
        SessionInfo session(String id, String conversation) =>
            SessionInfo.fromJson({
              'id': id,
              'provider': 'claude',
              'projectPath': '/p',
              'claudeSessionId': conversation,
              'status': 'idle',
              'createdAt': '',
              'lastActivityAt': '',
            });
        const usage = SessionUsageMessage(cost: SessionCost(usd: 40));
        store.applySessionContext(session('s', 'conversation'));
        expect(store.sessionUsage('s'), isNull);
        store.applyServerMessage('s', usage);
        store.applyServerMessage('s', const HistoryMessage(messages: []));
        store.clearHistory('s');
        expect(store.sessionUsage('s'), usage);

        // The screen moves on to another conversation.
        store.applySessionContext(session('v', 'new'));
        store.migrateSession('s', 'v');
        expect(store.sessionUsage('v'), isNull);

        store.applySessionContext(session('t', 'conversation'));
        store.applySessionContext(session('u', 'another'));
        expect(store.sessionUsage('t'), usage);
        expect(store.sessionUsage('u'), isNull);

        store.clearAll();
        store.applySessionContext(session('t', 'conversation'));
        expect(store.sessionUsage('t'), isNull);
      },
    );

    test('filtered coverage waits for each missing input across migration, delta and live echo', () {
      final store = SessionRuntimeStore();
      const user = UserInputMessage(text: 'photo', imageCount: 1);
      store.applyServerMessage('s', user, historySeq: 1);
      store.expectUserInput('s', 2);
      store.expectUserInput('s', 4);
      store.applyServerMessage(
        's',
        const SessionActivityMessage(),
        historySeq: 6,
        allowFilteredLiveGaps: true,
      );
      expect(store.cachedHistorySeq('s'), 1);
      store.migrateSession('s', 't');
      store.applyServerMessage(
        't',
        const HistoryDeltaMessage(
          fromSeq: 2,
          toSeq: 2,
          entries: [HistoryEntry(seq: 2, message: user)],
        ),
      );
      expect(store.cachedHistorySeq('t'), 3);
      store.applyServerMessage('t', user, historySeq: 4);
      expect(store.cachedHistorySeq('t'), 6);
      store.expectUserInput('t', 4);
      store.applyServerMessage(
        't',
        user,
        historySeq: 8,
        allowFilteredLiveGaps: true,
      );
      expect(store.cachedHistorySeq('t'), 8);
    });

    test(
      'replacing or clearing history drops stale input gaps and coverage',
      () {
        for (final replacement in <ServerMessage?>[
          null,
          const HistoryMessage(messages: []),
          const HistorySnapshotMessage(
            fromSeq: 1,
            toSeq: 1,
            reason: 'reset',
            entries: [],
          ),
        ]) {
          final store = SessionRuntimeStore();
          const row = UserInputMessage(text: 'a');
          store.applyServerMessage('s', row, historySeq: 1);
          store.expectUserInput('s', 2);
          store.applyServerMessage(
            's',
            row,
            historySeq: 9,
            allowFilteredLiveGaps: true,
          );
          if (replacement == null) {
            store.clearHistory('s');
          } else {
            store.applyServerMessage('s', replacement);
          }
          store.applyServerMessage('s', row, historySeq: 1);
          store.applyServerMessage(
            's',
            row,
            historySeq: 3,
            allowFilteredLiveGaps: true,
          );
          expect(store.cachedHistorySeq('s'), 3);
        }
      },
    );

    test('advances over intentional filtered gaps but rejects actual gaps', () {
      final store = SessionRuntimeStore();
      store.applyServerMessage(
        's1',
        const HistoryDeltaMessage(
          filtered: true,
          fromSeq: 1,
          toSeq: 100,
          entries: [],
        ),
      );
      expect(store.cachedHistorySeq('s1'), 100);
      store.applyServerMessage(
        's1',
        const HistoryDeltaMessage(
          filtered: true,
          fromSeq: 102,
          toSeq: 110,
          entries: [],
        ),
      );
      expect(store.cachedHistorySeq('s1'), 100);
      store.applyServerMessage(
        's1',
        const SessionActivityMessage(),
        historySeq: 120,
      );
      expect(store.latestHistorySeq('s1'), 120);
      expect(store.messages('s1'), isEmpty);
      store.setExplorerHistory(
        's1',
        currentPath: '/repo/images',
        recentPeekedFiles: [],
      );
      store.clearHistory('s1');
      expect(store.cachedHistorySeq('s1'), 0);
      expect(store.snapshot('s1').explorerHistory.currentPath, '/repo/images');
    });

    test('stores canonical context outside the chat timeline', () {
      final store = SessionRuntimeStore();
      final context = SessionInfo(
        id: 's1',
        provider: 'claude',
        projectPath: '/repo',
        status: 'idle',
        createdAt: '',
        lastActivityAt: '',
        sandboxEnabled: true,
      );

      store.applyServerMessage(
        's1',
        SessionContextMessage(sessionId: 's1', context: context),
      );

      expect(store.snapshot('s1').sessionContext, same(context));
      expect(store.snapshot('s1').projectPath, '/repo');
      expect(store.messages('s1'), isEmpty);
    });

    test('keeps goal state out of the chat timeline cache', () {
      final store = SessionRuntimeStore();
      store.applyServerMessage(
        's1',
        const GoalStateMessage(
          sessionId: 's1',
          goal: CodexGoal(
            threadId: 'thread-1',
            objective: 'Goal',
            status: CodexThreadGoalStatus.active,
            tokenBudget: null,
            tokensUsed: 0,
            timeUsedSeconds: 0,
            createdAt: 1,
            updatedAt: 1,
          ),
        ),
      );

      expect(store.messages('s1'), isEmpty);
    });

    test('keeps repeated codex settings out of the chat timeline cache', () {
      final store = SessionRuntimeStore();
      const settings = SystemMessage(
        subtype: 'codex_settings',
        provider: 'codex',
        model: 'gpt-5.6-terra',
        modelReasoningEffort: 'xhigh',
        serviceTier: 'fast',
      );

      store.applyServerMessage('s1', settings);
      store.applyServerMessage('s1', settings);

      expect(store.messages('s1'), isEmpty);
    });

    test('keeps timeline and explorer history separated by session', () {
      final store = SessionRuntimeStore();

      store.applyServerMessage(
        's1',
        AssistantServerMessage(
          message: AssistantMessage(
            id: 'a1',
            role: 'assistant',
            content: const [TextContent(text: 'one')],
            model: 'claude',
          ),
        ),
      );
      store.setExplorerHistory(
        's1',
        currentPath: '/repo/lib',
        recentPeekedFiles: const ['lib/main.dart'],
      );

      store.applyServerMessage(
        's2',
        const StatusMessage(status: ProcessStatus.running),
      );

      expect(store.messages('s1'), hasLength(1));
      expect(store.messages('s2'), hasLength(1));
      expect(store.getExplorerHistory('s1').currentPath, '/repo/lib');
      expect(store.getExplorerHistory('s2').currentPath, isEmpty);
    });

    test('history replaces the cached timeline', () {
      final store = SessionRuntimeStore();
      store.applyServerMessage(
        's1',
        AssistantServerMessage(
          message: AssistantMessage(
            id: 'old',
            role: 'assistant',
            content: const [TextContent(text: 'old')],
            model: 'claude',
          ),
        ),
      );

      store.applyServerMessage(
        's1',
        HistoryMessage(
          messages: [
            const StatusMessage(status: ProcessStatus.idle),
            AssistantServerMessage(
              message: AssistantMessage(
                id: 'new',
                role: 'assistant',
                content: const [TextContent(text: 'new')],
                model: 'claude',
              ),
            ),
          ],
        ),
      );

      final messages = store.messages('s1');
      expect(messages, hasLength(2));
      expect(
        ((messages.last as AssistantServerMessage).message.content.single
                as TextContent)
            .text,
        'new',
      );
      expect(store.latestHistorySeq('s1'), 0);
      expect(store.cachedHistorySeq('s1'), 0);
    });

    test('history delta appends newer sequenced entries', () {
      final store = SessionRuntimeStore();
      store.applyServerMessage(
        's1',
        const HistoryDeltaMessage(
          fromSeq: 1,
          toSeq: 2,
          entries: [
            HistoryEntry(
              seq: 2,
              message: StatusMessage(status: ProcessStatus.running),
            ),
          ],
        ),
      );

      expect(store.messages('s1'), hasLength(1));
      expect(store.latestHistorySeq('s1'), 2);
      expect(store.cachedHistorySeq('s1'), 0);
    });

    test('bootstrap history delta replaces unsequenced cached timeline', () {
      final store = SessionRuntimeStore();
      store.applyServerMessage(
        's1',
        AssistantServerMessage(
          message: AssistantMessage(
            id: 'cached',
            role: 'assistant',
            content: const [TextContent(text: 'cached')],
            model: 'claude',
          ),
        ),
      );

      store.applyServerMessage(
        's1',
        const HistoryDeltaMessage(
          fromSeq: 1,
          toSeq: 1,
          entries: [
            HistoryEntry(
              seq: 1,
              message: StatusMessage(status: ProcessStatus.idle),
            ),
          ],
        ),
      );

      final messages = store.messages('s1');
      expect(messages, hasLength(1));
      expect(messages.single, isA<StatusMessage>());
      expect(store.latestHistorySeq('s1'), 1);
      expect(store.cachedHistorySeq('s1'), 1);
    });

    test('history snapshot replaces cached timeline and records sequence', () {
      final store = SessionRuntimeStore();
      store.applyServerMessage(
        's1',
        const StatusMessage(status: ProcessStatus.running),
      );

      store.applyServerMessage(
        's1',
        const HistorySnapshotMessage(
          fromSeq: 5,
          toSeq: 7,
          reason: 'compacted',
          entries: [
            HistoryEntry(
              seq: 7,
              message: StatusMessage(status: ProcessStatus.idle),
            ),
          ],
        ),
      );

      final messages = store.messages('s1').cast<StatusMessage>();
      expect(messages, hasLength(1));
      expect(messages.single.status, ProcessStatus.idle);
      expect(store.latestHistorySeq('s1'), 7);
      expect(store.cachedHistorySeq('s1'), 7);
    });

    test('history snapshot does not discard stable session metadata', () {
      final store = SessionRuntimeStore();
      store.applyServerMessage(
        's1',
        const SystemMessage(
          subtype: 'session_created',
          sessionId: 's1',
          provider: 'codex',
          projectPath: '/tmp/project',
        ),
      );

      store.applyServerMessage(
        's1',
        const HistorySnapshotMessage(
          fromSeq: 1,
          toSeq: 1,
          reason: 'response_completed',
          entries: [
            HistoryEntry(seq: 1, message: ResultMessage(subtype: 'success')),
          ],
        ),
      );

      expect(store.snapshot('s1').projectPath, '/tmp/project');
    });

    test('tracks latest and cached history sequence separately', () {
      final store = SessionRuntimeStore();
      store.applyServerMessage(
        's1',
        const StatusMessage(status: ProcessStatus.starting),
        historySeq: 1,
      );
      store.applyServerMessage(
        's1',
        const InputAckMessage(clientMessageId: 'cm-1', acceptedSeq: 2),
        historySeq: 2,
      );
      store.applyServerMessage(
        's1',
        AssistantServerMessage(
          message: AssistantMessage(
            id: 'assistant-1',
            role: 'assistant',
            content: const [TextContent(text: 'cached assistant')],
            model: 'gpt-5.5',
          ),
        ),
        historySeq: 4,
      );

      expect(store.latestHistorySeq('s1'), 4);
      expect(store.cachedHistorySeq('s1'), 1);

      store.applyServerMessage(
        's1',
        HistoryDeltaMessage(
          fromSeq: 2,
          toSeq: 4,
          entries: [
            const HistoryEntry(
              seq: 2,
              message: UserInputMessage(text: 'hi', clientMessageId: 'cm-1'),
            ),
            const HistoryEntry(
              seq: 3,
              message: StatusMessage(status: ProcessStatus.running),
            ),
            HistoryEntry(
              seq: 4,
              message: AssistantServerMessage(
                message: AssistantMessage(
                  id: 'assistant-1',
                  role: 'assistant',
                  content: const [TextContent(text: 'canonical assistant')],
                  model: 'gpt-5.5',
                ),
              ),
            ),
          ],
        ),
      );

      final messages = store.messages('s1');
      expect(messages.map((message) => message.runtimeType), [
        StatusMessage,
        UserInputMessage,
        StatusMessage,
        AssistantServerMessage,
      ]);
      expect((messages[1] as UserInputMessage).text, 'hi');
      expect(
        (((messages[3] as AssistantServerMessage).message.content.single)
                as TextContent)
            .text,
        'canonical assistant',
      );
      expect(store.latestHistorySeq('s1'), 4);
      expect(store.cachedHistorySeq('s1'), 4);
    });

    test('ignores transient stream deltas', () {
      final store = SessionRuntimeStore();

      store.applyServerMessage('s1', const StreamDeltaMessage(text: 'hello'));
      store.applyServerMessage('s1', const ThinkingDeltaMessage(text: 'hmm'));

      expect(store.messages('s1'), isEmpty);
    });

    test('migrates runtime state to a new session id', () {
      final store = SessionRuntimeStore();
      store.applyServerMessage(
        'pending',
        const StatusMessage(status: ProcessStatus.running),
      );
      store.setExplorerHistory(
        'pending',
        currentPath: '/repo',
        recentPeekedFiles: const ['README.md'],
      );
      store.applySessionContext(
        const SessionInfo(
          id: 'pending',
          provider: 'claude',
          projectPath: '/repo',
          status: 'running',
          createdAt: '',
          lastActivityAt: '',
        ),
      );

      store.migrateSession('pending', 'real');

      expect(store.messages('pending'), isEmpty);
      expect(store.getExplorerHistory('pending').currentPath, isEmpty);
      expect(store.messages('real'), hasLength(1));
      expect(store.getExplorerHistory('real').currentPath, '/repo');
      expect(store.latestHistorySeq('real'), 0);
      expect(store.cachedHistorySeq('real'), 0);
      expect(store.snapshot('real').sessionContext, isNull);
    });

    test('fork copies only explorer state and keeps the source cache', () {
      final store = SessionRuntimeStore();
      store.applyServerMessage(
        'source',
        const StatusMessage(status: ProcessStatus.idle),
      );
      store.setExplorerHistory(
        'source',
        currentPath: '/repo',
        recentPeekedFiles: const ['README.md'],
      );

      store.copyExplorerHistory('source', 'fork');

      expect(store.messages('source'), hasLength(1));
      expect(store.messages('fork'), isEmpty);
      expect(store.getExplorerHistory('fork').currentPath, '/repo');
      expect(store.getExplorerHistory('source').currentPath, '/repo');
      expect(store.cachedHistorySeq('fork'), 0);
    });

    test('keeps the newest messages from before the session was resumed', () {
      final store = SessionRuntimeStore(maxMessagesPerSession: 2);
      PastHistoryMessage past(List<String> texts) => PastHistoryMessage(
        claudeSessionId: 'c',
        messages: [
          for (final text in texts)
            PastMessage(
              role: 'user',
              content: [TextContent(text: text)],
            ),
        ],
      );
      List<String>? texts(String sessionId) => store
          .pastHistory(sessionId)
          ?.messages
          .map((row) => (row.content.single as TextContent).text)
          .toList();

      expect(store.isHistoryLoaded('s'), isFalse);
      store.applyServerMessage('s', past(['a', 'b']));
      expect(texts('s'), ['a', 'b']);
      expect(store.pastHistory('s')!.olderHistoryAvailable, isFalse);
      expect(store.isHistoryLoaded('s'), isFalse);

      store.applyServerMessage('s', past(['a', 'b', 'c']));
      store.applyServerMessage('s', const HistoryMessage(messages: []));
      expect(texts('s'), ['b', 'c']);
      expect(store.pastHistory('s')!.olderHistoryAvailable, isTrue);
      expect(store.isHistoryLoaded('s'), isTrue);
      expect(store.messages('s'), isEmpty);

      store.clearHistory('s');
      expect(texts('s'), isNull);
      expect(store.isHistoryLoaded('s'), isFalse);

      store.applyServerMessage('s', past(['a']));
      store.applyServerMessage('s', const HistoryMessage(messages: []));
      store.applyServerMessage('s', const HistoryMessage(messages: []));
      expect(texts('s'), isNull, reason: 'a history without an older part');

      // The screen moves on to another conversation.
      store.applyServerMessage('s', past(['a']));
      store.migrateSession('s', 't');
      expect(texts('s'), isNull);
      expect(texts('t'), isNull);
      expect(store.isHistoryLoaded('t'), isFalse);
    });

    test('trims old messages per session', () {
      final store = SessionRuntimeStore(maxMessagesPerSession: 2);

      store.applyServerMessage(
        's1',
        const StatusMessage(status: ProcessStatus.starting),
      );
      store.applyServerMessage(
        's1',
        const StatusMessage(status: ProcessStatus.running),
      );
      store.applyServerMessage(
        's1',
        const StatusMessage(status: ProcessStatus.idle),
      );

      final messages = store.messages('s1').cast<StatusMessage>();
      expect(messages, hasLength(2));
      expect(messages.first.status, ProcessStatus.running);
      expect(messages.last.status, ProcessStatus.idle);
    });

    test('keeps unsequenced initial history ahead of later sequenced user inputs on delta merge', () {
      final store = SessionRuntimeStore();
      final initialUser = const UserInputMessage(
        text: 'first prompt',
        userMessageUuid: 'antigravity:replay:1',
      );
      final initialAssistant = AssistantServerMessage(
        message: AssistantMessage(
          id: 'a1',
          role: 'assistant',
          content: const [TextContent(text: 'first reply')],
          model: 'antigravity',
        ),
      );
      store.applyServerMessage(
        's1',
        HistoryMessage(messages: [initialUser, initialAssistant]),
      );

      // User sends a new message from idle; ack caches it with historySeq.
      final secondUser = const UserInputMessage(
        text: 'resume',
        clientMessageId: 'c2',
      );
      store.applyServerMessage('s1', secondUser, historySeq: 50);

      // A subsequent delta arrives starting past seq 1; sorting sequenced
      // entries must not move the new user message ahead of prior history.
      final secondAssistant = AssistantServerMessage(
        message: AssistantMessage(
          id: 'a2',
          role: 'assistant',
          content: const [TextContent(text: 'second reply')],
          model: 'antigravity',
        ),
      );
      store.applyServerMessage(
        's1',
        HistoryDeltaMessage(
          fromSeq: 50,
          toSeq: 51,
          entries: [
            HistoryEntry(seq: 50, message: secondUser),
            HistoryEntry(seq: 51, message: secondAssistant),
          ],
        ),
      );

      final timeline = store.messages('s1');
      expect(timeline, hasLength(4));
      expect((timeline[0] as UserInputMessage).text, 'first prompt');
      expect((timeline[1] as AssistantServerMessage).message.id, 'a1');
      expect((timeline[2] as UserInputMessage).text, 'resume');
      expect((timeline[3] as AssistantServerMessage).message.id, 'a2');
    });

    test('advances cachedHistorySeq across filtered live gaps only when allowed and already synced', () {
      final store = SessionRuntimeStore();

      // Before baseline sync (cachedHistorySeq == 0), filtered live gaps must
      // not advance cachedHistorySeq.
      store.applyServerMessage(
        's1',
        const ToolResultMessage(toolUseId: 't0', content: ''),
        historySeq: 5,
        allowFilteredLiveGaps: true,
      );
      expect(store.cachedHistorySeq('s1'), 0);

      // Baseline snapshot syncs cachedHistorySeq to 10.
      store.applyServerMessage(
        's1',
        const HistorySnapshotMessage(
          fromSeq: 1,
          toSeq: 10,
          reason: 'reset',
          entries: [
            HistoryEntry(
              seq: 10,
              message: StatusMessage(status: ProcessStatus.running),
            ),
          ],
        ),
      );
      expect(store.cachedHistorySeq('s1'), 10);

      // seq 11 was dropped by performance mode; seq 12 arrives on the same
      // synced connection with allowFilteredLiveGaps: true.
      store.applyServerMessage(
        's1',
        const ToolResultMessage(toolUseId: 't1', content: ''),
        historySeq: 12,
        allowFilteredLiveGaps: true,
      );
      expect(store.cachedHistorySeq('s1'), 12);

      // SessionActivityMessage also advances cachedHistorySeq when allowed.
      store.applyServerMessage(
        's1',
        const SessionActivityMessage(),
        historySeq: 15,
        allowFilteredLiveGaps: true,
      );
      expect(store.cachedHistorySeq('s1'), 15);

      // InputAckMessage never advances cachedHistorySeq even when filtered.
      store.applyServerMessage(
        's1',
        const InputAckMessage(
          sessionId: 's1',
          clientMessageId: 'c1',
          acceptedSeq: 18,
        ),
        historySeq: 18,
        allowFilteredLiveGaps: true,
      );
      expect(store.cachedHistorySeq('s1'), 15);
      expect(store.latestHistorySeq('s1'), 18);

      // After a reconnect (allowFilteredLiveGaps: false), gaps stop
      // cachedHistorySeq so missed messages are fetched via delta.
      store.applyServerMessage(
        's1',
        const ToolResultMessage(toolUseId: 't2', content: ''),
        historySeq: 22,
        allowFilteredLiveGaps: false,
      );
      expect(store.cachedHistorySeq('s1'), 15);
    });
  });
}
