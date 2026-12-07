import 'dart:async';

import 'package:ccpocket/features/chat_session/state/chat_session_cubit.dart';
import 'package:ccpocket/features/chat_session/state/streaming_state_cubit.dart';
import 'package:ccpocket/features/chat_session/widgets/chat_message_list.dart';
import 'package:ccpocket/features/chat_session/widgets/scroll_to_bottom_button.dart';
import 'package:ccpocket/features/chat_session/widgets/session_mode_bar.dart';
import 'package:ccpocket/features/chat_session/widgets/status_line.dart';
import 'package:ccpocket/features/gallery/widgets/gallery_filter_chips.dart';
import 'package:ccpocket/features/session_list/widgets/running_sessions_header.dart';
import 'package:ccpocket/features/workspace/widgets/workspace_pane_navigator.dart';
import 'package:ccpocket/hooks/use_scroll_tracking.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/providers/bridge_cubits.dart';
import 'package:ccpocket/services/bridge_service.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:ccpocket/widgets/chat_input_bar.dart';
import 'package:ccpocket/widgets/duo/duo_control_strip.dart';
import 'package:ccpocket/widgets/indexed_scroll_controller.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _TestBridgeService extends BridgeService {
  final _messages = StreamController<ServerMessage>.broadcast();
  final _tagged = StreamController<(ServerMessage, String?)>.broadcast();

  @override
  Stream<ServerMessage> get messages => _messages.stream;

  @override
  Stream<ServerMessage> messagesForSession(String sessionId) => _tagged.stream
      .where((entry) => entry.$2 == null || entry.$2 == sessionId)
      .map((entry) => entry.$1);

  void emit(ServerMessage message, {String? sessionId}) {
    _tagged.add((message, sessionId));
    _messages.add(message);
  }

  @override
  void send(ClientMessage message) {}

  @override
  void dispose() {
    _messages.close();
    _tagged.close();
  }
}

Widget _app({required Widget child, ThemeData? theme}) {
  return MaterialApp(
    theme: theme ?? AppTheme.darkTheme,
    localizationsDelegates: appLocalizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    locale: const Locale('en'),
    home: Scaffold(body: child),
  );
}

class _TickingCounterWidget extends StatefulWidget {
  const _TickingCounterWidget({required this.onTick});
  final VoidCallback onTick;

  @override
  State<_TickingCounterWidget> createState() => _TickingCounterWidgetState();
}

class _TickingCounterWidgetState extends State<_TickingCounterWidget>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller =
        AnimationController(
          vsync: this,
          duration: const Duration(milliseconds: 500),
        )..addListener(() {
          widget.onTick();
        });
    _controller.repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const Text('ticker');
}

