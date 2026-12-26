import 'package:auto_route/auto_route.dart';
import 'package:ccpocket/features/bots/bot_chat.dart';
import 'package:ccpocket/features/bots/bot_requests.dart';
import 'package:ccpocket/features/bots/state/bot_cubit.dart';
import 'package:ccpocket/features/chat_session/widgets/session_inbox_panel.dart';
import 'package:ccpocket/features/codex_session/codex_session_screen.dart';
import 'package:ccpocket/features/git/git_screen.dart';
import 'package:ccpocket/features/session_list/widgets/home_content.dart';
import 'package:ccpocket/features/session_list/widgets/worker_group.dart';
import 'package:ccpocket/features/settings/state/settings_cubit.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/mock/mock_scenarios.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/screens/mock_preview_screen.dart';
import 'package:ccpocket/services/draft_service.dart';
import 'package:ccpocket/services/in_app_review_service.dart';
import 'package:ccpocket/services/mock_bridge_service.dart';
import 'package:ccpocket/services/revenuecat_service.dart';
import 'package:ccpocket/services/support_banner_service.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:ccpocket/theme/provider_style.dart';
import 'package:ccpocket/utils/composer_tokens.dart';
import 'package:ccpocket/utils/session_tools.dart';
import 'package:ccpocket/widgets/bubbles/session_message_bubble.dart';
import 'package:ccpocket/widgets/bubbles/session_tool_card.dart';
import 'package:ccpocket/widgets/bubbles/user_bubble.dart';
import 'package:ccpocket/widgets/frosted_composer.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

Finder _key(String key) => find.byKey(ValueKey(key));

