import 'dart:async';

import 'package:ccpocket/features/chat_session/state/chat_session_cubit.dart';
import 'package:ccpocket/features/chat_session/state/streaming_state_cubit.dart';
import 'package:ccpocket/features/chat_session/widgets/chat_message_list.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/providers/bridge_cubits.dart';
import 'package:ccpocket/services/bridge_service.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:ccpocket/widgets/indexed_scroll_controller.dart';
import 'package:ccpocket/widgets/message_bubble.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _TestBridge extends BridgeService {
  final _messages = StreamController<(ServerMessage, String?)>.broadcast();

  void emit(ServerMessage message) =>
      _messages.add((message, 'streaming-timestamp'));

  @override
  Stream<ServerMessage> messagesForSession(String sessionId) => _messages.stream
      .where((event) => event.$2 == sessionId)
      .map((event) => event.$1);

  @override
  void requestSessionHistory(String sessionId) {}

  @override
  void send(ClientMessage message) {}

  @override
  void dispose() {
    _messages.close();
    super.dispose();
  }
}

void main() {
  testWidgets(
    'streaming row displays last delta timestamp and preserves it across rebuilds and activity updates',
    (tester) async {
      var now = DateTime(2026, 12, 8, 21, 35);
      final bridge = _TestBridge();
      final streamingCubit = StreamingStateCubit(now: () => now);
      final chatCubit = ChatSessionCubit(
        sessionId: 'streaming-timestamp',
        bridge: bridge,
        streamingCubit: streamingCubit,
      );
      final controller = IndexedScrollController();
      addTearDown(controller.dispose);
      addTearDown(chatCubit.close);
      addTearDown(streamingCubit.close);
      addTearDown(bridge.dispose);

      Widget buildApp({double bottomPadding = 0}) {
        return MultiRepositoryProvider(
          providers: [RepositoryProvider<BridgeService>.value(value: bridge)],
          child: MultiBlocProvider(
            providers: [
              BlocProvider<ChatSessionCubit>.value(value: chatCubit),
              BlocProvider<StreamingStateCubit>.value(value: streamingCubit),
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
                  sessionId: 'streaming-timestamp',
                  scrollController: controller,
                  httpBaseUrl: null,
                  onRetryMessage: null,
                  collapseToolResults: null,
                  bottomPadding: bottomPadding,
                ),
              ),
            ),
          ),
        );
      }

      await tester.pumpWidget(buildApp());
      bridge.emit(const StatusMessage(status: ProcessStatus.running));
      bridge.emit(const StreamDeltaMessage(text: 'Batch 2 complete.'));
      await tester.pump(const Duration(milliseconds: 100));

      final streamingEntryFinder = find.byWidgetPredicate(
        (widget) =>
            widget is ChatEntryWidget && widget.entry is StreamingChatEntry,
      );
      expect(streamingEntryFinder, findsOneWidget);
      expect(
        tester.widget<ChatEntryWidget>(streamingEntryFinder).entry.timestamp,
        DateTime(2026, 12, 8, 21, 35),
      );
      expect(find.text('21:35'), findsOneWidget);

      // Advance clock, trigger activity update and widget rebuild without new
      // deltas: timestamp must stay at 21:35, not jump to rebuild/open time.
      now = DateTime(2026, 12, 8, 22, 20);
      bridge.emit(
        const AgentActivityMessage(
          activity: AgentActivityInfo(summary: 'Running background command'),
        ),
      );
      await tester.pumpWidget(buildApp(bottomPadding: 16));
      await tester.pump(const Duration(milliseconds: 100));

      expect(
        tester.widget<ChatEntryWidget>(streamingEntryFinder).entry.timestamp,
        DateTime(2026, 12, 8, 21, 35),
      );
      expect(find.text('21:35'), findsOneWidget);
      expect(find.text('22:20'), findsNothing);

      // A new delta updates the timestamp to the latest delta time.
      now = DateTime(2026, 12, 8, 22, 25);
      bridge.emit(const StreamDeltaMessage(text: ' Batch 3 started.'));
      await tester.pump(const Duration(milliseconds: 100));

      expect(
        tester.widget<ChatEntryWidget>(streamingEntryFinder).entry.timestamp,
        DateTime(2026, 12, 8, 22, 25),
      );
      expect(find.text('22:25'), findsOneWidget);
    },
  );
}
