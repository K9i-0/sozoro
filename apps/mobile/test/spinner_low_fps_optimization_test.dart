import 'dart:async';

import 'package:ccpocket/features/chat_session/state/chat_session_cubit.dart';
import 'package:ccpocket/features/chat_session/state/streaming_state_cubit.dart';
import 'package:ccpocket/features/chat_session/widgets/background_tasks_bar.dart';
import 'package:ccpocket/features/chat_session/widgets/chat_message_list.dart';
import 'package:ccpocket/features/chat_session/widgets/context_compaction_card.dart';
import 'package:ccpocket/features/chat_session/widgets/floating_composer_layout.dart';
import 'package:ccpocket/features/chat_session/widgets/reconnect_banner.dart';
import 'package:ccpocket/features/chat_session/widgets/scroll_to_bottom_button.dart';
import 'package:ccpocket/features/chat_session/widgets/session_mode_bar.dart';
import 'package:ccpocket/features/chat_session/widgets/status_line.dart';
import 'package:ccpocket/features/session_list/widgets/running_sessions_header.dart';
import 'package:ccpocket/features/session_list/widgets/session_reconnect_banner.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/models/logo_style.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/providers/bridge_cubits.dart';
import 'package:ccpocket/services/bridge_service.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:ccpocket/widgets/app_spinner.dart';
import 'package:ccpocket/widgets/bubbles/streaming_bubble.dart';
import 'package:ccpocket/widgets/bubbles/thinking_bubble.dart';
import 'package:ccpocket/widgets/bubbles/user_bubble.dart';
import 'package:ccpocket/widgets/chat_input_bar.dart';
import 'package:ccpocket/widgets/indexed_scroll_controller.dart';
import 'package:ccpocket/widgets/session_card/status_accent.dart';
import 'package:ccpocket/widgets/session_card/status_dot.dart';
import 'package:ccpocket/widgets/shared_low_fps_clock.dart';
import 'package:ccpocket/widgets/sozoro_logo.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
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

Widget _app({
  required Widget child,
  ThemeData? theme,
  bool disableAnimations = false,
  bool tickerEnabled = true,
}) {
  return MaterialApp(
    theme: theme ?? AppTheme.darkTheme,
    localizationsDelegates: appLocalizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    locale: const Locale('en'),
    builder: (context, navigator) => MediaQuery(
      data: MediaQuery.of(context)
          .copyWith(disableAnimations: disableAnimations),
      child: TickerMode(enabled: tickerEnabled, child: navigator!),
    ),
    home: Scaffold(body: child),
  );
}

