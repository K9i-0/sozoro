import 'dart:async';
import 'dart:convert';

import 'package:ccpocket/features/sketch/sketch_screen.dart';

import 'package:ccpocket/features/bots/bot_chat.dart';
import 'package:ccpocket/features/bots/bot_client.dart';
import 'package:ccpocket/features/bots/bot_composer.dart';
import 'package:ccpocket/features/bots/bot_models.dart';
import 'package:ccpocket/features/bots/bot_requests.dart';
import 'package:ccpocket/features/bots/state/bot_cubit.dart';
import 'package:ccpocket/features/settings/state/settings_cubit.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/services/bridge_service.dart';
import 'package:ccpocket/services/database_service.dart';
import 'package:ccpocket/services/prompt_history_service.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:ccpocket/utils/composer_tokens.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _bot = <String, dynamic>{
  'id': 'bot',
  'version': 1,
  'name': 'Mugi',
  'provider': 'codex',
  'projectIds': ['project', 'other'],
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

class _TestBridge extends BridgeService {
  @override
  bool get supportsAntigravityMedia => true;
  final Map<String, List<String>> filesByProject = {};
  final Map<String, StreamController<FileListMessage>> _fileControllers = {};
  final List<String> requestedFileListPaths = [];
  @override
  int connectionEpoch = 1;
  bool delayFiles = false;

  void setFiles(String projectPath, List<String> files) {
    filesByProject[projectPath] = files;
    _fileControllers[projectPath]?.add(
      FileListMessage(files: files, projectPath: projectPath),
    );
  }

  @override
  List<String> fileListForProject(String projectPath) =>
      filesByProject[projectPath] ?? const [];

  @override
  Stream<FileListMessage> fileListMessagesForProject(String projectPath) {
    final controller = _fileControllers.putIfAbsent(
      projectPath,
      () => StreamController<FileListMessage>.broadcast(),
    );
    return controller.stream;
  }

  @override
  String requestProjectFileList(String projectPath, {bool liveOnly = false}) {
    expect(liveOnly, isTrue);
    requestedFileListPaths.add(projectPath);
    final files = filesByProject[projectPath];
    if (!delayFiles && files != null) {
      Future<void>.microtask(() {
        final controller = _fileControllers[projectPath];
        if (controller != null && !controller.isClosed) {
          controller.add(
            FileListMessage(files: files, projectPath: projectPath),
          );
        }
      });
    }
    return 'files-${requestedFileListPaths.length}';
  }

  @override
  void dispose() {
    for (final controller in _fileControllers.values) {
      controller.close();
    }
    super.dispose();
  }
}

class _TestBotCubit extends BotCubit {
  _TestBotCubit(BridgeService bridge, SharedPreferences prefs)
    : super(bridge, prefs, () => const {});

  final List<BotJson> commands = [];
  String? failWith;
  Completer<void>? chatAck;

  void restoring(bool value) => emit(state.copyWith(restoring: value));

