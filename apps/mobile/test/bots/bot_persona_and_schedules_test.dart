import 'package:ccpocket/features/bots/bot_chat.dart';
import 'package:ccpocket/features/bots/bot_client.dart';
import 'package:ccpocket/features/bots/bot_editor.dart';
import 'package:ccpocket/features/bots/bot_models.dart';
import 'package:ccpocket/features/bots/bot_schedules.dart';
import 'package:ccpocket/features/bots/state/bot_cubit.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/l10n/app_localizations_en.dart';
import 'package:ccpocket/l10n/app_localizations_ja.dart';
import 'package:ccpocket/services/bridge_service.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _bot = <String, dynamic>{
  'id': 'bot',
  'version': 1,
  'name': 'Mugi',
  'provider': 'codex',
  'persona': '語尾はやわらかく、結論から簡潔に伝える。',
  'projectIds': ['project', 'other'],
  'scheduleCount': 1,
  'watchCount': 1,
};

const _worker = <String, dynamic>{
  'sessionId': 'worker',
  'conversationId': 'thread',
  'name': 'Review',
  'checkedAt': 1,
  'provider': 'codex',
  'projectId': 'project',
  'projectName': 'App',
  'owned': true,
  'canSend': true,
  'status': 'idle',
};

BotJson _sampleScheduleJson({
  String id = 'sched-1',
  int version = 2,
  String state = 'active',
  String name = 'Morning PR check',
  String? projectId = 'project',
  int consecutiveFailures = 0,
  String? error,
  BotJson? timing,
  BotJson? run,
}) => {
  'id': id,
  'version': version,
  'state': state,
  'nextAt': DateTime(2027, 1, 15, 9, 0).millisecondsSinceEpoch,
  'lastRun': DateTime(2027, 1, 14, 9, 0).millisecondsSinceEpoch,
  'consecutiveFailures': consecutiveFailures,
  'pending': false,
  'error': ?error,
  'roots': ['/root/app'],
  'spec': {
    'name': name,
    'projectId': ?projectId,
    'timeZone': 'Asia/Tokyo',
    'timing':
        timing ??
        {
          'kind': 'weekly',
          'days': [1, 2, 3, 4, 5],
          'times': ['09:00', '18:00'],
        },
    'run':
        run ??
        {
          'kind': 'script',
          'runtime': 'bash',
          'script': 'gh pr list --state open',
          'prompt': 'Summarize open PRs',
          'trigger': 'on_output',
        },
  },
};

class _TestBotCubit extends BotCubit {
  _TestBotCubit(BridgeService bridge, SharedPreferences prefs)
    : super(bridge, prefs, () => const {});

  final List<BotJson> commands = [];
  BotJson dryRunResponse = const {
    'ok': true,
    'exitCode': 0,
    'stdout': 'PR #42 Open\n',
    'stderr': '',
    'durationMs': 125,
    'truncated': false,
  };
  String? failWith;

  void show(
    BotThread thread, {
    bool canSetPersona = true,
    bool canSchedule = true,
    bool canWatch = true,
  }) {
    emit(
      state.copyWith(
        loaded: true,
        supported: true,
        canCall: true,
        canWatch: canWatch,
        canSetEffort: true,
        canSetPersona: canSetPersona,
        canSchedule: canSchedule,
        display: BotDisplay.stories,
        bots: [thread.bot],
        threads: {thread.bot.id: thread},
        projects: [
          BotProject({
            'id': 'project',
            'name': 'App',
            'roots': ['/root/app'],
          }),
          BotProject({
            'id': 'other',
            'name': 'Backend',
            'roots': ['/root/backend'],
          }),
        ],
      ),
    );
  }

  @override
  Future<void> load(String id) async {}

  @override
  Future<void> refresh() async {}

  @override
  Future<BotJson> send(String op, {String? id, BotJson args = const {}}) async {
    commands.add({'op': op, 'botId': ?id, ...args});
    if (failWith != null) throw BotException(failWith!);
    if (op == 'dryRunSchedule') return dryRunResponse;
    if (op == 'create' || op == 'update') return {'bot': _bot};
    return {};
  }
}

Finder _key(String value) => find.byKey(ValueKey(value));

