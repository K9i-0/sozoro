import 'dart:async';
import 'dart:convert';

import 'package:ccpocket/features/bots/bot_audio.dart';
import 'package:ccpocket/features/bots/bot_avatar.dart';
import 'package:ccpocket/features/bots/bot_calls.dart';
import 'package:ccpocket/features/bots/bot_chat.dart';
import 'package:ccpocket/features/bots/bot_icon.dart';
import 'package:ccpocket/features/bots/bot_icon_picker.dart';
import 'package:ccpocket/features/bots/bot_client.dart';
import 'package:ccpocket/features/bots/bot_editor.dart';
import 'package:ccpocket/features/bots/bot_list.dart';
import 'package:ccpocket/features/bots/bot_models.dart';
import 'package:ccpocket/features/bots/bot_requests.dart';
import 'package:ccpocket/features/bots/bot_settings_tile.dart';
import 'package:ccpocket/features/bots/bot_tabs.dart';
import 'package:ccpocket/features/bots/state/bot_cubit.dart';
import 'package:ccpocket/features/bots/state/bot_state.dart';
import 'package:ccpocket/features/file_peek/file_peek_sheet.dart';
import 'package:ccpocket/features/session_list/widgets/session_list_loading_view.dart';
import 'package:ccpocket/features/settings/state/settings_cubit.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/models/model_picker_style.dart';
import 'package:ccpocket/services/bridge_service.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:ccpocket/widgets/bubbles/user_bubble.dart';
import 'package:ccpocket/widgets/frosted_action_button.dart';
import 'package:ccpocket/widgets/session_card.dart';
import 'package:ccpocket/widgets/session_card/header_widgets.dart';
import 'package:ccpocket/widgets/shared_low_fps_clock.dart';
import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoTabBar;
import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _bot = <String, dynamic>{
  'id': 'bot',
  'version': 1,
  'name': 'Mugi',
  'provider': 'codex',
  'projectIds': ['project'],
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
};

BotThread _thread({
  BotJson profile = const {},
  String status = 'reply',
  String summary = 'A short summary',
  String original = 'Unabridged worker answer',
  String worker = 'idle',
  bool unread = false,
  List<BotJson> additional = const [],
  bool approval = false,
  BotJson issueFields = const {},
  int updatedAt = 10,
  List<String> roots = const ['/root/app'],
  String? worktree = '/work/app',
}) {
  final target = {..._worker, 'status': worker};
  return BotThread({
    'bot': {..._bot, ...profile, if (unread) 'unread': 'report'},
    'targets': [target],
    'messages': [
      if (status == 'reply')
        {
          'id': 'report',
          'at': 42,
          'role': 'reply',
          'operationId': 'request',
          'text': summary,
        },
    ],
    'operations': [
      {
        'id': 'request',
        'status': status,
        ...issueFields,
        'target': target,
        'live': true,
        'approval': approval,
        'createdAt': 1,
        'updatedAt': updatedAt,
        'roots': roots,
        'worktreePath': worktree,
        'action': {
          'kind': 'start',
          'prompt': 'Please review',
          'provider': 'codex',
          'useWorktree': true,
        },
        if (status == 'reply') ...{'reply': original, 'reportId': 'report'},
      },
      ...additional,
    ],
  });
}

/// Feed rendered domain states directly. WebSocket delivery is covered by
/// the Bridge integration tests and the device scenario.
class _CatalogBridge extends BridgeService {
  final reads = <BotJson>[];
  final fileRequests = <String>[];
  final fileUpdates = StreamController<FileListMessage>.broadcast();
  final files = <String, List<String>>{};
  final responses = StreamController<FileContentMessage>.broadcast();
  bool online = false;
  @override
  bool get isConnected => online;
  @override
  Stream<FileContentMessage> get fileContent => responses.stream;
  @override
  String requestProjectFileList(String projectPath, {bool liveOnly = false}) {
    fileRequests.add(projectPath);
    return 'request-${fileRequests.length}';
  }

  @override
  List<String> currentFileListForProject(String projectPath) =>
      files[projectPath] ?? const [];

  @override
  Stream<FileListMessage> fileListMessagesForProject(String projectPath) =>
      fileUpdates.stream.where((update) => update.projectPath == projectPath);

  void setFiles(String project, List<String> paths) {
    files[project] = paths;
    fileUpdates.add(FileListMessage(projectPath: project, files: paths));
  }

  @override
  void send(ClientMessage message) {
    if (message.type == 'read_file') {
      reads.add(jsonDecode(message.toJson()) as BotJson);
    } else {
      super.send(message);
    }
  }

  final lists = StreamController<List<SessionInfo>>.broadcast();
  final catalogs = StreamController<AntigravityCatalogMessage>.broadcast();
  int requests = 0;

  @override
  List<String> codexModels = ['gpt-a', 'gpt-b', 'gpt-6-astra'];
  @override
  Map<String, List<String>> get codexModelReasoningEfforts => {
    'gpt-a': ['low', 'high', 'high'],
    'gpt-b': ['medium', 'high', 'max', 'persistent'],
    'gpt-6-astra': ['none', 'minimal', 'low'],
  };
  @override
  Stream<List<SessionInfo>> get sessionList => lists.stream;
  @override
  bool supportsAntigravityCatalog = true;
  @override
  Set<String> codexFallbackEffortModels = {};
  @override
  AntigravitySettings? antigravityCatalog;
  @override
  Stream<AntigravityCatalogMessage> get antigravityCatalogResults =>
      catalogs.stream;
  @override
  void requestAntigravityCatalog() => requests++;

  @override
  void dispose() {
    responses.close();
    fileUpdates.close();
    lists.close();
    catalogs.close();
    super.dispose();
  }
}

class _ScreenCubit extends BotCubit {
  _ScreenCubit(
    BridgeService bridge,
    SharedPreferences prefs, {
    super.audioFactory,
  }) : super(bridge, prefs, () => const {});

  final commands = <BotJson>[];
  String? failWith;
  List<BotJson> pets = [];
  void projects(List<BotProject> list) => emit(state.copyWith(projects: list));
  void show(
    BotThread thread, {
    BotDisplay display = BotDisplay.stories,
    bool canSetEffort = true,
  }) {
    emit(
      state.copyWith(
        loaded: true,
        supported: true,
        canCall: true,
        canWatch: true,
        canSetEffort: canSetEffort,
        display: display,
        bots: [thread.bot],
        threads: {'bot': thread},
        projects: [
          BotProject({
            'id': 'project',
            'name': 'App',
            'roots': ['/root/app'],
          }),
        ],
      ),
    );
  }

  void empty({bool loaded = true, BotDisplay display = BotDisplay.stories}) =>
      emit(
        state.copyWith(bots: [], threads: {}, loaded: loaded, display: display),
      );

  void checking(BotDisplay display) =>
      emit(BotState(display: display, checkingSupport: true));
  void disconnect() => emit(BotState(display: state.display));
  void restoring(bool value) => emit(state.copyWith(restoring: value));
  void showCall(BotCallState call) => emit(state.copyWith(activeCall: call));

  @override
  Future<void> load(String id) async {}

  @override
  Future<void> refresh() async {}

  @override
  Future<BotJson> send(String op, {String? id, BotJson args = const {}}) async {
    commands.add({'op': op, 'botId': ?id, ...args});
    if (failWith != null) throw BotException(failWith!);
    if (op == 'pets') return {'pets': pets};
    if (op == 'preview') {
      return {'kind': 'image', 'data': pets.single['thumbnail']};
    }
    if (op == 'create' || op == 'update') return {'bot': _bot};
    return {};
  }
}

class _Audio implements BotAudio {
  final pending = Completer<String>();
  int closes = 0;
  bool muted = false;
  @override
  Future<String> offer() => pending.future;
  @override
  Future<void> answer(String sdp) async =>
      fail('No answer expected for an ended call');
  @override
  void mute(bool muted) => this.muted = muted;
  @override
  Future<void> close() async {
    closes++;
  }
}

Finder _key(String value) => find.byKey(ValueKey(value));

Widget _app(_ScreenCubit cubit, Widget child, {bool bar = false}) {
  final nav = GlobalKey<NavigatorState>();
  return RepositoryProvider<BridgeService>.value(
    value: cubit.bridge as BridgeService,
    child: BlocProvider<BotCubit>.value(
      value: cubit,
      child: MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('ja'),
        theme: AppTheme.darkTheme,
        navigatorKey: nav,
        builder: bar
            ? (context, child) => BotCallHost(navigatorKey: nav, child: child!)
            : null,
        home: Scaffold(body: child),
      ),
    ),
  );
}

