import 'dart:async';

import 'package:ccpocket/features/bots/bot_editor.dart';
import 'package:ccpocket/features/bots/bot_models.dart';
import 'package:ccpocket/features/bots/bot_project_picker.dart';
import 'package:ccpocket/features/bots/state/bot_cubit.dart';
import 'package:ccpocket/features/settings/state/settings_cubit.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/providers/bridge_cubits.dart';
import 'package:ccpocket/services/bridge_service.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _TestBridge extends BridgeService {
  int projectRequests = 0;

  @override
  void requestProjects() => projectRequests++;
}

class _TestBotCubit extends BotCubit {
  _TestBotCubit(BridgeService bridge, SharedPreferences prefs)
    : super(bridge, prefs, () => const {});

  final commands = <BotJson>[];
  int refreshCount = 0;
  List<BotProject>? projectsOnRefresh;

  void setLoaded({
    List<BotProfile> bots = const [],
    List<BotProject> projects = const [],
  }) {
    emit(
      state.copyWith(
        loaded: true,
        supported: true,
        canSetEffort: true,
        canAutoCloseWorkers: true,
        display: BotDisplay.stories,
        bots: bots,
        projects: projects,
      ),
    );
  }

  @override
  Future<void> load(String id) async {}

  @override
  Future<void> refresh() async {
    refreshCount++;
    if (projectsOnRefresh != null) {
      emit(state.copyWith(projects: projectsOnRefresh!));
    }
  }

  @override
  Future<BotJson> send(String op, {String? id, BotJson args = const {}}) async {
    commands.add({'op': op, 'botId': ?id, ...args});
    if (op == 'create' || op == 'update') {
      return {
        'bot': {'id': id ?? 'new-bot'},
      };
    }
    return {};
  }
}

Finder _key(String value) => find.byKey(ValueKey(value));

List<BotProject> _sampleProjects() => [
  BotProject({
    'id': 'p1',
    'name': 'Mobile App',
    'folderPath': '/Users/alice/Workspace/mobile-app',
    'roots': ['/Users/alice/Workspace/mobile-app'],
  }),
  BotProject({
    'id': 'p2',
    'name': 'Backend Suite',
    'roots': ['/home/bob/dev/api', '/home/bob/dev/shared-lib'],
  }),
  BotProject({
    'id': 'p3',
    'name': 'Windows Tool',
    'folderPath': r'C:\Users\carol\projects\win-tool',
    'roots': [r'C:\Users\carol\projects\win-tool'],
  }),
];