Widget _wrapApp(
  _TestBotCubit cubit,
  BridgeService bridge,
  Widget child, {
  Locale locale = const Locale('ja'),
}) => RepositoryProvider<BridgeService>.value(
  value: bridge,
  child: BlocProvider<BotCubit>.value(
    value: cubit,
    child: MaterialApp(
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: locale,
      theme: AppTheme.darkTheme,
      home: child,
    ),
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Schedule models & formatters', () {
    test('ScheduleSpec serializes strict JSON without null optional keys', () {
      const spec = ScheduleSpec(
        name: 'Nightly check',
        projectId: null,
        timeZone: 'Asia/Tokyo',
        timing: IntervalScheduleTiming(everyMinutes: 60),
        run: ScriptScheduleRun(
          runtime: 'node',
          script: 'console.log("ok")',
          prompt: '   ',
          trigger: 'on_alert',
        ),
      );
      final json = spec.toJson();
      expect(json.containsKey('projectId'), isFalse);
      final timing = json['timing'] as BotJson;
      expect(timing.containsKey('startAt'), isFalse);
      expect(timing, {'kind': 'interval', 'everyMinutes': 60});
      final run = json['run'] as BotJson;
      expect(run.containsKey('prompt'), isFalse);
      expect(run.containsKey('timeoutSec'), isFalse);
      expect(run, {
        'kind': 'script',
        'runtime': 'node',
        'script': 'console.log("ok")',
        'trigger': 'on_alert',
      });
    });

    test('formatScheduleTiming formats weekly, monthly, interval and once', () {
      final ja = AppLocalizationsJa();
      final en = AppLocalizationsEn();

      const weekdays = WeeklyScheduleTiming(
        days: [1, 2, 3, 4, 5],
        times: ['09:00', '18:00'],
      );
      expect(
        formatScheduleTiming(ja, weekdays, timeZone: 'Asia/Tokyo'),
        '毎週 平日 09:00, 18:00 (Asia/Tokyo)',
      );
      expect(
        formatScheduleTiming(en, weekdays, timeZone: 'Asia/Tokyo'),
        'Weekly Weekdays 09:00, 18:00 (Asia/Tokyo)',
      );

      const daily = WeeklyScheduleTiming(
        days: [0, 1, 2, 3, 4, 5, 6],
        times: ['08:30'],
      );
      expect(formatScheduleTiming(ja, daily), '毎日 08:30');
      expect(formatScheduleTiming(en, daily), 'Every day 08:30');

      const monthEnd = MonthlyScheduleTiming(dayOfMonth: -1, times: ['17:00']);
      expect(formatScheduleTiming(ja, monthEnd), '毎月 月末 17:00');
      expect(formatScheduleTiming(en, monthEnd), 'Monthly Month end 17:00');

      const hourly = IntervalScheduleTiming(everyMinutes: 120);
      expect(formatScheduleTiming(ja, hourly), '2時間ごと');
      expect(formatScheduleTiming(en, hourly), 'Every 2 hr');

      const mins = IntervalScheduleTiming(everyMinutes: 45);
      expect(formatScheduleTiming(ja, mins), '45分ごと');
    });
  });

  group('Bot Persona UI', () {
    late BridgeService bridge;
    late _TestBotCubit cubit;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      bridge = BridgeService();
      cubit = _TestBotCubit(bridge, await SharedPreferences.getInstance());
    });

    tearDown(() async {
      await cubit.close();
      bridge.dispose();
    });

    testWidgets(
      'BotEditor shows Persona field when canSetPersona is true, focuses on showPersona, and sends persona in config',
      (tester) async {
        final thread = BotThread({'bot': _bot});
        cubit.show(thread, canSetPersona: true);

        await tester.pumpWidget(
          _wrapApp(
            cubit,
            bridge,
            BotEditor(bot: thread.bot, showPersona: true),
          ),
        );
        await tester.pumpAndSettle();

        final fieldFinder = _key('bot_persona');
        expect(fieldFinder, findsOneWidget);
        final field = tester.widget<TextField>(fieldFinder);
        expect(field.controller?.text, '語尾はやわらかく、結論から簡潔に伝える。');
        expect(field.focusNode?.hasFocus, isTrue);

        await tester.enterText(fieldFinder, '一人称は「私」。関西弁で話す。');
        await tester.pump();
        await tester.tap(_key('bot_save'));
        await tester.pumpAndSettle();

        final update = cubit.commands.firstWhere((c) => c['op'] == 'update');
        expect((update['config'] as BotJson)['persona'], '一人称は「私」。関西弁で話す。');
      },
    );

    testWidgets(
      'BotEditor hides Persona field and omits persona when connected to an older Bridge',
      (tester) async {
        final thread = BotThread({'bot': _bot});
        cubit.show(thread, canSetPersona: false);

        await tester.pumpWidget(
          _wrapApp(cubit, bridge, BotEditor(bot: thread.bot)),
        );
        await tester.pumpAndSettle();

        expect(_key('bot_persona'), findsNothing);
        await tester.tap(_key('bot_save'));
        await tester.pumpAndSettle();

        final update = cubit.commands.firstWhere((c) => c['op'] == 'update');
        expect((update['config'] as BotJson).containsKey('persona'), isFalse);
      },
    );

    testWidgets(
      'BotChat renders distinct persona-updated chip alongside memory chip and opens editor focused to persona',
      (tester) async {
        final thread = BotThread({
          'bot': {
            ..._bot,
            'notes': [
              {'id': 'n1', 'text': 'Use Riverpod', 'projectId': 'project'},
            ],
          },
          'messages': [
            {
              'id': 'm1',
              'at': 10,
              'role': 'assistant',
              'text': '了解しました！',
              'remembered': ['persona', 'n1'],
            },
          ],
        });
        cubit.show(thread, canSetPersona: true);

        await tester.pumpWidget(
          _wrapApp(cubit, bridge, BotChatScreen(id: 'bot', onBack: () {})),
        );
        await tester.pumpAndSettle();

        expect(_key('bot_remembered_persona_m1'), findsOneWidget);
        expect(find.text('人格を更新しました'), findsOneWidget);
        expect(_key('bot_remembered_m1'), findsOneWidget);
        expect(find.text('記憶を更新しました'), findsOneWidget);

        await tester.tap(_key('bot_remembered_persona_m1'));
        await tester.pumpAndSettle();

        expect(_key('bot_persona'), findsOneWidget);
        final field = tester.widget<TextField>(_key('bot_persona'));
        expect(field.focusNode?.hasFocus, isTrue);
      },
    );
  });

  group('Chat Composer Schedule Mode & Proposal Card', () {
    late BridgeService bridge;
    late _TestBotCubit cubit;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      bridge = BridgeService();
      cubit = _TestBotCubit(bridge, await SharedPreferences.getInstance());
    });

    tearDown(() async {
      await cubit.close();
      bridge.dispose();
    });

    testWidgets(
      'Schedule Mode persists across sends, is mutually exclusive with Instruction Mode, and clears on close',
      (tester) async {
        final thread = BotThread({
          'bot': _bot,
          'targets': [_worker],
          'schedules': [_sampleScheduleJson()],
        });
        cubit.show(thread, canSchedule: true);

        await tester.pumpWidget(
          _wrapApp(cubit, bridge, BotChatScreen(id: 'bot', onBack: () {})),
        );
        await tester.pumpAndSettle();

        expect(_key('bot_schedule_bar'), findsNothing);
        expect(_key('bot_schedule_mode_button'), findsOneWidget);

        // Open schedule picker and choose Create new schedule.
        await tester.tap(_key('bot_schedule_mode_button'));
        await tester.pumpAndSettle();
        expect(_key('bot_schedule_pick_new'), findsOneWidget);
        expect(_key('bot_schedule_pick_sched-1'), findsOneWidget);

        await tester.tap(_key('bot_schedule_pick_new'));
        await tester.pumpAndSettle();

        expect(_key('bot_schedule_bar'), findsOneWidget);
        expect(find.text('新規スケジュール'), findsOneWidget);

        // Turn 1: sends scheduleContext: {mode: create} and stays in Schedule Mode.
        await tester.enterText(_key('bot_chat_input'), '平日9時にPR確認して');
        await tester.pump();
        await tester.tap(_key('bot_send'));
        await tester.pumpAndSettle();

        expect(cubit.commands, hasLength(1));
        expect(cubit.commands.last['op'], 'chat');
        expect(cubit.commands.last['scheduleContext'], {'mode': 'create'});
        expect(_key('bot_schedule_bar'), findsOneWidget);

        // Turn 2: still in Schedule Mode!
        await tester.enterText(_key('bot_chat_input'), '18時も追加して');
        await tester.pump();
        await tester.tap(_key('bot_send'));
        await tester.pumpAndSettle();

        expect(cubit.commands, hasLength(2));
        expect(cubit.commands.last['scheduleContext'], {'mode': 'create'});
        expect(_key('bot_schedule_bar'), findsOneWidget);

        // Switch target via bar to edit existing schedule.
        await tester.tap(_key('bot_schedule_bar'));
        await tester.pumpAndSettle();
        await tester.tap(_key('bot_schedule_pick_sched-1'));
        await tester.pumpAndSettle();
        expect(find.text('編集: Morning PR check'), findsOneWidget);

        await tester.enterText(_key('bot_chat_input'), '金曜を外して');
        await tester.pump();
        await tester.tap(_key('bot_send'));
        await tester.pumpAndSettle();
        expect(cubit.commands.last['scheduleContext'], {
          'mode': 'edit',
          'scheduleId': 'sched-1',
        });

        // Entering Instruction Mode clears Schedule Mode (mutually exclusive).
        await tester.tap(_key('bot_delegate'));
        await tester.pumpAndSettle();
        await tester.tap(_key('bot_execute'));
        await tester.pumpAndSettle();
        expect(_key('bot_instruction_bar'), findsOneWidget);
        expect(_key('bot_schedule_bar'), findsNothing);

        // Entering Schedule Mode clears Instruction Mode.
        await tester.tap(_key('bot_schedule_mode_button'));
        await tester.pumpAndSettle();
        await tester.tap(_key('bot_schedule_pick_new'));
        await tester.pumpAndSettle();
        expect(_key('bot_instruction_bar'), findsNothing);
        expect(_key('bot_schedule_bar'), findsOneWidget);

        // Clear button exits Schedule Mode and next chat omits scheduleContext.
        await tester.tap(_key('bot_schedule_clear'));
        await tester.pumpAndSettle();
        expect(_key('bot_schedule_bar'), findsNothing);

        await tester.enterText(_key('bot_chat_input'), '普通の相談');
        await tester.pump();
        await tester.tap(_key('bot_send'));
        await tester.pumpAndSettle();
        expect(cubit.commands.last.containsKey('scheduleContext'), isFalse);
      },
    );

    testWidgets('Only a successful automatic save closes Schedule Mode', (
      tester,
    ) async {
      void show(String status) => cubit.show(
        BotThread({
          'bot': _bot,
          'operations': [
            {
              'id': status == 'failure' ? 'failed' : 'saved',
              'status': status,
              'executionMode': 'auto',
              'createdAt': 100,
              'updatedAt': 101,
              'action': {
                'kind': 'schedule',
                'schedule': _sampleScheduleJson()['spec'],
              },
            },
          ],
        }),
      );
      cubit.show(BotThread({'bot': _bot}));
      await tester.pumpWidget(
        _wrapApp(cubit, bridge, BotChatScreen(id: 'bot', onBack: () {})),
      );
      await tester.pumpAndSettle();
      await tester.tap(_key('bot_schedule_mode_button'));
      await tester.pumpAndSettle();
      await tester.tap(_key('bot_schedule_pick_new'));
      await tester.pumpAndSettle();
      for (final status in ['failure', 'starting']) {
        show(status);
        await tester.pumpAndSettle();
        expect(_key('bot_schedule_bar'), findsOneWidget);
      }
      show('done');
      await tester.pumpAndSettle();
      expect(_key('bot_schedule_bar'), findsNothing);
      expect(_key('bot_approve_saved'), findsNothing);
    });

    testWidgets(
      'Schedule proposal card renders details, runs Dry Run, sends error to composer, and auto-clears Schedule Mode on approve',
      (tester) async {
        final spec = {
          'name': 'PR Digest',
          'projectId': 'project',
          'timeZone': 'Asia/Tokyo',
          'timing': {
            'kind': 'weekly',
            'days': [1, 2, 3, 4, 5],
            'times': ['09:00', '18:00'],
          },
          'run': {
            'kind': 'script',
            'runtime': 'bash',
            'script': 'gh pr list --state open',
            'prompt': 'Report open PRs cleanly',
            'trigger': 'on_output',
          },
        };
        final thread = BotThread({
          'bot': {..._bot, 'provider': 'antigravity'},
          'operations': [
            {
              'id': 'op-sched',
              'providerReview': true,
              'status': 'proposed',
              'createdAt': 100,
              'updatedAt': 100,
              'roots': ['/root/app'],
              'projectName': 'App',
              'action': {'kind': 'schedule', 'schedule': spec},
            },
          ],
        });
        cubit.show(thread, canSchedule: true);

        await tester.pumpWidget(
          _wrapApp(cubit, bridge, BotChatScreen(id: 'bot', onBack: () {})),
        );
        await tester.pumpAndSettle();

        // Enter Schedule Mode (create) first so we can verify auto-clear on approve.
        await tester.tap(_key('bot_schedule_mode_button'));
        await tester.pumpAndSettle();
        await tester.tap(_key('bot_schedule_pick_new'));
        await tester.pumpAndSettle();
        expect(_key('bot_schedule_bar'), findsOneWidget);

        expect(find.textContaining('Antigravity · '), findsOneWidget);
        // Verify proposal card details.
        expect(find.text('PR Digest'), findsOneWidget);
        expect(find.text('毎週 平日 09:00, 18:00 (Asia/Tokyo)'), findsOneWidget);
        expect(find.text('出力あり'), findsOneWidget);
        expect(find.text('bash'), findsOneWidget);
        expect(find.text('gh pr list --state open'), findsOneWidget);

        // Dry Run fails -> displays stderr & exit code & "Send error to Bot" CTA.
        cubit.dryRunResponse = const {
          'ok': false,
          'exitCode': 1,
          'stdout': '',
          'stderr': 'gh: command not found',
          'durationMs': 42,
          'truncated': true,
        };
        await tester.tap(_key('bot_schedule_dry_run_op-sched'));
        await tester.pumpAndSettle();

        expect(cubit.commands.last, {
          'op': 'dryRunSchedule',
          'botId': 'bot',
          'operationId': 'op-sched',
        });
        expect(_key('bot_schedule_dry_run_result_op-sched'), findsOneWidget);
        expect(find.text('gh: command not found'), findsOneWidget);
        expect(find.text('終了コード 1'), findsOneWidget);
        expect(find.text('出力の一部を省略しました'), findsOneWidget);

        // Tap "Send error to Bot to fix" -> populates composer.
        await tester.tap(_key('bot_schedule_send_error_op-sched'));
        await tester.pumpAndSettle();
        final composerField = tester.widget<TextField>(_key('bot_chat_input'));
        expect(
          composerField.controller?.text,
          contains('gh: command not found'),
        );

        // Dry Run succeeds.
        cubit.dryRunResponse = const {
          'ok': true,
          'exitCode': 0,
          'stdout': '2 PRs open',
          'stderr': '',
          'durationMs': 88,
        };
        await Scrollable.ensureVisible(
          tester.element(_key('bot_schedule_dry_run_op-sched')),
          alignment: .5,
        );
        await tester.pumpAndSettle();
        await tester.tap(_key('bot_schedule_dry_run_op-sched'));
        await tester.pumpAndSettle();
        expect(find.text('2 PRs open'), findsOneWidget);
        expect(find.text('成功'), findsOneWidget);

        // Approve proposal -> executes action and auto-clears Schedule Mode!
        await Scrollable.ensureVisible(
          tester.element(_key('bot_approve_op-sched')),
          alignment: .5,
        );
        await tester.pumpAndSettle();
        await tester.tap(_key('bot_approve_op-sched'));
        await tester.pumpAndSettle();
        expect(cubit.commands.last['op'], 'execute');
        expect(cubit.commands.last['operationId'], 'op-sched');
        expect(_key('bot_schedule_bar'), findsNothing);
      },
    );
  });

  group('Schedules Management & Direct Edit Sheet', () {
    late BridgeService bridge;
    late _TestBotCubit cubit;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      bridge = BridgeService();
      cubit = _TestBotCubit(bridge, await SharedPreferences.getInstance());
    });

    tearDown(() async {
      await cubit.close();
      bridge.dispose();
    });

    testWidgets(
      'Empty state CTA and top + button hand off back to chat in Schedule Mode (create)',
      (tester) async {
        cubit.show(BotThread({'bot': _bot, 'schedules': []}));
        await tester.pumpWidget(
          _wrapApp(cubit, bridge, BotChatScreen(id: 'bot', onBack: () {})),
        );
        await tester.pumpAndSettle();

        // Open Schedules from menu -> tap empty state CTA.
        await tester.tap(_key('bot_chat_menu'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('スケジュール (0)'));
        await tester.pumpAndSettle();
        expect(_key('bot_schedule_empty_create'), findsOneWidget);

        await tester.tap(_key('bot_schedule_empty_create'));
        await tester.pumpAndSettle();
        expect(_key('bot_schedule_bar'), findsOneWidget);
        expect(find.text('新規スケジュール'), findsOneWidget);

        // Clear, reopen Schedules, and tap top + button.
        await tester.tap(_key('bot_schedule_clear'));
        await tester.pumpAndSettle();
        await tester.tap(_key('bot_chat_menu'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('スケジュール (0)'));
        await tester.pumpAndSettle();
        await tester.tap(_key('bot_schedule_add'));
        await tester.pumpAndSettle();
        expect(_key('bot_schedule_bar'), findsOneWidget);
      },
    );

    testWidgets(
      'Schedule card ON/OFF toggle pauses/resumes and Edit sheet saves directly, dry runs, and hands off to Bot',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(420, 880));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        cubit.show(
          BotThread({
            'bot': _bot,
            'schedules': [
              _sampleScheduleJson(
                consecutiveFailures: 2,
                error: 'script_failed',
              ),
            ],
          }),
        );
        await tester.pumpWidget(
          _wrapApp(cubit, bridge, BotChatScreen(id: 'bot', onBack: () {})),
        );
        await tester.pumpAndSettle();

        // Open Schedules management screen.
        await tester.tap(_key('bot_chat_menu'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('スケジュール (1)'));
        await tester.pumpAndSettle();

        expect(_key('bot_schedule_sched-1'), findsOneWidget);
        expect(find.text('連続失敗 2回'), findsOneWidget);

        // Toggle OFF -> pauseSchedule.
        await tester.tap(_key('bot_schedule_toggle_sched-1'));
        await tester.pumpAndSettle();
        expect(cubit.commands.last['op'], 'execute');
        expect(cubit.commands.last['action'], {
          'kind': 'pauseSchedule',
          'scheduleId': 'sched-1',
          'version': 2,
        });

        // Update state to paused and toggle ON -> resumeSchedule.
        cubit.show(
          BotThread({
            'bot': _bot,
            'schedules': [_sampleScheduleJson(state: 'paused')],
          }),
        );
        await tester.pumpAndSettle();
        await tester.tap(_key('bot_schedule_toggle_sched-1'));
        await tester.pumpAndSettle();
        expect(cubit.commands.last['action'], {
          'kind': 'resumeSchedule',
          'scheduleId': 'sched-1',
          'version': 2,
        });

        // Open Detail / Edit sheet.
        await tester.tap(_key('bot_schedule_edit_sched-1'));
        await tester.pumpAndSettle();

        // All 7 weekday chips stay on a single crisp row.
        final sunTop = tester.getTopLeft(_key('bot_schedule_day_0')).dy;
        final satTop = tester.getTopLeft(_key('bot_schedule_day_6')).dy;
        expect(satTop, closeTo(sunTop, 1.0));
        expect(
          tester
              .widget<ChoiceChip>(_key('bot_schedule_timing_weekly'))
              .showCheckmark,
          isFalse,
        );

        // Toggle weekday shortcut (週末) and remove one time (18:00).
        await tester.ensureVisible(_key('bot_schedule_shortcut_weekends'));
        await tester.pumpAndSettle();
        await tester.tap(_key('bot_schedule_shortcut_weekends'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(_key('bot_schedule_time_remove_18:00'));
        await tester.pumpAndSettle();
        await tester.tap(_key('bot_schedule_time_remove_18:00'));
        await tester.pumpAndSettle();
        expect(_key('bot_schedule_time_18:00'), findsNothing);
        expect(_key('bot_schedule_time_09:00'), findsOneWidget);

        // Select on_alert trigger.
        await tester.ensureVisible(_key('bot_schedule_trigger_on_alert'));
        await tester.pumpAndSettle();
        await tester.tap(_key('bot_schedule_trigger_on_alert'));
        await tester.pumpAndSettle();

        // Dry run current edited spec directly in editor sheet.
        await tester.ensureVisible(_key('bot_schedule_editor_dry_run'));
        await tester.pumpAndSettle();
        await tester.tap(_key('bot_schedule_editor_dry_run'));
        await tester.pumpAndSettle();
        expect(cubit.commands.last['op'], 'dryRunSchedule');
        expect((cubit.commands.last['spec'] as BotJson)['timing'], {
          'kind': 'weekly',
          'days': [0, 6],
          'times': ['09:00'],
        });
        expect(_key('bot_schedule_editor_dry_run_result'), findsOneWidget);

        // Save directly via execute (NOT propose!).
        await tester.ensureVisible(_key('bot_schedule_save'));
        await tester.pumpAndSettle();
        await tester.tap(_key('bot_schedule_save'));
        await tester.pumpAndSettle();

        final saveCmd = cubit.commands.last;
        expect(saveCmd['op'], 'execute');
        final action = saveCmd['action'] as BotJson;
        expect(action['kind'], 'schedule');
        expect(action['scheduleId'], 'sched-1');
        expect(action['version'], 2);
        final savedSpec = action['schedule'] as BotJson;
        expect(savedSpec['timing'], {
          'kind': 'weekly',
          'days': [0, 6],
          'times': ['09:00'],
        });
        expect((savedSpec['run'] as BotJson)['trigger'], 'on_alert');

        // Reopen Edit sheet and tap "Ask Bot to revise" -> pops to chat in edit mode!
        await tester.tap(_key('bot_schedule_edit_sched-1'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(_key('bot_schedule_ask_bot'));
        await tester.pumpAndSettle();
        await tester.tap(_key('bot_schedule_ask_bot'));
        await tester.pumpAndSettle();

        expect(_key('bot_schedule_bar'), findsOneWidget);
        expect(find.text('編集: Morning PR check'), findsOneWidget);
      },
    );

    testWidgets(
      'Schedule editor supports monthly month-end timing, delete confirmation, and chat schedule failure/report posts',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(420, 880));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        cubit.show(
          BotThread({
            'bot': _bot,
            'schedules': [_sampleScheduleJson()],
            'messages': [
              {
                'id': 'rep-1',
                'at': 100,
                'role': 'watch',
                'scheduleId': 'sched-1',
                'watchId': 'sched-1',
                'text': 'All PRs reviewed.',
              },
              {
                'id': 'fail-1',
                'at': 200,
                'role': 'failure',
                'scheduleId': 'sched-1',
                'watchId': 'sched-1',
                'text': 'script_tampered',
              },
            ],
          }),
        );
        await tester.pumpWidget(
          _wrapApp(cubit, bridge, BotChatScreen(id: 'bot', onBack: () {})),
        );
        await tester.pumpAndSettle();

        // Schedule report and failure posts show schedule name and mapped error.
        expect(find.textContaining('Morning PR check'), findsNWidgets(2));
        expect(find.textContaining('整合性'), findsOneWidget);

        // Open Schedules, switch timing to monthly + month-end (-1), save directly.
        await tester.tap(_key('bot_chat_menu'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('スケジュール (1)'));
        await tester.pumpAndSettle();
        await tester.tap(_key('bot_schedule_edit_sched-1'));
        await tester.pumpAndSettle();

        await tester.tap(_key('bot_schedule_timing_monthly'));
        await tester.pumpAndSettle();
        await tester.tap(_key('bot_schedule_month_end'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(_key('bot_schedule_save'));
        await tester.pumpAndSettle();
        await tester.tap(_key('bot_schedule_save'));
        await tester.pumpAndSettle();

        final saveAction = cubit.commands.last['action'] as BotJson;
        expect((saveAction['schedule'] as BotJson)['timing'], {
          'kind': 'monthly',
          'dayOfMonth': -1,
          'times': ['09:00', '18:00'],
        });

        // Delete schedule -> confirm dialog -> removeSchedule execute.
        await tester.tap(_key('bot_schedule_delete_sched-1'));
        await tester.pumpAndSettle();
        await tester.tap(_key('bot_confirm'));
        await tester.pumpAndSettle();
        expect(cubit.commands.last['action'], {
          'kind': 'removeSchedule',
          'scheduleId': 'sched-1',
          'version': 2,
        });
      },
    );

    testWidgets(
      'BotChat renders grouped schedule auto-pause notice with missing path and opens schedules screen from link',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(420, 880));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final pausedJson = _sampleScheduleJson(
          state: 'paused',
          error: 'scope_changed',
        );
        pausedJson['pauseDetail'] = {
          'reason': 'path_missing',
          'projectName': 'メンテナンス',
          'paths': ['/Users/me/Workspace/k9i.app'],
        };

        cubit.show(
          BotThread({
            'bot': _bot,
            'schedules': [pausedJson],
            'messages': [
              {
                'id': 'pause-group',
                'at': 300,
                'role': 'failure',
                'text': 'scope_changed',
                'schedulePause': {
                  'reason': 'path_missing',
                  'projectName': 'メンテナンス',
                  'paths': ['/Users/me/Workspace/k9i.app'],
                  'schedules': [
                    {'id': 'sched-1', 'name': '週次 PR 確認'},
                    {'id': 'sched-2', 'name': '週次 Issue 確認'},
                  ],
                },
              },
            ],
          }),
        );
        await tester.pumpWidget(
          _wrapApp(cubit, bridge, BotChatScreen(id: 'bot', onBack: () {})),
        );
        await tester.pumpAndSettle();

        expect(find.textContaining('2件のスケジュールを自動一時停止しました。'), findsOneWidget);
        expect(find.textContaining('• 週次 PR 確認'), findsOneWidget);
        expect(find.textContaining('• 週次 Issue 確認'), findsOneWidget);
        expect(
          find.textContaining('プロジェクト「メンテナンス」のフォルダが見つからないため停止しました'),
          findsOneWidget,
        );
        expect(
          find.textContaining('/Users/me/Workspace/k9i.app'),
          findsOneWidget,
        );

        await tester.tap(_key('bot_schedule_pause_link_pause-group'));
        await tester.pumpAndSettle();

        expect(find.text('Morning PR check'), findsOneWidget);
        expect(
          find.textContaining('プロジェクト「メンテナンス」のフォルダが見つからないため停止しました'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'BotChat renders single-schedule auto-pause notice and falls back gracefully without schedulePause',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(420, 880));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        cubit.show(
          BotThread({
            'bot': _bot,
            'schedules': [],
            'messages': [
              {
                'id': 'pause-single',
                'at': 100,
                'role': 'failure',
                'scheduleId': 'sched-9',
                'text': 'scope_changed',
                'schedulePause': {
                  'reason': 'project_unassigned',
                  'projectName': 'App',
                  'schedules': [
                    {'id': 'sched-9', 'name': 'Daily check'},
                  ],
                },
              },
              {
                'id': 'pause-legacy',
                'at': 200,
                'role': 'failure',
                'scheduleId': 'sched-8',
                'text': 'scope_changed',
              },
            ],
          }),
        );
        await tester.pumpWidget(
          _wrapApp(cubit, bridge, BotChatScreen(id: 'bot', onBack: () {})),
        );
        await tester.pumpAndSettle();

        expect(
          find.textContaining('スケジュール「Daily check」を自動一時停止しました。'),
          findsOneWidget,
        );
        expect(
          find.textContaining('プロジェクト「App」が担当から外れたため停止しました。'),
          findsOneWidget,
        );
        expect(find.textContaining('担当または対象が変わりました。'), findsOneWidget);
        expect(_key('bot_schedule_pause_link_pause-single'), findsOneWidget);
        expect(_key('bot_schedule_pause_link_pause-legacy'), findsNothing);
      },
    );
  });
}