Widget _chat(_ScreenCubit cubit, {String? focus}) =>
    _app(cubit, BotChatScreen(id: 'bot', focusOperation: focus, onBack: () {}));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _ScreenCubit cubit;
  late _Audio audio;
  late _CatalogBridge bridge;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    bridge = _CatalogBridge();
    audio = _Audio();
    cubit = _ScreenCubit(
      bridge,
      await SharedPreferences.getInstance(),
      audioFactory: (_) => audio,
    );
    cubit.show(_thread());
  });

  tearDown(() async {
    await cubit.close();
    bridge.dispose();
  });

  for (final original in [false, true]) {
    testWidgets(
      'worker file opens from the ${original ? "original" : "report"} without visiting a session',
      (tester) async {
        bridge.online = true;
        const name = 'README.md';
        final root = original ? '/work/app' : '/root/app';
        cubit.show(
          _thread(
            summary: original ? 'See the original' : '`$name`',
            original: name,
            worktree: original ? root : null,
          ),
        );
        await tester.pumpWidget(_chat(cubit));
        await tester.pumpAndSettle();
        if (original) {
          expect(bridge.fileRequests, isEmpty);
          await tester.tap(_key('bot_report_original_request'));
          await tester.pumpAndSettle();
        }
        expect(bridge.fileRequests, [root]);
        bridge.setFiles(root, [name]);
        await tester.pumpAndSettle();
        expect(bridge.fileRequests, [root]);
        expect(bridge.reads, isEmpty);
        await tester.tap(find.text(name, findRichText: true));
        await tester.pump();
        final read = bridge.reads.single;
        expect(read['projectPath'], root);
        expect(read['filePath'], name);
        bridge.responses.add(
          FileContentMessage(
            projectPath: root,
            filePath: name,
            requestId: read['requestId'] as String?,
            content: '# My project',
          ),
        );
        await tester.pumpAndSettle();
        expect(_key('file_peek_close_button'), findsOneWidget);
      },
    );
  }

  testWidgets(
    'worker file lists wait for recovery and refresh only for newer reports',
    (tester) async {
      bridge.online = true;
      BotThread report(int at) =>
          _thread(summary: '`README.md`', original: 'README.md', updatedAt: at);
      cubit.show(report(1));
      cubit.restoring(true);
      await tester.pumpWidget(_chat(cubit));
      await tester.pumpAndSettle();
      expect(bridge.fileRequests, isEmpty);
      cubit.restoring(false);
      await tester.pumpAndSettle();
      expect(bridge.fileRequests, ['/work/app']);
      await tester.tap(_key('bot_report_original_request'));
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      cubit.show(report(1));
      await tester.pumpAndSettle();
      expect(bridge.fileRequests, ['/work/app']);
      cubit.show(report(2));
      await tester.pumpAndSettle();
      expect(bridge.fileRequests, ['/work/app', '/work/app']);
      expect(bridge.reads, isEmpty);
    },
  );

  testWidgets(
    'worker file lists skip changed, unassigned and ambiguous roots',
    (tester) async {
      bridge.online = true;
      cubit.show(_thread(summary: '`README.md`', roots: ['/old/app']));
      await tester.pumpWidget(_chat(cubit));
      await tester.pumpAndSettle();
      cubit.show(_thread(summary: '`README.md`'));
      cubit.projects([]);
      await tester.pumpAndSettle();
      const roots = ['/root/app', '/root/lib'];
      cubit.show(_thread(summary: '`README.md`', roots: roots, worktree: null));
      cubit.projects([
        BotProject({'name': 'App', 'id': 'project', 'roots': roots}),
      ]);
      await tester.pumpAndSettle();
      expect(bridge.fileRequests, isEmpty);
      expect(bridge.reads, isEmpty);
    },
  );

  testWidgets(
    'an open original stays during recovery and closes when its Bot disappears',
    (tester) async {
      await tester.pumpWidget(_chat(cubit));
      await tester.pumpAndSettle();
      await tester.tap(_key('bot_report_original_request'));
      await tester.pumpAndSettle();
      cubit.restoring(true);
      await tester.pumpAndSettle();
      expect(_key('bot_original_text'), findsOneWidget);
      cubit.disconnect();
      await tester.pumpAndSettle();
      expect(_key('bot_original_text'), findsNothing);
    },
  );

  const path = '/Users/example/Downloads/sozoro-bot-workers-05.png';
  for (final original in [false, true]) {
    testWidgets(
      'opens a worker image from ${original ? "original" : "summary"}',
      (tester) async {
        bridge.online = true;
        cubit.show(
          _thread(
            summary: original ? 'See the original' : '[Comparison]($path)',
            original: '![Comparison]($path)',
          ),
        );
        await tester.pumpWidget(_chat(cubit));
        await tester.pumpAndSettle();
        if (original) {
          await tester.tap(_key('bot_report_original_request'));
          await tester.pumpAndSettle();
        }
        expect(bridge.reads, isEmpty);
        await tester.tap(
          original
              ? _key('markdown_image_chip')
              : find.text('Comparison', findRichText: true),
        );
        await tester.pump();
        final read = bridge.reads.single;
        expect(read['projectPath'], '/work/app');
        expect(read['filePath'], path);
        bridge.responses.add(
          FileContentMessage(
            projectPath: '/work/app',
            filePath: path,
            requestId: read['requestId'] as String?,
            content: '',
            kind: 'image',
            mimeType: 'image/png',
            base64: 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(FilePeekImage), findsOneWidget);
      },
    );
  }

  testWidgets('direct Bot link shows the Bridge denial', (tester) async {
    bridge.online = true;
    cubit.show(
      BotThread({
        'bot': _bot,
        'messages': [
          {
            'id': 'direct',
            'role': 'assistant',
            'at': 42,
            'text': '[Denied](file://$path)',
          },
        ],
      }),
    );
    await tester.pumpWidget(_chat(cubit));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Denied', findRichText: true));
    await tester.pump();
    final read = bridge.reads.single;
    expect(read['projectPath'], '/root/app');
    expect(read['filePath'], path);
    bridge.responses.add(
      FileContentMessage(
        projectPath: '/root/app',
        filePath: path,
        requestId: read['requestId'] as String?,
        content: '',
        error: 'Path not allowed',
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Path not allowed'), findsOneWidget);
  });

  testWidgets(
    'first chat offers real help and saves assignments only on review',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);
      cubit.show(
        BotThread({
          'bot': {
            ..._bot,
            'projectIds': [],
            'notes': [],
            'sozoroAssistant': true,
          },
        }),
      );
      await tester.pumpWidget(_chat(cubit));
      await tester.pumpAndSettle();
      expect(find.textContaining('Sozoroの使い方'), findsOneWidget);
      expect(find.textContaining('どんな仕事'), findsNothing);
      expect(tester.getCenter(_key('bot_example')).dx, closeTo(195, 1));
      await tester.tap(_key('bot_example'));
      await tester.pumpAndSettle();
      expect(find.text('Sozoroで何ができる？'), findsOneWidget);
      expect(_key('bot_example'), findsNothing);
      expect(cubit.commands, isEmpty);
      await tester.enterText(_key('bot_chat_input'), 'READMEを調べて');
      await tester.tap(_key('bot_delegate'));
      await tester.pumpAndSettle();
      expect(_key('bot_project_project'), findsOneWidget);
      expect(_key('bot_worktree'), findsNothing);
      await tester.tap(_key('bot_project_picker_done'));
      await tester.pumpAndSettle();
      expect(_key('bot_save'), findsNothing);
      expect(find.text('READMEを調べて'), findsOneWidget);
      await tester.tap(_key('bot_assign_projects'));
      await tester.pumpAndSettle();
      await tester.tap(_key('bot_project_project'));
      await tester.tap(_key('bot_project_picker_done'));
      await tester.pumpAndSettle();
      expect(
        _key('bot_selected_project_project').hitTestable(),
        findsOneWidget,
      );
      expect(find.textContaining('担当を変更すると'), findsOneWidget);
      expect(cubit.commands, isEmpty);
      await tester.tap(_key('bot_save'));
      await tester.pumpAndSettle();
      expect(cubit.commands.single['op'], 'update');
      expect(cubit.commands.single['config']['projectIds'], ['project']);
      expect(find.text('READMEを調べて'), findsOneWidget);
    },
  );

  testWidgets('a project with no sessions offers a read-only first task', (
    tester,
  ) async {
    cubit.show(
      BotThread({
        'bot': {..._bot, 'notes': []},
      }),
    );
    await tester.pumpWidget(_chat(cubit));
    await tester.pumpAndSettle();
    await tester.tap(_key('bot_example'));
    await tester.pumpAndSettle();
    expect(find.text('ファイルを変更せずにプロジェクトの概要を調べて'), findsOneWidget);
    expect(cubit.commands, isEmpty);
  });

  testWidgets('assigned bot suggests a progress question without sending it', (
    tester,
  ) async {
    cubit.show(
      BotThread({
        'bot': {..._bot, 'notes': []},
        'targets': [_worker],
      }),
    );
    await tester.pumpWidget(_chat(cubit));
    await tester.pumpAndSettle();
    await tester.tap(_key('bot_example'));
    await tester.pumpAndSettle();
    expect(find.text('担当プロジェクトの最近の作業をまとめて'), findsOneWidget);
    expect(cubit.commands, isEmpty);
    expect(_key('bot_share_projects'), findsNothing);
  });

  testWidgets(
    'first task and memory updates lead to review and selective deletion',
    (tester) async {
      final profile = {..._bot, 'notes': []};
      cubit.show(BotThread({'bot': profile}));
      await tester.pumpWidget(_chat(cubit));
      await tester.pumpAndSettle();
      expect(find.textContaining('どんな仕事'), findsOneWidget);
      cubit.show(
        BotThread({
          'bot': {
            ...profile,
            'role': '進捗管理',
            'memory': '既存の記憶',
            'notes': [
              {'id': 'one', 'text': 'GraphQL', 'projectId': 'project'},
            ],
          },
          'messages': [
            {
              'role': 'assistant',
              'text': '了解',
              'at': 1,
              'id': 'a',
              'remembered': ['one'],
            },
          ],
        }),
      );
      await tester.pumpAndSettle();
      await tester.tap(_key('bot_remembered_a'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('記憶 · 3'));
      final remove = find.descendant(
        of: _key('bot_note_one'),
        matching: find.byIcon(Icons.delete_outline),
      );
      await tester.ensureVisible(remove);
      await tester.pumpAndSettle();
      await tester.tap(remove);
      await tester.pumpAndSettle();
      await tester.tap(_key('bot_save'));
      await tester.pumpAndSettle();
      final update = cubit.commands.firstWhere((c) => c['op'] == 'update');
      expect(update['forget'], ['one']);
      expect(update['config']['memory'], '既存の記憶');
      expect(update['config']['role'], '進捗管理');
    },
  );

  testWidgets(
    'pet grid loads progressively and stays selectable after failures',
    (tester) async {
      final first = Completer<String?>();
      final lateFrame = Completer<String?>();
      final requested = <String>[];
      String? selected;
      await tester.pumpWidget(
        _app(
          cubit,
          Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                selected = await pickBotPet(
                  context,
                  [
                    for (final id in ['one', 'two', 'three', 'four'])
                      {
                        'id': id,
                        'name': id,
                        'scope': 'account',
                        'pending': true,
                      },
                  ],
                  (id, scope) async {
                    requested.add(id);
                    if (id == 'one') return first.future;
                    if (id == 'two') throw const BotException('invalid_icon');
                    return lateFrame.future;
                  },
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('two'), findsOneWidget);
      expect(requested, ['one']);
      expect(find.byType(Image), findsNothing);
      first.complete(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
      );
      await tester.pumpAndSettle();
      expect(find.byType(Image), findsOneWidget);
      expect(requested, ['one', 'two', 'three']);
      await tester.tap(_key('bot_pet_two'));
      await tester.pumpAndSettle();
      expect(selected, 'two');
      lateFrame.complete(null);
      await tester.pump();
      expect(requested, ['one', 'two', 'three']);
    },
  );

  testWidgets(
    'wide editor shows folders, project management and pet thumbnails',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1100, 900);
      addTearDown(tester.view.reset);
      cubit.projects([
        ...cubit.state.projects,
        BotProject({
          'id': 'f',
          'folderPath': '/api',
          'name': 'API',
          'roots': ['/api'],
        }),
      ]);
      cubit.pets = [
        {
          'id': 'tama',
          'name': 'Tama',
          'thumbnail': 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
        },
      ];
      await tester.pumpWidget(
        _app(
          cubit,
          Builder(
            builder: (context) => TextButton(
              onPressed: () => editBot(context),
              child: const Text('create'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('create'));
      await tester.pumpAndSettle();
      expect(tester.getSize(find.byType(BotEditor)).width, 580);
      expect(find.byType(TextField), findsOneWidget);
      await tester.tap(_key('bot_select_projects'));
      await tester.pumpAndSettle();
      expect(_key('bot_manage_projects'), findsOneWidget);
      expect(_key('bot_project_project'), findsOneWidget);
      await tester.tap(_key('bot_project_f'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<CheckboxListTile>(_key('bot_project_f')).value,
        isTrue,
      );
      await tester.tap(_key('bot_project_picker_done'));
      await tester.pumpAndSettle();
      expect(_key('bot_selected_project_f'), findsOneWidget);
      expect(find.byType(TextField), findsOneWidget);
      await tester.tap(_key('bot_icon'));
      await tester.pumpAndSettle();
      await tester.tap(_key('bot_icon_host'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Tama'), findsOneWidget);
      expect(find.byType(Image), findsOneWidget);
      await tester.tap(_key('bot_pet_tama'));
      await tester.pumpAndSettle();
      expect(cubit.commands.last['icon'], {'kind': 'host', 'petId': 'tama'});
      expect(_key('bot_pet_tama'), findsNothing);
      expect(
        find.descendant(of: _key('bot_icon'), matching: find.byType(Image)),
        findsOneWidget,
      );
    },
  );

  Future<void> tap(WidgetTester tester, String key) async {
    await tester.tap(_key(key));
    await tester.pumpAndSettle();
  }

  testWidgets('bot overrides start unset and only include offered levels', (
    tester,
  ) async {
    await tester.pumpWidget(_app(cubit, const BotEditor()));
    await tester.pumpAndSettle();
    expect(find.text('既定'), findsNWidgets(2));
    await tap(tester, 'bot_effort');
    expect(_key('bot_effort_default_option'), findsNothing);
    await tap(tester, 'bot_model');
    await tap(tester, 'bot_model_gpt-a_option');
    await tap(tester, 'bot_effort');
    expect(_key('bot_effort_low_option'), findsOneWidget);
    expect(_key('bot_effort_high_option'), findsOneWidget);
    expect(_key('bot_effort_none_option'), findsNothing);
    expect(_key('bot_effort_medium_option'), findsNothing);
    await tap(tester, 'bot_effort_high_option');
    await tap(tester, 'bot_model');
    await tap(tester, 'bot_model_gpt-a_option');
    expect(find.text('High'), findsOneWidget);
    await tap(tester, 'bot_model');
    await tap(tester, 'bot_model_gpt-6-astra_option');
    expect(find.text('既定'), findsOneWidget);
    await tap(tester, 'bot_effort');
    expect(_key('bot_effort_none_option'), findsNothing);
    expect(_key('bot_effort_minimal_option'), findsNothing);
    await tap(tester, 'bot_effort_low_option');
    await tester.enterText(_key('bot_name'), 'Mugi');
    await tester.pump();
    await tap(tester, 'bot_save');
    final config = cubit.commands.last['config'] as BotJson;
    expect(config['provider'], 'codex');
    expect(config['model'], 'gpt-6-astra');
    expect(config['effort'], 'low');
  });

  testWidgets('model and effort use popup and enabled model preferences', (
    tester,
  ) async {
    final settings = SettingsCubit(cubit.prefs)
      ..setModelPickerStyle(ModelPickerStyle.popupMenu)
      ..setEnabledCodexModels({'gpt-b'})
      ..setShowExtendedCodexEfforts(false)
      ..setShowCodexPersistent(false);
    addTearDown(settings.close);
    await tester.pumpWidget(
      BlocProvider.value(
        value: settings,
        child: _app(cubit, const BotEditor()),
      ),
    );
    await tester.pumpAndSettle();
    await tap(tester, 'bot_model');
    expect(_key('bot_model_gpt-a_option'), findsNothing);
    expect(
      tester.widget(_key('bot_model_gpt-b_option')),
      isA<PopupMenuItem<String>>(),
    );
    await tap(tester, 'bot_model_gpt-b_option');
    await tap(tester, 'bot_effort');
    expect(_key('bot_effort_persistent_option'), findsNothing);
    expect(_key('bot_effort_max_option'), findsNothing);
    await tap(tester, 'bot_effort_medium_option');
    expect(find.text('Medium'), findsOneWidget);
    await tap(tester, 'bot_model');
    await tap(tester, 'bot_model_default_option');
    expect(find.text('既定'), findsNWidgets(2));
  });

  testWidgets('edits can clear an override and preserve an unknown model', (
    tester,
  ) async {
    final bot = BotProfile({..._bot, 'model': 'legacy-name', 'effort': 'high'});
    await tester.pumpWidget(_app(cubit, BotEditor(bot: bot)));
    await tester.pumpAndSettle();
    expect(find.text('legacy-name'), findsOneWidget);
    expect(find.text('High'), findsOneWidget);
    await tap(tester, 'bot_effort');
    expect(_key('bot_effort_high_option'), findsNothing);
    await tap(tester, 'bot_effort_default_option');
    await tap(tester, 'bot_save');
    final config = cubit.commands.last['config'] as BotJson;
    expect(config['model'], 'legacy-name');
    expect(config['effort'], isEmpty);
  });

  testWidgets(
    'live catalogs replace fallback levels without altering the selection',
    (tester) async {
      bridge.codexFallbackEffortModels = {'gpt-a'};
      await tester.pumpWidget(_app(cubit, const BotEditor()));
      await tester.pumpAndSettle();
      await tap(tester, 'bot_model');
      await tap(tester, 'bot_model_gpt-a_option');
      await tap(tester, 'bot_effort');
      expect(_key('bot_effort_default_option'), findsNothing);
      bridge.codexFallbackEffortModels = {};
      bridge.lists.add(const []);
      await tester.pumpAndSettle();
      await tap(tester, 'bot_effort');
      await tap(tester, 'bot_effort_high_option');
      bridge.codexModels = ['gpt-b'];
      bridge.lists.add(const []);
      await tester.pumpAndSettle();
      expect(find.text('gpt-a'), findsOneWidget);
      expect(find.text('High'), findsOneWidget);
      await tap(tester, 'bot_provider_antigravity');
      expect(find.text('既定'), findsNWidgets(2));
      expect(bridge.requests, 1);
      bridge.catalogs.add(const AntigravityCatalogMessage(error: 'offline'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('リトライ'));
      await tester.pumpAndSettle();
      expect(bridge.requests, 2);
      await tap(tester, 'bot_provider_codex');
      expect(find.text('既定'), findsNWidgets(2));
    },
  );

  testWidgets(
    'late Antigravity discovery exposes only the selected family levels',
    (tester) async {
      bridge.supportsAntigravityCatalog = false;
      await tester.pumpWidget(
        _app(cubit, const BotEditor(provider: 'antigravity')),
      );
      await tester.pumpAndSettle();
      expect(bridge.requests, 0);
      bridge.supportsAntigravityCatalog = true;
      bridge.antigravityCatalog = const AntigravitySettings(
        baseModel: 'flash',
        thoughtLevel: 'high',
        modelOptions: [
          AntigravityModelOption(
            id: 'flash',
            name: 'Flash',
            thoughtLevels: ['high', 'low'],
          ),
          AntigravityModelOption(
            id: 'pro',
            name: 'Pro',
            thoughtLevels: ['medium'],
          ),
          AntigravityModelOption(id: 'basic', name: 'Basic'),
        ],
      );
      bridge.catalogs.add(
        AntigravityCatalogMessage(catalog: bridge.antigravityCatalog),
      );
      await tester.pumpAndSettle();
      expect(find.text('既定'), findsNWidgets(2));
      await tap(tester, 'bot_model');
      expect(_key('bot_model_gpt-a_option'), findsNothing);
      await tap(tester, 'bot_model_flash_option');
      await tap(tester, 'bot_effort');
      expect(_key('bot_effort_medium_option'), findsNothing);
      expect(
        tester.getTopLeft(find.text('Low')).dy,
        lessThan(tester.getTopLeft(find.text('High')).dy),
      );
      await tap(tester, 'bot_effort_low_option');
      await tap(tester, 'bot_model');
      await tap(tester, 'bot_model_basic_option');
      await tap(tester, 'bot_effort');
      expect(_key('bot_effort_default_option'), findsNothing);
      await tap(tester, 'bot_model');
      await tap(tester, 'bot_model_pro_option');
      await tap(tester, 'bot_effort');
      expect(_key('bot_effort_low_option'), findsNothing);
      await tap(tester, 'bot_effort_medium_option');
      await tester.enterText(_key('bot_name'), 'Aoi');
      await tester.pump();
      await tap(tester, 'bot_save');
      final config = cubit.commands.last['config'] as BotJson;
      expect(config['provider'], 'antigravity');
      expect(config['model'], 'pro');
      expect(config['effort'], 'medium');
    },
  );

  testWidgets(
    'a busy bot explains when edits apply and lets the user recover from a stale effort',
    (tester) async {
      final profile = {
        ..._bot,
        'busy': true,
        'model': 'gpt-a',
        'effort': 'low',
      };
      cubit.show(BotThread({'bot': profile}));
      await tester.pumpWidget(
        _app(cubit, BotEditor(bot: cubit.state.bots.first)),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('次の依頼'), findsNothing);
      await tap(tester, 'bot_effort');
      await tap(tester, 'bot_effort_high_option');
      expect(find.textContaining('次の依頼'), findsOneWidget);
      cubit.failWith = 'unsupported_effort';
      await tap(tester, 'bot_save');
      expect(find.textContaining('選択したエフォート'), findsOneWidget);
      cubit.failWith = null;
      await tap(tester, 'bot_model');
      await tap(tester, 'bot_model_default_option');
      expect(find.textContaining('選択したエフォート'), findsNothing);
      await tap(tester, 'bot_save');
      final config = cubit.commands.last['config'] as BotJson;
      expect(config['model'], isEmpty);
      expect(config['effort'], isEmpty);
    },
  );

  testWidgets('old Bridges allow model edits but never receive effort', (
    tester,
  ) async {
    cubit.show(_thread(), canSetEffort: false);
    await tester.pumpWidget(
      _app(cubit, BotEditor(bot: cubit.state.bots.first)),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Bridge の更新'), findsOneWidget);
    await tap(tester, 'bot_model');
    await tap(tester, 'bot_model_gpt-b_option');
    await tap(tester, 'bot_effort');
    expect(_key('bot_effort_default_option'), findsNothing);
    await tap(tester, 'bot_save');
    final config = cubit.commands.last['config'] as BotJson;
    expect(config['model'], 'gpt-b');
    expect(config.containsKey('effort'), isFalse);
  });

  testWidgets('editor keeps the project selection and model while filtering', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(375, 812);
    addTearDown(tester.view.reset);
    cubit.projects([
      ...cubit.state.projects,
      for (int i = 0; i < 7; i++)
        BotProject({
          'id': 'p$i',
          'name': 'Client $i',
          'roots': ['/root/client-$i', '/root/shared/lib-$i'],
        }),
    ]);
    await tester.pumpWidget(_app(cubit, const BotEditor()));
    await tester.pumpAndSettle();
    final save = _key('bot_save');
    expect(tester.widget<TextButton>(save).onPressed, isNull);
    await tester.enterText(_key('bot_name'), '  ');
    await tester.pump();
    expect(tester.widget<TextButton>(save).onPressed, isNull);
    await tester.enterText(_key('bot_name'), 'Rin');
    await tester.tap(_key('bot_model'));
    await tester.pumpAndSettle();
    await tester.tap(_key('bot_model_gpt-a_option'));
    await tester.pumpAndSettle();
    await tester.tap(_key('bot_provider_codex'));
    await tester.pumpAndSettle();
    expect(find.text('A'), findsOneWidget);
    expect(tester.widget<TextButton>(save).onPressed, isNotNull);
    await tester.tap(_key('bot_select_projects'));
    await tester.pumpAndSettle();
    await tester.tap(_key('bot_project_project'));
    await tester.pumpAndSettle();
    final search = _key('bot_project_search');
    await tester.enterText(search, 'LIB-6');
    await tester.pumpAndSettle();
    expect(_key('bot_project_project'), findsNothing);
    expect(tester.widget<Text>(_key('bot_project_picker_count')).data, '1');
    await tester.tap(_key('bot_project_p6'));
    await tester.enterText(search, 'missing');
    await tester.pumpAndSettle();
    expect(find.text('一致するプロジェクトがありません'), findsOneWidget);
    await tester.tap(_key('bot_project_search_clear'));
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(_key('bot_project_picker_count')).data, '2');
    expect(
      tester.widget<CheckboxListTile>(_key('bot_project_project')).value,
      isTrue,
    );
    await tester.tap(_key('bot_project_picker_done'));
    await tester.pumpAndSettle();
    expect(find.text('担当プロジェクト · 2'), findsOneWidget);
    expect(_key('bot_selected_project_project'), findsOneWidget);
    expect(_key('bot_selected_project_p6'), findsOneWidget);
    expect(find.text('A'), findsOneWidget);
    await tester.tap(_key('bot_provider_antigravity'));
    await tester.pumpAndSettle();
    expect(find.text('A'), findsNothing);
  });

  testWidgets('small screens with large text keep bot actions in reach', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    cubit.empty();
    await tester.pumpWidget(_app(cubit, const BotStories(embedded: true)));
    await tester.pumpAndSettle();
    await tester.tap(_key('bot_first'));
    await tester.pumpAndSettle();
    expect(_key('bot_name').hitTestable(), findsOneWidget);
    final codex = tester.getRect(_key('bot_provider_codex'));
    final agy = tester.getRect(_key('bot_provider_antigravity'));
    expect(codex.bottom, lessThanOrEqualTo(agy.top));
    await tester.scrollUntilVisible(
      _key('bot_select_projects'),
      150,
      scrollable: find
          .ancestor(of: _key('bot_model'), matching: find.byType(Scrollable))
          .first,
    );
    await tester.pumpAndSettle();
    expect(_key('bot_select_projects').hitTestable(), findsOneWidget);
    await tester.tap(_key('bot_select_projects'));
    await tester.pumpAndSettle();
    expect(_key('bot_project_project').hitTestable(), findsOneWidget);
    expect(_key('bot_project_picker_done').hitTestable(), findsOneWidget);

    cubit.show(_thread(status: 'sent', worker: 'running'));
    await tester.pumpWidget(_app(cubit, const BotsScreen()));
    await tester.pumpAndSettle();
    expect(_key('bot_edit_bot').hitTestable(), findsOneWidget);
    await tester.pumpWidget(_chat(cubit));
    await tester.pumpAndSettle();
    await tester.tap(_key('bot_worker_approvals'));
    await tester.pumpAndSettle();
    expect(_key('bot_pending_request').hitTestable(), findsOneWidget);
    expect(_key('bot_chat_input').hitTestable(), findsOneWidget);
    await tester.tap(_key('bot_delegate'));
    await tester.pumpAndSettle();
    expect(_key('bot_worktree'), findsOneWidget);
    await tester.scrollUntilVisible(
      _key('bot_execute'),
      180,
      scrollable: find
          .ancestor(of: _key('bot_worktree'), matching: find.byType(Scrollable))
          .first,
    );
    await tester.pumpAndSettle();
    expect(_key('bot_execute').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'connection skeleton reserves the story height only in story layouts',
    (tester) async {
      final loading = _key('bot_stories_loading');
      cubit.checking(BotDisplay.hidden);
      await tester.pumpWidget(_app(cubit, const SessionListLoadingView()));
      expect(loading, findsNothing);
      expect(find.byType(SessionListSkeleton), findsOneWidget);
      cubit.checking(BotDisplay.tabs);
      await tester.pump();
      expect(loading, findsNothing);
      await tester.pumpWidget(
        _app(cubit, const SessionListLoadingView(embedded: true)),
      );
      expect(loading, findsOneWidget);
      cubit.checking(BotDisplay.stories);
      await tester.pumpWidget(_app(cubit, const SessionListLoadingView()));
      final slot = tester.getRect(loading);
      expect(_key('bot_first'), findsNothing);
      cubit.show(_thread());
      await tester.pump();
      expect(tester.getRect(_key('bot_stories')), slot);
      expect(loading, findsNothing);
      cubit.disconnect();
      await tester.pump();
      expect(loading, findsNothing);
      expect(_key('bot_stories'), findsNothing);
    },
  );

  testWidgets(
    'card skeleton switches directly to a bot card or the empty state',
    (tester) async {
      cubit.empty(loaded: false, display: BotDisplay.tabs);
      await tester.pumpWidget(_app(cubit, const BotsScreen()));
      expect(_key('bot_cards_loading'), findsOneWidget);
      expect(_key('bot_create_empty'), findsNothing);
      cubit.show(_thread(), display: BotDisplay.tabs);
      await tester.pump();
      expect(_key('bot_cards_loading'), findsNothing);
      expect(_key('bot_card_bot'), findsOneWidget);
      cubit.empty(display: BotDisplay.tabs);
      await tester.pump();
      expect(_key('bot_create_empty'), findsOneWidget);
    },
  );

  for (final first in [true, false]) {
    testWidgets(
      'Bots tab opens editor from ${first ? "empty state" : "plus button"}',
      (tester) async {
        cubit.show(_thread(), display: BotDisplay.tabs);
        if (first) cubit.empty(display: BotDisplay.tabs);
        await tester.pumpWidget(
          _app(cubit, const BotTabContent(usageSummary: SizedBox.shrink())),
        );
        expect(find.byType(FloatingActionButton), findsNothing);
        expect(_key('bot_create'), findsOneWidget);
        expect(_key('bot_select_sessions'), findsNothing);
        expect(find.text('Bots'), findsNothing);
        await tester.tap(_key(first ? 'bot_create_empty' : 'bot_create'));
        await tester.pumpAndSettle();
        expect(_key('bot_name'), findsOneWidget);
      },
    );
  }

  testWidgets('first bot occupies the same story slot and opens the editor', (
    tester,
  ) async {
    cubit.empty(loaded: false);
    await tester.pumpWidget(_app(cubit, const BotStories(embedded: true)));
    expect(_key('bot_first'), findsNothing);

    cubit.empty(display: BotDisplay.tabs);
    await tester.pumpAndSettle();
    final first = _key('bot_first');
    final slot = tester.getRect(first);
    expect(slot.shortestSide, greaterThanOrEqualTo(48));
    expect(find.bySemanticsLabel('Bot を作成'), findsOneWidget);
    expect(_key('bot_story_all'), findsNothing);
    expect(_key('bot_story_call'), findsNothing);
    await tester.tap(first);
    await tester.pumpAndSettle();
    expect(_key('bot_name'), findsOneWidget);
    await tester.tap(find.byType(CloseButton));
    await tester.pumpAndSettle();

    cubit.show(_thread(), display: BotDisplay.tabs);
    await tester.pumpAndSettle();
    expect(first, findsNothing);
    expect(tester.getRect(_key('bot_story_bot')), slot);
    expect(_key('bot_story_all'), findsOneWidget);
    expect(_key('bot_story_call'), findsOneWidget);
    await tester.pumpWidget(_app(cubit, const BotStories(embedded: false)));
    expect(_key('bot_stories'), findsNothing);
  });

  testWidgets(
    'a compact bot list keeps the preview and both actions accessible',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(300, 650);
      addTearDown(tester.view.reset);
      cubit.show(
        BotThread({
          'bot': {..._bot, 'lastMessage': 'テスト完了', 'busy': true},
        }),
      );
      await tester.pumpWidget(_app(cubit, const BotsScreen()));
      expect(find.text('テスト完了'), findsOneWidget);
      expect(find.textContaining('担当 worker 0'), findsNothing);
      expect(_key('bot_call_bot'), findsOneWidget);
      expect(find.byIcon(Icons.bolt_rounded), findsOneWidget);
      await tester.tap(_key('bot_edit_bot'));
      await tester.pumpAndSettle();
      expect(_key('bot_name'), findsOneWidget);
      expect(
        find.descendant(
          of: _key('bot_icon'),
          matching: find.byIcon(Icons.bolt_rounded),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: _key('bot_icon'),
          matching: find.byIcon(Icons.edit_rounded),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'explicit hiding removes stories, worker badge and session call entrance',
    (tester) async {
      await tester.pumpWidget(
        _app(
          cubit,
          const Column(
            children: [
              BotStories(embedded: true),
              BotOriginBadge(
                origin: BotOrigin(botId: 'bot', operationId: 'request'),
              ),
              SessionCallButton(sessionId: 'worker'),
              BotSettingsTile(),
            ],
          ),
        ),
      );
      expect(_key('bot_story_bot'), findsOneWidget);
      expect(_key('bot_origin_request'), findsOneWidget);
      expect(_key('session_call_bot'), findsOneWidget);
      await tester.tap(_key('bot_display'));
      await tester.pumpAndSettle();
      await tester.tap(_key('bot_display_hidden'));
      await tester.pumpAndSettle();
      expect(_key('bot_story_bot'), findsNothing);
      expect(_key('bot_origin_request'), findsNothing);
      expect(_key('session_call_bot'), findsNothing);
      expect(cubit.state.threads, isEmpty);
      expect(_key('bot_display'), findsOneWidget);
    },
  );

  testWidgets(
    'call targets with the same name show their status and distinct IDs',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      for (final (id, status) in [
        ('a1', 'idle'),
        ('a2', 'running'),
        ('a3', 'stopped'),
      ]) {
        bridge.sessions.add(
          SessionInfo.fromJson({
            'id': id,
            'provider': 'codex',
            'name': 'Review',
            'projectPath': r'C:\Work\App',
            'status': status,
          }),
        );
      }
      await tester.pumpWidget(
        _app(
          cubit,
          RepositoryProvider<BridgeService>.value(
            value: bridge,
            child: Builder(
              builder: (context) => TextButton(
                onPressed: () => selectSessionsForCall(context),
                child: const Text('Select'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Select'));
      await tester.pumpAndSettle();
      expect(find.text('App · Review'), findsNWidgets(2));
      expect(find.text('Codex · 待機中 · a1'), findsOneWidget);
      expect(find.text('Codex · 実行中 · a2'), findsOneWidget);
      expect(_key('bot_target_a3'), findsNothing);
      await tester.tap(_key('bot_target_a2'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<CheckboxListTile>(_key('bot_target_a1')).value,
        isFalse,
      );
      expect(
        tester.widget<CheckboxListTile>(_key('bot_target_a2')).value,
        isTrue,
      );
      expect(find.text('通話 · 1'), findsOneWidget);
      expect(cubit.commands, isEmpty);
    },
  );

  testWidgets(
    'worker cards keep the sender avatar in line with the project label',
    (tester) async {
      const worker = {
        'id': 'worker',
        'sessionId': 'thread',
        'provider': 'codex',
        'name': 'Worker',
        'projectPath': '/root/app',
        'botOrigin': {'botId': 'bot', 'operationId': 'request'},
      };
      await tester.pumpWidget(
        _app(
          cubit,
          Column(
            children: [
              RunningSessionCard(
                session: SessionInfo.fromJson(worker),
                onTap: () {},
              ),
              RecentSessionCard(
                session: RecentSession.fromJson(worker),
                onTap: () {},
              ),
            ],
          ),
        ),
      );
      final cards = [
        find.byType(RunningSessionCard),
        find.byType(RecentSessionCard),
      ];
      final heights = [for (final card in cards) tester.getSize(card).height];
      for (final card in cards) {
        final avatar = find.descendant(
          of: card,
          matching: find.byType(BotAvatar),
        );
        final label = find.descendant(
          of: card,
          matching: find.byType(SessionProjectBadge),
        );
        final iconRect = tester.getRect(avatar);
        final labelRect = tester.getRect(label);
        expect(tester.widget<BotAvatar>(avatar).plain, isTrue);
        expect(iconRect.height, closeTo(labelRect.height, 1));
        expect(iconRect.center.dy, labelRect.center.dy);
        expect(labelRect.left - iconRect.right, inInclusiveRange(0, 4));
      }
      cubit.setDisplay(BotDisplay.hidden);
      await tester.pumpAndSettle();
      expect(find.byType(BotAvatar), findsNothing);
      for (final (index, card) in cards.indexed) {
        expect(tester.getSize(card).height, closeTo(heights[index], 1));
      }
    },
  );

  testWidgets(
    'recent worker badge opens independently of resume and respects hiding',
    (tester) async {
      final recent =
          RecentSession.fromJson({
                'sessionId': 'thread',
                'provider': 'codex',
                'name': 'Worker',
                'projectPath': '/root/app',
                'botOrigin': {'botId': 'bot', 'operationId': 'request'},
                'firstPrompt':
                    '[ccpocket message from "Mugi" (codex, session bot)]\n'
                    'Please review\n[ccpocket: sent by another agent session, not by the user. bot-operation=request]',
              })
              .copyWithName(name: 'Renamed')
              .copyWithCodexApprovalDefaults(
                approvalPolicy: 'on-request',
                approvalsReviewer: 'user',
              );
      var resumes = 0;
      await tester.pumpWidget(
        _app(
          cubit,
          SizedBox(
            width: 300,
            child: RecentSessionCard(session: recent, onTap: () => resumes++),
          ),
        ),
      );
      expect(find.text('Please review', findRichText: true), findsOneWidget);
      expect(
        find.textContaining('[ccpocket', findRichText: true),
        findsNothing,
      );
      await tester.tap(_key('bot_origin_request'));
      await tester.pumpAndSettle();
      expect(resumes, 0);
      await tester.tap(find.text('Renamed', findRichText: true));
      await tester.pumpAndSettle();
      expect(resumes, 1);
      cubit.setDisplay(BotDisplay.hidden);
      await tester.pumpAndSettle();
      expect(_key('bot_origin_request'), findsNothing);
    },
  );

  testWidgets(
    'worker messages link to a known bot only while the device shows bots',
    (tester) async {
      const text =
          '[ccpocket message from "Mugi" (codex, session bot)]\n'
          'Please review\n[ccpocket: sent by another agent session, not by the user. bot-operation=request]';
      await tester.pumpWidget(_app(cubit, const UserBubble(text: text)));
      final sender = tester.widget<BotAvatar>(find.byType(BotAvatar));
      expect(sender.size, BotAvatar.inlineSize);
      expect(sender.plain, isTrue);
      expect(
        tester.widget<InkWell>(_key('session_message_sender')).onTap,
        isNotNull,
      );
      expect(find.bySemanticsLabel(RegExp('起動元の依頼を開く')), findsOneWidget);
      cubit.setDisplay(BotDisplay.hidden);
      await tester.pumpAndSettle();
      expect(
        tester.widget<InkWell>(_key('session_message_sender')).onTap,
        isNull,
      );
      expect(find.bySemanticsLabel(RegExp('起動元の依頼を開く')), findsNothing);
      expect(find.text('Please review'), findsOneWidget);
    },
  );

  testWidgets(
    'tab ordering preserves the current tab and multi-pane uses stories',
    (tester) async {
      cubit.show(_thread(), display: BotDisplay.tabs);
      await tester.pumpWidget(
        _app(
          cubit,
          BlocBuilder<BotCubit, BotState>(
            builder: (context, state) => Column(
              children: [
                const BotStories(embedded: false),
                const BotStories(embedded: true),
                BotTabs(
                  botsFirst: state.botsFirst,
                  selected: state.botsSelected,
                ),
              ],
            ),
          ),
        ),
      );
      expect(_key('bot_stories'), findsOneWidget);
      expect(
        tester.getCenter(_key('bot_tab_bots')).dx,
        greaterThan(tester.getCenter(_key('bot_tab_sessions')).dx),
      );
      BotGlyph tabGlyph() => tester
          .widget<BotIcon>(
            find.descendant(
              of: _key('bot_tab_bots'),
              matching: find.byType(BotIcon),
            ),
          )
          .glyph;
      expect(tabGlyph(), BotGlyph.bot);
      await tester.tap(_key('bot_tab_bots'));
      await tester.pumpAndSettle();
      expect(tabGlyph(), BotGlyph.selected);
      cubit.setFirst(true);
      await tester.pumpAndSettle();
      expect(
        tester.getCenter(_key('bot_tab_bots')).dx,
        lessThan(tester.getCenter(_key('bot_tab_sessions')).dx),
      );
      expect(cubit.state.botsSelected, isTrue);
      expect(
        tester
            .widget<CupertinoTabBar>(find.byType(CupertinoTabBar))
            .currentIndex,
        0,
      );
    },
  );

  testWidgets(
    'floating tabs stay centered without badges and keep session creation',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 568));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      cubit.show(_thread(unread: true), display: BotDisplay.tabs);
      var creates = 0;
      const bottom = EdgeInsets.only(bottom: 34);
      await tester.pumpWidget(
        _app(
          cubit,
          MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 568),
              padding: bottom,
              viewPadding: bottom,
              textScaler: TextScaler.linear(2),
            ),
            child: Scaffold(
              extendBody: true,
              bottomNavigationBar: BlocBuilder<BotCubit, BotState>(
                builder: (context, state) => BotTabs(
                  botsFirst: state.botsFirst,
                  selected: state.botsSelected,
                  onNewSession: () => creates++,
                ),
              ),
            ),
          ),
        ),
      );
      final bar = find.byType(CupertinoTabBar);
      final frame = tester.getRect(bar);
      final create = _key('new_session_fab');
      final button = tester.getRect(create);
      expect(frame.center.dx, 160);
      expect(frame.bottom, lessThanOrEqualTo(568 - bottom.bottom));
      expect(frame.height, button.height);
      expect(frame.center.dy, button.center.dy);
      expect(frame.right, lessThan(button.left));
      expect(button.right, lessThan(320));
      expect(cubit.state.bots.single.needsAttention, isTrue);
      expect(find.byType(Badge), findsNothing);
      await tester.tap(create);
      await tester.pumpAndSettle();
      expect(creates, 1);
      expect(cubit.state.botsSelected, isFalse);
      await tester.tap(find.text('Bots'));
      await tester.pumpAndSettle();
      expect(cubit.state.botsSelected, isTrue);
      expect(create, findsNothing);
      expect(tester.getRect(bar), frame);
      cubit.show(_thread(), display: BotDisplay.tabs);
      await tester.pumpAndSettle();
      expect(find.byType(Badge), findsNothing);
      await tester.tap(find.text('セッション'));
      await tester.pumpAndSettle();
      expect(create, findsOneWidget);
      expect(tester.getRect(bar), frame);
      expect(creates, 1);
    },
    variant: TargetPlatformVariant.all(),
  );

  testWidgets(
    'history scrolls behind the fixed avatar and clears it at the start',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 760));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      tester.view.padding = const FakeViewPadding(top: 90);
      addTearDown(tester.view.resetPadding);
      cubit.show(_thread(summary: List.filled(30, 'History').join('\n')));
      await tester.pumpWidget(_chat(cubit));
      await tester.pumpAndSettle();
      final bar = tester.getRect(find.byType(AppBar));
      final avatar = tester.getRect(_key('bot_avatar_menu'));
      final list = find.byKey(const ValueKey(('bot_timeline', 'bot')));
      expect(tester.getTopLeft(list).dy, closeTo(bar.top, 1));
      final position = tester.widget<ListView>(list).controller!.position;
      position.jumpTo(position.maxScrollExtent);
      await tester.pumpAndSettle();
      final first = _key('bot_item_request');
      final start = tester.getTopLeft(first).dy;
      expect(start, greaterThanOrEqualTo(bar.bottom));
      position.jumpTo(position.pixels - (start - avatar.center.dy));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(first).dy, closeTo(avatar.center.dy, 1));
      expect(tester.getRect(_key('bot_avatar_menu')), avatar);
      await tester.tap(_key('bot_avatar_menu'));
      await tester.pumpAndSettle();
      expect(find.text('Bot を編集'), findsOneWidget);
    },
  );

  testWidgets('narrow chat centers a long bot name above a worker alert', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 568));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const name = 'A very long name for the project assistant';
    cubit.show(
      _thread(
        status: 'unknown',
        profile: const {
          'name': name,
          'workerIssueId': 'request',
          'workerIssueStatus': 'unknown',
          'issueToken': 'summary',
        },
        issueFields: const {'workerIssueToken': 'exact'},
      ),
    );
    await tester.pumpWidget(_chat(cubit));
    await tester.pumpAndSettle();
    final bar = find.byType(AppBar);
    Finder inBar(Finder finder) => find.descendant(of: bar, matching: finder);
    final avatar = inBar(find.byType(BotAvatar));
    final title = inBar(find.text(name));
    final status = inBar(find.text('待機中'));
    for (final item in [avatar, title, status]) {
      expect(tester.getCenter(item).dx, 160);
    }
    expect(
      tester.getBottomLeft(avatar).dy,
      lessThan(tester.getTopLeft(title).dy),
    );
    expect(
      tester.getBottomLeft(title).dy,
      lessThan(tester.getTopLeft(status).dy),
    );
    expect(tester.widget<Text>(title).overflow, TextOverflow.ellipsis);
    expect(
      inBar(find.textContaining('Codex', findRichText: true)),
      findsNothing,
    );
    expect(
      inBar(find.byType(FrostedActionButton)).hitTestable(),
      findsOneWidget,
    );
    expect(inBar(find.byType(BackButton)).hitTestable(), findsOneWidget);
    expect(
      tester.getTopLeft(_key('bot_attention_request')).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(bar).dy),
    );
    expect(find.text('解決済みにする').first.hitTestable(), findsOneWidget);
  });

  testWidgets('avatar and overflow both offer calls, avatar also opens edit', (
    tester,
  ) async {
    await tester.pumpWidget(_chat(cubit));
    await tester.pumpAndSettle();
    expect(_key('bot_call_bot'), findsNothing);
    for (final menu in ['bot_avatar_menu', 'bot_chat_menu']) {
      await tester.tap(_key(menu));
      await tester.pumpAndSettle();
      expect(find.text('Bot を編集'), findsOneWidget);
      expect(
        _key('bot_menu_history'),
        menu == 'bot_chat_menu' ? findsOneWidget : findsNothing,
      );
      await tester.tap(find.text('通話'));
      await tester.pumpAndSettle();
      expect(cubit.state.activeCall?.botId, 'bot');
      await cubit.hangup();
      await tester.pumpAndSettle();
    }
    audio.pending.complete('late offer');
    cubit.show(_thread(profile: const {'provider': 'antigravity'}));
    await tester.pumpAndSettle();
    await tester.tap(_key('bot_avatar_menu'));
    await tester.pumpAndSettle();
    expect(find.text('通話'), findsNothing);
    await tester.tap(find.text('Bot を編集'));
    await tester.pumpAndSettle();
    expect(_key('bot_name'), findsOneWidget);
  });

  testWidgets('bot menu reopens after returning from watches on iOS', (
    tester,
  ) async {
    await tester.pumpWidget(_chat(cubit));
    await tester.pumpAndSettle();
    await tester.tap(_key('bot_chat_menu'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('スケジュール (0)'));
    await tester.pumpAndSettle();
    expect(_key('bot_watch_add'), findsOneWidget);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await tester.tap(_key('bot_chat_menu'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Bot を編集'));
    await tester.pumpAndSettle();
    expect(_key('bot_name'), findsOneWidget);
    expect(find.text('Codex'), findsWidgets);
    expect(cubit.commands, isEmpty);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('disconnect dismisses the open bot menu with the chat', (
    tester,
  ) async {
    await tester.pumpWidget(_chat(cubit));
    await tester.tap(_key('bot_chat_menu'));
    await tester.pumpAndSettle();
    expect(find.text('Bot を削除'), findsOneWidget);
    cubit.disconnect();
    await tester.pumpAndSettle();
    expect(_key('bot_chat_menu'), findsNothing);
    expect(find.text('Bot を削除'), findsNothing);
    expect(cubit.commands, isEmpty);
  });

  testWidgets('system back dismisses the bot menu before the chat', (
    tester,
  ) async {
    await tester.pumpWidget(_chat(cubit));
    await tester.tap(_key('bot_chat_menu'));
    await tester.pumpAndSettle();
    expect(find.text('Bot を編集'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Bot を編集'), findsNothing);
    expect(_key('bot_chat_menu'), findsOneWidget);
  });

  testWidgets('Claude sharing needs confirmation and lasts one message', (
    tester,
  ) async {
    cubit.show(
      BotThread({
        'bot': _bot,
        'targets': [
          {..._worker, 'provider': 'claude', 'owned': false, 'canSend': false},
        ],
      }),
    );
    await tester.pumpWidget(_chat(cubit));
    await tester.tap(_key('bot_share_claude'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Claude · App'));
    await tester.pumpAndSettle();
    expect(cubit.commands, isEmpty);
    await tester.tap(_key('bot_confirm'));
    await tester.pumpAndSettle();
    for (final text in ['with context', 'without context']) {
      await tester.enterText(_key('bot_chat_input'), text);
      await tester.pump();
      await tester.tap(_key('bot_send'));
      await tester.pumpAndSettle();
    }
    expect(cubit.commands.map((m) => m['text']), [
      'with context',
      'without context',
    ]);
    expect(cubit.commands.first['shareClaude'], ['worker']);
    expect(cubit.commands.last, isNot(contains('shareClaude')));
  });

  testWidgets('resolves only the displayed worker from the alert or card', (
    tester,
  ) async {
    cubit.show(
      _thread(
        status: 'unknown',
        profile: const {
          'workerIssueId': 'request',
          'workerIssueStatus': 'unknown',
          'issueToken': 'summary',
        },
        issueFields: const {'workerIssueToken': 'exact'},
      ),
    );
    await tester.pumpWidget(_chat(cubit));
    final resolve = find.text('解決済みにする');
    expect(resolve, findsNWidgets(2));
    cubit.failWith = 'operation_conflict';
    await tester.tap(resolve.first);
    await tester.pumpAndSettle();
    expect(find.textContaining('別の端末で変更'), findsOneWidget);
    expect(find.text('要確認'), findsOneWidget);
    cubit.failWith = null;
    await tester.ensureVisible(resolve.last);
    await tester.tap(resolve.last);
    await tester.pumpAndSettle();
    const command = {
      'op': 'dismissIssue',
      'botId': 'bot',
      'operationId': 'request',
      'token': 'exact',
    };
    expect(cubit.commands, [command, command]);
    cubit.show(
      _thread(status: 'unknown', issueFields: const {'issueDismissed': true}),
    );
    await tester.pumpAndSettle();
    expect(resolve, findsNothing);
    expect(_key('bot_attention_request'), findsNothing);
    expect(find.text('要確認'), findsNothing);
    expect(find.text('解決済み'), findsOneWidget);
    expect(find.text('依頼の結果不明'), findsOneWidget);
  });

  testWidgets('resolves a read failure from its card without a summary alert', (
    tester,
  ) async {
    cubit.show(
      _thread(
        status: 'failure',
        issueFields: const {'workerIssueToken': 'failed'},
      ),
    );
    await tester.pumpWidget(_chat(cubit));
    await tester.tap(find.text('解決済みにする'));
    await tester.pumpAndSettle();
    expect(cubit.commands.single, {
      'op': 'dismissIssue',
      'botId': 'bot',
      'operationId': 'request',
      'token': 'failed',
    });
    cubit.show(
      _thread(status: 'failure', issueFields: const {'issueDismissed': true}),
    );
    await tester.pumpAndSettle();
    expect(find.text('解決済み'), findsOneWidget);
    expect(find.text('依頼失敗'), findsOneWidget);
  });

  testWidgets('legacy dismissal is available only for an isolated alert', (
    tester,
  ) async {
    const issue = {
      'workerIssueId': 'request',
      'workerIssueStatus': 'unknown',
      'issueToken': 'legacy',
    };
    cubit.show(
      _thread(
        status: 'unknown',
        profile: {...issue, 'error': 'interrupted', 'errorId': 'other'},
      ),
    );
    await tester.pumpWidget(_chat(cubit));
    expect(find.text('解決済みにする'), findsNothing);
    cubit.show(_thread(status: 'unknown', profile: issue));
    await tester.pumpAndSettle();
    await tester.tap(find.text('解決済みにする').first);
    await tester.pumpAndSettle();
    expect(cubit.commands.single, {
      'op': 'dismissIssue',
      'botId': 'bot',
      'token': 'legacy',
    });
  });

  test(
    'invalidates closed chat details when resolving from the list',
    () async {
      cubit.show(
        _thread(
          status: 'unknown',
          issueFields: const {'workerIssueToken': 'snapshot'},
        ),
      );
      await cubit.dismissIssue('bot', 'snapshot', operationId: 'request');
      expect(cubit.state.threads, isEmpty);
    },
  );

  testWidgets('worker issue remains actionable as bot finishes, then clears', (
    tester,
  ) async {
    const issue = {'workerIssueId': 'request', 'workerIssueStatus': 'unknown'};
    cubit.show(_thread(status: 'unknown', profile: {...issue, 'busy': true}));
    await tester.pumpWidget(_chat(cubit));
    expect(find.byIcon(Icons.bolt_rounded), findsOneWidget);
    expect(find.byIcon(Icons.priority_high_rounded), findsWidgets);
    expect(find.textContaining('依頼の結果不明 · Review'), findsOneWidget);
    cubit.show(_thread(status: 'unknown', profile: issue));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.bolt_rounded), findsNothing);
    expect(find.textContaining('待機中'), findsOneWidget);
    await tester.tap(_key('bot_attention_request'));
    await tester.pumpAndSettle();
    expect(_key('bot_latest'), findsOneWidget);
    expect(cubit.commands, isEmpty);
    cubit.show(_thread(status: 'unknown'));
    await tester.pumpAndSettle();
    expect(_key('bot_attention_request'), findsNothing);
    expect(find.byIcon(Icons.priority_high_rounded), findsNothing);
  });

  testWidgets('pending approval and a failed request have separate links', (
    tester,
  ) async {
    cubit.show(
      _thread(
        status: 'sent',
        approval: true,
        worker: 'waiting_approval',
        profile: const {
          'waiting': true,
          'workerIssueId': 'older',
          'workerIssueStatus': 'failure',
        },
        additional: const [
          {
            'id': 'older',
            'status': 'failure',
            'action': {'kind': 'send', 'prompt': 'Review'},
            'createdAt': 0,
            'updatedAt': 1,
          },
        ],
      ),
    );
    await tester.pumpWidget(_chat(cubit));
    expect(_key('bot_attention_request'), findsOneWidget);
    expect(_key('bot_attention_older'), findsOneWidget);
    expect(find.textContaining('承認待ち · Review'), findsOneWidget);
    expect(find.textContaining('依頼失敗 · '), findsOneWidget);
    await tester.tap(_key('bot_attention_request'));
    await tester.pumpAndSettle();
    expect(_key('bot_latest'), findsOneWidget);
    expect(cubit.commands, isEmpty);
  });

  testWidgets(
    'request and summary share one original, and an older focus does not mark a report read',
    (tester) async {
      cubit.show(_thread(unread: true));
      await tester.pumpWidget(_chat(cubit, focus: 'request'));
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(_key('bot_item_request')).dy,
        greaterThanOrEqualTo(tester.getBottomLeft(find.byType(AppBar)).dy - 1),
      );
      expect(cubit.commands, isEmpty);
      expect(_key('bot_original_request'), findsOneWidget);
      expect(find.text('返信あり'), findsOneWidget);
      expect(
        tester.getCenter(_key('bot_original_request')).dy,
        closeTo(tester.getCenter(find.text('報告を見る')).dy, 1),
      );
      expect(
        find.text('Unabridged worker answer', findRichText: true),
        findsNothing,
      );
      expect(find.textContaining('/work/app'), findsNothing);
      await tester.tap(_key('bot_location_request'));
      await tester.pumpAndSettle();
      expect(find.textContaining('/work/app'), findsOneWidget);
      await tester.tap(_key('bot_latest'));
      await tester.pumpAndSettle();
      expect(cubit.commands.single, {
        'op': 'read',
        'botId': 'bot',
        'messageId': 'report',
      });
      expect(
        find.textContaining('A short summary', findRichText: true),
        findsWidgets,
      );
      await tester.tap(_key('bot_report_original_request'));
      await tester.pumpAndSettle();
      expect(_key('bot_original_text'), findsOneWidget);
      expect(
        find.text('Unabridged worker answer', findRichText: true),
        findsOneWidget,
      );
      expect(cubit.commands, hasLength(1));
    },
  );

  testWidgets(
    'floating actions keep the last report links reachable at phone width',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      cubit.show(_thread(summary: 'Long report. ' * 100));
      await tester.pumpWidget(_chat(cubit));
      await tester.pumpAndSettle();
      final report = tester.getRect(_key('bot_item_report'));
      final original = _key('bot_report_original_request');
      expect(report.width, 320);
      expect(
        report.bottom,
        lessThan(tester.getTopLeft(_key('bot_delegate')).dy),
      );
      for (final control in [
        find.text('依頼を見る'),
        original,
        _key('bot_delegate'),
        _key('bot_worker_approvals'),
      ]) {
        expect(control.hitTestable(), findsOneWidget);
      }
      await tester.tap(original);
      await tester.pumpAndSettle();
      expect(_key('bot_original_text'), findsOneWidget);
    },
  );

  testWidgets('a missing request opens the latest message and marks it read', (
    tester,
  ) async {
    cubit.show(_thread(unread: true));
    await tester.pumpWidget(_chat(cubit, focus: 'compacted-request'));
    await tester.pumpAndSettle();
    expect(_key('bot_report_original_request').hitTestable(), findsOneWidget);
    expect(_key('bot_latest'), findsNothing);
    expect(cubit.commands.single, {
      'op': 'read',
      'botId': 'bot',
      'messageId': 'report',
    });
  });

  testWidgets('draft survives a reconnect while availability is rechecked', (
    tester,
  ) async {
    await tester.pumpWidget(_chat(cubit));
    await tester.enterText(_key('bot_chat_input'), 'Draft');
    cubit.disconnect();
    await tester.pump();
    expect(_key('bot_send'), findsNothing);
    cubit.show(_thread());
    await tester.pumpAndSettle();
    expect(find.text('Draft'), findsOneWidget);
    expect(cubit.commands, isEmpty);
    await tester.tap(_key('bot_send'));
    await tester.pumpAndSettle();
    expect(cubit.commands.single['text'], 'Draft');
    expect(find.text('Draft'), findsNothing);
  });

  Future<void> openTargetPicker(WidgetTester tester) async {
    await tester.pumpWidget(
      _app(
        cubit,
        Builder(
          builder: (context) => TextButton(
            onPressed: () => selectRequestTarget(
              context,
              cubit.state.threads['bot']!,
              targetId: 'worker',
              supplement: true,
            ),
            child: const Text('Compose'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Compose'));
    await tester.pumpAndSettle();
  }

  testWidgets('a long selected destination always shows its worker ID', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 760);
    addTearDown(tester.view.reset);
    cubit.show(
      BotThread({
        'bot': _bot,
        'targets': [
          {
            ..._worker,
            'name': 'codex-worker',
            'projectName':
                'A very long project name that will truncate the worker',
            'status': 'running',
          },
        ],
      }),
    );
    await openTargetPicker(tester);
    expect(find.text('worker').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'target picker shortens home paths in display while preserving raw roots in expected payload',
    (tester) async {
      cubit.projects([
        BotProject({
          'id': 'project',
          'name': 'App',
          'roots': ['/Users/alice/workspace/app'],
        }),
      ]);
      await tester.pumpWidget(_chat(cubit));
      await tester.pumpAndSettle();
      await tester.tap(_key('bot_delegate'));
      await tester.pumpAndSettle();
      expect(find.text('~/workspace/app'), findsOneWidget);
      expect(find.text('/Users/alice/workspace/app'), findsNothing);
      await tester.tap(_key('bot_execute'));
      await tester.pumpAndSettle();
      await tester.enterText(_key('bot_chat_input'), 'Check build');
      await tester.pumpAndSettle();
      await tester.tap(_key('bot_send'));
      await tester.pumpAndSettle();
      expect(cubit.commands.single['expected'], {
        'roots': ['/Users/alice/workspace/app'],
      });
    },
  );

  testWidgets(
    'a pending reply allows just a supplement and owner stop, retry preserves operation id',
    (tester) async {
      cubit.show(_thread(status: 'sent', worker: 'running'));
      await tester.pumpWidget(_chat(cubit));
      await tester.pumpAndSettle();
      await tester.tap(_key('bot_delegate'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('既存のセッション'));
      await tester.pumpAndSettle();
      expect(_key('bot_request_send'), findsNothing);
      expect(_key('bot_request_supplement'), findsOneWidget);
      expect(_key('bot_request_stop'), findsOneWidget);
      await tester.tap(_key('bot_request_supplement'));
      await tester.pumpAndSettle();
      await tester.tap(_key('bot_execute'));
      await tester.pumpAndSettle();
      await tester.enterText(_key('bot_chat_input'), 'Add this');
      await tester.pumpAndSettle();
      cubit.failWith = 'timeout';
      await tester.tap(_key('bot_send'));
      await tester.pumpAndSettle();
      expect(cubit.commands.single['action'], {
        'kind': 'supplement',
        'targetId': 'worker',
        'prompt': 'Add this',
      });
      expect(cubit.commands.single['expected'], {
        'conversationId': 'thread',
        'provider': 'codex',
        'projectId': 'project',
      });
      cubit.failWith = null;
      await tester.tap(_key('bot_send'));
      await tester.pumpAndSettle();
      expect(cubit.commands, hasLength(2));
      expect(
        cubit.commands.first['operationId'],
        cubit.commands.last['operationId'],
      );
      expect(cubit.state.threads['bot']!.waitingFor('worker'), isTrue);
    },
  );

  testWidgets(
    'worker finishing while composing cannot silently change supplement to send',
    (tester) async {
      cubit.show(_thread(status: 'sent', worker: 'running'));
      await tester.pumpWidget(_chat(cubit));
      await tester.pumpAndSettle();
      await tester.tap(_key('bot_delegate'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('既存のセッション'));
      await tester.pumpAndSettle();
      await tester.tap(_key('bot_request_supplement'));
      await tester.pumpAndSettle();
      await tester.tap(_key('bot_execute'));
      await tester.pumpAndSettle();
      await tester.enterText(_key('bot_chat_input'), 'Add this');
      await tester.pumpAndSettle();

      cubit.show(_thread(status: 'reply'));
      await tester.pumpAndSettle();
      expect(tester.widget<IconButton>(_key('bot_send')).onPressed, isNull);
      expect(cubit.commands, isEmpty);

      await tester.tap(_key('bot_instruction_bar'));
      await tester.pumpAndSettle();
      expect(_key('bot_request_supplement'), findsNothing);
      expect(_key('bot_request_send'), findsOneWidget);
      expect(
        tester.widget<FilledButton>(_key('bot_execute')).onPressed,
        isNull,
      );
      expect(cubit.commands, isEmpty);

      await tester.tap(_key('bot_request_send'));
      await tester.pumpAndSettle();
      await tester.tap(_key('bot_execute'));
      await tester.pumpAndSettle();
      await tester.tap(_key('bot_send'));
      await tester.pumpAndSettle();
      expect(cubit.commands.single['action'], {
        'kind': 'send',
        'targetId': 'worker',
        'prompt': 'Add this',
      });
    },
  );

  testWidgets('watch conditions and intervals stay separate on a phone', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(360, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(_chat(cubit));
    Future<void> tap(Finder target) async {
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    await tap(_key('bot_chat_menu'));
    await tap(find.text('スケジュール (0)'));
    await tap(_key('bot_watch_add'));
    await tap(_key('bot_watch_check'));
    await tap(find.text('CI の実行状況').last);
    await tap(find.text('一度だけ確認').last);
    await tap(find.text('条件が成立したとき').last);
    final hint = find.text('失敗した実行があるとき');
    expect(
      tester.getBottomLeft(hint).dy,
      lessThan(tester.getTopLeft(find.text('間隔（分）')).dy),
    );
    await tap(_key('bot_watch_check'));
    await tap(find.text('ディスク空き容量').last);
    expect(hint, findsNothing);
    expect(find.text('空き容量が下回ったら通知（GiB）'), findsOneWidget);
    await tester.ensureVisible(_key('bot_watch_propose'));
    await tester.pumpAndSettle();
    expect(_key('bot_watch_propose').hitTestable(), findsOneWidget);
    expect(cubit.commands, isEmpty);
  });

  testWidgets(
    'watch proposal shows reviewed command and submits only with explicit approval',
    (tester) async {
      final spec = <String, dynamic>{
        'name': 'Worktrees',
        'projectId': 'project',
        'check': 'worktrees',
        'mode': 'change',
        'at': 1800000000000,
        'timeZone': '+09:00',
        'intervalMinutes': 10,
      };
      final action = {'kind': 'watch', 'watch': spec};
      cubit.show(
        _thread(
          additional: [
            {
              'id': 'watch',
              'action': action,
              'createdAt': 65,
              'updatedAt': 65,
              'status': 'proposed',
              'check': {
                'command': 'git',
                'args': ['worktree', 'list'],
                'output': 'worktrees',
              },
              'roots': ['/root/app'],
            },
          ],
        ),
      );
      await tester.pumpWidget(_chat(cubit, focus: 'watch'));
      await tester.pumpAndSettle();
      expect(find.textContaining('git worktree list'), findsOneWidget);
      expect(find.textContaining('/root/app'), findsOneWidget);
      expect(cubit.commands, isEmpty);
      await tester.tap(_key('bot_approve_watch'));
      await tester.pumpAndSettle();
      expect(cubit.commands.single['action'], action);
      expect(cubit.commands.single['operationId'], 'watch');
    },
  );

  testWidgets(
    'call bar points to pending voice work and has mute and end controls',
    (tester) async {
      cubit.show(
        _thread(
          additional: [
            {
              'id': 'voice',
              'action': {'kind': 'stop', 'targetId': 'worker'},
              'voice': true,
              'createdAt': 60,
              'updatedAt': 60,
              'status': 'proposed',
            },
          ],
        ),
      );
      cubit.showCall(
        const BotCallState(
          botId: 'bot',
          id: 'call',
          targets: ['worker'],
          connected: true,
        ),
      );
      await tester.pumpWidget(_app(cubit, const Text('Session'), bar: true));
      expect(find.textContaining('Mugi · 通話中'), findsOneWidget);
      expect(find.textContaining('確認待ち'), findsOneWidget);
      expect(find.textContaining('Review'), findsOneWidget);
      await tester.tap(_key('bot_call_mute'));
      await tester.pump();
      expect(cubit.state.activeCall!.muted, isTrue);
      await tester.tap(_key('bot_call_hangup'));
      await tester.pumpAndSettle();
      expect(_key('bot_call_bar'), findsNothing);
      expect(find.text('Session'), findsOneWidget);
    },
  );

  test(
    'stopping a call before microphone access resolves discards the late offer',
    () async {
      final pending = cubit.call('bot', ['worker'], []);
      expect(cubit.state.activeCall?.connected, isFalse);
      await cubit.hangup();
      audio.pending.complete('late offer');
      await pending;
      expect(audio.closes, 1);
      expect(cubit.state.activeCall, isNull);
      expect(cubit.state.callError, isNull);
      expect(cubit.preferred('worker'), isNull);
    },
  );

  test('permission failure releases the audio session and keeps text chat available', () async {
    final pending = cubit.call('bot', [], []);
    audio.pending.completeError(const BotException('microphone'));
    await pending;
    expect(audio.closes, 1);
    expect(cubit.state.callError, 'microphone');
    expect(cubit.state.activeCall, isNull);
    expect(cubit.state.threads['bot']!.bot.name, 'Mugi');
  });

  group('Android rendering cost', () {
    // 1x1 transparent PNG; the tests read the sprite offset, not the pixels.
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
    );

    tearDown(() {
      debugUseLowFpsStatusAnimationsOverride = null;
      debugDefaultTargetPlatformOverride = null;
      SharedAnimationClock.instance.resetForTest();
    });

    double spriteX(WidgetTester tester) => tester
        .widget<Transform>(
          find.descendant(
            of: find.byType(BotAvatar),
            matching: find.byType(Transform),
          ),
        )
        .transform
        .getTranslation()
        .x;

    testWidgets('pets use one centered cell without the circular image mask', (
      tester,
    ) async {
      debugUseLowFpsStatusAnimationsOverride = false;
      final avatar = find.byType(BotAvatar);
      Finder inside(Type type) =>
          find.descendant(of: avatar, matching: find.byType(type));
      for (final size in [BotAvatar.inlineSize, 50.0, 66.0]) {
        await tester.pumpWidget(
          _app(
            cubit,
            Center(
              child: BotAvatar(
                size: size,
                preview: BotArtwork(png, animated: true),
              ),
            ),
          ),
        );
        expect(inside(ClipOval), findsNothing);
        expect(inside(ColoredBox), findsNothing);
        final frame = tester.getRect(inside(ClipRect));
        expect(frame.center, tester.getCenter(avatar));
        expect(frame.height, size);
        expect(frame.width, closeTo(size * 192 / 208, .001));
        final image = tester.widget<Image>(inside(Image));
        expect(image.width, closeTo(frame.width * 8, .001));
        expect(image.filterQuality, FilterQuality.low);
        expect(spriteX(tester), 0);
        await tester.pump(const Duration(milliseconds: 300));
        expect(spriteX(tester), closeTo(-frame.width, .001));
      }

      await tester.pumpWidget(
        _app(
          cubit,
          Center(child: BotAvatar(preview: BotArtwork(png, animated: false))),
        ),
      );
      expect(inside(ClipOval), findsOneWidget);
      expect(inside(ColoredBox), findsOneWidget);
      expect(tester.widget<Image>(inside(Image)).fit, BoxFit.cover);
    });

    testWidgets('idle pets rest after a few loops on the shared clock', (
      tester,
    ) async {
      debugUseLowFpsStatusAnimationsOverride = true;
      SharedAnimationClock.instance.resetForTest();
      await tester.pumpWidget(
        _app(
          cubit,
          Center(child: BotAvatar(preview: BotArtwork(png, animated: true))),
        ),
      );
      await tester.pump();
      final first = spriteX(tester);
      expect(SharedAnimationClock.instance.hasActiveListeners, isTrue);

      await tester.pump(const Duration(milliseconds: 400));
      expect(spriteX(tester), isNot(first));

      // The idle row lasts 1.1 s per loop.
      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 67));
      }
      expect(SharedAnimationClock.instance.hasActiveListeners, isFalse);
      expect(spriteX(tester), first);
      await tester.pump(const Duration(seconds: 2));
      expect(spriteX(tester), first);
    });

    Future<void> pumpPet(WidgetTester tester, {BotProfile? bot}) async {
      await tester.pumpWidget(
        _app(
          cubit,
          Center(
            child: BotAvatar(
              bot: bot,
              preview: BotArtwork(png, animated: true),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    Future<Set<double>> spriteXsOver(WidgetTester tester, Duration span) async {
      final xs = <double>{};
      for (
        var t = Duration.zero;
        t < span;
        t += const Duration(milliseconds: 67)
      ) {
        await tester.pump(const Duration(milliseconds: 67));
        xs.add(spriteX(tester));
      }
      return xs;
    }

    testWidgets('busy pets keep animating on the shared clock', (tester) async {
      debugUseLowFpsStatusAnimationsOverride = true;
      SharedAnimationClock.instance.resetForTest();
      await pumpPet(tester, bot: BotProfile({..._bot, 'busy': true}));
      await tester.pump(const Duration(seconds: 5));
      expect(SharedAnimationClock.instance.hasActiveListeners, isTrue);
      expect(
        await spriteXsOver(tester, const Duration(seconds: 1)),
        hasLength(greaterThan(1)),
      );
    });

    testWidgets('idle pets keep looping on their own timers elsewhere', (
      tester,
    ) async {
      debugUseLowFpsStatusAnimationsOverride = false;
      await pumpPet(tester);
      for (var i = 0; i < 50; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(SharedAnimationClock.instance.hasActiveListeners, isFalse);
      expect(
        await spriteXsOver(tester, const Duration(milliseconds: 1200)),
        hasLength(greaterThan(1)),
      );
    });

    for (final android in [true, false]) {
      testWidgets(
        'floating tabs ${android ? "stay opaque without" : "blur with"} frosted glass',
        (tester) async {
          debugDefaultTargetPlatformOverride = android
              ? TargetPlatform.android
              : TargetPlatform.iOS;
          cubit.show(_thread(), display: BotDisplay.tabs);
          await tester.pumpWidget(
            _app(cubit, const BotTabs(botsFirst: false, selected: false)),
          );
          final bar = find.byType(CupertinoTabBar);
          expect(
            find.descendant(
              of: find.byType(BotTabs),
              matching: find.byType(BackdropFilter),
            ),
            android ? findsNothing : findsOneWidget,
          );
          expect(
            tester.widget<CupertinoTabBar>(bar).opaque(tester.element(bar)),
            android,
          );
          debugDefaultTargetPlatformOverride = null;
        },
      );
    }
  });
}