void main() {
  group('RunningSessionsHeader idle animation & repaint isolation', () {
    testWidgets('stops ticking when animate is false and isolates when true', (
      tester,
    ) async {
      Widget buildHeader({required bool animate}) {
        return _app(
          child: RunningSessionsHeader(
            label: 'RUNNING (1)',
            emptyLabel: 'No running sessions',
            color: Colors.green,
            usageSummary: null,
            showEmptyMessage: false,
            animate: animate,
          ),
        );
      }

      await tester.pumpWidget(buildHeader(animate: false));
      // Zero active tickers when idle.
      await tester.pumpAndSettle();

      final staticIcon = tester.widget<Icon>(
        find.byKey(const ValueKey('running_sessions_header_icon')),
      );
      expect(staticIcon.shadows, isNull);

      // Enable animation: icon is isolated in a RepaintBoundary with no blurred shadows.
      await tester.pumpWidget(buildHeader(animate: true));
      await tester.pump(const Duration(milliseconds: 200));

      final animatedIcon = tester.widget<Icon>(
        find.byKey(const ValueKey('running_sessions_header_icon')),
      );
      expect(animatedIcon.shadows, isNull);
      expect(
        find.ancestor(
          of: find.byKey(const ValueKey('running_sessions_header_icon')),
          matching: find.byType(RepaintBoundary),
        ),
        findsAtLeastNWidgets(1),
      );

      // Turning animate back off stops the ticker so pumpAndSettle completes.
      await tester.pumpWidget(buildHeader(animate: false));
      await tester.pumpAndSettle();
    });
  });

  group('Android BackdropFilter bypass', () {
    testWidgets('ScrollToBottomButton bypasses BackdropFilter on Android', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(child: ScrollToBottomButton(onPressed: () {})),
      );
      await tester.pump();

      expect(find.byType(BackdropFilter), findsNothing);
      final surfaceBox = tester.widget<DecoratedBox>(
        find
            .ancestor(
              of: find.byKey(const ValueKey('scroll_to_bottom_button')),
              matching: find.byType(DecoratedBox),
            )
            .first,
      );
      final surfaceDecoration = surfaceBox.decoration as BoxDecoration;
      expect(surfaceDecoration.gradient, isNull);
      expect(surfaceDecoration.color, isNotNull);
      expect(surfaceDecoration.color!.a, 1.0);
      expect(
        find.ancestor(
          of: find.byKey(const ValueKey('scroll_to_bottom_button')),
          matching: find.byType(RepaintBoundary),
        ),
        findsAtLeastNWidgets(1),
      );
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));

    testWidgets('ScrollToBottomButton uses BackdropFilter on iOS', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(child: ScrollToBottomButton(onPressed: () {})),
      );
      await tester.pump();

      expect(find.byType(BackdropFilter), findsOneWidget);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

    testWidgets(
      'SessionModeBar bypasses BackdropFilter on Android and isolates pulsing border',
      (tester) async {
        final bridge = _TestBridgeService();
        final streamingCubit = StreamingStateCubit();
        final chatCubit = ChatSessionCubit(
          sessionId: 'mode-bar-android',
          bridge: bridge,
          streamingCubit: streamingCubit,
          provider: Provider.codex,
        );
        addTearDown(chatCubit.close);
        addTearDown(streamingCubit.close);
        addTearDown(bridge.dispose);

        await tester.pumpWidget(
          RepositoryProvider<BridgeService>.value(
            value: bridge,
            child: MultiBlocProvider(
              providers: [
                BlocProvider<ChatSessionCubit>.value(value: chatCubit),
                BlocProvider<StreamingStateCubit>.value(value: streamingCubit),
              ],
              child: _app(child: const SessionModeBar()),
            ),
          ),
        );
        bridge.emit(
          const SystemMessage(
            subtype: 'set_permission_mode',
            provider: 'codex',
            permissionMode: 'plan',
            executionMode: 'default',
            planMode: true,
          ),
          sessionId: 'mode-bar-android',
        );
        bridge.emit(
          const StatusMessage(status: ProcessStatus.running),
          sessionId: 'mode-bar-android',
        );
        await tester.pump(const Duration(milliseconds: 100));

        expect(find.byType(BackdropFilter), findsNothing);
        final barContainer = tester.widget<Container>(
          find
              .ancestor(
                of: find.byKey(const ValueKey('session_mode_bar_button')),
                matching: find.byType(Container),
              )
              .first,
        );
        final barDecoration = barContainer.decoration as BoxDecoration;
        expect(barDecoration.color, isNotNull);
        expect(barDecoration.color!.a, 1.0);
        final borderPaint = find.byWidgetPredicate(
          (widget) =>
              widget is CustomPaint &&
              widget.painter.runtimeType.toString() == '_RotatingBorderPainter',
        );
        expect(borderPaint, findsOneWidget);
        expect(
          find.ancestor(
            of: borderPaint,
            matching: find.byType(RepaintBoundary),
          ),
          findsAtLeastNWidgets(1),
        );
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );

    testWidgets('SessionModeBar uses BackdropFilter on iOS', (tester) async {
      final bridge = _TestBridgeService();
      final streamingCubit = StreamingStateCubit();
      final chatCubit = ChatSessionCubit(
        sessionId: 'mode-bar-ios',
        bridge: bridge,
        streamingCubit: streamingCubit,
      );
      addTearDown(chatCubit.close);
      addTearDown(streamingCubit.close);
      addTearDown(bridge.dispose);

      await tester.pumpWidget(
        RepositoryProvider<BridgeService>.value(
          value: bridge,
          child: MultiBlocProvider(
            providers: [
              BlocProvider<ChatSessionCubit>.value(value: chatCubit),
              BlocProvider<StreamingStateCubit>.value(value: streamingCubit),
            ],
            child: _app(child: const SessionModeBar()),
          ),
        ),
      );
      await tester.pump();

      expect(find.byType(BackdropFilter), findsOneWidget);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
  });

  group('StatusLine animation and blur removal', () {
    testWidgets(
      'renders static line when idle and blur-free RepaintBoundary when running',
      (tester) async {
        await tester.pumpWidget(
          _app(child: const StatusLine(status: ProcessStatus.idle)),
        );
        await tester.pumpAndSettle();

        await tester.pumpWidget(
          _app(child: const StatusLine(status: ProcessStatus.running)),
        );
        await tester.pump(const Duration(milliseconds: 200));

        expect(
          find.descendant(
            of: find.byType(StatusLine),
            matching: find.byType(RepaintBoundary),
          ),
          findsOneWidget,
        );
        final boxes = tester.widgetList<DecoratedBox>(
          find.descendant(
            of: find.byType(StatusLine),
            matching: find.byType(DecoratedBox),
          ),
        );
        for (final box in boxes) {
          final decoration = box.decoration as BoxDecoration;
          expect(decoration.boxShadow, isNull);
        }
      },
    );
  });

  group('WorkspacePaneNavigator TickerMode & Offstage', () {
    testWidgets('mutes tickers and offstages hidden panes', (tester) async {
      var ticks = 0;
      final navKey = GlobalKey<NavigatorState>();

      Widget buildNav({required bool visible}) {
        return _app(
          child: WorkspacePaneNavigator(
            navigatorKey: navKey,
            compact: true,
            active: visible,
            visible: visible,
            onDidRemovePage: (_) {},
            pages: [
              WorkspacePanePage(
                key: const ValueKey('root'),
                compact: true,
                isRoot: true,
                child: _TickingCounterWidget(onTick: () => ticks++),
              ),
            ],
          ),
        );
      }

      await tester.pumpWidget(buildNav(visible: false));
      await tester.pump(const Duration(milliseconds: 300));
      expect(ticks, 0);

      final offstage = tester.widget<Offstage>(
        find.descendant(
          of: find.byType(WorkspacePaneNavigator),
          matching: find.byType(Offstage),
        ),
      );
      expect(offstage.offstage, isTrue);

      await tester.pumpWidget(buildNav(visible: true));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));
      expect(ticks, greaterThan(0));
    });
  });

  group('DuoStripHost Android short-circuit', () {
    testWidgets(
      'short-circuits on Android without DuoStripScope or pointer rebuilds',
      (tester) async {
        var childBuilds = 0;
        await tester.pumpWidget(
          _app(
            child: DuoStripHost(
              child: DuoStripTouchRegion(
                child: Builder(
                  builder: (context) {
                    childBuilds++;
                    expect(DuoStripScope.maybeOf(context), isNull);
                    return Center(
                      child: GestureDetector(
                        key: const ValueKey('duo_target'),
                        behavior: HitTestBehavior.opaque,
                        onTap: () {},
                        child: const SizedBox(width: 100, height: 100),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(childBuilds, 1);

        await tester.tap(find.byKey(const ValueKey('duo_target')));
        await tester.pump();
        expect(childBuilds, 1);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );
  });

  group('useScrollTracking rebuild avoidance', () {
    testWidgets(
      'crossing reading and return-button thresholds does not rebuild host',
      (tester) async {
        var hostBuilds = 0;
        late ScrollTrackingResult tracking;

        await tester.pumpWidget(
          _app(
            child: HookBuilder(
              builder: (context) {
                hostBuilds++;
                tracking = useScrollTracking('no-rebuild-scroll');
                return ListView.builder(
                  controller: tracking.controller,
                  reverse: true,
                  itemCount: 100,
                  itemBuilder: (_, index) =>
                      SizedBox(height: 50, child: Text('row $index')),
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(hostBuilds, 1);

        tracking.controller.jumpTo(16);
        await tester.pump();
        expect(tracking.isReadingHistoryListenable.value, isTrue);
        expect(tracking.showScrollToLatestListenable.value, isFalse);
        expect(hostBuilds, 1);

        tracking.controller.jumpTo(180);
        await tester.pump();
        expect(tracking.isReadingHistoryListenable.value, isTrue);
        expect(tracking.showScrollToLatestListenable.value, isTrue);
        expect(hostBuilds, 1);

        tracking.controller.jumpTo(0);
        await tester.pump();
        expect(tracking.isReadingHistoryListenable.value, isFalse);
        expect(tracking.showScrollToLatestListenable.value, isFalse);
        expect(hostBuilds, 1);
      },
    );
  });

  group('ChatMessageList scroll measurement & rebuild scoping', () {
    testWidgets(
      'skips _measureVisibleAnchor during active fling and measures once on settle',
      (tester) async {
        final bridge = _TestBridgeService();
        final streamingCubit = StreamingStateCubit();
        final chatCubit = ChatSessionCubit(
          sessionId: 'fling-anchor',
          bridge: bridge,
          streamingCubit: streamingCubit,
        );
        final controller = IndexedScrollController();
        final isReadingHistory = ValueNotifier<bool>(true);
        addTearDown(isReadingHistory.dispose);
        addTearDown(controller.dispose);
        addTearDown(chatCubit.close);
        addTearDown(streamingCubit.close);
        addTearDown(bridge.dispose);
        addTearDown(() => debugOnChatListMeasureVisibleAnchor = null);

        await tester.pumpWidget(
          RepositoryProvider<BridgeService>.value(
            value: bridge,
            child: MultiBlocProvider(
              providers: [
                BlocProvider<ChatSessionCubit>.value(value: chatCubit),
                BlocProvider<StreamingStateCubit>.value(value: streamingCubit),
                BlocProvider<FileListCubit>(
                  create: (_) => FileListCubit(const [], const Stream.empty()),
                ),
              ],
              child: _app(
                child: ChatMessageList(
                  sessionId: 'fling-anchor',
                  scrollController: controller,
                  httpBaseUrl: null,
                  onRetryMessage: null,
                  collapseToolResults: null,
                  isReadingHistoryListenable: isReadingHistory,
                ),
              ),
            ),
          ),
        );

        bridge.emit(
          PastHistoryMessage(
            claudeSessionId: 'past',
            messages: List.generate(
              40,
              (index) => PastMessage(
                role: 'user',
                content: [TextContent(text: 'Message $index line')],
              ),
            ),
          ),
          sessionId: 'fling-anchor',
        );
        await tester.pumpAndSettle();

        var measureCount = 0;
        debugOnChatListMeasureVisibleAnchor = () => measureCount++;

        await tester.fling(find.byType(ListView), const Offset(0, 600), 1400);
        // Pump several frames while the ballistic fling is still in motion.
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(controller.position.isScrollingNotifier.value, isTrue);
        expect(measureCount, 0);

        // Once the fling finishes, ScrollEndNotification triggers one measurement.
        await tester.pumpAndSettle();
        expect(measureCount, 1);
      },
    );

    testWidgets(
      'does not rebuild ChatMessageList on unrelated ChatSessionCubit updates',
      (tester) async {
        final bridge = _TestBridgeService();
        final streamingCubit = StreamingStateCubit();
        final chatCubit = ChatSessionCubit(
          sessionId: 'select-scoping',
          bridge: bridge,
          streamingCubit: streamingCubit,
        );
        final controller = IndexedScrollController();
        addTearDown(controller.dispose);
        addTearDown(chatCubit.close);
        addTearDown(streamingCubit.close);
        addTearDown(bridge.dispose);

        await tester.pumpWidget(
          RepositoryProvider<BridgeService>.value(
            value: bridge,
            child: MultiBlocProvider(
              providers: [
                BlocProvider<ChatSessionCubit>.value(value: chatCubit),
                BlocProvider<StreamingStateCubit>.value(value: streamingCubit),
                BlocProvider<FileListCubit>(
                  create: (_) => FileListCubit(const [], const Stream.empty()),
                ),
              ],
              child: _app(
                child: ChatMessageList(
                  sessionId: 'select-scoping',
                  scrollController: controller,
                  httpBaseUrl: null,
                  onRetryMessage: null,
                  collapseToolResults: null,
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        bridge.emit(
          const PastHistoryMessage(
            claudeSessionId: 'past',
            messages: [
              PastMessage(
                role: 'user',
                content: [TextContent(text: 'hello')],
              ),
            ],
          ),
          sessionId: 'select-scoping',
        );
        await tester.pump();

        final listElement = tester.element(find.byType(ChatMessageList));
        expect(listElement.dirty, isFalse);

        chatCubit.setExplorerCurrentPath('/tmp/some/dir');
        chatCubit.setRecentPeekedFiles(const ['lib/main.dart']);
        expect(chatCubit.state.explorerCurrentPath, '/tmp/some/dir');
        expect(chatCubit.state.recentPeekedFiles, const ['lib/main.dart']);
        // Targeted context.select must not mark ChatMessageList dirty for
        // unrelated ChatSessionState fields.
        expect(listElement.dirty, isFalse);
      },
    );
  });

  group('ShaderMask & Opacity removal', () {
    testWidgets('GalleryFilterChips renders fade without ShaderMask', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(
          child: GalleryFilterChips(
            projectCounts: const {'alpha': 2, 'beta': 3},
            totalCount: 5,
            selectedProject: null,
            onSelected: (_) {},
          ),
        ),
      );
      await tester.pump();

      expect(find.byType(ShaderMask), findsNothing);
    });

    testWidgets(
      'ChatInputBar disabled buttons avoid Opacity saveLayer wrappers',
      (tester) async {
        final inputController = TextEditingController();
        addTearDown(inputController.dispose);

        await tester.pumpWidget(
          _app(
            child: ChatInputBar(
              inputController: inputController,
              status: ProcessStatus.idle,
              hasInputText: false,
              isInputEmpty: false,
              isVoiceAvailable: false,
              isRecording: false,
              onSend: () {},
              onStop: () {},
              onInterrupt: () {},
              onToggleVoice: () {},
              onIndent: () {},
              onDedent: () {},
              canDedent: false,
              onSlashCommand: () {},
              onMention: () {},
              isInMentionContext: true,
              attachedImages: const [],
              editableSketchIndices: const {},
            ),
          ),
        );
        await tester.pump();

        expect(
          find.descendant(
            of: find.byType(ChatInputBar),
            matching: find.byType(Opacity),
          ),
          findsNothing,
        );
      },
    );
  });
}
