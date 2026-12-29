import 'dart:async';

import 'package:ccpocket/features/chat_session/widgets/message_navigation.dart';
import 'package:ccpocket/features/chat_session/widgets/context_compaction_card.dart';
import 'package:ccpocket/features/generated_image_preview/widgets/generated_image_chat_group.dart';
import 'package:ccpocket/features/media_feedback/media_feedback_scope.dart';
import 'package:ccpocket/features/media_feedback/state/media_feedback_cubit.dart';
import 'package:ccpocket/features/message_images/message_images_screen.dart';
import 'package:ccpocket/features/session_transcript/session_transcript_screen.dart';
import 'package:ccpocket/features/session_transcript/state/session_transcript_cubit.dart';
import 'package:ccpocket/features/session_transcript/state/session_transcript_state.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/providers/bridge_cubits.dart';
import 'package:ccpocket/services/bridge_service.dart';
import 'package:ccpocket/services/mock_bridge_service.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:ccpocket/widgets/bubbles/plan_card.dart';
import 'package:ccpocket/widgets/bubbles/result_chip.dart';
import 'package:ccpocket/widgets/bubbles/tool_result_bubble.dart';
import 'package:ccpocket/widgets/frosted_action_button.dart';
import 'package:ccpocket/widgets/indexed_scroll_controller.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _TestTranscriptCubit extends SessionTranscriptCubit {
  void prepend() => emit(
    state.copyWith(
      startIndex: 0,
      entries: [
        for (var i = 0; i < 20; i++) UserChatEntry("older $i"),
        ...state.entries,
      ],
    ),
  );
  _TestTranscriptCubit(SessionTranscriptState initial)
    : super(
        messages: const Stream.empty(),
        send: (_) {},
        sessionId: 'session-1',
        untilLatestCompaction: true,
      ) {
    emit(initial);
  }
}

Widget _wrapApp(
  Widget home, {
  List<String> files = const [],
  BridgeService? bridge,
  MediaFeedbackBinding? mediaFeedbackBinding,
}) {
  Widget child = MaterialApp(
    localizationsDelegates: appLocalizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    locale: const Locale('en'),
    theme: AppTheme.darkTheme,
    home: home,
  );
  if (mediaFeedbackBinding != null) {
    child = MediaFeedbackScope(binding: mediaFeedbackBinding, child: child);
  }
  return MultiBlocProvider(
    providers: [
      BlocProvider<FileListCubit>(
        create: (_) => FileListCubit(files, const Stream.empty()),
      ),
      if (bridge != null)
        RepositoryProvider<BridgeService>.value(value: bridge),
    ],
    child: child,
  );
}

