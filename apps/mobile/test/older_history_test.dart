import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:ccpocket/features/chat_session/state/chat_session_cubit.dart';
import 'package:ccpocket/features/chat_session/state/chat_session_state.dart';
import 'package:ccpocket/features/chat_session/state/older_history.dart';
import 'package:ccpocket/features/chat_session/state/streaming_state_cubit.dart';
import 'package:ccpocket/features/chat_session/widgets/chat_history_loading.dart';
import 'package:ccpocket/features/chat_session/widgets/chat_message_list.dart';
import 'package:ccpocket/features/chat_session/widgets/older_history_row.dart';
import 'package:ccpocket/features/claude_session/widgets/rewind_message_list_sheet.dart';
import 'package:ccpocket/hooks/use_scroll_tracking.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/models/chat_display_filter.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/providers/bridge_cubits.dart';
import 'package:ccpocket/services/bridge_service.dart';
import 'package:ccpocket/services/session_runtime_store.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:ccpocket/widgets/app_spinner.dart';
import 'package:ccpocket/widgets/indexed_scroll_controller.dart';
import 'package:collection/collection.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// A Bridge with a saved conversation of any length.
class _Bridge extends BridgeService {
  _Bridge(this.transcript);

  List<PastMessage> transcript;
  final requests = <Map<String, dynamic>>[];
  final _messages = StreamController<ServerMessage>.broadcast();
  final _store = SessionRuntimeStore();
  bool answers = true;
  Map<String, dynamic>? edit;

  @override
  bool supportsSessionTranscript = true;
  @override
  bool supportsSessionUsage = true;
  @override
  bool isConnected = true;

  @override
  Stream<ServerMessage> messagesForSession(String sessionId) =>
      _messages.stream;

  void emit(ServerMessage message) {
    _store.applyServerMessage('s1', message);
    _messages.add(message);
  }

  @override
  List<ServerMessage> cachedSessionMessages(String sessionId) =>
      _store.messages(sessionId);
  @override
  bool cachedSessionOlderHistoryAvailable(String sessionId) =>
      _store.snapshot(sessionId).olderHistoryAvailable;
  @override
  PastHistoryMessage? cachedSessionPastHistory(String sessionId) =>
      _store.pastHistory(sessionId);
  @override
  bool isSessionHistoryLoaded(String sessionId) =>
      _store.isHistoryLoaded(sessionId);

  @override
  void send(ClientMessage message) {
    final request = jsonDecode(message.toJson()) as Map<String, dynamic>;
    if (request['type'] == 'edit_message') edit = request;
    if (request['type'] != 'get_session_transcript') return;
    requests.add(request);
    if (answers) answer(request);
  }

  @override
  Future<void> queueInput(ClientMessage message) async {}

  @override
  Future<List<ClientMessage>> pendingInputMessagesForSession(
    String sessionId,
  ) async => const [];

  void answer(Map<String, dynamic> request) {
    final end = math.min(
      request['beforeIndex'] as int? ?? transcript.length,
      transcript.length,
    );
    final start = math.max(0, end - (request['limit'] as int));
    emit(
      SessionTranscriptMessage(
        sessionId: 's1',
        requestId: request['requestId'] as String,
        provider: 'claude',
        startIndex: start,
        endIndex: end,
        total: transcript.length,
        messages: transcript.sublist(start, end),
      ),
    );
  }

  @override
  void dispose() {
    _messages.close();
    super.dispose();
  }
}

/// Every fifth row is from the user.
PastMessage _row(int i, {bool ids = true}) => PastMessage(
  role: i % 5 == 0 ? 'user' : 'assistant',
  uuid: ids ? 'u$i' : null,
  content: [TextContent(text: 'row $i')],
);

List<PastMessage> _rows(int count) => [for (var i = 0; i < count; i++) _row(i)];

ServerMessage _live(int i) => i % 5 == 0
    ? UserInputMessage(text: 'row $i', userMessageUuid: 'u$i')
    : AssistantServerMessage(
        messageUuid: 'u$i',
        message: AssistantMessage(
          id: 'm$i',
          role: 'assistant',
          model: 'test',
          content: [TextContent(text: 'row $i')],
        ),
      );

PastHistoryMessage _past(Iterable<PastMessage> rows, {bool older = false}) =>
    PastHistoryMessage(
      claudeSessionId: 'c1',
      messages: rows.toList(),
      olderHistoryAvailable: older,
    );

HistoryMessage _history(int from, int to, {bool older = false}) =>
    HistoryMessage(
      messages: [for (var i = from; i < to; i++) _live(i)],
      olderHistoryAvailable: older,
    );

int? _number(ChatEntry entry) => switch (entry) {
  UserChatEntry(:final text) => int.tryParse(text.replaceFirst('row ', '')),
  ServerChatEntry(message: AssistantServerMessage(:final message)) =>
    int.tryParse(
      (message.content.first as TextContent).text.replaceFirst('row ', ''),
    ),
  _ => null,
};

List<int?> _range(int from, int to) => [for (var i = from; i < to; i++) i];