void main() {
  setUp(() {
    debugUseLowFpsStatusAnimationsOverride = null;
    SharedAnimationClock.instance.resetForTest();
    SozoroLogoPainter.clearGlowCache();
  });

  tearDown(() {
    debugUseLowFpsStatusAnimationsOverride = null;
    SozoroLogoPainter.clearGlowCache();
  });

  group('SharedAnimationClock', () {
    testWidgets(
      'starts on first listener, stops on last listener, and pauses in background',
      (tester) async {
        final clock = SharedAnimationClock();
        addTearDown(clock.dispose);

        expect(clock.isRunning, isFalse);
        expect(clock.hasActiveListeners, isFalse);
        expect(clock.tickCount, 0);

        var aTicks = 0;
        var bTicks = 0;
        void listenerA() => aTicks++;
        void listenerB() => bTicks++;

        clock.addListener(listenerA);
        expect(clock.isRunning, isTrue);
        expect(clock.hasActiveListeners, isTrue);

        clock.addListener(listenerB);
        await tester.pump(const Duration(milliseconds: 210));
        // 67ms * 3 = 201ms -> 3 synchronized ticks delivered to both.
        expect(clock.tickCount, 3);
        expect(aTicks, 3);
        expect(bTicks, 3);
        expect(
          clock.phase(const Duration(milliseconds: 1000)),
          closeTo(0.201, 0.001),
        );
        expect(
          clock.pulseRange(
            const Duration(milliseconds: 1000),
            begin: 0.3,
            end: 1.0,
          ),
          inInclusiveRange(0.3, 1.0),
        );

        // Background lifecycle pauses timer while listeners stay registered.
        for (final state in const [
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
          AppLifecycleState.detached,
        ]) {
          clock.handleAppLifecycleStateChanged(state);
          expect(clock.isRunning, isFalse);
          expect(clock.isPausedByLifecycle, isTrue);
          final before = clock.tickCount;
          await tester.pump(const Duration(milliseconds: 250));
          expect(clock.tickCount, before);

          clock.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
          expect(clock.isRunning, isTrue);
          expect(clock.isPausedByLifecycle, isFalse);
          await tester.pump(const Duration(milliseconds: 70));
          expect(clock.tickCount, greaterThan(before));
        }

        // Removing one listener keeps the timer alive.
        clock.removeListener(listenerA);
        expect(clock.isRunning, isTrue);

        // Removing the final listener cancels the timer immediately.
        clock.removeListener(listenerB);
        expect(clock.isRunning, isFalse);
        expect(clock.hasActiveListeners, isFalse);

        // Resuming while idle must NOT restart the timer.
        clock.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        clock.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        expect(clock.isRunning, isFalse);
      },
    );
  });

  group('AppSpinner', () {
    testWidgets(
      'uses RepaintBoundary + CustomPaint on shared clock with zero VSync tickers on Android',
      (tester) async {
        await tester.pumpWidget(_app(child: const AppSpinner(size: 16)));
        await tester.pump();

        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(
          find.descendant(
            of: find.byType(AppSpinner),
            matching: find.byType(RepaintBoundary),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byType(AppSpinner),
            matching: find.byType(CustomPaint),
          ),
          findsOneWidget,
        );
        expect(SharedAnimationClock.instance.isRunning, isTrue);
        expect(tester.binding.hasScheduledFrame, isFalse);

        final beforeTicks = SharedAnimationClock.instance.tickCount;
        await tester.pump(const Duration(milliseconds: 140));
        expect(
          SharedAnimationClock.instance.tickCount,
          greaterThan(beforeTicks),
        );
        expect(tester.binding.hasScheduledFrame, isFalse);

        // Hiding the pane via TickerMode unsubscribes immediately.
        await tester.pumpWidget(
          _app(child: const AppSpinner(size: 16), tickerEnabled: false),
        );
        expect(SharedAnimationClock.instance.isRunning, isFalse);

        // Re-enabling TickerMode with disableAnimations keeps clock stopped.
        await tester.pumpWidget(
          _app(
            child: const AppSpinner(size: 16),
            tickerEnabled: true,
            disableAnimations: true,
          ),
        );
        expect(SharedAnimationClock.instance.isRunning, isFalse);

        // Unmounting leaves zero pending timers.
        await tester.pumpWidget(const SizedBox.shrink());
        expect(SharedAnimationClock.instance.isRunning, isFalse);
      },
      variant: const TargetPlatformVariant({
        TargetPlatform.android,
        TargetPlatform.macOS,
      }),
    );

    testWidgets('uses VSync AnimationController without shared clock on iOS', (
      tester,
    ) async {
      await tester.pumpWidget(_app(child: const AppSpinner(size: 16)));

      expect(SharedAnimationClock.instance.isRunning, isFalse);
      expect(tester.binding.hasScheduledFrame, isTrue);
      await tester.pump(const Duration(milliseconds: 100));

      // Respects disableAnimations on iOS too.
      await tester.pumpWidget(
        _app(child: const AppSpinner(size: 16), disableAnimations: true),
      );
      await tester.pumpAndSettle();
      expect(tester.binding.hasScheduledFrame, isFalse);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
  });

  group('Zero 90/120 Hz tickers on Android during /compact and running', () {
    testWidgets(
      'all concurrent chat & session-list status animations run exclusively on SharedAnimationClock',
      (tester) async {
        final bridge = _TestBridgeService();
        final streamingCubit = StreamingStateCubit();
        final fileListCubit = FileListCubit(const [], const Stream.empty());
        final chatCubit = ChatSessionCubit(
          sessionId: 'compact-android-test',
          bridge: bridge,
          streamingCubit: streamingCubit,
          provider: Provider.codex,
        );
        addTearDown(chatCubit.close);
        addTearDown(streamingCubit.close);
        addTearDown(fileListCubit.close);
        addTearDown(bridge.dispose);

        final animateStreaming = ValueNotifier<bool>(true);
        addTearDown(animateStreaming.dispose);

        Widget buildAll({
          bool tickerEnabled = true,
          bool disableAnimations = false,
        }) {
          return RepositoryProvider<BridgeService>.value(
            value: bridge,
            child: MultiBlocProvider(
              providers: [
                BlocProvider<ChatSessionCubit>.value(value: chatCubit),
                BlocProvider<StreamingStateCubit>.value(value: streamingCubit),
                BlocProvider<FileListCubit>.value(value: fileListCubit),
              ],
              child: _app(
                tickerEnabled: tickerEnabled,
                disableAnimations: disableAnimations,
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const StatusLine(status: ProcessStatus.compacting),
                      const SessionModeBar(),
                      const CompactingIndicatorRow(),
                      const BackgroundTasksBar(
                        tasks: [
                          BackgroundTaskInfo(
                            taskId: 'bg-1',
                            taskType: 'local_bash',
                            description: 'Build worker',
                          ),
                        ],
                      ),
                      const UserBubble(
                        text: '/compact',
                        status: MessageStatus.sending,
                      ),
                      const ReconnectBanner(
                        bridgeState: BridgeConnectionState.reconnecting,
                      ),
                      const SessionReconnectBanner(),
                      ValueListenableBuilder<bool>(
                        valueListenable: animateStreaming,
                        builder: (_, animate, _) => StreamingBubble(
                          text: 'Streaming text',
                          thinking: 'Thinking step',
                          animate: animate,
                        ),
                      ),
                      const ThinkingBubble(
                        thinking: 'Deep thought',
                        isStreaming: true,
                      ),
                      const RunningSessionsHeader(
                        label: 'RUNNING (1)',
                        emptyLabel: 'Empty',
                        color: Colors.green,
                        usageSummary: null,
                        showEmptyMessage: false,
                        animate: true,
                      ),
                      const SessionStatusDot(
                        color: Colors.amber,
                        animate: true,
                        inPlanMode: true,
                      ),
                      const SizedBox(
                        width: 14,
                        height: 60,
                        child: SessionCardStatusAccentLayer(
                          color: Colors.amber,
                          animate: true,
                          visible: true,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        }

        await tester.pumpWidget(buildAll());
        bridge.emit(
          const SystemMessage(
            subtype: 'set_permission_mode',
            provider: 'codex',
            permissionMode: 'plan',
            executionMode: 'default',
            planMode: true,
          ),
          sessionId: 'compact-android-test',
        );
        bridge.emit(
          const StatusMessage(status: ProcessStatus.compacting),
          sessionId: 'compact-android-test',
        );
        await tester.pump(Duration.zero);

        // Zero Material CircularProgressIndicators remain in any hot widget.
        expect(find.byType(CircularProgressIndicator), findsNothing);
        // BackgroundTasksBar spinner is now isolated inside RepaintBoundary.
        expect(
          find.descendant(
            of: find.byType(BackgroundTasksBar),
            matching: find.byType(RepaintBoundary),
          ),
          findsAtLeastNWidgets(1),
        );
        // Shared clock drives every animation; ZERO 90/120 Hz VSync frames scheduled.
        expect(SharedAnimationClock.instance.isRunning, isTrue);
        expect(tester.binding.hasScheduledFrame, isFalse);

        final beforeTicks = SharedAnimationClock.instance.tickCount;
        await tester.pump(const Duration(milliseconds: 210));
        expect(
          SharedAnimationClock.instance.tickCount,
          greaterThan(beforeTicks),
        );
        expect(tester.binding.hasScheduledFrame, isFalse);

        // Active StreamingBubble initially shows the blinking cursor.
        expect(find.text('\u258D'), findsOneWidget);

        // Pausing StreamingBubble during compaction keeps text visible while
        // removing the blinking cursor.
        animateStreaming.value = false;
        await tester.pump();
        expect(find.text('\u258D'), findsNothing);
        expect(
          find.textContaining('Streaming text', findRichText: true),
          findsOneWidget,
        );

        // Disabling TickerMode (hidden pane) stops EVERY subscription on clock.
        await tester.pumpWidget(buildAll(tickerEnabled: false));
        expect(SharedAnimationClock.instance.isRunning, isFalse);
        expect(SharedAnimationClock.instance.hasActiveListeners, isFalse);

        // Accessibility disableAnimations stops EVERY subscription on clock.
        await tester.pumpWidget(
          buildAll(tickerEnabled: true, disableAnimations: true),
        );
        expect(SharedAnimationClock.instance.isRunning, isFalse);
        expect(SharedAnimationClock.instance.hasActiveListeners, isFalse);

        // Disposing tree leaves zero listeners / zero pending timers.
        await tester.pumpWidget(const SizedBox.shrink());
        expect(SharedAnimationClock.instance.isRunning, isFalse);
        expect(SharedAnimationClock.instance.hasActiveListeners, isFalse);
      },
      variant: const TargetPlatformVariant({
        TargetPlatform.android,
        TargetPlatform.macOS,
      }),
    );

    testWidgets(
      'ChatMessageList pauses StreamingBubble animation during compacting without dropping text and runs _AgentActivityBar on shared clock when running',
      (tester) async {
        final bridge = _TestBridgeService();
        final streamingCubit = StreamingStateCubit();
        final fileListCubit = FileListCubit(const [], const Stream.empty());
        final chatCubit = ChatSessionCubit(
          sessionId: 'chat-list-clock-test',
          bridge: bridge,
          streamingCubit: streamingCubit,
        );
        final scrollController = IndexedScrollController();
        addTearDown(scrollController.dispose);
        addTearDown(chatCubit.close);
        addTearDown(streamingCubit.close);
        addTearDown(fileListCubit.close);
        addTearDown(bridge.dispose);

        await tester.pumpWidget(
          RepositoryProvider<BridgeService>.value(
            value: bridge,
            child: MultiBlocProvider(
              providers: [
                BlocProvider<ChatSessionCubit>.value(value: chatCubit),
                BlocProvider<StreamingStateCubit>.value(value: streamingCubit),
                BlocProvider<FileListCubit>.value(value: fileListCubit),
              ],
              child: _app(
                child: ChatMessageList(
                  sessionId: 'chat-list-clock-test',
                  scrollController: scrollController,
                  httpBaseUrl: null,
                  onRetryMessage: (_) {},
                  collapseToolResults: null,
                ),
              ),
            ),
          ),
        );

        // Running with no streaming text shows _AgentActivityBar with AppSpinner
        // driven by SharedAnimationClock (zero VSync tickers).
        bridge.emit(
          const StatusMessage(status: ProcessStatus.running),
          sessionId: 'chat-list-clock-test',
        );
        await tester.pump(Duration.zero);
        expect(find.byType(AppSpinner), findsOneWidget);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(SharedAnimationClock.instance.isRunning, isTrue);
        expect(tester.binding.hasScheduledFrame, isFalse);

        // Mid-turn streaming text followed by auto-compaction keeps the streamed
        // text visible while pausing StreamingBubble's cursor animation.
        bridge.emit(
          const StreamDeltaMessage(text: 'Important partial answer'),
          sessionId: 'chat-list-clock-test',
        );
        await tester.pump(Duration.zero);
        expect(find.byType(StreamingBubble), findsOneWidget);
        expect(find.text('\u258D'), findsOneWidget);

        bridge.emit(
          const StatusMessage(status: ProcessStatus.compacting),
          sessionId: 'chat-list-clock-test',
        );
        await tester.pump(Duration.zero);
        expect(find.byType(CompactingIndicatorRow), findsOneWidget);
        expect(find.byType(StreamingBubble), findsOneWidget);
        expect(
          tester.widget<StreamingBubble>(find.byType(StreamingBubble)).animate,
          isFalse,
        );
        expect(find.text('\u258D'), findsNothing);
        expect(tester.binding.hasScheduledFrame, isFalse);

        // Returning to idle clears streaming and stops the shared clock.
        bridge.emit(
          const StatusMessage(status: ProcessStatus.idle),
          sessionId: 'chat-list-clock-test',
        );
        await tester.pump(Duration.zero);
        expect(SharedAnimationClock.instance.isRunning, isFalse);
      },
      variant: const TargetPlatformVariant({
        TargetPlatform.android,
        TargetPlatform.macOS,
      }),
    );
  });

  group('SozoroLogo ui.Image glow cache', () {
    testWidgets(
      'caches glow image across repaints and enforces bounded LRU size',
      (tester) async {
        expect(SozoroLogoPainter.glowCacheLength, 0);
        expect(SozoroLogoPainter.glowRenderCount, 0);

        final logoSize = ValueNotifier<double>(28);
        final repaintCounter = ValueNotifier<int>(0);
        addTearDown(logoSize.dispose);
        addTearDown(repaintCounter.dispose);

        await tester.pumpWidget(
          _app(
            theme: AppTheme.darkTheme,
            child: ValueListenableBuilder<double>(
              valueListenable: logoSize,
              builder: (_, size, _) => ValueListenableBuilder<int>(
                valueListenable: repaintCounter,
                builder: (_, step, _) => ColoredBox(
                  color: Color(0xFF000000 + step),
                  child: SozoroLogo(
                    key: ValueKey('logo_${size}_$step'),
                    size: size,
                    style: LogoStyle.standard,
                  ),
                ),
              ),
            ),
          ),
        );
        expect(SozoroLogoPainter.glowCacheLength, 1);
        expect(SozoroLogoPainter.glowRenderCount, 1);

        // Rebuilding / repainting at the same size reuses the cached ui.Image
        // instead of re-running the 12 MaskFilter.blur strokes.
        for (var i = 1; i <= 4; i++) {
          repaintCounter.value = i;
          await tester.pump();
        }
        expect(SozoroLogoPainter.glowCacheLength, 1);
        expect(SozoroLogoPainter.glowRenderCount, 1);

        // Rendering more than 8 distinct sizes evicts old entries cleanly.
        for (var i = 0; i < 12; i++) {
          logoSize.value = 20.0 + i * 2;
          await tester.pump();
        }
        expect(SozoroLogoPainter.glowCacheLength, 8);
        expect(SozoroLogoPainter.glowRenderCount, greaterThan(8));
        // Pump a post-frame cycle to confirm deferred evicted image disposal
        // completes cleanly without exceptions.
        await tester.pump();
        expect(tester.takeException(), isNull);

        // Fractional DPR (e.g. Pixel 7 2.625) also renders and reuses cache.
        tester.view.devicePixelRatio = 2.625;
        addTearDown(tester.view.resetDevicePixelRatio);
        final beforeDprRenders = SozoroLogoPainter.glowRenderCount;
        repaintCounter.value++;
        await tester.pump();
        expect(SozoroLogoPainter.glowRenderCount, beforeDprRenders + 1);
        repaintCounter.value++;
        await tester.pump();
        expect(SozoroLogoPainter.glowRenderCount, beforeDprRenders + 1);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('Android flattened static BoxShadows on non-blurred chrome', () {
    testWidgets(
      'drops heavy BoxShadows on non-blurred composer, mode bar, scroll button, and input bar on Android',
      (tester) async {
        final bridge = _TestBridgeService();
        final streamingCubit = StreamingStateCubit();
        final chatCubit = ChatSessionCubit(
          sessionId: 'shadow-android',
          bridge: bridge,
          streamingCubit: streamingCubit,
        );
        final inputController = TextEditingController();
        addTearDown(inputController.dispose);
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
              child: _app(
                child: Column(
                  children: [
                    const SessionModeBar(),
                    ScrollToBottomButton(onPressed: () {}),
                    Expanded(
                      child: FloatingComposerLayout(
                        content: const SizedBox.expand(),
                        bars: const SizedBox.shrink(),
                        composer: ChatInputBar(
                          inputController: inputController,
                          status: ProcessStatus.idle,
                          hasInputText: false,
                          isVoiceAvailable: false,
                          isRecording: false,
                          onSend: () {},
                          onStop: () {},
                          onInterrupt: () {},
                          onToggleVoice: () {},
                          onIndent: () {},
                          onDedent: () {},
                          onSlashCommand: () {},
                          onMention: () {},
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

        final composerFrame = tester.widget<DecoratedBox>(
          find.byKey(const ValueKey('floating_composer_frame')),
        );
        expect((composerFrame.decoration as BoxDecoration).boxShadow, isNull);

        final scrollSurface = tester.widget<DecoratedBox>(
          find
              .ancestor(
                of: find.byKey(const ValueKey('scroll_to_bottom_button')),
                matching: find.byType(DecoratedBox),
              )
              .first,
        );
        expect((scrollSurface.decoration as BoxDecoration).boxShadow, isNull);

        final modeBar = tester.widget<Container>(
          find
              .ancestor(
                of: find.byKey(const ValueKey('session_mode_bar_button')),
                matching: find.byType(Container),
              )
              .first,
        );
        expect((modeBar.decoration as BoxDecoration).boxShadow, isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );

    testWidgets('preserves BoxShadows on iOS chrome', (tester) async {
      await tester.pumpWidget(
        _app(child: ScrollToBottomButton(onPressed: () {})),
      );
      final scrollSurface = tester.widget<DecoratedBox>(
        find
            .ancestor(
              of: find.byKey(const ValueKey('scroll_to_bottom_button')),
              matching: find.byType(DecoratedBox),
            )
            .first,
      );
      expect((scrollSurface.decoration as BoxDecoration).boxShadow, isNotEmpty);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
  });
}