void main() {
  test('aligned stop is skipped both ways and last stop leads to bottom', () {
    expect(
      messageTargets(
        [0, 4, 9],
        4,
        lastAligned: 4,
        atTop: false,
        atBottom: false,
      ),
      (up: 0, down: 9),
    );
    expect(messageTargets([0, 4, 9], 10, atTop: false, atBottom: false), (
      up: 9,
      down: -1,
    ));
  });
  test(
    'both directions skip all aligned stops and down never targets zero at top',
    () {
      expect(
        messageTargets(
          [0, 3, 4, 6],
          3,
          lastAligned: 4,
          atTop: false,
          atBottom: false,
        ),
        (up: 0, down: 6),
      );
      expect(messageTargets([0, 3], 0, atTop: true, atBottom: false), (
        up: null,
        down: 3,
      ));
    },
  );
  testWidgets(
    'down skips a collapsed leading row and the aligned first message',
    (tester) async {
      final controller = IndexedScrollController();
      final nav = MessageNavigation(controller);
      addTearDown(controller.dispose);
      addTearDown(nav.dispose);
      final entries = [
        null,
        for (var i = 1; i <= 12; i++) UserChatEntry('message $i'),
      ];
      var backgroundTaps = 0;
      nav.configure(entries, 36);
      await tester.pumpWidget(
        _wrapApp(
          Scaffold(
            body: Stack(
              children: [
                ListView(
                  reverse: true,
                  controller: controller,
                  padding: const EdgeInsets.only(top: 36),
                  children: [
                    for (var i = 12; i >= 0; i--)
                      IndexedScrollTag(
                        controller: controller,
                        index: i,
                        child: SizedBox(height: i == 0 ? 0 : 80),
                      ),
                  ],
                ),
                Positioned.fill(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => backgroundTaps++,
                  ),
                ),
                Align(
                  alignment: Alignment.bottomRight,
                  child: MessageNavigationButtons(navigation: nav),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> checkDisabled(String key) async {
        final button = find.byKey(ValueKey(key));
        final offset = controller.offset;
        final point = tester.getCenter(button);
        for (var i = 0; i < 3; i++) {
          await tester.tapAt(point);
        }
        await tester.longPressAt(point);
        await tester.tapAt(tester.getTopLeft(button) + const Offset(1, 1));
        await tester.pumpAndSettle();
        expect(controller.offset, offset);
        expect(backgroundTaps, 0);
      }

      await checkDisabled('scroll_to_bottom_button');
      controller.jumpTo(controller.position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(nav.value, (up: null, down: 2));
      await checkDisabled('scroll_to_top_button');
      await tester.tapAt(const Offset(100, 100));
      expect(backgroundTaps, 1);
      await tester.tap(find.byKey(const ValueKey('scroll_to_bottom_button')));
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(find.byWidget(controller.tagMap[2]!.widget)).dy,
        closeTo(36, 0.1),
      );
      expect(nav.value.up, 1);
    },
  );

  testWidgets(
    'completed transcript leaves only the copy and result rows beside buttons',
    (tester) async {
      final entries = [
        for (var i = 0; i < 40; i++) UserChatEntry('line $i'),
        ServerChatEntry(
          AssistantServerMessage(
            message: AssistantMessage(
              id: 'answer',
              role: 'assistant',
              content: [TextContent(text: 'Answer')],
              model: 'claude',
            ),
          ),
        ),
        ServerChatEntry(
          const ResultMessage(subtype: 'success', result: 'Answer'),
        ),
      ];
      final cubit = _TestTranscriptCubit(
        SessionTranscriptState(
          status: SessionTranscriptStatus.loaded,
          entries: entries,
        ),
      );
      addTearDown(cubit.close);
      await tester.pumpWidget(
        _wrapApp(
          BlocProvider<SessionTranscriptCubit>.value(
            value: cubit,
            child: const SessionTranscriptScreen(
              httpBaseUrl: null,
              isCodex: true,
              liteMode: false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<ListView>(
              find.byKey(const ValueKey('session_transcript_list')),
            )
            .padding!
            .resolve(TextDirection.ltr)
            .bottom,
        36,
      );
      final nav = tester
          .widget<MessageNavigationButtons>(
            find.byType(MessageNavigationButtons),
          )
          .navigation;
      expect(
        nav.configure(
          entries,
          0,
          allowCompactClearance: true,
          statusPillHeight: 30,
        ),
        8,
      );
      expect(nav.configure(entries, 0, statusPillHeight: 30), 78);
      expect(
        nav.configure(entries, 0, allowCompactClearance: true, safeBottom: 20),
        56,
      );
      expect(
        nav.configure(
          [...entries, UserChatEntry('next')],
          0,
          allowCompactClearance: true,
        ),
        108,
      );
    },
  );

  testWidgets('navigation clearance alone cannot keep buttons visible', (
    tester,
  ) async {
    final controller = IndexedScrollController();
    final nav = MessageNavigation(controller);
    addTearDown(controller.dispose);
    addTearDown(nav.dispose);
    final entries = [UserChatEntry('last')];
    Future<void> layout(double height) async {
      final padding = nav.configure(entries, 0, statusPillHeight: 30);
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: ListView(
            controller: controller,
            reverse: true,
            padding: EdgeInsets.only(bottom: padding + 30),
            children: [SizedBox(height: height)],
          ),
        ),
      );
    }

    await layout(700);
    expect(nav.buttonsVisible.value, isTrue);
    // 562 + 30 for the pill + 8 base padding exactly fills the viewport.
    await layout(562);
    expect(controller.position.maxScrollExtent, 70);
    expect(nav.buttonsVisible.value, isFalse);
  });

  testWidgets('jump buttons skip session messages in both directions', (
    tester,
  ) async {
    UserChatEntry incoming(String kind) => UserChatEntry(
      '[sozoro $kind from "Agent" (codex, session abc)]\n'
      'Hello\n[sozoro: sent by another agent session]',
    );
    final cubit = _TestTranscriptCubit(
      SessionTranscriptState(
        status: SessionTranscriptStatus.loaded,
        startIndex: 0,
        entries: [
          incoming('message'),
          UserChatEntry('first'),
          incoming('message'),
          incoming('reply'),
          for (var i = 0; i < 30; i++) UserChatEntry('message $i'),
        ],
      ),
    );
    addTearDown(cubit.close);
    await tester.pumpWidget(
      _wrapApp(
        BlocProvider<SessionTranscriptCubit>.value(
          value: cubit,
          child: const SessionTranscriptScreen(
            httpBaseUrl: null,
            isCodex: true,
            liteMode: false,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final up = find.byKey(const ValueKey('scroll_to_top_button'));
    final down = find.byKey(const ValueKey('scroll_to_bottom_button'));
    final nav = tester
        .widget<MessageNavigationButtons>(find.byType(MessageNavigationButtons))
        .navigation;
    for (final index in [0, 2, 3]) {
      expect(nav.isMessage(index), isFalse);
    }
    expect(nav.isMessage(1), isTrue);
    nav.jump(4, null);
    await tester.pumpAndSettle();
    expect(nav.value.up, 1);
    await tester.tap(up);
    await tester.pumpAndSettle();
    expect(nav.value, (up: 0, down: 4));
    await tester.tap(down);
    await tester.pumpAndSettle();
    expect(nav.value.up, 1);
  });

  testWidgets(
    'jump buttons follow reverse transcript and preserve position on prepend',
    (tester) async {
      final cubit = _TestTranscriptCubit(
        SessionTranscriptState(
          status: SessionTranscriptStatus.loaded,
          startIndex: 20,
          entries: [for (var i = 0; i < 60; i++) UserChatEntry('message $i')],
        ),
      );
      addTearDown(cubit.close);
      await tester.pumpWidget(
        _wrapApp(
          BlocProvider<SessionTranscriptCubit>.value(
            value: cubit,
            child: const SessionTranscriptScreen(
              httpBaseUrl: null,
              isCodex: true,
              liteMode: false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final up = find.byKey(const ValueKey('scroll_to_top_button'));
      final down = find.byKey(const ValueKey('scroll_to_bottom_button'));
      final nav = tester
          .widget<MessageNavigationButtons>(
            find.byType(MessageNavigationButtons),
          )
          .navigation;
      expect(
        tester
            .getBottomLeft(find.byWidget(nav.controller.tagMap[60]!.widget))
            .dy,
        lessThanOrEqualTo(tester.getTopLeft(up).dy - 8),
      );
      expect(nav.value.down, isNull);
      bool enabled(Finder button) => tester
          .widget<FrostedActionButton>(
            find.ancestor(
              of: button,
              matching: find.byType(FrostedActionButton),
            ),
          )
          .enabled;
      expect(enabled(down), isFalse);
      expect(enabled(up), isTrue);
      expect(
        tester
            .widget<Tooltip>(
              find.ancestor(of: up, matching: find.byType(Tooltip)),
            )
            .message,
        'Previous message from you',
      );
      final fixedPosition = tester.getCenter(up);
      final initial = nav.value.up!;
      await tester.tap(up);
      await tester.pumpAndSettle();
      expect(nav.value.up, initial - 1);
      expect(enabled(down), isTrue);
      expect(tester.getCenter(up), fixedPosition);
      await tester.tap(up);
      await tester.pumpAndSettle();
      expect(nav.value.down, initial);
      await tester.tap(down);
      await tester.pumpAndSettle();
      expect(nav.value.up, initial - 1);
      await tester.longPress(up);
      await tester.pumpAndSettle();
      expect(nav.value.up, isNull);
      expect(enabled(up), isFalse);
      expect(enabled(down), isTrue);
      expect(
        find
            .byKey(const ValueKey('transcript_load_older_button'))
            .hitTestable(),
        findsOneWidget,
      );
      final offset = nav.controller.offset;
      cubit.prepend();
      await tester.pumpAndSettle();
      expect(nav.controller.offset, closeTo(offset, 1));
      expect(nav.value.up, isNotNull);
      await tester.longPress(down);
      await tester.pumpAndSettle();
      expect(nav.controller.offset, 0);
    },
  );
  group('ContextCompactionCard summary links', () {
    testWidgets(
      'opens file links and backtick file paths in compaction summary',
      (tester) async {
        final tappedPaths = <String>[];
        await tester.pumpWidget(
          _wrapApp(
            Scaffold(
              body: SingleChildScrollView(
                child: ContextCompactionCard(
                  message: const ContextCompactionMessage(
                    id: 'c1',
                    provider: 'claude',
                    trigger: 'auto',
                    summary: '[report](docs/report.md)\n\n`lib/main.dart`',
                  ),
                  onFileTap: tappedPaths.add,
                ),
              ),
            ),
            files: const ['docs/report.md', 'lib/main.dart'],
          ),
        );

        await tester.tap(
          find.byKey(const ValueKey('context_compaction_summary_button')),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('report', findRichText: true));
        await tester.pump();
        await tester.tap(find.text('lib/main.dart', findRichText: true));
        await tester.pump();

        expect(tappedPaths, ['docs/report.md', 'lib/main.dart']);
      },
    );
  });

  group('SessionTranscriptScreen', () {
    testWidgets(
      'restored replies use only matching Bot assignments without a Bot list',
      (tester) async {
        ServerChatEntry reply(String id) => ServerChatEntry(
          AssistantServerMessage(
            message: AssistantMessage(
              id: 'a-$id',
              role: 'assistant',
              model: 'codex',
              content: [
                ToolUseContent(
                  id: 't-$id',
                  name: 'mcp__sozoro__send_message',
                  input: {'to': id, 'message': 'done', 'expect_reply': false},
                ),
              ],
            ),
          ),
        );
        final cubit = _TestTranscriptCubit(
          SessionTranscriptState(
            status: SessionTranscriptStatus.loaded,
            entries: [
              UserChatEntry(
                '[sozoro message from "Sozoro PdM" (codex, session bot-123)]\nwork\n[sozoro: reply bot-operation=op-1]\n\n'
                '[sozoro message from "Other" (codex, session s-2)]\nwork\n[sozoro: reply]',
              ),
              reply('bot-123'),
              reply('s-2'),
            ],
          ),
        );
        addTearDown(cubit.close);
        await tester.pumpWidget(
          _wrapApp(
            BlocProvider<SessionTranscriptCubit>.value(
              value: cubit,
              child: const SessionTranscriptScreen(
                httpBaseUrl: null,
                isCodex: true,
                liteMode: false,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('scroll_to_top_button')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('scroll_to_bottom_button')),
          findsNothing,
        );
        expect(
          tester
              .widget<ListView>(
                find.byKey(const ValueKey('session_transcript_list')),
              )
              .padding!
              .resolve(TextDirection.ltr)
              .bottom,
          8,
        );
        expect(find.text('Sent to Sozoro PdM'), findsOneWidget);
        expect(find.text('Sent to s-2'), findsOneWidget);
      },
    );

    testWidgets('taps markdown, backtick, and bare file paths in transcript', (
      tester,
    ) async {
      final tappedPaths = <String>[];
      final cubit = _TestTranscriptCubit(
        SessionTranscriptState(
          status: SessionTranscriptStatus.loaded,
          entries: [
            ServerChatEntry(
              AssistantServerMessage(
                message: AssistantMessage(
                  id: 'a1',
                  role: 'assistant',
                  content: [
                    TextContent(
                      text: '[guide](docs/guide.md)\n\n`lib/main.dart`\n\nREADME.md',
                    ),
                  ],
                  model: 'claude',
                ),
              ),
              timestamp: DateTime(2026, 12, 8, 10, 0),
            ),
          ],
        ),
      );
      addTearDown(cubit.close);

      await tester.pumpWidget(
        _wrapApp(
          BlocProvider<SessionTranscriptCubit>.value(
            value: cubit,
            child: SessionTranscriptScreen(
              httpBaseUrl: 'http://localhost:8765',
              isCodex: false,
              liteMode: false,
              projectPath: '/workspace/app',
              onFileTap: tappedPaths.add,
            ),
          ),
          files: const ['docs/guide.md', 'lib/main.dart', 'README.md'],
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('guide', findRichText: true));
      await tester.pump();
      await tester.tap(find.text('lib/main.dart', findRichText: true));
      await tester.pump();
      await tester.tap(find.text('README.md', findRichText: true));
      await tester.pump();

      expect(tappedPaths, ['docs/guide.md', 'lib/main.dart', 'README.md']);
    });

    testWidgets(
      'preserves FileListCubit and MediaFeedbackScope via openSessionTranscript',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final mediaCubit = MediaFeedbackCubit(prefs);
        addTearDown(mediaCubit.close);
        final binding = MediaFeedbackBinding(mediaCubit, 'session-42');
        final bridge = MockBridgeService();
        addTearDown(bridge.dispose);

        await tester.pumpWidget(
          _wrapApp(
            Builder(
              builder: (context) => Scaffold(
                body: ElevatedButton(
                  onPressed: () => openSessionTranscript(
                    context,
                    sessionId: 'session-42',
                    untilLatestCompaction: false,
                    httpBaseUrl: 'http://localhost:8765',
                    isCodex: false,
                    liteMode: false,
                    projectPath: '/workspace/app',
                    claudeSessionId: 'claude-42',
                  ),
                  child: const Text('Open'),
                ),
              ),
            ),
            files: const ['lib/from_parent.dart'],
            bridge: bridge,
            mediaFeedbackBinding: binding,
          ),
        );

        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();

        final screenContext = tester.element(
          find.byType(SessionTranscriptScreen),
        );
        expect(screenContext.read<FileListCubit>().state, [
          'lib/from_parent.dart',
        ]);
        expect(MediaFeedbackBinding.maybeOf(screenContext), same(binding));
      },
    );

    testWidgets('resolves plan text written before ExitPlanMode', (
      tester,
    ) async {
      final cubit = _TestTranscriptCubit(
        SessionTranscriptState(
          status: SessionTranscriptStatus.loaded,
          entries: [
            ServerChatEntry(
              AssistantServerMessage(
                message: AssistantMessage(
                  id: 'a-write',
                  role: 'assistant',
                  content: [
                    ToolUseContent(
                      id: 'tool-write',
                      name: 'Write',
                      input: const {
                        'file_path': '/Users/me/.claude/plans/my-plan.md',
                        'content': '# Implementation Plan\n\nStep 1',
                      },
                    ),
                  ],
                  model: 'claude',
                ),
              ),
              timestamp: DateTime(2026, 12, 8, 10, 0),
            ),
            ServerChatEntry(
              AssistantServerMessage(
                message: AssistantMessage(
                  id: 'a-exit',
                  role: 'assistant',
                  content: [
                    ToolUseContent(
                      id: 'tool-exit',
                      name: 'ExitPlanMode',
                      input: const {},
                    ),
                  ],
                  model: 'claude',
                ),
              ),
              timestamp: DateTime(2026, 12, 8, 10, 1),
            ),
          ],
        ),
      );
      addTearDown(cubit.close);

      await tester.pumpWidget(
        _wrapApp(
          BlocProvider<SessionTranscriptCubit>.value(
            value: cubit,
            child: const SessionTranscriptScreen(
              httpBaseUrl: null,
              isCodex: false,
              liteMode: false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(PlanCard), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(PlanCard),
          matching: find.textContaining(
            'Implementation Plan',
            findRichText: true,
          ),
        ),
        findsWidgets,
      );
    });

    testWidgets(
      'hides intermediate results and duplicate synthetic permission outcomes',
      (tester) async {
        final cubit = _TestTranscriptCubit(
          SessionTranscriptState(
            status: SessionTranscriptStatus.loaded,
            entries: [
              ServerChatEntry(
                const PermissionRequestMessage(
                  toolUseId: 'perm-1',
                  toolName: 'Bash',
                  input: {'command': 'ls'},
                ),
                timestamp: DateTime(2026, 12, 8, 10, 0),
              ),
              ServerChatEntry(
                const ToolResultMessage(
                  toolUseId: 'perm-1',
                  toolName: 'Bash',
                  content: 'Rejected by user',
                  permissionOutcome: PermissionOutcome.rejected,
                ),
                timestamp: DateTime(2026, 12, 8, 10, 1),
              ),
              ServerChatEntry(
                AssistantServerMessage(
                  message: AssistantMessage(
                    id: 'a-1',
                    role: 'assistant',
                    content: [TextContent(text: 'Done')],
                    model: 'claude',
                  ),
                ),
                timestamp: DateTime(2026, 12, 8, 10, 2),
              ),
              ServerChatEntry(
                const ResultMessage(subtype: 'success', result: 'Done'),
                timestamp: DateTime(2026, 12, 8, 10, 3),
              ),
              ServerChatEntry(
                const ResultMessage(subtype: 'success', result: 'Done'),
                timestamp: DateTime(2026, 12, 8, 10, 4),
              ),
            ],
          ),
        );
        addTearDown(cubit.close);

        await tester.pumpWidget(
          _wrapApp(
            BlocProvider<SessionTranscriptCubit>.value(
              value: cubit,
              child: const SessionTranscriptScreen(
                httpBaseUrl: null,
                isCodex: false,
                liteMode: false,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(ToolResultBubble), findsNothing);
        expect(find.byType(ResultChip), findsOneWidget);
      },
    );

    testWidgets(
      'groups generated image responses into GeneratedImageChatGroup',
      (tester) async {
        const tinyPng =
            'data:image/png;base64,'
            'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJ'
            'AAAACklEQVR4nGMAAQAABQABDQottAAAAABJRU5ErkJggg==';
        final cubit = _TestTranscriptCubit(
          SessionTranscriptState(
            status: SessionTranscriptStatus.loaded,
            entries: [
              ServerChatEntry(
                const ToolResultMessage(
                  toolUseId: 'gen-1',
                  toolName: 'ImageGeneration',
                  content: 'status: completed\nsavedPath: /tmp/a.png',
                  images: [
                    ImageRef(id: 'img-1', url: tinyPng, mimeType: 'image/png'),
                  ],
                ),
                timestamp: DateTime(2026, 12, 8, 10, 0),
              ),
              ServerChatEntry(
                const ToolResultMessage(
                  toolUseId: 'gen-2',
                  toolName: 'ImageGeneration',
                  content: 'status: completed\nsavedPath: /tmp/b.png',
                  images: [
                    ImageRef(id: 'img-2', url: tinyPng, mimeType: 'image/png'),
                  ],
                ),
                timestamp: DateTime(2026, 12, 8, 10, 1),
              ),
            ],
          ),
        );
        addTearDown(cubit.close);

        await tester.pumpWidget(
          _wrapApp(
            BlocProvider<SessionTranscriptCubit>.value(
              value: cubit,
              child: const SessionTranscriptScreen(
                httpBaseUrl: 'http://localhost:8765',
                isCodex: false,
                liteMode: false,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(GeneratedImageChatGroup), findsOneWidget);
        expect(find.byType(ToolResultBubble), findsNothing);
      },
    );

    testWidgets('opens MessageImagesScreen when user image chip is tapped', (
      tester,
    ) async {
      final bridge = MockBridgeService();
      addTearDown(bridge.dispose);
      final cubit = _TestTranscriptCubit(
        SessionTranscriptState(
          status: SessionTranscriptStatus.loaded,
          entries: [
            UserChatEntry(
              'Check this screenshot',
              timestamp: DateTime(2026, 12, 8, 10, 0),
              messageUuid: 'user-msg-1',
              imageCount: 1,
            ),
          ],
        ),
      );
      addTearDown(cubit.close);

      await tester.pumpWidget(
        _wrapApp(
          BlocProvider<SessionTranscriptCubit>.value(
            value: cubit,
            child: const SessionTranscriptScreen(
              httpBaseUrl: 'http://localhost:8765',
              isCodex: false,
              liteMode: false,
              claudeSessionId: 'claude-session-1',
            ),
          ),
          bridge: bridge,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.image_outlined));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byType(MessageImagesScreen), findsOneWidget);
    });
  });
}