  void show(
    BotThread thread, {
    List<BotProject>? projects,
    bool canSchedule = false,
  }) {
    emit(
      state.copyWith(
        loaded: true,
        supported: true,
        canCall: true,
        canWatch: true,
        display: BotDisplay.stories,
        bots: [thread.bot],
        threads: {thread.bot.id: thread},
        canSchedule: canSchedule,
        projects:
            projects ??
            [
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
    if (op == 'chat') await chatAck?.future;
    if (failWith != null) throw BotException(failWith!);
    if (op == 'get') {
      return {
        'bot': {'sozoroAssistant': state.bot(id!)!.sozoroAssistant},
      };
    }
    return {};
  }
}

class _MemoryPromptHistoryService extends PromptHistoryService {
  _MemoryPromptHistoryService(this._entries) : super(DatabaseService());

  final List<PromptHistoryEntry> _entries;
  final List<String> recorded = [];
  String? lastSession;

  @override
  bool get isMemoryCacheReady => true;

  @override
  PromptHistoryPage? getPromptsPageSync({
    PromptSortOrder sort = PromptSortOrder.recency,
    String? projectPath,
    PromptHistoryFilters filters = const PromptHistoryFilters(),
    String? currentProjectPath,
    String? currentProjectId,
    String? currentBotSessionId,
    String? currentBridgeId,
    String query = '',
    int limit = 50,
    int offset = 0,
  }) {
    final q = query.trim().toLowerCase();
    final filtered = _entries
        .where((e) => q.isEmpty || e.text.toLowerCase().contains(q))
        .toList();
    final items = filtered.skip(offset).take(limit).toList();
    return PromptHistoryPage(
      entries: items,
      totalCount: filtered.length,
      hasMore: offset + items.length < filtered.length,
    );
  }

  @override
  Future<List<PromptHistoryEntry>> getPrompts({
    PromptSortOrder sort = PromptSortOrder.recency,
    String? projectPath,
    PromptHistoryFilters filters = const PromptHistoryFilters(),
    String? currentSessionId,
    String? currentProjectPath,
    String? currentProjectId,
    String? currentBotSessionId,
    String? currentBridgeId,
    String query = '',
    int limit = 30,
    int offset = 0,
  }) async {
    return getPromptsPageSync(
      sort: sort,
      projectPath: projectPath,
      filters: filters,
      currentProjectPath: currentProjectPath,
      currentProjectId: currentProjectId,
      currentBotSessionId: currentBotSessionId,
      currentBridgeId: currentBridgeId,
      query: query,
      limit: limit,
      offset: offset,
    )!.entries;
  }

  @override
  Future<void> recordPrompt(
    String text, {
    String projectPath = '',
    SessionWorkspaceInfo? workspace,
    BridgeService? bridgeService,
    String? sessionId,
  }) async {
    lastSession = sessionId;
    recorded.add(text);
  }
}

BotThread _buildThread({
  String id = 'bot',
  bool assistant = false,
  bool supportsChatFiles = false,
  bool busy = false,
  String workerStatus = 'idle',
  String opStatus = 'reply',
  String prompt = 'Please review',
  List<BotJson>? targets,
  List<BotJson>? operations,
  List<BotJson>? messages,
}) {
  final target = {..._worker, 'status': workerStatus};
  return BotThread({
    'supportsChatFiles': supportsChatFiles,
    'bot': {..._bot, 'id': id, 'busy': busy, 'sozoroAssistant': assistant},
    'targets': targets ?? [target],
    'messages':
        messages ??
        [
          {'id': 'm1', 'at': 20, 'role': 'assistant', 'text': 'Ready to help.'},
        ],
    'operations':
        operations ??
        [
          {
            'id': 'op1',
            'status': opStatus,
            'target': target,
            'live': true,
            'createdAt': 10,
            'updatedAt': 15,
            'roots': ['/root/app'],
            'action': {
              'kind': 'start',
              'prompt': prompt,
              'provider': 'codex',
              'useWorktree': false,
            },
          },
        ],
  });
}

Finder _key(String id) => find.byKey(ValueKey(id));

Widget _wrapApp(
  _TestBotCubit cubit,
  _TestBridge bridge, {
  String id = 'bot',
  SettingsCubit? settings,
  PromptHistoryService? promptHistory,
  VoidCallback? onBack,
  Locale locale = const Locale('ja'),
  bool disableAnimations = false,
}) {
  Widget app = MaterialApp(
    localizationsDelegates: appLocalizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    locale: locale,
    theme: AppTheme.darkTheme,
    home: BotChatScreen(id: id, onBack: onBack ?? () {}),
  );
  if (disableAnimations) {
    app = MediaQuery(
      data: const MediaQueryData(disableAnimations: true),
      child: app,
    );
  }
  return MultiRepositoryProvider(
    providers: [
      RepositoryProvider<BridgeService>.value(value: bridge),
      if (promptHistory != null)
        RepositoryProvider<PromptHistoryService>.value(value: promptHistory),
    ],
    child: MultiBlocProvider(
      providers: [
        BlocProvider<BotCubit>.value(value: cubit),
        if (settings != null)
          BlocProvider<SettingsCubit>.value(value: settings),
      ],
      child: app,
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _TestBridge bridge;
  late _TestBotCubit cubit;
  late SharedPreferences prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    bridge = _TestBridge();
    cubit = _TestBotCubit(bridge, prefs);
    cubit.show(_buildThread());
  });

  tearDown(() async {
    await cubit.close();
    bridge.dispose();
  });

  testWidgets(
    'draft survives exit and failed retry, late success clears only its bot',
    (tester) async {
      final history = _MemoryPromptHistoryService([]);
      Future<void> open(String id) async {
        cubit.show(_buildThread(id: id, supportsChatFiles: true));
        await tester.pumpWidget(
          _wrapApp(cubit, bridge, id: id, promptHistory: history),
        );
        await tester.pumpAndSettle();
      }

      BotChatDraft draft() =>
          tester.widget<BotComposer>(find.byType(BotComposer)).draft;
      await open('bot');
      await tester.enterText(_key('bot_chat_input'), 'hello');
      draft().images.value = [
        (
          bytes: base64Decode(
            'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+ip1sAAAAASUVORK5CYII=',
          ),
          mimeType: 'image/png',
        ),
      ];
      await tester.pumpWidget(const SizedBox());
      await open('other');
      expect(draft().text.text, isEmpty);
      expect(draft().images.value, isEmpty);
      await tester.enterText(_key('bot_chat_input'), 'other text');
      await open('bot');
      expect(draft().text.text, 'hello');
      expect(_key('attached_image_0'), findsOneWidget);
      cubit.failWith = 'timeout';
      await tester.tap(_key('bot_send'));
      await tester.pumpAndSettle();
      final failed = cubit.commands.last;
      cubit.failWith = null;
      await open('other');
      await open('bot');
      expect(draft().text.text, 'hello');
      expect(_key('attached_image_0'), findsOneWidget);
      cubit.chatAck = Completer();
      await tester.tap(_key('bot_send'));
      await tester.pump();
      expect(cubit.commands.last, failed);
      await open('other');
      cubit.chatAck!.complete();
      await tester.pumpAndSettle();
      expect(history.lastSession, 'bot:bot');
      expect(draft().text.text, 'other text');
      await open('bot');
      expect(draft().text.text, isEmpty);
      expect(draft().images.value, isEmpty);
    },
  );

  testWidgets('narrow keyboard layout, common tools and latest threshold', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 680);
    addTearDown(tester.view.reset);
    cubit.show(
      _buildThread(
        supportsChatFiles: true,
        messages: [
          for (var i = 0; i < 30; i++)
            {
              'id': 'm$i',
              'at': 20 + i,
              'role': 'assistant',
              'text': 'Message $i',
            },
        ],
      ),
      canSchedule: true,
    );
    await tester.pumpWidget(
      _wrapApp(cubit, bridge, promptHistory: _MemoryPromptHistoryService([])),
    );
    await tester.pumpAndSettle();
    final tools = [
      'bot_slash_button',
      'bot_indent_button',
      'bot_mention_button',
      'bot_skill_button',
      'attach_image_button',
      'bot_prompt_history_button',
      'bot_voice_button',
      'bot_send',
    ];
    final xs = tools.map((key) => tester.getCenter(_key(key)).dx).toList();
    expect(xs, orderedEquals(xs.toList()..sort()));
    await tester.tap(_key('bot_slash_button'));
    await tester.pumpAndSettle();
    expect(find.text('/'), findsOneWidget);
    await tester.tap(_key('bot_skill_button'));
    await tester.pumpAndSettle();
    expect(find.text(r'/ $'), findsOneWidget);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();
    final scroll = tester
        .widget<ListView>(find.byKey(const ValueKey(('bot_timeline', 'bot'))))
        .controller!;
    final atBottom = [
      for (final key in [
        'bot_delegate',
        'bot_schedule_mode_button',
        'bot_worker_approvals',
      ])
        tester.getRect(_key(key)),
    ];
    scroll.jumpTo(100);
    await tester.pump();
    expect(_key('bot_latest'), findsNothing);
    scroll.jumpTo(130);
    await tester.pumpAndSettle();
    final latest = tester.getRect(_key('bot_latest'));
    final worker = tester.getRect(_key('bot_worker_approvals'));
    final schedule = tester.getRect(_key('bot_schedule_mode_button'));
    final request = tester.getRect(_key('bot_delegate'));
    expect([request, schedule, worker], orderedEquals(atBottom));
    expect(request.right, lessThan(schedule.left));
    expect(schedule.right, lessThan(worker.left));
    expect({request.top, schedule.top, worker.top, latest.top}, hasLength(1));
    expect(worker.right, lessThan(latest.left));
    expect(
      latest.bottom,
      lessThan(tester.getTopLeft(_key('bot_chat_input')).dy),
    );
    tester.view.physicalSize = const Size(320, 568);
    await tester.pumpAndSettle();
    final compact = [
      'bot_delegate',
      'bot_schedule_mode_button',
      'bot_worker_approvals',
      'bot_latest',
    ];
    for (var i = 0; i < compact.length; i++) {
      final button = _key(compact[i]);
      expect(button.hitTestable(), findsOneWidget);
      if (i > 0) {
        expect(
          tester.getRect(_key(compact[i - 1])).right,
          lessThan(tester.getRect(button).left),
        );
      }
    }
    await tester.tap(_key('bot_latest'));
    await tester.pumpAndSettle();
    expect(scroll.offset, 0);
    expect(_key('bot_latest'), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('only direct assistant requests change local display and theme', (
    tester,
  ) async {
    final settings = SettingsCubit(prefs);
    addTearDown(settings.close);
    await tester.pumpWidget(_wrapApp(cubit, bridge, settings: settings));
    await tester.pumpAndSettle();
    Future<void> send(String text) async {
      await tester.enterText(_key('bot_chat_input'), text);
      await tester.pump();
      await tester.tap(_key('bot_send'));
      await tester.pumpAndSettle();
    }

    await send('ダークモードにして');
    expect(settings.state.themeMode, ThemeMode.system);
    expect(cubit.commands.last.containsKey('device'), false);
    cubit.show(_buildThread(assistant: true));
    await tester.pumpAndSettle();
    await send('ダークモードにしてと言われたら？');
    expect(settings.state.themeMode, ThemeMode.system);
    await send('ダークモードにして');
    expect(settings.state.themeMode, ThemeMode.dark);
    expect(cubit.commands.last['device']['applied'], 'theme');
    await send('Botの表示をボトムタブ型にして');
    expect(cubit.state.display, BotDisplay.tabs);
    expect(cubit.commands.last['device']['applied'], 'display');
    await send('テーマをシステムに戻して');
    expect(settings.state.themeMode, ThemeMode.system);
  });

  testWidgets(
    'hiding Bots from chat waits for acceptance and leaves without a Bridge error',
    (tester) async {
      final settings = SettingsCubit(prefs);
      addTearDown(settings.close);
      var closed = 0;
      cubit.show(_buildThread(assistant: true));
      cubit.chatAck = Completer<void>();
      await tester.pumpWidget(
        _wrapApp(cubit, bridge, settings: settings, onBack: () => closed++),
      );
      await tester.pumpAndSettle();
      await tester.enterText(_key('bot_chat_input'), 'Botを非表示にして');
      await tester.pump();
      await tester.tap(_key('bot_send'));
      await tester.pump();
      expect(closed, 0);
      expect(cubit.state.display, BotDisplay.stories);
      cubit.chatAck!.complete();
      await tester.pumpAndSettle();
      expect(closed, 1);
      expect(cubit.state.display, BotDisplay.hidden);
      expect(find.textContaining('再表示できます'), findsOneWidget);
      expect(find.textContaining('接続先の Bridge'), findsNothing);
      expect(_key('bot_chat_input'), findsNothing);
    },
  );

  testWidgets(
    'empty session mentions explain the available scope without editing a draft',
    (tester) async {
      cubit.show(_buildThread(targets: [], operations: []));
      await tester.pumpWidget(_wrapApp(cubit, bridge));
      await tester.pumpAndSettle();
      await tester.enterText(_key('bot_chat_input'), 'Check');
      await tester.pumpAndSettle();
      expect(find.byTooltip('セッションをメンション'), findsOneWidget);
      await tester.tap(_key('bot_mention_button'));
      await tester.pumpAndSettle();
      expect(find.textContaining('候補がありません'), findsOneWidget);
      expect(find.text('Check'), findsOneWidget);
      expect(cubit.commands, isEmpty);
    },
  );

  testWidgets(
    'project approval shows primary, removed roots and schedule effects',
    (tester) async {
      cubit.show(
        _buildThread(
          operations: [
            {
              'id': 'change',
              'createdAt': 10,
              'updatedAt': 15,
              'status': 'proposed',
              'action': {
                'kind': 'project',
                'projectId': 'a',
                'name': 'New',
                'previous': {
                  'name': 'Old',
                  'roots': ['/old'],
                },
                'roots': ['/new'],
                'affected': [
                  {
                    'name': 'Other Bot',
                    'schedules': ['Daily'],
                  },
                ],
              },
            },
          ],
        ),
      );
      await tester.pumpWidget(_wrapApp(cubit, bridge));
      await tester.pumpAndSettle();
      expect(find.textContaining('/old → /new'), findsOneWidget);
      expect(find.textContaining('Other Bot · Daily'), findsOneWidget);
      expect(_key('bot_approve_change'), findsOneWidget);
    },
  );

  testWidgets(
    'leaving the welcome chat clears setup sharing without a build notification',
    (tester) async {
      cubit.show(
        _buildThread(assistant: true, messages: [], operations: []),
        canSchedule: true,
      );
      await tester.pumpWidget(_wrapApp(cubit, bridge));
      await tester.pumpAndSettle();
      expect(_key('bot_example'), findsOneWidget);
      await tester.tap(_key('bot_share_projects'));
      await tester.pumpAndSettle();
      await tester.tap(_key('bot_project_project'));
      await tester.tap(_key('bot_project_picker_done'));
      await tester.pumpAndSettle();
      expect(_key('bot_example'), findsNothing);
      await tester.tap(_key('bot_schedule_mode_button'));
      await tester.pumpAndSettle();
      await tester.tap(_key('bot_schedule_pick_new'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(_key('bot_schedule_bar'), findsOneWidget);
      expect(_key('bot_shared_projects'), findsNothing);
      await tester.tap(_key('bot_schedule_clear'));
      await tester.pumpAndSettle();
      expect(_key('bot_example'), findsOneWidget);
      expect(_key('bot_shared_projects'), findsNothing);
    },
  );

  testWidgets('project selection is attached only to the next user chat', (
    tester,
  ) async {
    cubit.show(
      _buildThread(assistant: true),
      projects: [
        BotProject({
          'id': 'extra',
          'name': 'Extra',
          'roots': ['/outside'],
        }),
      ],
    );
    await tester.pumpWidget(_wrapApp(cubit, bridge));
    await tester.pumpAndSettle();
    await tester.tap(_key('bot_share_projects'));
    await tester.pumpAndSettle();
    expect(find.textContaining('作成・編集するときだけ'), findsOneWidget);
    await tester.tap(_key('bot_project_extra'));
    await tester.tap(_key('bot_project_picker_done'));
    await tester.pumpAndSettle();
    expect(find.text('管理用に一時共有 · Extra'), findsOneWidget);
    tester.widget<InputChip>(_key('bot_shared_projects')).onDeleted!();
    await tester.pumpAndSettle();
    expect(_key('bot_shared_projects'), findsNothing);
    await tester.tap(_key('bot_share_projects'));
    await tester.pumpAndSettle();
    await tester.tap(_key('bot_project_extra'));
    await tester.pumpAndSettle();
    await tester.tap(_key('bot_project_picker_done'));
    await tester.pumpAndSettle();
    await tester.enterText(_key('bot_chat_input'), 'add this');
    await tester.pumpAndSettle();
    cubit.failWith = 'timeout';
    await tester.tap(_key('bot_send'));
    await tester.pumpAndSettle();
    cubit.failWith = null;
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(_wrapApp(cubit, bridge));
    await tester.pumpAndSettle();
    for (final text in ['add this', 'next']) {
      await tester.enterText(_key('bot_chat_input'), text);
      await tester.pump();
      await tester.tap(_key('bot_send'));
      await tester.pumpAndSettle();
    }
    final chats = cubit.commands.where((cmd) => cmd['op'] == 'chat').toList();
    expect(chats[1], chats.first);
    expect(chats.first['selectedProjects'], [
      {
        'id': 'extra',
        'name': 'Extra',
        'roots': ['/outside'],
      },
    ]);
    expect(chats.last.containsKey('selectedProjects'), isFalse);
  });

  testWidgets(
    'sketch-only chat keeps edits on failure, retries once and clears after acceptance',
    (tester) async {
      await tester.pumpWidget(_wrapApp(cubit, bridge));
      await tester.pumpAndSettle();
      expect(_key('attach_image_button'), findsNothing);
      cubit.show(_buildThread(supportsChatFiles: true));
      await tester.pumpAndSettle();
      await tester.tap(_key('attach_image_button'));
      await tester.pumpAndSettle();
      expect(_key('attach_media_file'), findsNothing);
      await tester.tap(_key('attach_sketch'));
      await tester.pumpAndSettle();
      const png =
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+ip1sAAAAASUVORK5CYII=';
      const doc =
          '{"version":1,"width":600,"height":800,"background":4294967295,"drawing":{"schemaVersion":1,"drawables":[]}}';
      void finish() =>
          Navigator.of(tester.element(find.byType(SketchScreen)))
              .pop<SketchResult>((bytes: base64Decode(png), documentJson: doc));
      finish();
      await tester.pumpAndSettle();
      await tester.tap(_key('attached_image_0'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<SketchScreen>(find.byType(SketchScreen))
            .initialDocumentJson,
        doc,
      );
      finish();
      await tester.pumpAndSettle();
      cubit.failWith = 'timeout';
      await tester.tap(_key('bot_send'));
      await tester.pumpAndSettle();
      expect(_key('attached_image_0'), findsOneWidget);
      final first = cubit.commands.last;
      expect(first['op'], 'chat');
      expect(first['text'], 'What is in this image?');
      expect(first['images'], [
        {'mimeType': 'image/png', 'base64': png},
      ]);
      cubit.failWith = null;
      await tester.tap(_key('bot_send'));
      await tester.pumpAndSettle();
      expect(cubit.commands.last, first);
      expect(_key('attached_image_0'), findsNothing);
      cubit.show(
        _buildThread(
          supportsChatFiles: true,
          messages: [
            {
              'id': first['messageId'],
              'at': 20,
              'role': 'user',
              'text': first['text'],
              'imageCount': 1,
            },
          ],
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(_key('bot_image_${first['messageId']}_0'));
      await tester.pumpAndSettle();
      expect(find.byType(InteractiveViewer), findsOneWidget);
    },
  );

  testWidgets(
    'Antigravity file chips honor availability and send bytes with the prompt',
    (tester) async {
      void show(bool supported) => cubit.show(
        BotThread({
          'bot': {..._bot, 'provider': 'antigravity'},
          'supportsChatFiles': true,
          'supportsChatMedia': supported,
        }),
      );
      show(true);
      await tester.pumpWidget(_wrapApp(cubit, bridge));
      await tester.pumpAndSettle();
      await tester.tap(_key('attach_image_button'));
      await tester.pumpAndSettle();
      expect(_key('attach_media_file'), findsOneWidget);
      Navigator.pop(tester.element(_key('attach_media_file')));
      await tester.pumpAndSettle();
      final draft = tester.widget<BotComposer>(find.byType(BotComposer)).draft;
      final file = (
        name: 'demo.pdf',
        mimeType: 'application/pdf',
        bytes: base64Decode('JVBERg=='),
      );
      draft.media.value = [file];
      await tester.pumpAndSettle();
      await tester.tap(_key('remove_media_attachment_0'));
      await tester.pumpAndSettle();
      expect(draft.media.value, isEmpty);
      draft.media.value = [file];
      show(false);
      await tester.pumpAndSettle();
      await tester.enterText(_key('bot_chat_input'), 'summarize');
      await tester.tap(_key('bot_send'));
      await tester.pumpAndSettle();
      expect(cubit.commands.where((cmd) => cmd['op'] == 'chat'), isEmpty);
      expect(draft.media.value, isNotEmpty);
      show(true);
      await tester.pumpAndSettle();
      await tester.tap(_key('bot_send'));
      await tester.pumpAndSettle();
      expect(cubit.commands.last['text'], 'summarize');
      expect(cubit.commands.last['attachments'], [
        {
          'name': 'demo.pdf',
          'mimeType': 'application/pdf',
          'base64': 'JVBERg==',
        },
      ]);
      expect(draft.media.value, isEmpty);
    },
  );

  group('Unified composer & target picker', () {
    testWidgets(
      'selects start-worker target, edits it via bar, sends with expected snapshot, and clears mode',
      (tester) async {
        await tester.pumpWidget(_wrapApp(cubit, bridge));
        await tester.pumpAndSettle();

        expect(_key('bot_instruction_bar'), findsNothing);

        // Open target picker via delegate button.
        await tester.tap(_key('bot_delegate'));
        await tester.pumpAndSettle();
        expect(find.byType(BotTargetPickerSheet), findsOneWidget);

        // Enable worktree and confirm target.
        await tester.tap(_key('bot_worktree'));
        await tester.pumpAndSettle();
        await tester.tap(_key('bot_execute'));
        await tester.pumpAndSettle();

        // Instruction bar appears with project name and Worktree badge.
        expect(_key('bot_instruction_bar'), findsOneWidget);
        expect(find.textContaining('worker を起動 · App'), findsOneWidget);
        expect(find.text('Worktree'), findsOneWidget);

        // Hint text switched to instruction mode.
        final field = tester.widget<TextField>(_key('bot_chat_input'));
        expect(field.decoration?.hintText, 'worker への指示を入力…');

        // Tap instruction bar to re-open sheet pre-filled.
        await tester.tap(find.textContaining('worker を起動 · App'));
        await tester.pumpAndSettle();
        expect(
          tester.widget<SwitchListTile>(_key('bot_worktree')).value,
          isTrue,
        );
        // Switch provider to Antigravity and confirm.
        await tester.tap(_key('bot_provider_antigravity'));
        await tester.pumpAndSettle();
        await tester.tap(_key('bot_execute'));
        await tester.pumpAndSettle();

        // Fail first attempt to verify idempotent retry operationId.
        cubit.failWith = 'timeout';
        await tester.enterText(_key('bot_chat_input'), 'Fix login bug');
        await tester.pump();
        await tester.tap(_key('bot_send'));
        await tester.pumpAndSettle();

        expect(cubit.commands, hasLength(1));
        expect(cubit.commands.single['op'], 'execute');
        expect(cubit.commands.single['action'], {
          'kind': 'start',
          'projectId': 'project',
          'provider': 'antigravity',
          'useWorktree': true,
          'prompt': 'Fix login bug',
        });
        expect(cubit.commands.single['expected'], {
          'roots': ['/root/app'],
        });
        // Instruction mode and draft remain intact after error.
        expect(_key('bot_instruction_bar'), findsOneWidget);
        expect(find.text('Fix login bug'), findsOneWidget);

        // Retry succeeds with same operationId and auto-clears mode & text.
        cubit.failWith = null;
        await tester.tap(_key('bot_send'));
        await tester.pumpAndSettle();

        expect(cubit.commands, hasLength(2));
        expect(
          cubit.commands.first['operationId'],
          cubit.commands.last['operationId'],
        );
        expect(_key('bot_instruction_bar'), findsNothing);
        expect(find.text('Fix login bug'), findsNothing);
      },
    );

    testWidgets(
      'BotRequestCard instruct button sets composer instruction mode and focuses input',
      (tester) async {
        await tester.pumpWidget(_wrapApp(cubit, bridge));
        await tester.pumpAndSettle();

        await tester.tap(_key('bot_instruct_op1'));
        await tester.pumpAndSettle();

        expect(_key('bot_instruction_bar'), findsOneWidget);
        expect(
          find.descendant(
            of: _key('bot_instruction_bar'),
            matching: find.textContaining('App · Review'),
          ),
          findsOneWidget,
        );

        final field = tester.widget<TextField>(_key('bot_chat_input'));
        expect(field.focusNode?.hasFocus, isTrue);

        // Clear button exits instruction mode.
        await tester.tap(_key('bot_instruction_clear'));
        await tester.pumpAndSettle();
        expect(_key('bot_instruction_bar'), findsNothing);
      },
    );

    for (final fromPanel in [false, true]) {
      testWidgets(
        'follow up from ${fromPanel ? "worker list" : "report"} keeps draft and pins conversation until send',
        (tester) async {
          cubit.show(
            _buildThread(
              targets: [
                _worker,
                {
                  ..._worker,
                  'sessionId': 'other-worker',
                  'conversationId': 'other-thread',
                },
              ],
              messages: [
                {
                  'id': 'report',
                  'at': 25,
                  'operationId': 'op1',
                  'role': 'reply',
                  'text': 'Done',
                },
              ],
            ),
          );
          await tester.pumpWidget(_wrapApp(cubit, bridge));
          await tester.pumpAndSettle();
          await tester.enterText(_key('bot_chat_input'), 'Which line?');
          await tester.pumpAndSettle();
          if (fromPanel) {
            await tester.tap(_key('bot_worker_approvals'));
            await tester.pumpAndSettle();
            expect(
              tester
                  .widget<TextField>(_key('bot_chat_input'))
                  .focusNode
                  ?.hasFocus,
              isFalse,
            );
            await tester.ensureVisible(_key('bot_worker_instruct_worker'));
            await tester.tap(_key('bot_worker_instruct_worker'));
          } else {
            await tester.tap(_key('bot_report_follow_up_op1'));
          }
          await tester.pumpAndSettle();
          expect(_key('worker_approvals_close'), findsNothing);
          expect(
            tester
                .widget<TextField>(_key('bot_chat_input'))
                .focusNode
                ?.hasFocus,
            isTrue,
          );
          expect(find.text('Which line?'), findsOneWidget);
          expect(
            find.descendant(
              of: _key('bot_instruction_bar'),
              matching: find.textContaining('App · Review · worker'),
            ),
            findsOneWidget,
          );
          expect(cubit.commands, isEmpty);
          await tester.tap(_key('bot_send'));
          await tester.pumpAndSettle();
          expect(cubit.commands.single['action'], {
            'kind': 'send',
            'targetId': 'worker',
            'prompt': 'Which line?',
          });
          expect(cubit.commands.single['expected'], {
            'provider': 'codex',
            'conversationId': 'thread',
            'projectId': 'project',
          });
        },
      );
    }

    testWidgets(
      'a report cannot address a replaced, read-only or blocked worker',
      (tester) async {
        for (final change in [
          {'conversationId': 'reused'},
          {'provider': 'antigravity'},
          {'projectId': 'other'},
          {'canSend': false},
          {'status': 'waiting_approval'},
        ]) {
          cubit.show(
            _buildThread(
              targets: [
                {..._worker, ...change},
              ],
              messages: [
                {
                  'id': 'report',
                  'at': 25,
                  'operationId': 'op1',
                  'role': 'reply',
                  'text': 'Done',
                },
              ],
            ),
          );
          await tester.pumpWidget(_wrapApp(cubit, bridge));
          await tester.pumpAndSettle();
          expect(
            _key('bot_report_follow_up_op1'),
            findsNothing,
            reason: change.toString(),
          );
          expect(_key('bot_instruct_op1'), findsNothing);
        }
        expect(cubit.commands, isEmpty);
      },
    );

    testWidgets(
      'worker panel uses supplement only while the worker is running',
      (tester) async {
        cubit.show(_buildThread(workerStatus: 'running', opStatus: 'sent'));
        await tester.pumpWidget(_wrapApp(cubit, bridge));
        await tester.pumpAndSettle();
        await tester.tap(_key('bot_worker_approvals'));
        await tester.pumpAndSettle();
        final link = _key('bot_worker_instruct_worker');
        expect(
          find.descendant(of: link, matching: find.textContaining('自動返信なし')),
          findsOneWidget,
        );
        await tester.ensureVisible(link);
        await tester.tap(link);
        await tester.pumpAndSettle();
        await tester.enterText(_key('bot_chat_input'), 'One more detail');
        cubit.show(_buildThread());
        await tester.pumpAndSettle();
        await tester.tap(_key('bot_send'));
        await tester.pumpAndSettle();
        expect(cubit.commands, isEmpty);
        expect(find.text('One more detail'), findsOneWidget);
      },
    );

    testWidgets(
      'a pending approval shows queue delivery on an already selected session',
      (tester) async {
        await tester.pumpWidget(_wrapApp(cubit, bridge));
        await tester.pumpAndSettle();
        await tester.tap(_key('bot_instruct_op1'));
        await tester.pumpAndSettle();
        cubit.show(_buildThread(workerStatus: 'waiting_approval'));
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: _key('bot_instruction_bar'),
            matching: find.textContaining('次のターンに依頼'),
          ),
          findsOneWidget,
        );
        expect(_key('bot_instruct_op1'), findsNothing);
        expect(cubit.commands, isEmpty);
      },
    );

    testWidgets(
      'stop action executes directly from target picker sheet without prompt text',
      (tester) async {
        cubit.show(_buildThread(workerStatus: 'running', opStatus: 'sent'));
        await tester.pumpWidget(_wrapApp(cubit, bridge));
        await tester.pumpAndSettle();

        await tester.tap(_key('bot_delegate'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('既存のセッション'));
        await tester.pumpAndSettle();

        expect(_key('bot_request_send'), findsNothing);
        expect(_key('bot_request_supplement'), findsOneWidget);
        expect(_key('bot_request_stop'), findsOneWidget);

        await tester.tap(_key('bot_request_stop'));
        await tester.pumpAndSettle();
        await tester.tap(_key('bot_execute'));
        await tester.pumpAndSettle();

        expect(cubit.commands, hasLength(1));
        expect(cubit.commands.single['op'], 'execute');
        expect(cubit.commands.single['action'], {
          'kind': 'stop',
          'targetId': 'worker',
        });
        expect(_key('bot_instruction_bar'), findsNothing);
      },
    );

    testWidgets(
      'running worker going idle invalidates active supplement and blocks send until user changes mode',
      (tester) async {
        cubit.show(_buildThread(workerStatus: 'running', opStatus: 'sent'));
        await tester.pumpWidget(_wrapApp(cubit, bridge));
        await tester.pumpAndSettle();

        // Enter supplement mode from request card.
        await tester.tap(_key('bot_instruct_op1'));
        await tester.pumpAndSettle();
        await tester.enterText(_key('bot_chat_input'), 'Also check tests');
        await tester.pump();
        expect(
          tester.widget<IconButton>(_key('bot_send')).onPressed,
          isNotNull,
        );

        // Worker finishes -> status becomes idle.
        cubit.show(_buildThread(workerStatus: 'idle', opStatus: 'reply'));
        await tester.pumpAndSettle();

        // Warning shown and send disabled (never silently turns into send).
        expect(find.textContaining('補足を届けられませんでした'), findsOneWidget);
        expect(tester.widget<IconButton>(_key('bot_send')).onPressed, isNull);
        expect(cubit.commands, isEmpty);

        // User taps bar, explicitly selects send, confirms, and sends.
        await tester.tap(
          find.descendant(
            of: _key('bot_instruction_bar'),
            matching: find.textContaining('App · Review'),
          ),
        );
        await tester.pumpAndSettle();
        expect(_key('bot_request_supplement'), findsNothing);
        expect(_key('bot_request_send'), findsOneWidget);
        await tester.tap(_key('bot_request_send'));
        await tester.pumpAndSettle();
        await tester.tap(_key('bot_execute'));
        await tester.pumpAndSettle();

        expect(
          tester.widget<IconButton>(_key('bot_send')).onPressed,
          isNotNull,
        );
        await tester.tap(_key('bot_send'));
        await tester.pumpAndSettle();

        expect(cubit.commands.single['action'], {
          'kind': 'send',
          'targetId': 'worker',
          'prompt': 'Also check tests',
        });
        expect(cubit.commands.single['expected'], {
          'provider': 'codex',
          'conversationId': 'thread',
          'projectId': 'project',
        });
      },
    );

    testWidgets(
      'Claude sharing is hidden and suppressed while in instruction mode',
      (tester) async {
        cubit.show(
          _buildThread(
            targets: [
              _worker,
              {
                'sessionId': 'claude1',
                'name': 'Research',
                'checkedAt': 2,
                'provider': 'claude',
                'projectId': 'project',
                'projectName': 'App',
                'owned': false,
                'canSend': false,
              },
            ],
          ),
        );
        await tester.pumpWidget(_wrapApp(cubit, bridge));
        await tester.pumpAndSettle();

        // Normal chat: share Claude button exists and works.
        expect(_key('bot_share_claude'), findsOneWidget);
        await tester.tap(_key('bot_share_claude'));
        await tester.pumpAndSettle();
        await tester.tap(find.textContaining('Claude · App'));
        await tester.pumpAndSettle();
        await tester.tap(_key('bot_confirm'));
        await tester.pumpAndSettle();
        expect(find.byType(InputChip), findsOneWidget);

        // Entering instruction mode hides button and clears shared chip.
        await tester.tap(_key('bot_instruct_op1'));
        await tester.pumpAndSettle();
        expect(_key('bot_share_claude'), findsNothing);
        expect(find.byType(InputChip), findsNothing);

        // Clearing instruction mode brings button back without stale chip.
        await tester.tap(_key('bot_instruction_clear'));
        await tester.pumpAndSettle();
        expect(_key('bot_share_claude'), findsOneWidget);
        expect(find.byType(InputChip), findsNothing);
      },
    );

    testWidgets(
      'removed project invalidates active start-worker instruction and disables send',
      (tester) async {
        await tester.pumpWidget(_wrapApp(cubit, bridge));
        await tester.pumpAndSettle();

        await tester.tap(_key('bot_delegate'));
        await tester.pumpAndSettle();
        await tester.tap(_key('bot_execute'));
        await tester.pumpAndSettle();

        await tester.enterText(_key('bot_chat_input'), 'Start task');
        await tester.pump();
        expect(
          tester.widget<IconButton>(_key('bot_send')).onPressed,
          isNotNull,
        );

        // Remove project from BotState -> warning shown and send disabled.
        cubit.show(_buildThread(), projects: const []);
        await tester.pumpAndSettle();

        expect(find.textContaining('担当または対象が変わりました'), findsOneWidget);
        expect(tester.widget<IconButton>(_key('bot_send')).onPressed, isNull);
      },
    );

    testWidgets(
      'target picker sheet always shows worker ID for a long destination name',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(320, 760);
        addTearDown(tester.view.reset);
        cubit.show(
          _buildThread(
            targets: [
              {
                ..._worker,
                'name': 'codex-worker',
                'projectName':
                    'A very long project name that will truncate the worker',
                'status': 'running',
              },
            ],
          ),
        );
        await tester.pumpWidget(_wrapApp(cubit, bridge));
        await tester.pumpAndSettle();

        await tester.tap(_key('bot_delegate'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('既存のセッション'));
        await tester.pumpAndSettle();

        expect(find.text('worker').hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('@-mention switching & token highlighting', () {
    for (final immediate in [false, true]) {
      testWidgets(
        'a draft reloads worker files after reconnect only for the same conversation (immediate: $immediate)',
        (tester) async {
          const root = '/root/app';
          bridge.sessions.add(
            SessionInfo.fromJson({
              'id': 'worker',
              'provider': 'codex',
              'claudeSessionId': 'thread',
              'projectPath': root,
            }),
          );
          bridge.setFiles(root, ['before.dart']);
          await tester.pumpWidget(_wrapApp(cubit, bridge));
          await tester.pumpAndSettle();
          await tester.tap(_key('bot_instruct_op1'));
          await tester.pumpAndSettle();
          await tester.enterText(_key('bot_chat_input'), 'Check ');
          await tester.tap(_key('bot_mention_button'));
          await tester.pumpAndSettle();
          expect(bridge.requestedFileListPaths, [root]);
          expect(find.text('before.dart'), findsOneWidget);

          cubit.restoring(true);
          bridge.connectionEpoch++;
          bridge.delayFiles = true;
          if (!immediate) {
            await tester.pumpAndSettle();
            expect(bridge.requestedFileListPaths, [root]);
            expect(find.text('before.dart'), findsNothing);
            expect(find.text('Check @'), findsOneWidget);
          }
          cubit.restoring(false);
          await tester.pumpAndSettle();
          expect(bridge.requestedFileListPaths, [root, root]);
          expect(find.text('before.dart'), findsNothing);
          bridge.setFiles(root, ['after.dart']);
          await tester.pumpAndSettle();
          expect(find.text('after.dart'), findsOneWidget);
          expect(find.text('before.dart'), findsNothing);

          cubit.restoring(true);
          await tester.pumpAndSettle();
          expect(find.text('after.dart'), findsNothing);
          cubit.show(
            _buildThread(
              targets: [
                {..._worker, 'conversationId': 'replaced'},
              ],
            ),
          );
          cubit.restoring(false);
          await tester.pumpAndSettle();
          expect(bridge.requestedFileListPaths, [root, root]);
          expect(cubit.commands, isEmpty);
        },
      );
    }

    for (final conflict in [
      'conversation',
      'project',
      'provider',
      'path',
      'missing',
    ]) {
      testWidgets('no file suggestions for an unverified worker ($conflict)', (
        tester,
      ) async {
        if (conflict != 'missing') {
          bridge.sessions.add(
            SessionInfo.fromJson({
              'id': 'worker',
              'provider': conflict == 'provider' ? 'antigravity' : 'codex',
              'claudeSessionId': conflict == 'conversation'
                  ? 'unrelated'
                  : 'thread',
              'workspace': {
                'projectId': conflict == 'project' ? 'other' : 'project',
              },
              'projectPath': conflict == 'path' ? '/unrelated' : '/root/app',
              'worktreePath': '/unrelated/worktree',
              'status': 'idle',
            }),
          );
        }
        await tester.pumpWidget(_wrapApp(cubit, bridge));
        await tester.pumpAndSettle();
        await tester.tap(_key('bot_instruct_op1'));
        await tester.pumpAndSettle();
        expect(bridge.requestedFileListPaths, isEmpty);
      });
    }

    testWidgets(
      'normal chat @-mention lists owned workers first, disambiguates duplicates, and highlights session token',
      (tester) async {
        cubit.show(
          _buildThread(
            targets: [
              {
                'sessionId': 's-other',
                'name': 'Review',
                'checkedAt': 1,
                'provider': 'claude',
                'projectId': 'project',
                'projectName': 'App',
                'owned': false,
                'canSend': false,
                'status': 'idle',
              },
              {
                'sessionId': 's-owned',
                'name': 'Review',
                'checkedAt': 2,
                'provider': 'codex',
                'projectId': 'project',
                'projectName': 'App',
                'owned': true,
                'canSend': true,
                'status': 'running',
              },
              {
                'sessionId': 's-unique',
                'name': 'Build',
                'checkedAt': 3,
                'provider': 'codex',
                'projectId': 'other',
                'projectName': 'Backend',
                'owned': true,
                'canSend': true,
                'status': 'idle',
              },
            ],
          ),
        );
        await tester.pumpWidget(_wrapApp(cubit, bridge));
        await tester.pumpAndSettle();

        await tester.tap(_key('bot_mention_button'));
        await tester.pumpAndSettle();

        // Owned workers appear before non-owned workers; duplicate names include ID.
        expect(_key('plugin_completion_item_0'), findsOneWidget);
        expect(_key('plugin_completion_item_1'), findsOneWidget);
        expect(_key('plugin_completion_item_2'), findsOneWidget);
        expect(
          find.descendant(
            of: _key('plugin_completion_item_0'),
            matching: find.text('@Review (s-owned)'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: _key('plugin_completion_item_1'),
            matching: find.text('@Build'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: _key('plugin_completion_item_2'),
            matching: find.text('@Review (s-other)'),
          ),
          findsOneWidget,
        );

        // Selecting inserts plain text and highlights as a session mention token.
        await tester.tap(_key('plugin_completion_item_1'));
        await tester.pumpAndSettle();

        final field = tester.widget<TextField>(_key('bot_chat_input'));
        final controller = field.controller! as ComposerTextEditingController;
        expect(controller.text, '@Build ');
        final span = controller.buildTextSpan(
          context: tester.element(_key('bot_chat_input')),
          withComposing: false,
        );
        final tokenSpans =
            span.children?.whereType<TextSpan>().where(
              (s) => s.text == '@Build',
            ) ??
            const [];
        expect(tokenSpans, isNotEmpty);
        expect(tokenSpans.first.style?.fontWeight, FontWeight.w600);
      },
    );

    testWidgets(
      'instruction mode @-mention switches exclusively to target worker project files',
      (tester) async {
        // Session has a worktreePath different from project root.
        bridge.sessions.add(
          SessionInfo.fromJson({
            'id': 'worker',
            'provider': 'codex',
            'name': 'Review',
            'claudeSessionId': 'thread',
            'projectPath': '/root/app',
            'worktreePath': '/worktrees/app-fix',
            'status': 'idle',
          }),
        );
        bridge.setFiles('/worktrees/app-fix', [
          'lib/main.dart',
          'lib/features/bots/bot_composer.dart',
        ]);
        bridge.setFiles('/root/backend', ['server/index.ts']);

        await tester.pumpWidget(_wrapApp(cubit, bridge));
        await tester.pumpAndSettle();

        // Enter instruction mode for existing worker.
        await tester.tap(_key('bot_instruct_op1'));
        await tester.pumpAndSettle();

        expect(bridge.requestedFileListPaths, contains('/worktrees/app-fix'));

        // Trigger @-mention -> shows ONLY files from /worktrees/app-fix, no sessions.
        expect(find.byTooltip('ファイルをメンション'), findsOneWidget);
        await tester.tap(_key('bot_mention_button'));
        await tester.pumpAndSettle();

        expect(_key('plugin_completion_item_0'), findsNothing);
        expect(_key('file_completion_item_0'), findsOneWidget);
        expect(find.text('main.dart'), findsOneWidget);
        expect(find.text('bot_composer.dart'), findsOneWidget);
        expect(find.text('index.ts'), findsNothing);

        // Tap file item -> inserts @<path> and highlights.
        await tester.tap(find.text('bot_composer.dart'));
        await tester.pumpAndSettle();

        final field = tester.widget<TextField>(_key('bot_chat_input'));
        expect(field.controller?.text, '@lib/features/bots/bot_composer.dart ');
      },
    );

    testWidgets(
      'start-worker instruction mode falls back to project roots.first and supports keyboard navigation',
      (tester) async {
        bridge.setFiles('/root/app', ['lib/aa.dart', 'lib/bbb.dart']);
        await tester.pumpWidget(_wrapApp(cubit, bridge));
        await tester.pumpAndSettle();

        // Pick start-worker target.
        await tester.tap(_key('bot_delegate'));
        await tester.pumpAndSettle();
        await tester.tap(_key('bot_execute'));
        await tester.pumpAndSettle();

        expect(bridge.requestedFileListPaths, contains('/root/app'));

        await tester.tap(_key('bot_mention_button'));
        await tester.pumpAndSettle();
        expect(find.text('aa.dart'), findsOneWidget);
        expect(find.text('bbb.dart'), findsOneWidget);

        // Down arrow moves from index 0 (aa.dart) to index 1 (bbb.dart), Enter inserts it.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();

        final field = tester.widget<TextField>(_key('bot_chat_input'));
        expect(field.controller?.text, '@lib/bbb.dart ');

        // Escape dismisses open overlay.
        await tester.tap(_key('bot_mention_button'));
        await tester.pumpAndSettle();
        expect(_key('file_completion_item_0'), findsOneWidget);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(_key('file_completion_item_0'), findsNothing);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );
  });

  group('Input assists, busy indicator, and collapsible prompts', () {
    testWidgets(
      'markdown list auto-continuation, indent/dedent buttons, and desktop shortcuts work',
      (tester) async {
        final settings = SettingsCubit(prefs)..setIndentSize(4);
        addTearDown(settings.close);

        await tester.pumpWidget(_wrapApp(cubit, bridge, settings: settings));
        await tester.pumpAndSettle();

        final field = tester.widget<TextField>(_key('bot_chat_input'));
        final controller = field.controller!;

        // List auto-continuation: typing a single newline after "- item" inserts "- ".
        await tester.tap(_key('bot_chat_input'));
        await tester.pump();
        controller.value = const TextEditingValue(
          text: '- item',
          selection: TextSelection.collapsed(offset: 6),
        );
        await tester.pump();
        controller.value = const TextEditingValue(
          text: '- item\n',
          selection: TextSelection.collapsed(offset: 7),
        );
        await tester.pump();
        expect(controller.text, '- item\n- ');

        // Indent toolbar button uses SettingsCubit indentSize (4).
        await tester.tap(_key('bot_indent_button'));
        await tester.pump();
        expect(controller.text, '- item\n    - ');

        // Dedent toolbar button removes 4 spaces.
        await tester.tap(_key('bot_dedent_button'));
        await tester.pump();
        expect(controller.text, '- item\n- ');

        // Desktop Tab / Shift+Tab indents & dedents.
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        expect(controller.text, '- item\n    - ');

        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pump();
        expect(controller.text, '- item\n- ');

        // Desktop Enter sends message.
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(cubit.commands.single['op'], 'chat');
        expect(cubit.commands.single['text'], '- item\n-');
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    testWidgets(
      'prompt history toolbar button and desktop up/down recall work',
      (tester) async {
        final now = DateTime.now();
        final history = _MemoryPromptHistoryService([
          PromptHistoryEntry(
            id: 'h1',
            text: 'Check CI status',
            projectPath: '/root/app',
            useCount: 1,
            isFavorite: false,
            createdAt: now,
            lastUsedAt: now,
            updatedAt: now,
            commandKind: 'none',
            bridgeIds: const [],
            bridgeNames: const [],
            clientStats: const {},
            sessionStats: const {},
          ),
          PromptHistoryEntry(
            id: 'h2',
            text: 'Run unit tests',
            projectPath: '/root/app',
            useCount: 1,
            isFavorite: false,
            createdAt: now.subtract(const Duration(minutes: 1)),
            lastUsedAt: now.subtract(const Duration(minutes: 1)),
            updatedAt: now.subtract(const Duration(minutes: 1)),
            commandKind: 'none',
            bridgeIds: const [],
            bridgeNames: const [],
            clientStats: const {},
            sessionStats: const {},
          ),
        ]);

        await tester.pumpWidget(
          _wrapApp(cubit, bridge, promptHistory: history),
        );
        await tester.pumpAndSettle();

        expect(_key('bot_prompt_history_button'), findsOneWidget);

        // Desktop Up arrow recalls newest prompt.
        await tester.tap(_key('bot_chat_input'));
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pumpAndSettle();

        final field = tester.widget<TextField>(_key('bot_chat_input'));
        expect(field.controller?.text, 'Check CI status');

        // Second Up recalls older prompt, Down returns to newer.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pumpAndSettle();
        expect(field.controller?.text, 'Run unit tests');
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(field.controller?.text, 'Check CI status');

        // Open prompt history sheet via toolbar button and pick an entry.
        await tester.tap(_key('bot_prompt_history_button'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Run unit tests'));
        await tester.pumpAndSettle();
        expect(field.controller?.text, 'Run unit tests');
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    testWidgets(
      'voice button shows on mobile only when empty and bot not busy',
      (tester) async {
        await tester.pumpWidget(_wrapApp(cubit, bridge));
        await tester.pumpAndSettle();

        expect(_key('bot_voice_button'), findsOneWidget);

        await tester.enterText(_key('bot_chat_input'), 'Hello');
        await tester.pump();
        expect(_key('bot_voice_button'), findsNothing);

        await tester.enterText(_key('bot_chat_input'), '');
        await tester.pump();
        expect(_key('bot_voice_button'), findsOneWidget);

        // When bot is busy, voice button hides and interrupt button appears.
        cubit.show(_buildThread(busy: true));
        await tester.pump();
        expect(_key('bot_voice_button'), findsNothing);
        expect(_key('bot_interrupt'), findsOneWidget);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );

    testWidgets(
      'chat busy indicator appears when bot.busy is true and disappears when false',
      (tester) async {
        cubit.show(_buildThread(busy: true));
        await tester.pumpWidget(
          _wrapApp(cubit, bridge, disableAnimations: true),
        );
        await tester.pumpAndSettle();

        expect(_key('bot_busy_indicator'), findsOneWidget);
        expect(
          find.descendant(
            of: _key('bot_busy_indicator'),
            matching: find.text('Mugi · 作業中'),
          ),
          findsOneWidget,
        );

        cubit.show(_buildThread(busy: false));
        await tester.pumpAndSettle();
        expect(_key('bot_busy_indicator'), findsNothing);
      },
    );

    testWidgets(
      'completed request cards collapse long prompts while proposed cards stay expanded',
      (tester) async {
        const longPrompt =
            'Line 1: investigate the issue carefully\n'
            'Line 2: inspect all callers across the codebase\n'
            'Line 3: update the implementation and edge cases\n'
            'Line 4: add unit tests and run verification';
        cubit.show(
          _buildThread(
            operations: [
              {
                'id': 'done_long',
                'status': 'done',
                'target': _worker,
                'live': true,
                'createdAt': 10,
                'updatedAt': 12,
                'roots': ['/root/app'],
                'action': {'kind': 'send', 'prompt': longPrompt},
              },
              {
                'id': 'proposed_long',
                'status': 'proposed',
                'target': _worker,
                'live': true,
                'createdAt': 11,
                'updatedAt': 12,
                'roots': ['/root/app'],
                'action': {'kind': 'send', 'prompt': longPrompt},
              },
              {
                'id': 'done_short',
                'status': 'done',
                'target': _worker,
                'live': true,
                'createdAt': 12,
                'updatedAt': 13,
                'roots': ['/root/app'],
                'action': {'kind': 'send', 'prompt': 'Short prompt'},
              },
            ],
          ),
        );
        await tester.pumpWidget(_wrapApp(cubit, bridge));
        await tester.pumpAndSettle();

        final timelineScrollable = find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            )
            .first;

        // Short completed prompt has no toggle.
        expect(_key('bot_prompt_toggle_done_short'), findsNothing);
        // Proposed long prompt is never collapsed.
        await tester.scrollUntilVisible(
          _key('bot_operation_proposed_long'),
          180,
          scrollable: timelineScrollable,
        );
        await tester.pumpAndSettle();
        expect(_key('bot_prompt_toggle_proposed_long'), findsNothing);
        // Completed long prompt starts collapsed with expand toggle.
        final toggle = _key('bot_prompt_toggle_done_long');
        await tester.scrollUntilVisible(
          toggle,
          180,
          scrollable: timelineScrollable,
        );
        await tester.pumpAndSettle();
        expect(toggle, findsOneWidget);
        expect(
          find.descendant(of: toggle, matching: find.text('全文を見る')),
          findsOneWidget,
        );

        // Tap to expand -> switches label to collapse and shows SelectableText.
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        expect(
          find.descendant(of: toggle, matching: find.text('折りたたむ')),
          findsOneWidget,
        );

        // Tap again -> collapses back.
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        expect(
          find.descendant(of: toggle, matching: find.text('全文を見る')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'narrow 320px screen with 2x text scale renders composer without overflow',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(320, 640);
        addTearDown(tester.view.reset);
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

        await tester.pumpWidget(_wrapApp(cubit, bridge));
        await tester.pumpAndSettle();

        expect(_key('bot_chat_input').hitTestable(), findsOneWidget);
        expect(_key('bot_delegate').hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);

        // Enter instruction mode and verify bar also renders without overflow.
        await tester.tap(_key('bot_instruct_op1'));
        await tester.pumpAndSettle();
        expect(_key('bot_instruction_bar'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
