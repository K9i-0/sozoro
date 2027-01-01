import 'dart:async';
import 'dart:convert';

import 'package:ccpocket/features/chat_session/compaction_projection.dart';
import 'package:ccpocket/features/chat_session/state/older_history.dart';
import 'package:ccpocket/features/chat_session/widgets/context_compaction_card.dart';
import 'package:ccpocket/features/session_transcript/state/session_transcript_cubit.dart';
import 'package:ccpocket/features/session_transcript/state/session_transcript_state.dart';
import 'package:ccpocket/models/chat_display_filter.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/services/chat_message_handler.dart';
import 'package:ccpocket/services/session_runtime_store.dart';
import 'package:flutter_test/flutter_test.dart';

ServerChatEntry assistantEntry(String text) => ServerChatEntry(
  AssistantServerMessage(
    messageUuid: 'uuid-$text',
    message: AssistantMessage(
      id: text,
      role: 'assistant',
      content: [TextContent(text: text)],
      model: 'test',
    ),
  ),
  timestamp: DateTime(2026, 11, 7),
);

ServerChatEntry compactionEntry(String id) => ServerChatEntry(
  ContextCompactionMessage(id: id, provider: 'claude', trigger: 'auto'),
  timestamp: DateTime(2026, 11, 7),
);

void main() {
  group('ContextCompactionMessage parsing', () {
    test('parses the live message', () {
      final message = ServerMessage.fromJson({
        'type': 'context_compaction',
        'id': 'b1',
        'provider': 'claude',
        'trigger': 'manual',
        'preTokens': 21935,
        'postTokens': 7722,
        'summary': '1. Reply with ok.',
      });
      expect(message, isA<ContextCompactionMessage>());
      final compaction = message as ContextCompactionMessage;
      expect(compaction.isManual, isTrue);
      expect(compaction.preTokens, 21935);
      expect(compaction.postTokens, 7722);
      expect(compaction.summary, '1. Reply with ok.');
    });

    test('parses a past-history compaction marker', () {
      final past = PastMessage.fromJson({
        'role': 'compaction',
        'uuid': 'b1',
        'content': <dynamic>[],
        'compaction': {'trigger': 'auto', 'preTokens': 1000},
      });
      expect(past.compaction?.id, 'b1');
      expect(past.compaction?.isAuto, isTrue);
      expect(past.compaction?.preTokens, 1000);
    });

    test('reads olderHistoryAvailable on history frames', () {
      final history = ServerMessage.fromJson({
        'type': 'history',
        'messages': <dynamic>[],
        'olderHistoryAvailable': true,
      });
      expect((history as HistoryMessage).olderHistoryAvailable, isTrue);
    });

    test('advertises context_compaction support', () {
      final json = ClientMessage.clientCapabilities().toJson();
      expect(json, contains('"context_compaction"'));
    });

    test('formats token counts compactly', () {
      expect(formatTokenCount(999), '999');
      expect(formatTokenCount(21935), '21.9k');
      expect(formatTokenCount(180000), '180k');
    });
  });

  group('chatTimeline', () {
    OlderHistoryPage page(int start, List<String> texts) => OlderHistoryPage(
      startIndex: start,
      rows: [
        for (final text in texts)
          PastMessage(
            role: 'assistant',
            uuid: 'uuid-$text',
            content: [TextContent(text: text)],
          ),
      ],
    );

    List<Type> types(List<ChatEntry> entries) => [
      for (final entry in entries)
        (entry as ServerChatEntry).message.runtimeType,
    ];

    test('keeps the list unchanged when everything is loaded', () {
      final entries = [assistantEntry('a'), assistantEntry('b')];
      final timeline = chatTimeline(
        entries,
        olderHistoryAvailable: false,
        compacting: false,
      );
      expect(timeline.entries, same(entries));
      expect(timeline.olderKeys, isEmpty);
    });

    test('keeps the messages before a compaction', () {
      final entries = [
        assistantEntry('a'),
        compactionEntry('b1'),
        assistantEntry('b'),
        compactionEntry('b2'),
        assistantEntry('c'),
      ];
      final timeline = chatTimeline(
        entries,
        olderHistoryAvailable: false,
        compacting: false,
      );
      expect(timeline.entries, entries);
    });

    test('puts older pages and the marker before them first', () {
      final latest = assistantEntry('z');
      final timeline = chatTimeline(
        [latest],
        olderHistory: OlderHistory(
          pages: [
            page(4, ['a', 'b']),
            page(6, ['c']),
          ],
        ),
        olderHistoryAvailable: true,
        compacting: false,
      );
      expect(types(timeline.entries), [
        OlderHistoryMarkerMessage,
        AssistantServerMessage,
        AssistantServerMessage,
        AssistantServerMessage,
        AssistantServerMessage,
      ]);
      expect(timeline.entries.last, same(latest));
      expect(timeline.olderKeys, [
        olderHistoryRowKey,
        'older:4:0',
        'older:4:1',
        'older:6:0',
      ]);
    });

    test('appends a compacting row and survives performance mode', () {
      final timeline = chatTimeline(
        [compactionEntry('b1'), assistantEntry('a')],
        olderHistoryAvailable: false,
        compacting: true,
        filter: ChatDisplayFilter.recommended,
      );
      expect(types(timeline.entries), [
        ContextCompactionMessage,
        AssistantServerMessage,
        ContextCompactingMessage,
      ]);
    });

    test('keeps the marker when a filter hides everything else', () {
      final timeline = chatTimeline(
        const [],
        olderHistoryAvailable: true,
        compacting: false,
        filter: ChatDisplayFilter.recommended,
      );
      expect(types(timeline.entries), [OlderHistoryMarkerMessage]);
    });
  });

  group('ChatMessageHandler', () {
    test('adds live compaction markers as entries', () {
      final update = ChatMessageHandler().handle(
        const ContextCompactionMessage(id: 'b1', provider: 'codex'),
        isBackground: false,
      );
      expect(update.entriesToAdd, hasLength(1));
    });

    test('restores compaction markers from past history', () {
      final update = ChatMessageHandler().handle(
        PastHistoryMessage(
          claudeSessionId: 'c1',
          messages: [
            PastMessage.fromJson({
              'role': 'user',
              'content': [
                {'type': 'text', 'text': 'hello'},
              ],
            }),
            PastMessage.fromJson({
              'role': 'compaction',
              'uuid': 'b1',
              'content': <dynamic>[],
              'compaction': {'summary': 'Earlier work'},
            }),
          ],
        ),
        isBackground: true,
      );
      final marker = update.entriesToPrepend.last as ServerChatEntry;
      expect(
        (marker.message as ContextCompactionMessage).summary,
        'Earlier work',
      );
    });

    test('keeps transcript responses and failures out of the chat', () {
      final handler = ChatMessageHandler();
      expect(
        handler
            .handle(
              const SessionTranscriptMessage(
                sessionId: 's1',
                requestId: 'transcript-s1-1',
                provider: 'claude',
                startIndex: 0,
                endIndex: 0,
                total: 0,
                messages: [],
              ),
              isBackground: false,
            )
            .entriesToAdd,
        isEmpty,
      );
      expect(
        handler
            .handle(
              const ErrorMessage(
                message: 'failed',
                errorCode: 'session_transcript_failed',
                requestId: 'transcript-s1-1',
              ),
              isBackground: false,
            )
            .entriesToAdd,
        isEmpty,
      );
    });
  });

  group('SessionRuntimeStore', () {
    test('marks the cache when it trims older messages', () {
      final store = SessionRuntimeStore(maxMessagesPerSession: 2);
      store.applyServerMessage(
        's1',
        const HistoryMessage(
          messages: [
            StatusMessage(status: ProcessStatus.idle),
            StatusMessage(status: ProcessStatus.running),
            StatusMessage(status: ProcessStatus.idle),
          ],
        ),
      );
      expect(store.snapshot('s1').olderHistoryAvailable, isTrue);
    });

    test('takes the Bridge flag from history frames', () {
      final store = SessionRuntimeStore();
      store.applyServerMessage(
        's1',
        const HistoryMessage(messages: [], olderHistoryAvailable: true),
      );
      expect(store.snapshot('s1').olderHistoryAvailable, isTrue);
      store.migrateSession('s1', 'resumed');
      expect(store.snapshot('resumed').olderHistoryAvailable, isTrue);
      store.clearHistory('resumed');
      expect(store.snapshot('resumed').olderHistoryAvailable, isFalse);
    });
  });

  group('SessionTranscriptCubit', () {
    late StreamController<ServerMessage> messages;
    late List<Map<String, dynamic>> sent;

    SessionTranscriptCubit createCubit() => SessionTranscriptCubit(
      messages: messages.stream,
      send: (message) =>
          sent.add(jsonDecode(message.toJson()) as Map<String, dynamic>),
      sessionId: 's1',
      pageSize: 2,
      timeout: const Duration(milliseconds: 50),
    );

    SessionTranscriptMessage page(
      String requestId, {
      required int start,
      required List<String> texts,
    }) => SessionTranscriptMessage(
      sessionId: 's1',
      requestId: requestId,
      provider: 'claude',
      startIndex: start,
      endIndex: start + texts.length,
      total: 10,
      messages: [
        for (final text in texts)
          PastMessage(
            role: 'assistant',
            content: [TextContent(text: text)],
          ),
      ],
    );

    setUp(() {
      messages = StreamController<ServerMessage>.broadcast();
      sent = [];
    });
    tearDown(() => messages.close());

    test(
      'pages across a compaction that fell out of the chat window',
      () async {
        final cubit = createCubit()..load();
        addTearDown(cubit.close);
        messages.add(
          page(sent.single['requestId'] as String, start: 3, texts: ['c', 'd']),
        );
        await Future<void>.delayed(Duration.zero);
        cubit.loadOlder();
        expect(sent.last['beforeIndex'], 4);
        messages.add(
          SessionTranscriptMessage(
            sessionId: 's1',
            requestId: sent.last['requestId'] as String,
            provider: 'antigravity',
            startIndex: 1,
            endIndex: 4,
            total: 5,
            messages: [
              PastMessage.fromJson({'role': 'compaction', 'uuid': 'b1'}),
              PastMessage.fromJson({'role': 'user', 'content': 'b'}),
              PastMessage.fromJson({'role': 'assistant', 'content': 'c'}),
            ],
          ),
        );
        await Future<void>.delayed(Duration.zero);
        cubit.loadOlder();
        expect(sent.last['beforeIndex'], 2);
        messages.add(
          SessionTranscriptMessage(
            sessionId: 's1',
            requestId: sent.last['requestId'] as String,
            provider: 'antigravity',
            startIndex: 0,
            endIndex: 2,
            total: 5,
            messages: [
              PastMessage.fromJson({'role': 'assistant', 'content': 'a'}),
              PastMessage.fromJson({'role': 'compaction', 'uuid': 'b1'}),
            ],
          ),
        );
        await Future<void>.delayed(Duration.zero);
        expect(cubit.state.hasOlder, isFalse);
        expect(cubit.state.entries, hasLength(5));
        expect(cubit.state.entries[2], isA<UserChatEntry>());
        expect((cubit.state.entries[2] as UserChatEntry).text, 'b');
      },
    );

    test(
      'ignores late responses after closing and reopening a transcript',
      () async {
        final closed = createCubit()..load();
        final oldId = sent.single['requestId'] as String;
        await closed.close();
        final reopened = createCubit()..load();
        addTearDown(reopened.close);
        messages.add(page(oldId, start: 0, texts: ['stale']));
        messages.add(
          page(sent.last['requestId'] as String, start: 4, texts: ['current']),
        );
        await Future<void>.delayed(Duration.zero);
        expect(reopened.state.startIndex, 4);
      },
    );

    test(
      'detects shifted rows even when the page index looks adjacent',
      () async {
        final cubit = createCubit()..load();
        addTearDown(cubit.close);
        messages.add(
          page(sent.last['requestId'] as String, start: 4, texts: ['e', 'f']),
        );
        await Future<void>.delayed(Duration.zero);
        cubit.loadOlder();
        expect(sent.last['limit'], 3);
        messages.add(
          page(
            sent.last['requestId'] as String,
            start: 2,
            texts: ['d', 'e', 'f'],
          ),
        );
        await Future<void>.delayed(Duration.zero);
        expect(cubit.state.olderFailed, isTrue);
        expect(cubit.state.entries, hasLength(2));
        cubit.loadOlder();
        expect(sent.last.containsKey('beforeIndex'), isFalse);
        messages.add(
          page(sent.last['requestId'] as String, start: 3, texts: ['e', 'f']),
        );
        await Future<void>.delayed(Duration.zero);
        expect(cubit.state.olderFailed, isFalse);
        expect(cubit.state.startIndex, 3);
      },
    );

    test('rejects a page that skips rows and retries the same range', () async {
      final cubit = createCubit()..load();
      addTearDown(cubit.close);
      messages.add(
        page(sent.single['requestId'] as String, start: 3, texts: ['d']),
      );
      await Future<void>.delayed(Duration.zero);
      cubit.loadOlder();
      messages.add(
        page(sent.last['requestId'] as String, start: 0, texts: ['a']),
      );
      await Future<void>.delayed(Duration.zero);
      expect(cubit.state.olderFailed, isTrue);
      expect(cubit.state.entries, hasLength(1));
      cubit.loadOlder();
      expect(sent.last['beforeIndex'], 4);
      messages.add(
        page(
          sent.last['requestId'] as String,
          start: 1,
          texts: ['b', 'c', 'd'],
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(cubit.state.olderFailed, isFalse);
      expect(cubit.state.entries, hasLength(3));
    });

    test('loads the newest page, then older ones', () async {
      final cubit = createCubit()..load();
      final firstId = sent.single['requestId'] as String;
      expect(isSessionTranscriptRequestId(firstId), isTrue);

      messages.add(page('other', start: 0, texts: ['ignored']));
      messages.add(page(firstId, start: 4, texts: ['c', 'd']));
      await Future<void>.delayed(Duration.zero);
      expect(cubit.state.status, SessionTranscriptStatus.loaded);
      expect(cubit.state.entries, hasLength(2));
      expect(cubit.state.hasOlder, isTrue);

      cubit.loadOlder();
      expect(sent.last['beforeIndex'], 5);
      messages.add(
        page(
          sent.last['requestId'] as String,
          start: 2,
          texts: ['a', 'b', 'c'],
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(cubit.state.entries, hasLength(4));
      expect(cubit.state.startIndex, 2);
      expect(cubit.state.loadingOlder, isFalse);
      await cubit.close();
    });

    test('shows the update hint on older Bridges', () async {
      final cubit = createCubit()..load();
      messages.add(
        const ErrorMessage(
          message: 'get_session_transcript',
          errorCode: 'unsupported_message',
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(cubit.state.status, SessionTranscriptStatus.bridgeUpdateRequired);
      await cubit.close();
    });

    test('fails on a matching error or timeout', () async {
      final cubit = createCubit()..load();
      messages.add(
        ErrorMessage(
          message: 'boom',
          errorCode: 'session_transcript_failed',
          requestId: sent.single['requestId'] as String,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(cubit.state.status, SessionTranscriptStatus.failed);

      cubit.load();
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(cubit.state.status, SessionTranscriptStatus.failed);
      await cubit.close();
    });
  });
}