void main() {
  late _Bridge bridge;
  late StreamingStateCubit streaming;
  late ChatSessionCubit cubit;

  void enter(Provider provider) {
    streaming = StreamingStateCubit();
    cubit = ChatSessionCubit(
      sessionId: 's1',
      provider: provider,
      bridge: bridge,
      streamingCubit: streaming,
    );
  }

  void open(
    List<PastMessage> transcript, {
    Provider provider = Provider.claude,
  }) {
    bridge = _Bridge(transcript);
    enter(provider);
    addTearDown(() async {
      await cubit.close();
      await streaming.close();
      bridge.dispose();
    });
  }

  /// Leaves the chat and comes back to it.
  Future<void> reenter() async {
    await cubit.close();
    await streaming.close();
    enter(Provider.claude);
  }

  Future<void> receive(List<ServerMessage> messages) async {
    messages.forEach(bridge.emit);
    await pumpEventQueue();
  }

  Future<void> reject(String text) async {
    await cubit.sendMessage(text);
    await receive([
      InputRejectedMessage(
        clientMessageId: cubit.state.entries
            .whereType<UserChatEntry>()
            .last
            .clientMessageId,
        sessionId: 's1',
      ),
    ]);
  }

  Future<void> loadOlder() async {
    cubit.loadOlderHistory();
    await pumpEventQueue();
  }

  Future<void> reload(int pageStart) async {
    cubit.reloadOlderHistory(pageStart);
    await pumpEventQueue();
  }

  bool hasDroppedPages() =>
      cubit.state.olderHistory.pages.any((page) => page.isDropped);

  List<int?> older() => cubit.state.olderHistory.entries
      .whereNot(isDroppedHistory)
      .map(_number)
      .toList();
  List<int?> latest() => cubit.state.entries.map(_number).toList();

  test(
    'editing a paged message sends its UUID and removes later turns',
    () async {
      open(_rows(530));
      await receive([_history(430, 530, older: true)]);
      await loadOlder();
      final target = cubit.state.olderHistory.entries
          .whereType<UserChatEntry>()
          .firstWhere((entry) => entry.messageUuid == 'u250');
      cubit.editMessage(target, 'changed');
      expect(bridge.edit?['targetUuid'], 'u250');
      expect(bridge.edit?['text'], 'changed');
      expect(cubit.state.olderHistory.isEmpty, isTrue);
      expect(cubit.state.olderHistoryAvailable, isTrue);
      expect(cubit.state.entries.take(20).map(_number), _range(230, 250));
      expect(cubit.state.entries, hasLength(21));
      expect(
        (cubit.state.entries.last as UserChatEntry).status,
        MessageStatus.sending,
      );
    },
  );

  group('scrolling up', () {
    test('loads page after page up to the first message', () async {
      open(_rows(530));
      await receive([_history(430, 530, older: true)]);
      expect(cubit.state.olderHistoryAvailable, isTrue);

      await loadOlder();
      expect(older(), _range(230, 430));
      expect(cubit.state.olderHistoryAvailable, isTrue);
      await loadOlder();
      expect(older(), _range(30, 430));
      await loadOlder();
      expect(older(), _range(0, 430));
      expect(latest(), _range(430, 530));
      expect(cubit.state.olderHistoryAvailable, isFalse);

      await loadOlder();
      expect(bridge.requests, hasLength(3));
    });

    test(
      'keeps a limited number of pages and brings the others back',
      () async {
        open(_rows(2000));
        await receive([_history(1900, 2000, older: true)]);
        for (var i = 0; i < 7; i++) {
          await loadOlder();
          expect(older().length, lessThanOrEqualTo(1000));
        }
        expect(older(), _range(500, 1500));
        expect(hasDroppedPages(), isTrue);

        await reload(1500);
        expect(older(), _range(700, 1700));
        await reload(1700);
        expect(older(), _range(900, 1900));
        expect(hasDroppedPages(), isFalse);
        expect(cubit.state.olderHistoryAvailable, isTrue);
        await reload(1700);
        expect(bridge.requests, hasLength(9));
      },
    );

    test('a dropped page keeps the places of its rows', () async {
      open(_rows(1700));
      await receive([_history(1600, 1700, older: true)]);
      await loadOlder();
      int rows() => cubit.state.olderHistory.pages.last
          .rows(ChatDisplayFilter.all)
          .entries
          .length;
      expect(rows(), 200);
      for (var i = 0; i < 5; i++) {
        await loadOlder();
      }
      expect(cubit.state.olderHistory.pages.last.isDropped, isTrue);
      expect(rows(), 200);
    });

    test('goes on where it was after the older messages were let go', () async {
      open(_rows(1000));
      await receive([_history(900, 1000, older: true)]);
      for (var i = 0; i < 5; i++) {
        await loadOlder();
      }
      expect(cubit.state.olderHistoryAvailable, isFalse);
      cubit.releaseOlderHistory();
      expect(cubit.state.olderHistory.isEmpty, isTrue);
      expect(cubit.state.olderHistoryAvailable, isTrue);
      await loadOlder();
      expect(older(), _range(700, 900));
    });

    test('adds live messages at the end as before', () async {
      open(_rows(300));
      await receive([_history(200, 300, older: true)]);
      await loadOlder();
      await receive([_live(301)]);
      expect(latest(), [..._range(200, 300), 301]);
      expect(older(), _range(0, 200));
    });

    test('finds out that nothing is older', () async {
      open(_rows(50));
      await receive([_history(0, 50, older: true)]);
      await loadOlder();
      expect(older(), isEmpty);
      expect(cubit.state.olderHistoryAvailable, isFalse);
    });

    test('lists the loaded user messages, oldest first', () async {
      open(_rows(300));
      await receive([_history(200, 300, older: true)]);
      await loadOlder();
      expect(cubit.messageHistory.map(_number), [
        for (var i = 0; i < 300; i += 5) i,
      ]);
    });

    testWidgets('the message list shows a part that was dropped', (
      tester,
    ) async {
      open(_rows(1500));
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: BlocBuilder<ChatSessionCubit, ChatSessionState>(
              bloc: cubit,
              builder: (_, state) => UserMessageHistorySheet(
                messages: cubit.messageHistory,
                onScrollToMessage: (_) {},
                olderHistory: state.olderHistory.status,
                onReload: cubit.reloadOlderHistory,
              ),
            ),
          ),
        ),
      );
      bridge.emit(_history(1490, 1500, older: true));
      await tester.pumpAndSettle();
      for (var i = 0; i < 6; i++) {
        cubit.loadOlderHistory();
        await tester.pumpAndSettle();
      }
      final gap = find.byKey(const ValueKey('message_history_gap_1290'));
      expect(gap, findsOneWidget);
      expect(find.text('202+ messages'), findsOneWidget);
      await tester.tap(gap);
      await tester.pumpAndSettle();
      expect(gap, findsNothing);
      expect(find.text('row 1485'), findsOneWidget);
    });

    test('asks an older Bridge for nothing', () async {
      open(_rows(300));
      bridge.supportsSessionTranscript = false;
      await receive([_history(200, 300, older: true)]);
      await loadOlder();
      expect(bridge.requests, isEmpty);
      expect(cubit.state.olderHistoryAvailable, isTrue);
    });
  });

  group('failures', () {
    test('a request can be repeated', () async {
      open(_rows(300));
      await receive([_history(200, 300, older: true)]);
      bridge.answers = false;
      await loadOlder();
      expect(cubit.state.olderHistory.status, OlderHistoryStatus.loadingOlder);
      await receive([
        ErrorMessage(
          message: 'busy',
          errorCode: 'session_transcript_failed',
          requestId: bridge.requests.single['requestId'] as String,
        ),
      ]);
      expect(cubit.state.olderHistory.status, OlderHistoryStatus.failedOlder);
      expect(cubit.state.entries, hasLength(100));
      bridge.answers = true;
      await loadOlder();
      expect(older(), _range(0, 200));
    });

    test('rows that have moved are not joined to what is shown', () async {
      open(_rows(1000));
      await receive([_history(900, 1000, older: true)]);
      await loadOlder();
      bridge.transcript = [...bridge.transcript]..removeAt(10);
      await loadOlder();
      expect(older(), _range(700, 900));
      expect(cubit.state.olderHistory.status, OlderHistoryStatus.failedOlder);
      await loadOlder();
      expect(older(), _range(700, 900));
      await loadOlder();
      expect(older(), _range(500, 900));
    });

    test('a dropped page that has moved is not asked for forever', () async {
      open(_rows(1500));
      await receive([_history(1400, 1500, older: true)]);
      for (var i = 0; i < 7; i++) {
        await loadOlder();
      }
      expect(cubit.state.olderHistoryAvailable, isFalse);
      bridge.transcript = [...bridge.transcript]..removeAt(1050);
      await reload(1000);
      expect(cubit.state.olderHistory.status, OlderHistoryStatus.failedReload);
      await reload(1000);
      expect(older(), _range(1200, 1400));
      expect(cubit.state.olderHistoryAvailable, isTrue);
      await loadOlder();
      expect(older(), [..._range(999, 1050), ..._range(1051, 1400)]);
    });

    test('a conversation that does not match gets its own screen', () async {
      open([
        for (var i = 0; i < 1500; i++)
          PastMessage(
            role: 'assistant',
            uuid: 'other$i',
            content: [TextContent(text: 'other $i')],
          ),
      ]);
      await receive([_history(200, 300, older: true)]);
      await loadOlder();
      expect(bridge.requests.map((request) => request['limit']), [300, 1000]);
      expect(cubit.state.olderHistory.status, OlderHistoryStatus.separate);
      await loadOlder();
      expect(bridge.requests, hasLength(2));
    });

    test('an answer after the history was replaced is ignored', () async {
      open(_rows(300));
      await receive([_history(200, 300, older: true)]);
      bridge.answers = false;
      await loadOlder();
      await receive([const ConversationRewoundMessage()]);
      bridge.answer(bridge.requests.single);
      await pumpEventQueue();
      expect(cubit.state.loadedEntries, isEmpty);
      expect(cubit.state.olderHistory.status, OlderHistoryStatus.idle);
    });
  });

  group('restored conversation', () {
    test('opens with the newest messages only', () async {
      open(_rows(1000));
      await receive([_past(_rows(1000)), _history(1000, 1000)]);
      expect(latest(), _range(800, 1000));
      expect(cubit.state.olderHistoryAvailable, isTrue);
      await loadOlder();
      expect(older(), _range(600, 800));
    });

    test('continues before what the Bridge left out', () async {
      open(_rows(1003));
      await receive([
        _past(_rows(1000).skip(800), older: true),
        _history(1000, 1003),
      ]);
      expect(latest(), _range(800, 1003));
      expect(cubit.state.olderHistoryAvailable, isTrue);
      await loadOlder();
      expect(older(), _range(600, 800));
    });

    test('keeps it when the connection comes back', () async {
      open(_rows(1003));
      for (var i = 0; i < 2; i++) {
        cubit.refreshHistory();
        await receive([_past(_rows(1000)), _history(1000, 1003)]);
        expect(latest().last, 1002);
        expect(latest(), _range(latest().first!, 1003));
        expect(cubit.state.olderHistoryAvailable, isTrue);
      }
    });

    test('has no hole when live messages are missing after it', () async {
      open(_rows(700));
      await receive([_past(_rows(300)), _history(600, 700, older: true)]);
      expect(latest(), _range(600, 700));
      expect(cubit.state.olderHistoryAvailable, isTrue);
      await loadOlder();
      expect(older(), _range(400, 600));
    });

    test('stays as an older Bridge sent it', () async {
      open(_rows(1000));
      bridge.supportsSessionTranscript = false;
      await receive([_past(_rows(1000)), _history(1000, 1001)]);
      expect(latest(), _range(0, 1001));
    });
  });

  group('coming back to a chat', () {
    test('shows a restored conversation before the Bridge answers', () async {
      open(_rows(1003));
      final answer = [_past(_rows(1000)), _history(1000, 1003)];
      await receive(answer);
      await reenter();
      expect(latest(), _range(800, 1003));
      expect(cubit.state.olderHistoryAvailable, isTrue);
      await receive(answer);
      expect(latest(), _range(800, 1003));
      await loadOlder();
      expect(older(), _range(600, 800));
    });

    test('shows it also without messages since the restart', () async {
      open(_rows(100));
      final answer = [_past(_rows(100)), _history(100, 100)];
      await receive(answer);
      await reenter();
      expect(latest(), _range(0, 100));
      expect(cubit.state.olderHistoryAvailable, isFalse);
      await receive(answer);
      expect(latest(), _range(0, 100));
      expect(cubit.state.olderHistoryAvailable, isFalse);
    });

    test('takes over what happened in the meantime', () async {
      open(_rows(1010));
      await receive([_past(_rows(1000)), _history(1000, 1003)]);
      await reenter();
      await receive([_past(_rows(1000)), _history(1000, 1010)]);
      expect(latest(), _range(800, 1010));
    });

    test(
      'validates cached history even after paging before the reply',
      () async {
        open(_rows(1001));
        await receive([_past(_rows(1000)), _history(1000, 1001)]);
        await reenter();
        await loadOlder();
        expect(older(), _range(600, 800));
        await receive([_past(_rows(900)), _history(900, 901)]);
        expect(latest(), [..._range(700, 901), 1000]);
        expect(older(), isEmpty);
      },
    );

    test('removes what another device has rewound', () async {
      open(_rows(1000));
      await receive([_past(_rows(1000)), _history(1000, 1001)]);
      await reenter();
      await receive([_past(_rows(900)), _history(900, 901)]);
      // The merge of live messages keeps the last one, as on a reconnect.
      expect(latest(), [..._range(700, 901), 1000]);

      await reenter();
      expect(latest(), _range(700, 901));
      await receive([_history(900, 901)]);
      expect(latest(), [900]);
      expect(cubit.state.olderHistoryAvailable, isFalse);
      await reenter();
      expect(latest(), [900]);
    });

    test('has no hole when messages were dropped in the meantime', () async {
      open(_rows(700));
      await receive([_past(_rows(300)), _history(300, 303)]);
      await reenter();
      await receive([_past(_rows(300)), _history(600, 700, older: true)]);
      expect(latest(), _range(600, 700));
      await loadOlder();
      expect(older(), _range(400, 600));
    });

    test('has no hole when the live messages were trimmed', () async {
      open(_rows(600));
      await receive([_past(_rows(300)), _history(300, 600)]);
      await reenter();
      expect(latest(), _range(400, 600));
      expect(cubit.state.olderHistoryAvailable, isTrue);
      await receive([_past(_rows(300)), _history(300, 600)]);
      final start = latest().first!;
      expect(latest(), _range(start, 600));
      await loadOlder();
      expect(older(), _range(start - 200, start));
    });

    test('gets the whole conversation from an older Bridge', () async {
      open(_rows(1001));
      bridge.supportsSessionTranscript = false;
      final answer = [_past(_rows(1000)), _history(1000, 1001)];
      await receive(answer);
      await reenter();
      expect(latest(), _range(800, 1001));
      await receive(answer);
      expect(latest(), _range(0, 1001));
    });
  });

  group('reconnect', () {
    test('keeps the loaded messages before the live window', () async {
      open(_rows(300));
      await receive([_history(200, 300, older: true)]);
      await loadOlder();
      bridge.transcript = _rows(360);
      await receive([_history(260, 360, older: true)]);
      expect(latest(), _range(200, 360));
      expect(older(), _range(0, 200));
      expect(cubit.state.olderHistoryAvailable, isFalse);
    });

    test('starts anew when messages are missing in between', () async {
      open(_rows(600));
      await receive([_history(200, 300, older: true)]);
      await loadOlder();
      await receive([_history(500, 600, older: true)]);
      expect(latest(), _range(500, 600));
      expect(older(), isEmpty);
      expect(cubit.state.olderHistoryAvailable, isTrue);
      await loadOlder();
      expect(older(), _range(300, 500));
    });

    test('stays as it is when the window starts a bit earlier', () async {
      open(_rows(300));
      await receive([_history(210, 300, older: true)]);
      await loadOlder();
      await receive([_history(200, 300, older: true)]);
      expect(latest(), _range(210, 300));
      expect(older(), _range(10, 210));
      expect(cubit.state.olderHistoryAvailable, isTrue);
      await loadOlder();
      expect(older(), _range(0, 210));
      await receive([_history(200, 300, older: true)]);
      expect(older(), _range(0, 210));
      expect(cubit.state.olderHistoryAvailable, isFalse);
    });

    test('takes an earlier start that cannot be loaded otherwise', () async {
      open(_rows(300));
      await receive([for (var i = 250; i < 300; i++) _live(i)]);
      await receive([_history(200, 300, older: true)]);
      expect(latest(), _range(200, 300));
      await loadOlder();
      expect(older(), _range(0, 200));
    });
  });

  group('memory', () {
    test('a long conversation drops its start at a question', () async {
      open(_rows(1000));
      for (var i = 0; i < 1000; i++) {
        bridge.emit(_live(i));
        if (i % 50 == 0) {
          await pumpEventQueue();
          expect(cubit.state.entries.length, lessThanOrEqualTo(450));
        }
      }
      await pumpEventQueue();
      expect(latest(), _range(latest().first!, 1000));
      expect(latest().first! % 5, 0);
      await loadOlder();
      expect(
        cubit.state.loadedEntries.map(_number),
        _range(latest().first! - 200, 1000),
      );
    });

    test('nothing is dropped while the user reads older messages', () async {
      open(_rows(1000));
      cubit.isReadingHistory = true;
      await receive([for (var i = 0; i < 600; i++) _live(i)]);
      expect(cubit.state.entries, hasLength(600));
      cubit.isReadingHistory = false;
      cubit.releaseOlderHistory();
      expect(latest(), _range(400, 600));
    });

    test('a chat longer than one answer finds its start', () async {
      open(_rows(3000));
      cubit.isReadingHistory = true;
      await receive([
        _history(500, 600, older: true),
        for (var i = 600; i < 3000; i++) _live(i),
      ]);
      await loadOlder();
      expect(cubit.state.loadedEntries.map(_number), _range(300, 3000));
      await loadOlder();
      expect(cubit.state.loadedEntries.map(_number), _range(100, 3000));
    });

    test('rows the chat never got do not look like its start', () async {
      // In the performance mode, the Bridge leaves out most tool calls.
      bool isHidden(int i) => i % 5 == 1 || i == 2000;
      open(_rows(3000));
      cubit.isReadingHistory = true;
      await receive([
        _history(500, 501, older: true),
        for (var i = 501; i < 3000; i++)
          if (!isHidden(i)) _live(i),
      ]);
      await loadOlder();
      expect(older(), _range(300, 500));
      await loadOlder();
      expect(older(), _range(100, 500));
    });

    test('a question without an id does not stop the search', () async {
      open(_rows(1500));
      cubit.isReadingHistory = true;
      await receive([
        _history(0, 0, older: true),
        for (final i in [496, 497, 498])
          AssistantServerMessage(
            message: AssistantMessage(
              id: '',
              role: 'assistant',
              model: 'test',
              content: [TextContent(text: 'not saved $i')],
            ),
          ),
        const UserInputMessage(text: 'row 500'),
        for (var i = 501; i < 1500; i++) _live(i),
      ]);
      await loadOlder();
      expect(older(), _range(300, 500));
    });

    test('a compaction at the start of the chat is not loaded again', () async {
      const marker = ContextCompactionMessage(id: 'c1', provider: 'claude');
      open([
        for (final (i, row) in _rows(1500).indexed)
          i == 400
              ? const PastMessage(
                  role: 'compaction',
                  content: [],
                  compaction: marker,
                )
              : row,
      ]);
      cubit.isReadingHistory = true;
      await receive([
        const HistoryMessage(messages: [marker], olderHistoryAvailable: true),
        for (var i = 1300; i < 1500; i++) _live(i),
      ]);
      await loadOlder();
      expect(older(), _range(301, 400));
      await loadOlder();
      expect(older(), _range(101, 400));
    });

    test('a message that was not sent stays', () async {
      open(_rows(1000));
      cubit.isReadingHistory = true;
      await receive([for (var i = 0; i < 100; i++) _live(i)]);
      await cubit.sendMessage('unsent');
      await pumpEventQueue();
      final id = cubit.state.entries
          .whereType<UserChatEntry>()
          .last
          .clientMessageId;
      await receive([
        InputRejectedMessage(clientMessageId: id, sessionId: 's1'),
        for (var i = 100; i < 700; i++) _live(i),
      ]);
      cubit.isReadingHistory = false;
      cubit.releaseOlderHistory();
      expect(
        cubit.state.entries.whereType<UserChatEntry>().where(
          (entry) => entry.text == 'unsent',
        ),
        hasLength(1),
      );
      // The messages around it are let go nevertheless.
      expect(latest(), [null, ..._range(500, 700)]);
      await receive([for (var i = 700; i < 1000; i++) _live(i)]);
      expect(cubit.state.entries.length, lessThanOrEqualTo(401));
      expect(latest().first, isNull);
      await loadOlder();
      expect(older(), _range(latest()[1]! - 200, latest()[1]!));
    });

    test('an unsent message does not hide where the chat starts', () async {
      open(_rows(600));
      await receive([
        const StatusMessage(status: ProcessStatus.idle),
        _history(0, 10, older: true),
      ]);
      await reject('unsent');
      await receive([for (var i = 10; i < 600; i++) _live(i)]);
      final start = latest()[1]!;
      expect(latest(), [null, ..._range(start, 600)]);
      await loadOlder();
      await receive([_history(start - 20, 600, older: true)]);
      expect(latest(), [null, ..._range(start, 600)]);
      expect(older(), _range(start - 200, start));

      await reject('unsent too');

      // Messages are missing in between: only the unsent ones stay.
      bridge.transcript = _rows(700);
      await receive([_history(650, 700, older: true)]);
      expect(latest().whereNot((number) => number == null), _range(650, 700));
      expect(
        cubit.state.entries
            .whereType<UserChatEntry>()
            .where((e) => e.status == MessageStatus.failed)
            .map((e) => e.text),
        ['unsent', 'unsent too'],
      );
    });

    for (final (pages, uuid) in [(1, 'codex:user-turn:301'), (6, null)]) {
      test('numbers the next Codex turn with $pages pages loaded', () async {
        open([
          for (final (i, row) in _rows(1500).indexed)
            row.role == 'user'
                ? PastMessage(
                    role: 'user',
                    uuid: 'codex:user-turn:${i ~/ 5 + 1}',
                    content: row.content,
                  )
                : row,
        ], provider: Provider.codex);
        // The latest turn started before these.
        await receive([
          const StatusMessage(status: ProcessStatus.idle),
          _history(1496, 1500, older: true),
        ]);
        for (var i = 0; i < pages; i++) {
          await loadOlder();
        }
        expect(hasDroppedPages(), pages > 5);
        await cubit.sendMessage('next');
        expect(
          cubit.state.entries.whereType<UserChatEntry>().single.messageUuid,
          uuid,
        );
      });
    }

    test('the totals of an older Bridge need every message', () async {
      open(_rows(1000));
      bridge.supportsSessionUsage = false;
      await receive([_past(_rows(1000))]);
      expect(cubit.state.entries, hasLength(1000));
    });
  });

  group('findLoadedHistory', () {
    List<ChatEntry> texts(List<String> texts) => [
      for (final text in texts)
        ServerChatEntry(
          AssistantServerMessage(
            message: AssistantMessage(
              id: '',
              role: 'assistant',
              model: '',
              content: [TextContent(text: text)],
            ),
          ),
        ),
    ];
    PastMessage said(String text) => PastMessage(
      role: 'assistant',
      content: [TextContent(text: text)],
    );

    test('finds a tool call and its result by their ids', () {
      final rows = [
        said('a'),
        const PastMessage(
          role: 'assistant',
          content: [ToolUseContent(id: 't1', name: 'Bash', input: {})],
        ),
        const PastMessage(role: 'tool_result', toolUseId: 't1', content: []),
      ];
      const result = ToolResultMessage(toolUseId: 't1', content: 'ok');
      expect(findLoadedHistory(rows, [ServerChatEntry(result)])?.index, 2);
    });

    test('includes the question before a known answer', () {
      final rows = [_row(0), _row(4), _row(5), _row(6)];
      final entries = [
        UserChatEntry('row 5', status: MessageStatus.sent),
        ServerChatEntry(_live(6)),
      ];
      expect(findLoadedHistory(rows, entries)?.index, 2);
    });

    test('includes it also when the chat did not get a tool call', () {
      const call = PastMessage(
        role: 'assistant',
        uuid: 'call',
        content: [ToolUseContent(id: 't1', name: 'Bash', input: {})],
      );
      final found = findLoadedHistory(
        [_row(4), _row(5), call, _row(6)],
        [
          UserChatEntry('row 5', status: MessageStatus.sent),
          ServerChatEntry(_live(6)),
        ],
      );
      expect(found, (index: 1, matched: 3, isLaterMessage: false));
    });

    test('knows that a result at the start of the chat is missing', () {
      const result = ToolResultMessage(toolUseId: 't1', content: 'ok');
      final found = findLoadedHistory(
        [_row(6), _row(7)],
        [ServerChatEntry(result), ServerChatEntry(_live(6))],
      );
      expect(found, (index: 0, matched: 0, isLaterMessage: true));
    });

    test('does not take an equal text with another id for the same', () {
      final rows = [for (var i = 0; i < 5; i++) _row(i)];
      List<ChatEntry> chat(String? id) => [
        for (var i = 1; i < 4; i++)
          ServerChatEntry(
            AssistantServerMessage(
              messageUuid: id == null ? null : '$id$i',
              message: (_live(i) as AssistantServerMessage).message,
            ),
          ),
      ];
      expect(findLoadedHistory(rows, chat('other')), isNull);
      expect(findLoadedHistory(rows, chat(null))?.index, 1);
    });

    test('compares texts when there are no ids', () {
      final rows = ['ok', 'a', 'ok', 'b', 'c', 'd'].map(said).toList();
      expect(findLoadedHistory(rows, texts(['ok', 'b', 'c']))?.index, 2);
      expect(findLoadedHistory(rows, texts(['c', 'd']))?.index, 4);
    });

    test('does not take one equal text for the same place', () {
      final rows = ['ok', 'a', 'b'].map(said).toList();
      expect(findLoadedHistory(rows, texts(['ok']))?.index, isNull);
      final twice = ['a', 'b', 'c', 'a', 'b', 'c'].map(said).toList();
      expect(findLoadedHistory(twice, texts(['a', 'b', 'c']))?.index, isNull);
    });
  });

  group('chat list', () {
    late IndexedScrollController controller;
    late ValueNotifier<UserChatEntry?> jump;
    late ValueNotifier<bool> reading;

    Future<void> show(
      WidgetTester tester, {
      ChatDisplayFilter filter = ChatDisplayFilter.all,
    }) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      controller = IndexedScrollController();
      reading = ValueNotifier(false);
      addTearDown(controller.dispose);
      addTearDown(reading.dispose);
      jump = ValueNotifier(null);
      addTearDown(jump.dispose);
      controller.addListener(
        () => reading.value = isReadingHistoryAt(controller.offset),
      );
      await tester.pumpWidget(
        RepositoryProvider<BridgeService>.value(
          value: bridge,
          child: MultiBlocProvider(
            providers: [
              BlocProvider<ChatSessionCubit>.value(value: cubit),
              BlocProvider<StreamingStateCubit>.value(value: streaming),
              BlocProvider<FileListCubit>(
                create: (_) => FileListCubit(const [], const Stream.empty()),
              ),
            ],
            child: MaterialApp(
              theme: AppTheme.darkTheme,
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              locale: const Locale('en'),
              home: Scaffold(
                body: ChatMessageList(
                  sessionId: 's1',
                  scrollController: controller,
                  httpBaseUrl: null,
                  onRetryMessage: null,
                  collapseToolResults: null,
                  isReadingHistoryListenable: reading,
                  scrollToUserEntry: jump,
                  displayFilter: filter,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    /// Numbers of the rows on screen, from top to bottom.
    List<int> visible(WidgetTester tester) {
      final found = <(double, int)>[];
      for (final element
          in find
              .textContaining(RegExp(r'^row \d+$'), findRichText: true)
              .hitTestable()
              .evaluate()) {
        final box = element.renderObject! as RenderBox;
        final text = switch (element.widget) {
          RichText(:final text) => text.toPlainText(),
          Text(:final data?) => data,
          _ => null,
        };
        if (text == null) continue;
        found.add((
          box.localToGlobal(Offset.zero).dy,
          int.parse(text.substring(4)),
        ));
      }
      found.sort((a, b) => a.$1.compareTo(b.$1));
      return {for (final (_, number) in found) number}.toList();
    }

    void scrollBy(double delta) => controller.jumpTo(
      (controller.offset + delta).clamp(0, controller.position.maxScrollExtent),
    );

    void expectNoHole(WidgetTester tester) {
      final rows = visible(tester);
      expect(rows, isNotEmpty);
      if (find.byType(OlderHistoryRow).hitTestable().evaluate().isNotEmpty) {
        return;
      }
      expect(rows, _range(rows.first, rows.last + 1));
    }

    Future<void> frames(WidgetTester tester, [int count = 8]) async {
      for (var i = 0; i < count; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    Future<void> receiveInList(
      WidgetTester tester,
      List<ServerMessage> messages,
    ) async {
      messages.forEach(bridge.emit);
      await frames(tester);
    }

    testWidgets('a long first load shows that it is loading', (tester) async {
      final loader = find.descendant(
        of: find.byType(ChatHistoryLoading),
        matching: find.byType(AppSpinner),
      );
      open(_rows(50));
      await show(tester);
      await receiveInList(tester, [const SystemMessage(subtype: 'init')]);
      expect(loader, findsOneWidget);
      expect(find.text('Loading...'), findsOneWidget);
      await receiveInList(tester, [_past(_rows(50)), _history(50, 50)]);
      expect(loader, findsNothing);
      expectNoHole(tester);

      await tester.runAsync(reenter);
      await show(tester);
      expectNoHole(tester);
      await frames(tester);
      expect(loader, findsNothing);
    });

    testWidgets('a short load and an empty chat show no loader', (
      tester,
    ) async {
      open(const []);
      await show(tester);
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byType(AppSpinner), findsNothing);
      bridge.emit(_history(0, 0));
      await frames(tester);
      expect(find.byType(AppSpinner), findsNothing);
    });

    testWidgets('scrolls to the start of the conversation and back', (
      tester,
    ) async {
      open(_rows(2600));
      await show(tester);
      await receiveInList(tester, [
        _history(2500, 2600, older: true),
        const StatusMessage(status: ProcessStatus.idle),
      ]);
      expect(visible(tester).last, 2599);
      expect(bridge.requests, isEmpty);

      for (var i = 0; i < 2000 && !visible(tester).contains(0); i++) {
        scrollBy(500);
        await tester.pump();
        await tester.pump();
        expectNoHole(tester);
        expect(older().length, lessThanOrEqualTo(1000));
      }
      expect(visible(tester), contains(0));
      expect(hasDroppedPages(), isTrue);

      for (var i = 0; i < 2000 && controller.offset > 0; i++) {
        scrollBy(-500);
        await tester.pump();
        await tester.pump();
        expectNoHole(tester);
        expect(older().length, lessThanOrEqualTo(1000));
      }
      await frames(tester);
      expect(visible(tester).last, 2599);
      expect(cubit.state.olderHistory.isEmpty, isTrue);
      expect(cubit.state.olderHistoryAvailable, isTrue);
    });

    testWidgets('a jump reaches its message when a page arrives', (
      tester,
    ) async {
      open(_rows(600));
      await show(tester);
      await receiveInList(tester, [_history(400, 600, older: true)]);
      bridge.answers = false;
      cubit.loadOlderHistory();
      jump.value = cubit.state.entries.firstWhere(
        (entry) => _number(entry) == 405,
      ) as UserChatEntry;
      await tester.pump();
      expect(controller.isAutoScrolling, isTrue);
      bridge.answer(bridge.requests.single);
      await frames(tester, 60);
      await tester.pumpAndSettle();
      expect(cubit.state.olderHistory.pages, isNotEmpty);
      final target = find.text('row 405', findRichText: true);
      expect(tester.getCenter(target).dy, closeTo(400, 60));
    });

    testWidgets('the text being read stays in place', (tester) async {
      open(_rows(2600));
      await show(tester);
      await receiveInList(tester, [_history(2500, 2600, older: true)]);

      Future<void> expectStill(int row, Future<void> Function() change) async {
        final target = find.text('row $row', findRichText: true).first;
        final before = tester.getTopLeft(target).dy;
        await change();
        for (var i = 0; i < 4; i++) {
          await tester.pump();
          expect(tester.getTopLeft(target).dy, closeTo(before, 1));
        }
      }

      bridge.answers = false;
      for (var page = 0; page < 8; page++) {
        final requests = bridge.requests.length;
        for (var i = 0; i < 400 && bridge.requests.length == requests; i++) {
          scrollBy(300);
          await tester.pump();
          await tester.pump();
        }
        final rows = visible(tester);
        await expectStill(rows[rows.length ~/ 2], () async {
          bridge.answer(bridge.requests.last);
        });
      }
      expect(hasDroppedPages(), isTrue);

      // A page at the other end appears below the reader.
      final requests = bridge.requests.length;
      for (var i = 0; i < 2000 && bridge.requests.length == requests; i++) {
        scrollBy(-300);
        await tester.pump();
        await tester.pump();
      }
      final rows = visible(tester);
      await expectStill(rows.first, () async {
        bridge.answer(bridge.requests.last);
      });
    });

    testWidgets('a compaction leaves the messages before it in the chat', (
      tester,
    ) async {
      open(_rows(10));
      await show(tester);
      await receiveInList(tester, [
        _history(0, 4),
        const StatusMessage(status: ProcessStatus.compacting),
        const ContextCompactionMessage(id: 'b1', provider: 'claude'),
        const StatusMessage(status: ProcessStatus.idle),
        _live(4),
      ]);
      expect(visible(tester), [0, 1, 2, 3, 4]);
      final card = tester.getCenter(find.text('Context compacted')).dy;
      double y(int row) =>
          tester.getCenter(find.text('row $row', findRichText: true).first).dy;
      expect(y(3), lessThan(card));
      expect(y(4), greaterThan(card));
    });

    testWidgets('a filter that hides everything ends at the first message', (
      tester,
    ) async {
      open([
        _row(0),
        for (var i = 1; i < 1700; i++)
          PastMessage(
            role: 'tool_result',
            toolUseId: 't$i',
            toolName: 'Bash',
            toolResultContent: 'ok',
            content: const [],
          ),
        _row(1700),
      ]);
      await show(tester, filter: ChatDisplayFilter.recommended);
      await receiveInList(tester, [_history(1700, 1701, older: true)]);
      await frames(tester, 40);
      expect(visible(tester), containsAll([0, 1700]));
      final requests = bridge.requests.length;
      expect(requests, lessThan(15));
      await frames(tester, 40);
      expect(bridge.requests, hasLength(requests));
    });

    testWidgets('dropped pages on screen do not wait for a scroll', (
      tester,
    ) async {
      // One message of each page is visible, so many pages fit on the screen.
      open([
        for (var i = 0; i < 2001; i++)
          i % 200 == 100 || i == 2000
              ? _row(i)
              : PastMessage(
                  role: 'tool_result',
                  toolUseId: 't$i',
                  toolName: 'Bash',
                  toolResultContent: 'ok',
                  content: const [],
                ),
      ]);
      await show(tester, filter: ChatDisplayFilter.recommended);
      await receiveInList(tester, [_history(2000, 2001, older: true)]);
      await frames(tester, 60);
      expect(hasDroppedPages(), isTrue);
      expect(find.byType(AppSpinner), findsNothing);
      expect(find.byKey(const ValueKey('load_older_history')), findsWidgets);
      final requests = bridge.requests.length;
      await frames(tester, 20);
      expect(bridge.requests, hasLength(requests));
    });

    testWidgets('a dropped page offers to load after another one failed', (
      tester,
    ) async {
      open(_rows(1700));
      await show(tester);
      await receiveInList(tester, [_history(1600, 1700, older: true)]);
      for (var i = 0; i < 400 && !hasDroppedPages(); i++) {
        scrollBy(500);
        await tester.pump();
        await tester.pump();
      }
      bridge.answers = false;
      cubit.loadOlderHistory();
      await receiveInList(tester, [
        ErrorMessage(
          message: 'busy',
          errorCode: 'session_transcript_failed',
          requestId: bridge.requests.last['requestId'] as String,
        ),
      ]);
      expect(cubit.state.olderHistory.status, OlderHistoryStatus.failedOlder);
      bridge.answers = true;
      final retry = find.byKey(const ValueKey('load_older_history'));
      for (var i = 0; i < 400 && retry.hitTestable().evaluate().isEmpty; i++) {
        scrollBy(-500);
        await tester.pump();
        await tester.pump();
      }
      expect(find.byType(AppSpinner), findsNothing);
      await tester.tap(retry.hitTestable().first);
      await frames(tester);
      expect(cubit.state.olderHistory.status, OlderHistoryStatus.idle);
      expect(retry, findsNothing);
    });

    testWidgets('a failed page can be loaded again', (tester) async {
      open(_rows(300));
      bridge.answers = false;
      await show(tester);
      await receiveInList(tester, [_history(298, 300, older: true)]);
      await receiveInList(tester, [
        ErrorMessage(
          message: 'busy',
          requestId: bridge.requests.single['requestId'] as String,
        ),
      ]);
      expect(find.text("Couldn't load messages"), findsOneWidget);
      expect(bridge.requests, hasLength(1));
      bridge.answers = true;
      await tester.tap(find.text("Couldn't load messages"));
      await frames(tester);
      expect(visible(tester).last, 299);
      expect(visible(tester).length, greaterThan(2));
      expectNoHole(tester);
    });
  });
}