Future<void> _open(
  WidgetTester tester,
  String name, {
  bool ipad = false,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = ipad
      ? const Size(1376, 1032)
      : const Size(402, 874);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final bridge = MockBridgeService();
  addTearDown(bridge.dispose);
  final support = SupportBannerService(
    prefs: prefs,
    reviewService: InAppReviewService(prefs: prefs),
  );
  addTearDown(support.dispose);
  final purchases = RevenueCatService(
    publicApiKey: '',
    platform: TargetPlatform.iOS,
  );
  addTearDown(purchases.dispose);
  final nav = GlobalKey<NavigatorState>();
  await tester.pumpWidget(
    MultiRepositoryProvider(
      providers: [
        RepositoryProvider.value(value: DraftService(prefs)),
        RepositoryProvider.value(value: support),
        RepositoryProvider.value(value: purchases),
        BlocProvider(create: (_) => BotCubit(bridge, prefs, () => null)),
        BlocProvider(create: (_) => SettingsCubit(prefs)),
      ],
      child: MaterialApp(
        navigatorKey: nav,
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        theme: AppTheme.darkTheme,
        home: const SizedBox.shrink(),
      ),
    ),
  );
  final scenario = mockScenarios.singleWhere((s) => s.name == name);
  if (name.startsWith('LP ')) {
    expect(scenario.section, MockScenarioSection.landingScreenshot);
  }
  nav.currentState!.push(
    buildMockScenarioRoute(nav.currentContext!, scenario)!,
  );
  // Activity dots keep animating while the sessions run.
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pump(const Duration(seconds: 1));
  await tester.pump();
}

void main() {
  testWidgets(
    'Home shows three local bot stories and a collapsed worker group',
    (tester) async {
      await _open(tester, 'Self-Hosted Agents');
      expect(find.byType(HomeContent), findsOneWidget);
      final stories = tester.element(_key('bot_stories')).read<BotCubit>();
      expect(stories.state.bot('mugi')!.unread, isNotNull);
      expect(stories.state.bot('release')!.busy, isTrue);
      expect(stories.state.bot('ops')!.busy, isFalse);
      for (final bot in stories.state.bots) {
        expect(_key('bot_story_${bot.id}'), findsOneWidget);
        final artwork = await tester.runAsync(() => stories.artwork(bot));
        expect(artwork!.bytes.take(4), [137, 80, 78, 71]);
      }
      final card = tester.widget<WorkerGroupCard>(find.byType(WorkerGroupCard));
      expect(card.expanded, isFalse);
      expect(card.group.parent!.name, 'Checkout Redesign');
      expect(
        card.group.workers.map((w) => w.provider),
        unorderedEquals(['codex', 'claude', 'antigravity']),
      );
      for (final worker in card.group.workers) {
        expect(_key('worker_pill_${worker.id}'), findsOneWidget);
      }
      expect(find.text('API Rate Limits'), findsOneWidget);
      expect(find.text('UI Polish'), findsOneWidget);
      await tester.tap(_key('bot_story_call'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(_key('bot_target_${card.group.parent!.id}'), findsOneWidget);
    },
  );

  testWidgets('LP Bot Chat opens Mugi’s worktree request and report', (
    tester,
  ) async {
    await _open(tester, 'LP Bot Chat');
    expect(find.byType(BotChatScreen), findsOneWidget);
    final card = tester.widget<BotRequestCard>(find.byType(BotRequestCard));
    expect(card.thread.bot.name, 'Mugi');
    expect(card.thread.bot.projectIds, ['web-store', 'api-server']);
    expect(card.operation.kind, 'start');
    expect(card.operation.action['useWorktree'], isTrue);
    expect(card.operation.target!.provider, 'claude');
    expect(card.operation.status, 'reply');
    expect(_key('bot_item_qa-report'), findsOneWidget);
    expect(_key('bot_original_checkout-qa'), findsOneWidget);
    expect(FrostedComposer.of(tester.element(_key('bot_chat_input'))), isTrue);
  });

  testWidgets('LP Session Messaging links the peer, worker, reply and inbox', (
    tester,
  ) async {
    await _open(tester, 'LP Session Messaging');
    expect(find.byType(CodexSessionScreen), findsOneWidget);
    final user = tester.widgetList<UserBubble>(find.byType(UserBubble));
    expect(user.any((b) => b.text.contains('@UI Polish')), isTrue);
    final cards = tester.widgetList<SessionToolCard>(
      find.byType(SessionToolCard),
    );
    expect(
      cards.map((c) => c.name),
      unorderedEquals([sessionStartWorkerToolName, sessionSendToolName]),
    );
    final start = cards.singleWhere(
      (c) => c.name == sessionStartWorkerToolName,
    );
    expect(start.input['provider'], 'claude');
    expect(start.input['use_worktree'], isTrue);
    expect(find.text('Sent to UI Polish'), findsOneWidget);
    expect(find.byType(SessionMessageBubble), findsOneWidget);
    expect(find.text('Reply from API Contract Tests'), findsOneWidget);
    final links = AutoRouter.of(
      tester.element(find.byType(SessionMessageBubble)),
    ).root;
    for (final label in [
      'Started API Contract Tests',
      'Sent to UI Polish',
      'Reply from API Contract Tests',
    ]) {
      await tester.tap(find.text(label));
      await tester.pump();
      expect(links.stack, isEmpty);
    }

    final field = _key('message_input');
    final context = tester.element(field);
    final controller =
        tester.widget<TextField>(field).controller!
            as ComposerTextEditingController;
    final span = controller.buildTextSpan(
      context: context,
      withComposing: false,
    );
    final mention = span.children!.whereType<TextSpan>().singleWhere(
      (s) => s.text == '@UI Polish',
    );
    expect(
      mention.style!.color,
      providerStyleFor(context, Provider.antigravity).foreground,
    );
    expect(_key('session_inbox_steer_all_button'), findsOneWidget);
    final bar = tester.widget<SessionInboxBar>(find.byType(SessionInboxBar));
    expect(bar.inbox.items.single.senderName, 'UI Polish');
    final session = tester.widget<CodexSessionScreen>(
      find.byType(CodexSessionScreen),
    );
    Navigator.of(context).pop();
    await tester.pumpAndSettle();
    final drafts = DraftService(await SharedPreferences.getInstance());
    expect(drafts.getDraft(session.sessionId), isNull);
  });

  for (final scenario in [
    'Dark Workspace',
    'Self-Hosted Agents',
    'LP Bot Chat',
    'LP Session Messaging',
  ]) {
    testWidgets(
      'iPad $scenario places the conversation between sessions and Git',
      (tester) async {
        await _open(tester, scenario, ipad: true);
        final chat = find.byType(
          scenario == 'LP Bot Chat' ? BotChatScreen : CodexSessionScreen,
        );
        expect(_key('bot_stories'), findsOneWidget);
        final group = tester.widget<WorkerGroupCard>(
          find.byType(WorkerGroupCard),
        );
        expect(group.expanded, isTrue);
        expect(
          tester.getRect(find.byType(HomeContent)).right,
          lessThanOrEqualTo(tester.getRect(chat).left),
        );
        expect(
          tester.getRect(chat).right,
          lessThanOrEqualTo(tester.getRect(find.byType(GitScreen)).left),
        );
        expect(find.text('feat/pay-v2'), findsWidgets);
        if (scenario == 'Dark Workspace') {
          final context = tester.element(chat);
          final settings = context.read<SettingsCubit>();
          expect(settings.state.themeMode, ThemeMode.dark);
          await tester.tap(_key('session_inbox_open_button'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 500));
          expect(find.text('Reply from UI Polish'), findsOneWidget);
          Navigator.of(context).popUntil((route) => route.isFirst);
          await tester.pumpAndSettle();
          expect(settings.state.themeMode, ThemeMode.system);
        }
      },
    );
  }
}
