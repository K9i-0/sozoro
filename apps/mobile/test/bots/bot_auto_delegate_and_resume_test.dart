import 'package:ccpocket/features/bots/bot_models.dart';
import 'package:ccpocket/features/bots/bot_requests.dart';
import 'package:ccpocket/features/bots/bot_ui.dart';
import 'package:ccpocket/features/bots/state/bot_cubit.dart';
import 'package:ccpocket/features/bots/state/bot_state.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/services/bridge_service.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeBridge extends BridgeService {
  _FakeBridge({this.connected = true});
  bool connected;

  @override
  bool get isConnected => connected;

  @override
  void send(ClientMessage message) {}
}

class _SpyBotCubit extends BotCubit {
  _SpyBotCubit(
    super.bridge,
    super.prefs,
    super.capabilities, {
    required BotState initial,
  }) {
    emit(initial);
  }

  final List<Map<String, dynamic>> sentOps = [];
  final List<Map<String, dynamic>> executedOps = [];

  @override
  Future<BotJson> send(String op, {String? id, BotJson args = const {}}) async {
    sentOps.add({'op': op, 'id': id, ...args});
    return {};
  }

  @override
  Future<void> execute(
    String id,
    String operationId,
    BotJson action, {
    BotJson? expected,
  }) async {
    executedOps.add({
      'id': id,
      'operationId': operationId,
      'action': action,
      'expected': expected,
    });
  }
}

const _botJson = <String, dynamic>{
  'id': 'bot-1',
  'version': 1,
  'name': 'Sozoro Dev',
  'provider': 'codex',
  'projectIds': ['proj-1'],
};

const _projectJson = <String, dynamic>{
  'id': 'proj-1',
  'name': 'Sozoro',
  'roots': ['/workspace/sozoro'],
};