Widget _wrapApp({
  required _TestBridge bridge,
  required _TestBotCubit cubit,
  required SettingsCubit settings,
  required WorkspaceProjectsCubit workspaceProjects,
  required Widget child,
}) {
  return RepositoryProvider<BridgeService>.value(
    value: bridge,
    child: MultiBlocProvider(
      providers: [
        BlocProvider<BotCubit>.value(value: cubit),
        BlocProvider<SettingsCubit>.value(value: settings),
        BlocProvider<WorkspaceProjectsCubit>.value(value: workspaceProjects),
      ],
      child: MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('ja'),
        theme: AppTheme.darkTheme,
        home: child,
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('shortenHomePath', () {
    test('shortens macOS /Users/<name> prefixes', () {
      expect(
        shortenHomePath('/Users/alice/Workspace/ccpocket'),
        '~/Workspace/ccpocket',
      );
      expect(shortenHomePath('/Users/alice'), '~');
      expect(shortenHomePath('/Users/alice/'), '~/');
      expect(shortenHomePath('/Users/alice.smith/dev'), '~/dev');
    });

    test('shortens Linux /home/<name> prefixes', () {
      expect(shortenHomePath('/home/ubuntu/src/api'), '~/src/api');
      expect(shortenHomePath('/home/ubuntu'), '~');
      expect(shortenHomePath('/home/ubuntu/'), '~/');
    });

    test('shortens Windows home directory prefixes', () {
      expect(shortenHomePath(r'C:\Users\carol\projects\app'), '~/projects/app');
      expect(shortenHomePath(r'C:\Users\carol'), '~');
      expect(shortenHomePath('d:/users/bob/repo'), '~/repo');
    });

    test('leaves non-home and incomplete paths unchanged', () {
      expect(shortenHomePath('/var/www/app'), '/var/www/app');
      expect(shortenHomePath('/root/app'), '/root/app');
      expect(shortenHomePath('/opt/Users/alice/app'), '/opt/Users/alice/app');
      expect(shortenHomePath('~/already/short'), '~/already/short');
      expect(shortenHomePath(r'C:\Projects\app'), r'C:\Projects\app');
      expect(shortenHomePath('/Users/'), '/Users/');
      expect(shortenHomePath('/home'), '/home');
      expect(shortenHomePath(''), '');
    });
  });

  group('botProjectMatchesQuery', () {
    test('matches project name, raw path, and shortened path', () {
      final project = BotProject({
        'id': 'p1',
        'name': 'Mobile App',
        'folderPath': '/Users/alice/Workspace/mobile-app',
        'roots': ['/Users/alice/Workspace/mobile-app'],
      });
      expect(botProjectMatchesQuery(project, ''), isTrue);
      expect(botProjectMatchesQuery(project, '   '), isTrue);
      expect(botProjectMatchesQuery(project, 'mobile'), isTrue);
      expect(botProjectMatchesQuery(project, '/Users/alice'), isTrue);
      expect(botProjectMatchesQuery(project, '~/Workspace'), isTrue);
      expect(botProjectMatchesQuery(project, 'unmatched'), isFalse);
    });
  });

  group('BotEditor assigned-project picker', () {
    late _TestBridge bridge;
    late _TestBotCubit cubit;
    late SettingsCubit settings;
    late StreamController<ProjectsMessage> projectsStream;
    late WorkspaceProjectsCubit workspaceProjects;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      bridge = _TestBridge();
      cubit = _TestBotCubit(bridge, prefs);
      settings = SettingsCubit(prefs);
      projectsStream = StreamController<ProjectsMessage>.broadcast();
      workspaceProjects = WorkspaceProjectsCubit(
        const ProjectsMessage(projects: []),
        projectsStream.stream,
      );
      cubit.setLoaded(projects: _sampleProjects());
    });

    tearDown(() async {
      await workspaceProjects.close();
      await projectsStream.close();
      await settings.close();
      await cubit.close();
      bridge.dispose();
    });

    for (final saved in [null, false, true]) {
      testWidgets(
        'assistant switch honors first creation and saved value $saved',
        (tester) async {
          final existing = BotProfile({
            'id': 'bot-1',
            'version': 1,
            'name': 'Mugi',
            'provider': 'codex',
            'sozoroAssistant': saved ?? true,
            'autoCloseWorkers': ?saved,
          });
          if (saved != null) cubit.setLoaded(bots: [existing]);
          await tester.pumpWidget(
            _wrapApp(
              bridge: bridge,
              cubit: cubit,
              settings: settings,
              workspaceProjects: workspaceProjects,
              child: BotEditor(bot: saved == null ? null : existing),
            ),
          );
          await tester.pumpAndSettle();
          final close = _key('bot_auto_close_workers');
          expect(tester.widget<SwitchListTile>(close).value, saved ?? true);
          await tester.ensureVisible(close);
          await tester.pumpAndSettle();
          await tester.tap(close);
          await tester.pumpAndSettle();
          expect(tester.widget<SwitchListTile>(close).value, !(saved ?? true));
          final toggle = _key('bot_sozoro_assistant');
          expect(tester.widget<SwitchListTile>(toggle).value, saved ?? true);
          await tester.ensureVisible(toggle);
          await tester.pumpAndSettle();
          await tester.tap(toggle);
          await tester.pumpAndSettle();
          expect(tester.widget<SwitchListTile>(toggle).value, !(saved ?? true));
          if (saved == null) {
            await tester.enterText(_key('bot_name'), 'New');
            await tester.pump();
            await tester.tap(_key('bot_save'));
            await tester.pumpAndSettle();
            expect(cubit.commands.last['config']['sozoroAssistant'], false);
            expect(cubit.commands.last['config']['autoCloseWorkers'], false);
            expect(cubit.commands.last['config']['projectIds'], isEmpty);
          }
        },
      );
    }

    testWidgets('second bot defaults off even when first uses assistance', (
      tester,
    ) async {
      cubit.setLoaded(
        bots: [
          BotProfile({
            'id': 'first',
            'name': 'One',
            'provider': 'codex',
            'version': 1,
            'sozoroAssistant': true,
          }),
        ],
      );
      await tester.pumpWidget(
        _wrapApp(
          bridge: bridge,
          cubit: cubit,
          settings: settings,
          workspaceProjects: workspaceProjects,
          child: const BotEditor(),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester.widget<SwitchListTile>(_key('bot_sozoro_assistant')).value,
        false,
      );
    });

    testWidgets(
      'create mode shows empty-state card without inline search/checkboxes and opens picker on tap',
      (tester) async {
        await tester.pumpWidget(
          _wrapApp(
            bridge: bridge,
            cubit: cubit,
            settings: settings,
            workspaceProjects: workspaceProjects,
            child: const BotEditor(),
          ),
        );
        await tester.pumpAndSettle();

        // Only the bot name TextField is rendered inline (no inline search).
        expect(find.byType(TextField), findsOneWidget);
        expect(_key('bot_project_search'), findsNothing);
        expect(_key('bot_project_p1'), findsNothing);

        // Header shows 担当プロジェクト and trailing 選択 button.
        expect(find.text('担当プロジェクト'), findsOneWidget);
        expect(_key('bot_select_projects'), findsOneWidget);

        // Empty-state card shows l.botNoProjects and opens picker when tapped.
        expect(_key('bot_projects_empty'), findsOneWidget);
        expect(find.textContaining('担当なし'), findsOneWidget);

        await tester.tap(_key('bot_projects_empty'));
        await tester.pumpAndSettle();

        expect(_key('bot_project_search'), findsOneWidget);
        expect(_key('bot_manage_projects'), findsOneWidget);
        expect(_key('bot_project_p1'), findsOneWidget);
        expect(_key('bot_project_p2'), findsOneWidget);
        expect(_key('bot_project_p3'), findsOneWidget);
      },
    );

    testWidgets(
      'picker shortens home paths, filters by raw/shortened paths, preserves selection, and confirms on Done',
      (tester) async {
        await tester.pumpWidget(
          _wrapApp(
            bridge: bridge,
            cubit: cubit,
            settings: settings,
            workspaceProjects: workspaceProjects,
            child: const BotEditor(),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(_key('bot_select_projects'));
        await tester.pumpAndSettle();

        // Shortened paths are displayed.
        expect(find.text('~/Workspace/mobile-app'), findsOneWidget);
        expect(find.text('~/dev/api'), findsOneWidget);
        expect(find.text('~/projects/win-tool'), findsOneWidget);
        expect(find.text('/Users/alice/Workspace/mobile-app'), findsNothing);

        // Folder vs multi-folder icons.
        expect(
          find.descendant(
            of: _key('bot_project_p1'),
            matching: find.byIcon(Icons.folder_outlined),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: _key('bot_project_p2'),
            matching: find.byIcon(Icons.folder_copy_outlined),
          ),
          findsOneWidget,
        );

        // Select p1.
        await tester.tap(_key('bot_project_p1'));
        await tester.pumpAndSettle();
        expect(
          tester.widget<CheckboxListTile>(_key('bot_project_p1')).value,
          isTrue,
        );

        // Search by shortened path matches p2.
        await tester.enterText(_key('bot_project_search'), '~/dev/shared-lib');
        await tester.pumpAndSettle();
        expect(_key('bot_project_p1'), findsNothing);
        expect(_key('bot_project_p2'), findsOneWidget);

        // Select p2 while filtered.
        await tester.tap(_key('bot_project_p2'));
        await tester.pumpAndSettle();

        // Search by raw path matches p3.
        await tester.enterText(_key('bot_project_search'), r'C:\Users\carol');
        await tester.pumpAndSettle();
        expect(_key('bot_project_p3'), findsOneWidget);
        expect(_key('bot_project_p2'), findsNothing);

        // No-match message appears for unknown query.
        await tester.enterText(_key('bot_project_search'), 'nonexistent');
        await tester.pumpAndSettle();
        expect(find.text('一致するプロジェクトがありません'), findsOneWidget);

        // Clear search restores full list and retains both selections.
        await tester.tap(_key('bot_project_search_clear'));
        await tester.pumpAndSettle();
        expect(
          tester.widget<CheckboxListTile>(_key('bot_project_p1')).value,
          isTrue,
        );
        expect(
          tester.widget<CheckboxListTile>(_key('bot_project_p2')).value,
          isTrue,
        );
        expect(
          tester.widget<CheckboxListTile>(_key('bot_project_p3')).value,
          isFalse,
        );
        expect(find.text('2'), findsOneWidget);

        // Tap Done to commit selection back to BotEditor.
        await tester.tap(_key('bot_project_picker_done'));
        await tester.pumpAndSettle();

        expect(_key('bot_project_search'), findsNothing);
        expect(_key('bot_projects_empty'), findsNothing);
        expect(find.text('担当プロジェクト · 2'), findsOneWidget);
        expect(_key('bot_selected_project_p1'), findsOneWidget);
        expect(_key('bot_selected_project_p2'), findsOneWidget);
        expect(_key('bot_selected_project_p3'), findsNothing);
        expect(find.text('~/Workspace/mobile-app'), findsOneWidget);

        // Save sends only selected project IDs.
        await tester.enterText(_key('bot_name'), 'Mugi');
        await tester.pump();
        await tester.tap(_key('bot_save'));
        await tester.pumpAndSettle();

        final create = cubit.commands.firstWhere((c) => c['op'] == 'create');
        expect((create['config'] as BotJson)['projectIds'], ['p1', 'p2']);
      },
    );

    testWidgets(
      'edit mode shows selected projects, trailing remove triggers warnings, and restoring clears them',
      (tester) async {
        final existing = BotProfile({
          'id': 'bot-1',
          'version': 1,
          'name': 'Mugi',
          'provider': 'codex',
          'projectIds': ['p1', 'p2'],
        });
        cubit.setLoaded(bots: [existing], projects: _sampleProjects());

        await tester.pumpWidget(
          _wrapApp(
            bridge: bridge,
            cubit: cubit,
            settings: settings,
            workspaceProjects: workspaceProjects,
            child: BotEditor(bot: existing),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('担当プロジェクト · 2'), findsOneWidget);
        expect(_key('bot_selected_project_p1'), findsOneWidget);
        expect(_key('bot_selected_project_p2'), findsOneWidget);
        expect(_key('bot_selected_project_p3'), findsNothing);
        expect(find.text('担当を外したプロジェクトの記憶は削除されます。'), findsNothing);
        expect(find.textContaining('進行中の相談と通話を終了'), findsNothing);

        // Remove p1 via trailing X button.
        await tester.tap(_key('bot_selected_project_remove_p1'));
        await tester.pumpAndSettle();

        expect(find.text('担当プロジェクト · 1'), findsOneWidget);
        expect(_key('bot_selected_project_p1'), findsNothing);
        expect(_key('bot_selected_project_p2'), findsOneWidget);
        expect(find.text('担当を外したプロジェクトの記憶は削除されます。'), findsOneWidget);
        expect(find.textContaining('進行中の相談と通話を終了'), findsOneWidget);

        // Remove p2 -> empty-state card returns while warnings stay visible.
        await tester.tap(_key('bot_selected_project_remove_p2'));
        await tester.pumpAndSettle();

        expect(_key('bot_projects_empty'), findsOneWidget);
        expect(find.text('担当プロジェクト'), findsOneWidget);
        expect(find.text('担当を外したプロジェクトの記憶は削除されます。'), findsOneWidget);
        expect(find.textContaining('進行中の相談と通話を終了'), findsOneWidget);

        // Re-open picker via 選択 button, re-select p1 and p2 -> warnings clear.
        await tester.tap(_key('bot_select_projects'));
        await tester.pumpAndSettle();
        await tester.tap(_key('bot_project_p1'));
        await tester.tap(_key('bot_project_p2'));
        await tester.tap(_key('bot_project_picker_done'));
        await tester.pumpAndSettle();

        expect(find.text('担当プロジェクト · 2'), findsOneWidget);
        expect(find.text('担当を外したプロジェクトの記憶は削除されます。'), findsNothing);
        expect(find.textContaining('進行中の相談と通話を終了'), findsNothing);
      },
    );

    testWidgets(
      'dismissing picker without tapping Done keeps existing selection intact',
      (tester) async {
        final existing = BotProfile({
          'id': 'bot-1',
          'version': 1,
          'name': 'Mugi',
          'provider': 'codex',
          'projectIds': ['p1'],
        });
        cubit.setLoaded(bots: [existing], projects: _sampleProjects());

        await tester.pumpWidget(
          _wrapApp(
            bridge: bridge,
            cubit: cubit,
            settings: settings,
            workspaceProjects: workspaceProjects,
            child: BotEditor(bot: existing),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(_key('bot_select_projects'));
        await tester.pumpAndSettle();
        await tester.tap(_key('bot_project_p1'));
        await tester.tap(_key('bot_project_p3'));
        await tester.pumpAndSettle();

        // Dismiss modal route without tapping Done.
        Navigator.of(tester.element(_key('bot_project_picker_done'))).pop();
        await tester.pumpAndSettle();

        expect(_key('bot_selected_project_p1'), findsOneWidget);
        expect(_key('bot_selected_project_p3'), findsNothing);
      },
    );

    testWidgets(
      'Manage button opens project manager sheet and refreshes newly added projects live',
      (tester) async {
        await tester.pumpWidget(
          _wrapApp(
            bridge: bridge,
            cubit: cubit,
            settings: settings,
            workspaceProjects: workspaceProjects,
            child: const BotEditor(),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(_key('bot_select_projects'));
        await tester.pumpAndSettle();

        expect(_key('bot_project_p4'), findsNothing);
        cubit.projectsOnRefresh = [
          ..._sampleProjects(),
          BotProject({
            'id': 'p4',
            'name': 'Fresh Project',
            'folderPath': '/Users/alice/Workspace/fresh',
            'roots': ['/Users/alice/Workspace/fresh'],
          }),
        ];

        await tester.tap(_key('bot_manage_projects'));
        await tester.pumpAndSettle();

        expect(bridge.projectRequests, 1);
        expect(_key('project_sheet_close_button'), findsOneWidget);

        // Close project manager sheet; picker refreshes and displays p4 live.
        await tester.tap(_key('project_sheet_close_button'));
        await tester.pumpAndSettle();

        expect(cubit.refreshCount, 1);
        expect(_key('bot_project_p4'), findsOneWidget);
        expect(find.text('Fresh Project'), findsOneWidget);
        expect(find.text('~/Workspace/fresh'), findsOneWidget);
      },
    );

    testWidgets(
      'new multi-projects lead a matching search and remain unselected',
      (tester) async {
        await tester.pumpWidget(
          _wrapApp(
            bridge: bridge,
            cubit: cubit,
            settings: settings,
            workspaceProjects: workspaceProjects,
            child: const BotEditor(),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(_key('bot_select_projects'));
        await tester.pumpAndSettle();
        await tester.enterText(_key('bot_project_search'), 'mobile');
        await tester.pumpAndSettle();
        cubit.projectsOnRefresh = [
          ..._sampleProjects(),
          BotProject({
            'id': 'new',
            'name': 'Mobile Docs',
            'roots': ['/work/docs'],
          }),
        ];
        await tester.tap(_key('bot_manage_projects'));
        await tester.pumpAndSettle();
        await tester.tap(_key('project_sheet_close_button'));
        await tester.pumpAndSettle();
        expect(find.text('mobile'), findsOneWidget);
        expect(
          tester.getTopLeft(_key('bot_project_new')).dy,
          lessThan(tester.getTopLeft(_key('bot_project_p1')).dy),
        );
        expect(_key('bot_project_p2'), findsNothing);
        expect(_key('bot_project_picker_count'), findsNothing);
      },
    );

    testWidgets(
      'first assignment guides to Manage and distinguishes matching folders',
      (tester) async {
        cubit.setLoaded();
        await tester.pumpWidget(
          _wrapApp(
            bridge: bridge,
            cubit: cubit,
            settings: settings,
            workspaceProjects: workspaceProjects,
            child: const BotEditor(),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(_key('bot_projects_empty'));
        await tester.pumpAndSettle();
        expect(find.textContaining('マルチプロジェクトを作成'), findsOneWidget);
        await tester.enterText(_key('bot_project_search'), 'missing');
        await tester.pumpAndSettle();
        cubit.projectsOnRefresh = [
          for (final folder in [false, true])
            BotProject({
              'id': folder ? 'folder' : 'multi',
              'name': 'Weather',
              if (folder) 'folderPath': '/work/weather',
              'roots': ['/work/weather'],
            }),
        ];
        await tester.tap(_key('bot_project_guide_manage'));
        await tester.pumpAndSettle();
        expect(_key('project_create_button'), findsOneWidget);
        await tester.tap(_key('project_sheet_close_button'));
        await tester.pumpAndSettle();
        expect(find.text('Weather'), findsNWidgets(2));
        expect(find.text('マルチプロジェクト'), findsOneWidget);
        expect(find.text('フォルダ'), findsOneWidget);
        expect(_key('bot_project_picker_count'), findsNothing);
        await tester.tap(_key('bot_project_multi'));
        await tester.tap(_key('bot_project_picker_done'));
        await tester.pumpAndSettle();
        expect(_key('bot_selected_project_folder'), findsNothing);
        expect(_key('bot_selected_project_multi'), findsOneWidget);
        expect(find.text('マルチプロジェクト'), findsOneWidget);
        expect(cubit.commands, isEmpty);
      },
    );

    testWidgets(
      'small screen with large text scale renders editor and picker without overflow',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(320, 640);
        addTearDown(tester.view.reset);
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

        await tester.pumpWidget(
          _wrapApp(
            bridge: bridge,
            cubit: cubit,
            settings: settings,
            workspaceProjects: workspaceProjects,
            child: const BotEditor(),
          ),
        );
        await tester.pumpAndSettle();

        await tester.scrollUntilVisible(
          _key('bot_select_projects'),
          150,
          scrollable: find
              .ancestor(of: _key('bot_name'), matching: find.byType(Scrollable))
              .first,
        );
        await tester.pumpAndSettle();
        await tester.tap(_key('bot_select_projects'));
        await tester.pumpAndSettle();

        expect(_key('bot_project_search'), findsOneWidget);
        expect(_key('bot_project_picker_done'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