Widget _wrap({
  required BotCubit cubit,
  required BridgeService bridge,
  required Widget child,
}) {
  return MultiBlocProvider(
    providers: [BlocProvider<BotCubit>.value(value: cubit)],
    child: MaterialApp(
      theme: AppTheme.lightTheme,
      locale: const Locale('ja'),
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: SingleChildScrollView(child: child)),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('BotOperation parses auto/resume/restart metadata and stays compatible with legacy payloads', () {
    final legacy = BotOperation({
      'id': 'legacy-1',
      'status': 'sent',
      'createdAt': 1,
      'updatedAt': 2,
      'action': {
        'kind': 'start',
        'projectId': 'proj-1',
        'provider': 'codex',
        'prompt': 'Work',
        'useWorktree': true,
      },
    });
    expect(legacy.isAuto, isFalse);
    expect(legacy.isInterruptedByRestart, isFalse);
    expect(legacy.reconnected, isFalse);

    final modern = BotOperation({
      'id': 'resume-1',
      'status': 'unknown',
      'createdAt': 10,
      'updatedAt': 20,
      'executionMode': 'auto',
      'interruptedReason': 'bridge_restart',
      'reconnected': true,
      'action': {
        'kind': 'resume',
        'projectId': 'proj-1',
        'provider': 'antigravity',
        'conversationId': 'conv-1',
      },
    });
    expect(modern.isAuto, isTrue);
    expect(modern.isInterruptedByRestart, isTrue);
    expect(modern.reconnected, isTrue);
    expect(modern.kind, 'resume');
  });

  test('BotCubit enables canAutoDelegate and canResume only when Bridge advertises capabilities', () async {
    final prefs = await SharedPreferences.getInstance();
    final bridge = _FakeBridge();
    addTearDown(bridge.dispose);

    // Legacy Bridge without new capabilities
    final legacyCubit = BotCubit(bridge, prefs, () => {'bots_v1'});
    addTearDown(legacyCubit.close);
    expect(legacyCubit.state.supported, isTrue);
    expect(legacyCubit.state.canAutoDelegate, isFalse);
    expect(legacyCubit.state.canResume, isFalse);

    // Modern Bridge with new capabilities
    final modernCubit = BotCubit(
      bridge,
      prefs,
      () => {'bots_v1', 'bot_auto_delegate_v1', 'bot_resume_v1'},
    );
    addTearDown(modernCubit.close);
    expect(modernCubit.state.canAutoDelegate, isTrue);
    expect(modernCubit.state.canResume, isTrue);
  });

  testWidgets(
    'approval previews selected images without resending their bytes',
    (tester) async {
      final prefs = await SharedPreferences.getInstance();
      final bridge = _FakeBridge(connected: false);
      addTearDown(bridge.dispose);
      final thread = BotThread({'bot': _botJson});
      final cubit = _SpyBotCubit(
        bridge,
        prefs,
        () => {'bots_v1'},
        initial: BotState(
          display: BotDisplay.stories,
          supported: true,
          loaded: true,
          bots: [thread.bot],
          projects: [BotProject(_projectJson)],
          threads: {'bot-1': thread},
        ),
      );
      addTearDown(cubit.close);
      final op = BotOperation({
        'id': 'pictures',
        'createdAt': 100,
        'updatedAt': 100,
        'status': 'proposed',
        'projectName': 'Sozoro',
        'roots': ['/workspace/sozoro'],
        'action': {
          'kind': 'start',
          'projectId': 'proj-1',
          'provider': 'codex',
          'prompt': 'Review the sketches',
          'useWorktree': false,
        },
        'imageCount': 2,
        'imagePreviews': [
          'UklGRkwAAABXRUJQVlA4IEAAAABwAwCdASoYABgAPm00lkekIyIhKAgAgA2JZQDKLoB+AABBlBAA/vCbQ//ILlhdcjX/8gP+QH/ID/+PfYwoMAAA',
          'UklGRkgAAABXRUJQVlA4IDwAAAAQAwCdASoYABgAPm00lkekIyIhKAgAgA2JZQB2AACAoKAA/vkd2//+QH/+QH/+QH/8gP/+IXeyAwAAAAA=',
        ],
      });
      await tester.pumpWidget(
        _wrap(
          cubit: cubit,
          bridge: bridge,
          child: SizedBox(
            width: 320,
            child: BotRequestCard(thread: thread, operation: op, jump: (_) {}),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('添付画像 (2)'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('bot_forward_images_pictures')),
          matching: find.byType(Image),
        ),
        findsNWidgets(2),
      );
      await tester.tap(find.byKey(const ValueKey('bot_approve_pictures')));
      await tester.pumpAndSettle();
      expect(cubit.executedOps.single['action'], op.action);
      expect(op.action.containsKey('imagePreviews'), isFalse);
      expect(cubit.executedOps.single['expected'], {'imageCount': 2});
    },
  );

  testWidgets(
    'Auto-executed card omits approval buttons, shows Auto badge & Stop control; proposed card keeps approval buttons',
    (tester) async {
      final prefs = await SharedPreferences.getInstance();
      final bridge = _FakeBridge(connected: false);
      addTearDown(bridge.dispose);

      final liveTarget = <String, dynamic>{
        'sessionId': 'live-1',
        'conversationId': 'conv-1',
        'name': 'Worker 1',
        'checkedAt': 100,
        'provider': 'codex',
        'projectId': 'proj-1',
        'projectName': 'Sozoro',
        'status': 'running',
        'owned': true,
        'canSend': true,
      };
      final autoOp = BotOperation({
        'id': 'op-auto',
        'status': 'sent',
        'executionMode': 'auto',
        'live': true,
        'target': liveTarget,
        'createdAt': 100,
        'updatedAt': 101,
        'roots': ['/workspace/sozoro'],
        'action': {
          'kind': 'start',
          'projectId': 'proj-1',
          'provider': 'codex',
          'prompt': 'Fix restart UX',
          'useWorktree': true,
        },
      });
      final proposedStop = BotOperation({
        'id': 'op-stop',
        'status': 'proposed',
        'target': liveTarget,
        'live': true,
        'createdAt': 102,
        'updatedAt': 102,
        'expiresAt': DateTime.now().millisecondsSinceEpoch + 60000,
        'action': {'kind': 'stop', 'targetId': 'live-1'},
      });

      final thread = BotThread({
        'bot': _botJson,
        'targets': [liveTarget],
        'messages': const [],
        'operations': const [],
      });
      final cubit = _SpyBotCubit(
        bridge,
        prefs,
        () => {'bots_v1', 'bot_auto_delegate_v1', 'bot_resume_v1'},
        initial: BotState(
          display: BotDisplay.stories,
          supported: true,
          canAutoDelegate: true,
          canResume: true,
          loaded: true,
          bots: [BotProfile(_botJson)],
          projects: [BotProject(_projectJson)],
          threads: {'bot-1': thread},
        ),
      );
      addTearDown(cubit.close);

      await tester.pumpWidget(
        _wrap(
          cubit: cubit,
          bridge: bridge,
          child: Column(
            children: [
              BotRequestCard(thread: thread, operation: autoOp, jump: (_) {}),
              BotRequestCard(
                thread: thread,
                operation: proposedStop,
                jump: (_) {},
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Auto-executed start card has Auto badge and NO approval buttons
      expect(
        find.byKey(const ValueKey('bot_auto_badge_op-auto')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('bot_approve_op-auto')), findsNothing);
      expect(find.byKey(const ValueKey('bot_stop_op-auto')), findsOneWidget);

      // Proposed destructive stop card STILL has approval & cancel buttons
      expect(find.byKey(const ValueKey('bot_approve_op-stop')), findsOneWidget);
      expect(find.byKey(const ValueKey('bot_cancel_op-stop')), findsOneWidget);

      // Tapping direct Stop opens confirm dialog and dispatches stop execute
      await tester.tap(find.byKey(const ValueKey('bot_stop_op-auto')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('bot_confirm')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('bot_confirm')));
      await tester.pumpAndSettle();
      expect(cubit.executedOps, hasLength(1));
      expect(cubit.executedOps.first['action'], {
        'kind': 'stop',
        'targetId': 'live-1',
      });
    },
  );

  testWidgets(
    'Interrupted restart card shows restart notice and Resume action only when Bridge supports bot_resume_v1, and starting card supports Cancel',
    (tester) async {
      final prefs = await SharedPreferences.getInstance();
      final bridge = _FakeBridge(connected: false);
      addTearDown(bridge.dispose);

      final interruptedOp = BotOperation({
        'id': 'op-int',
        'status': 'unknown',
        'interruptedReason': 'bridge_restart',
        'live': false,
        'createdAt': 100,
        'updatedAt': 200,
        'roots': ['/workspace/sozoro'],
        'projectName': 'Sozoro',
        'target': {
          'sessionId': 'gone-1',
          'conversationId': 'conv-agy-1',
          'name': 'Research',
          'checkedAt': 200,
          'provider': 'antigravity',
          'projectId': 'proj-1',
          'projectName': 'Sozoro',
        },
        'action': {
          'kind': 'start',
          'projectId': 'proj-1',
          'provider': 'antigravity',
          'prompt': 'Investigate features',
          'useWorktree': true,
        },
      });
      final startingOp = BotOperation({
        'id': 'op-starting',
        'status': 'starting',
        'executionMode': 'auto',
        'live': false,
        'createdAt': 210,
        'updatedAt': 210,
        'roots': ['/workspace/sozoro'],
        'projectName': 'Sozoro',
        'action': {
          'kind': 'resume',
          'projectId': 'proj-1',
          'provider': 'antigravity',
          'conversationId': 'conv-agy-1',
        },
      });

      final thread = BotThread({
        'bot': _botJson,
        'targets': const [],
        'messages': const [],
        'operations': const [],
      });

      // 1. Modern Bridge: shows restart label, Resume button, and Starting Cancel button
      final cubit = _SpyBotCubit(
        bridge,
        prefs,
        () => {'bots_v1', 'bot_auto_delegate_v1', 'bot_resume_v1'},
        initial: BotState(
          display: BotDisplay.stories,
          supported: true,
          canAutoDelegate: true,
          canResume: true,
          loaded: true,
          bots: [BotProfile(_botJson)],
          projects: [BotProject(_projectJson)],
          threads: {'bot-1': thread},
        ),
      );
      addTearDown(cubit.close);

      await tester.pumpWidget(
        _wrap(
          cubit: cubit,
          bridge: bridge,
          child: Column(
            children: [
              BotRequestCard(
                thread: thread,
                operation: interruptedOp,
                jump: (_) {},
              ),
              BotRequestCard(
                thread: thread,
                operation: startingOp,
                jump: (_) {},
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('Bridge の再起動により中断'), findsOneWidget);
      expect(find.byKey(const ValueKey('bot_resume_op-int')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('bot_cancel_starting_op-starting')),
        findsOneWidget,
      );

      // Tap Resume -> executes resume with exact conversationId and sourceOperationId
      await tester.tap(find.byKey(const ValueKey('bot_resume_op-int')));
      await tester.pumpAndSettle();
      expect(cubit.executedOps.last['action'], {
        'kind': 'resume',
        'projectId': 'proj-1',
        'provider': 'antigravity',
        'conversationId': 'conv-agy-1',
        'sourceOperationId': 'op-int',
      });

      // Tap Cancel on starting op -> sends cancel
      await tester.tap(
        find.byKey(const ValueKey('bot_cancel_starting_op-starting')),
      );
      await tester.pumpAndSettle();
      expect(cubit.sentOps.last, {
        'op': 'cancel',
        'id': 'bot-1',
        'operationId': 'op-starting',
      });

      // 2. Legacy Bridge: Resume & Starting Cancel buttons are hidden
      cubit.emit(
        cubit.state.copyWith(canAutoDelegate: false, canResume: false),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('bot_resume_op-int')), findsNothing);
      expect(
        find.byKey(const ValueKey('bot_cancel_starting_op-starting')),
        findsNothing,
      );
    },
  );

  testWidgets('botError maps new resume and delegation error codes cleanly', (
    tester,
  ) async {
    late AppLocalizations l;
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ja'),
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) {
            l = AppLocalizations.of(context);
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    expect(botError(l, 'already_completed'), l.botAlreadyCompleted);
    expect(botError(l, 'awaiting_reply'), l.botRequestNotSent);
    expect(l.botRequestNotSent, isNot(l.botSent));
    expect(botError(l, 'resume_unavailable'), l.botResumeFailed);
    expect(botError(l, 'codex_thread_writer_conflict'), l.botResumeFailed);
    expect(botError(l, 'workspace_missing'), l.botResumeFailed);
    expect(botError(l, 'workspace_busy'), l.botBusyError);
    expect(botError(l, 'auto_start_rate_limit'), l.botLimit);
  });
}
