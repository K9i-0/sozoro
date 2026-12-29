import 'dart:async';

import 'package:ccpocket/features/bots/bot_editor.dart';
import 'package:ccpocket/features/bots/bot_models.dart';
import 'package:ccpocket/features/bots/bot_requests.dart';
import 'package:ccpocket/features/bots/state/bot_cubit.dart';
import 'package:ccpocket/features/settings/sections/bot_settings_section.dart';
import 'package:ccpocket/features/settings/state/settings_cubit.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/services/bridge_service.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _TestBridge extends BridgeService {
  final _lists = StreamController<List<SessionInfo>>.broadcast();
  final _catalogs = StreamController<AntigravityCatalogMessage>.broadcast();

  @override
  bool codexAutoReviewDisabled = false;

  @override
  List<String> codexModels = ['gpt-a', 'gpt-b'];

  @override
  Map<String, List<String>> get codexModelReasoningEfforts => {
    'gpt-a': ['low', 'high'],
    'gpt-b': ['medium', 'high'],
  };

  @override
  List<String> get claudeModels => ['default', 'opus', 'haiku'];

  @override
  List<ClaudeModelOption> get claudeModelOptions => const [
    ClaudeModelOption(value: 'default', displayName: 'Default (recommended)'),
    ClaudeModelOption(value: 'opus', displayName: 'Opus'),
    ClaudeModelOption(value: 'haiku', displayName: 'Haiku'),
  ];

  @override
  Map<String, List<String>> get claudeModelEfforts => {
    'default': ['low', 'xhigh'],
    'opus': ['low', 'max'],
    'haiku': [],
  };

  @override
  Stream<List<SessionInfo>> get sessionList => _lists.stream;

  @override
  bool supportsAntigravityCatalog = true;

  @override
  AntigravitySettings? antigravityCatalog = const AntigravitySettings(
    models: [
      AntigravityModel(id: 'flash-low', name: 'Flash Low'),
      AntigravityModel(id: 'flash-high', name: 'Flash High'),
    ],
    modelOptions: [
      AntigravityModelOption(
        id: 'flash',
        name: 'Flash',
        thoughtLevels: ['low', 'high'],
      ),
    ],
  );

  @override
  Stream<AntigravityCatalogMessage> get antigravityCatalogResults =>
      _catalogs.stream;

  @override
  void requestAntigravityCatalog() {}

  final copilotRequests = <Provider>[];
  bool copilotOn = false;
  AcpSettings? copilotCatalog = const AcpSettings(
    modelOptions: [
      AcpModelOption(
        id: 'sonnet',
        name: 'Sonnet',
        thoughtLevels: ['high', 'low'],
      ),
    ],
  );

  @override
  bool offersProvider(Provider provider) =>
      provider == Provider.copilot ? copilotOn : super.offersProvider(provider);

  @override
  bool supportsProviderCatalog(Provider provider) =>
      provider == Provider.copilot || super.supportsProviderCatalog(provider);

  @override
  AcpSettings? providerCatalog(Provider provider) =>
      provider != Provider.copilot
      ? super.providerCatalog(provider)
      : copilotCatalog;

  @override
  void requestProviderCatalog(Provider provider) {
    if (provider == Provider.copilot) copilotRequests.add(provider);
  }

  @override
  void dispose() {
    _lists.close();
    _catalogs.close();
    super.dispose();
  }
}

class _TestCubit extends BotCubit {
  _TestCubit(BridgeService bridge, SharedPreferences prefs)
    : super(
        bridge,
        prefs,
        () => const {'bot_worker_defaults_v1', 'bot_order_v1'},
        bridgeIdentity: () => 'home',
      );

  final commands = <BotJson>[];

  void seed({
    required BotProfile bot,
    bool canConfigurePermissions = true,
    bool canSetEffort = true,
    BotWorkerSettings? defaults,
    int version = 1,
    bool claude = false,
    bool copilot = false,
    bool? autoClose,
  }) {
    emit(
      state.copyWith(
        loaded: true,
        supported: true,
        canSetEffort: canSetEffort,
        canConfigurePermissions: canConfigurePermissions,
        canUseClaudeWorkers: claude,
        canUseCopilot: copilot,
        canAutoCloseWorkers: claude,
        workerDefaults: defaults == null
            ? null
            : (
                version: version,
                settings: defaults,
                autoCloseWorkers: autoClose,
              ),
        display: BotDisplay.stories,
        bots: [bot],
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

  @override
  Future<void> refresh() async {}

  @override
  Future<void> load(String id) async {}

  @override
  Future<BotJson> send(String op, {String? id, BotJson args = const {}}) async {
    commands.add({'op': op, 'botId': ?id, ...args});
    if (op == 'setWorkerDefaults') {
      final defaults = args['workerDefaults'] as BotJson;
      return {
        'workerDefaults': {
          ...defaults,
          'version': (defaults['version'] as int) + 1,
        },
      };
    }
    return {
      'bot': {
        'id': id ?? 'new-bot',
        'version': 2,
        'name': 'Test',
        'provider': 'codex',
        'projectIds': <String>[],
      },
    };
  }
}

Finder _key(String value) => find.byKey(ValueKey(value));

Future<void> _scrollAndTap(WidgetTester tester, String key) async {
  final target = _key(key);
  await tester.scrollUntilVisible(
    target,
    240,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<void> _select(WidgetTester tester, String field, String option) async {
  await _scrollAndTap(tester, field);
  final target = _key('${field}_$option');
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _TestBridge bridge;
  late _TestCubit cubit;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    bridge = _TestBridge();
    cubit = _TestCubit(bridge, prefs);
  });

  tearDown(() async {
    await cubit.close();
    bridge.dispose();
  });

  Widget wrap(Widget child, {SettingsCubit? settings}) =>
      MultiRepositoryProvider(
        providers: [RepositoryProvider<BridgeService>.value(value: bridge)],
        child: MultiBlocProvider(
          providers: [
            BlocProvider<BotCubit>.value(value: cubit),
            if (settings != null) BlocProvider.value(value: settings),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            locale: const Locale('ja'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: child,
          ),
        ),
      );

  BotProfile sampleBot({
    String provider = 'codex',
    String permissionMode = '',
    BotJson? workerSettings,
    bool busy = false,
  }) => BotProfile({
    'id': 'bot-1',
    'version': 1,
    'name': 'Mugi',
    'provider': provider,
    'permissionMode': permissionMode,
    'workerSettings': ?workerSettings,
    'busy': busy,
    'projectIds': ['project'],
  });

  test('BotWorkerSettings parses defaults and round-trips JSON', () {
    expect(BotWorkerSettings.fromJson(null).isDefault, isTrue);
    final parsed = BotWorkerSettings.fromJson({
      'codex': {
        'model': 'gpt-a',
        'effort': 'high',
        'permissionMode': 'fullAccess',
      },
      'antigravity': {
        'model': 'flash',
        'effort': 'low',
        'permissionMode': 'bypassPermissions',
      },
    });
    expect(parsed.isDefault, isFalse);
    expect(parsed.codex.model, 'gpt-a');
    expect(parsed.codex.effort, 'high');
    expect(parsed.codex.permissionMode, 'fullAccess');
    expect(parsed.antigravity.model, 'flash');
    expect(parsed.antigravity.effort, 'low');
    expect(parsed.antigravity.permissionMode, 'bypassPermissions');
    expect(BotWorkerSettings.fromJson(parsed.toJson()), parsed);
    final copilot = parsed.replace(
      Provider.copilot,
      const BotWorkerProviderSettings(model: 'sonnet'),
    );
    expect(copilot, isNot(parsed));
    expect(parsed.toJson().keys, ['codex', 'antigravity']);
    expect(
      BotWorkerSettings.fromJson(copilot.toJson(Provider.values)),
      copilot,
    );
  });

  const defaults = BotWorkerSettings(
    codex: BotWorkerProviderSettings(
      model: 'gpt-a',
      effort: 'low',
      permissionMode: 'default',
    ),
    antigravity: BotWorkerProviderSettings(
      model: 'flash',
      effort: 'high',
      permissionMode: 'auto',
    ),
  );

  Future<void> openDefaults(
    WidgetTester tester, {
    BotWorkerSettings initial = BotWorkerSettings.empty,
  }) async {
    cubit.seed(bot: sampleBot(), defaults: initial);
    await tester.pumpWidget(
      wrap(
        const Scaffold(
          body: SingleChildScrollView(child: BotSettingsSection()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('すべての Bot'), findsOneWidget);
    expect(find.textContaining('ほかの端末'), findsOneWidget);
    await tester.tap(_key('bot_worker_defaults'));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'settings saves one versioned worker snapshot for both providers',
    (tester) async {
      await openDefaults(tester);
      expect(find.text('既定 · Auto-review'), findsOneWidget);
      expect(find.text('既定 · Auto'), findsOneWidget);
      await _select(tester, 'bot_defaults_codex_permission', 'default');
      await _select(tester, 'bot_defaults_codex_model', 'gpt-a_option');
      await _select(tester, 'bot_defaults_codex_effort', 'low_option');
      await _select(tester, 'bot_defaults_antigravity_permission', 'auto');
      await _select(tester, 'bot_defaults_antigravity_model', 'flash_option');
      await _select(tester, 'bot_defaults_antigravity_effort', 'high_option');
      await tester.tap(_key('bot_worker_defaults_save'));
      await tester.pumpAndSettle();
      expect(cubit.commands.single, {
        'op': 'setWorkerDefaults',
        'workerDefaults': defaults.toDefaultsJson(1),
      });
      expect(cubit.state.workerDefaults, (
        version: 2,
        settings: defaults,
        autoCloseWorkers: null,
      ));
      expect(cubit.state.bots.single.workerSettings.isDefault, isTrue);
    },
  );

  testWidgets(
    'new shared unrestricted modes require confirmation, which can be cancelled',
    (tester) async {
      await openDefaults(tester, initial: defaults);
      await _select(tester, 'bot_defaults_codex_permission', 'fullAccess');
      await _select(
        tester,
        'bot_defaults_antigravity_permission',
        'bypassPermissions',
      );
      await tester.tap(_key('bot_worker_defaults_save'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Codex / Antigravity'), findsOneWidget);
      await tester.tap(find.text('キャンセル'));
      await tester.pumpAndSettle();
      expect(cubit.commands, isEmpty);
      expect(cubit.state.workerDefaults?.settings, defaults);
      await tester.tap(_key('bot_worker_defaults_save'));
      await tester.pumpAndSettle();
      await tester.tap(_key('bot_defaults_confirm_full_access'));
      await tester.pumpAndSettle();
      expect(cubit.commands.single['confirmFullAccess'], true);
      expect(
        cubit.state.workerDefaults!.settings.codex,
        defaults.codex.copyWith(permissionMode: 'fullAccess'),
      );
      expect(
        cubit.state.workerDefaults!.settings.antigravity,
        defaults.antigravity.copyWith(permissionMode: 'bypassPermissions'),
      );
    },
  );

  testWidgets(
    'editing a single worker field never copies inherited values into the bot',
    (tester) async {
      final bot = sampleBot(
        workerSettings: {
          'antigravity': {'permissionMode': 'acceptEdits'},
        },
      );
      cubit.seed(bot: bot, defaults: defaults);
      await tester.pumpWidget(wrap(BotEditor(bot: bot)));
      await _scrollAndTap(tester, 'bot_advanced_settings');
      expect(find.text('共通 · Default permissions'), findsOneWidget);
      expect(find.text('共通 · A'), findsOneWidget);
      expect(find.text('共通 · Light'), findsOneWidget);
      expect(find.text('共通 · Flash'), findsOneWidget);
      expect(find.text('共通 · High'), findsOneWidget);
      await _select(tester, 'bot_worker_codex_permission', 'autoReview');
      await _select(tester, 'bot_worker_codex_effort', 'high_option');
      await tester.tap(_key('bot_save'));
      await tester.pumpAndSettle();
      final command = cubit.commands.single;
      expect(command['workerDefaultsVersion'], 1);
      final config = command['config'] as BotJson;
      expect(config['permissionMode'], '');
      expect(config['workerSettings'], {
        'codex': {
          'model': '',
          'effort': 'high',
          'permissionMode': 'autoReview',
        },
        'antigravity': {
          'model': '',
          'effort': '',
          'permissionMode': 'acceptEdits',
        },
      });
    },
  );

  testWidgets('model, effort and permission can each return to inheritance', (
    tester,
  ) async {
    final bot = sampleBot(
      workerSettings: {
        'codex': {
          'model': 'gpt-b',
          'effort': 'high',
          'permissionMode': 'autoReview',
        },
      },
    );
    cubit.seed(bot: bot, defaults: defaults);
    await tester.pumpWidget(wrap(BotEditor(bot: bot)));
    await _scrollAndTap(tester, 'bot_advanced_settings');
    await _select(tester, 'bot_worker_codex_permission', 'inherit');
    expect(find.text('共通 · Default permissions'), findsOneWidget);
    await _select(tester, 'bot_worker_codex_model', 'default_option');
    expect(find.text('共通 · A'), findsOneWidget);
    expect(find.text('High'), findsOneWidget);
    await _select(tester, 'bot_worker_codex_effort', 'default_option');
    expect(find.text('共通 · Light'), findsOneWidget);
    await tester.tap(_key('bot_save'));
    await tester.pumpAndSettle();
    final config = cubit.commands.single['config'] as BotJson;
    expect(config['workerSettings'], BotWorkerSettings.empty.toJson());
  });

  testWidgets('inherited permissions remain readable on a small phone', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final bot = sampleBot();
    cubit.seed(bot: bot, defaults: defaults);
    await tester.pumpWidget(wrap(BotEditor(bot: bot)));
    await _scrollAndTap(tester, 'bot_advanced_settings');
    final value = find.text('共通 · Default permissions');
    await tester.ensureVisible(value);
    await tester.pumpAndSettle();
    expect(
      tester.renderObject<RenderParagraph>(value).didExceedMaxLines,
      isFalse,
    );
    expect(
      tester.getRect(value).right,
      lessThan(tester.getRect(_key('bot_worker_codex_permission')).right),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'clearing a shared model and permission falls back without changing the other provider',
    (tester) async {
      await openDefaults(tester, initial: defaults);
      await _select(tester, 'bot_defaults_codex_permission', 'inherit');
      await _select(tester, 'bot_defaults_codex_model', 'default_option');
      expect(find.text('既定 · Auto-review'), findsOneWidget);
      await tester.tap(_key('bot_worker_defaults_save'));
      await tester.pumpAndSettle();
      expect(cubit.state.workerDefaults!.settings.codex.isDefault, isTrue);
      expect(
        cubit.state.workerDefaults!.settings.antigravity,
        defaults.antigravity,
      );
      expect(cubit.commands.single.containsKey('confirmFullAccess'), isFalse);
    },
  );

  testWidgets(
    'a saved incompatible level stays dormant, with the effective level displayed',
    (tester) async {
      final bot = sampleBot(
        workerSettings: {
          'codex': {'effort': 'low'},
        },
      );
      cubit.seed(
        bot: bot,
        defaults: defaults.replace(
          Provider.codex,
          const BotWorkerProviderSettings(
            model: 'gpt-b',
            effort: 'medium',
            permissionMode: 'fullAccess',
          ),
        ),
      );
      await tester.pumpWidget(wrap(BotEditor(bot: bot)));
      expect(find.textContaining('共通 · Full access'), findsOneWidget);
      await _scrollAndTap(tester, 'bot_advanced_settings');
      expect(find.text('共通 · Medium'), findsOneWidget);
      expect(find.textContaining('「Light」'), findsOneWidget);
      expect(find.textContaining('フルアクセスでは'), findsOneWidget);
      await tester.tap(_key('bot_save'));
      await tester.pumpAndSettle();
      final config = cubit.commands.single['config'] as BotJson;
      expect(config['workerSettings'], bot.workerSettings.toJson());
    },
  );

  testWidgets(
    'returning to no shared model clears only an incompatible draft level',
    (tester) async {
      final bot = sampleBot();
      cubit.seed(bot: bot, defaults: BotWorkerSettings.empty);
      await tester.pumpWidget(wrap(BotEditor(bot: bot)));
      await _scrollAndTap(tester, 'bot_advanced_settings');
      await _select(tester, 'bot_worker_codex_model', 'gpt-b_option');
      await _select(tester, 'bot_worker_codex_effort', 'medium_option');
      await _select(tester, 'bot_worker_codex_model', 'default_option');
      await tester.tap(_key('bot_save'));
      await tester.pumpAndSettle();
      final config = cubit.commands.single['config'] as BotJson;
      expect(config['workerSettings'], BotWorkerSettings.empty.toJson());
    },
  );

  testWidgets(
    'remote defaults changes invalidate the open individual permission sheet',
    (tester) async {
      final bot = sampleBot(
        workerSettings: {
          'codex': {'permissionMode': 'default'},
        },
      );
      cubit.seed(bot: bot, defaults: BotWorkerSettings.empty);
      await tester.pumpWidget(wrap(BotEditor(bot: bot)));
      await _scrollAndTap(tester, 'bot_advanced_settings');
      await _scrollAndTap(tester, 'bot_worker_codex_permission');
      expect(find.text('共通 · Auto-review'), findsOneWidget);
      cubit.seed(
        bot: bot,
        version: 2,
        defaults: const BotWorkerSettings(
          codex: BotWorkerProviderSettings(permissionMode: 'fullAccess'),
        ),
      );
      await tester.pump();
      await tester.tap(_key('bot_worker_codex_permission_inherit'));
      await tester.pumpAndSettle();
      expect(tester.widget<TextButton>(_key('bot_save')).onPressed, isNull);
      expect(find.textContaining('別の端末で変更'), findsOneWidget);
      expect(cubit.commands, isEmpty);
    },
  );

  testWidgets('shares Claude settings and the automatic closing of workers', (
    tester,
  ) async {
    cubit.seed(
      bot: sampleBot(),
      defaults: BotWorkerSettings.empty,
      claude: true,
      autoClose: true,
    );
    await tester.pumpWidget(
      wrap(
        const Scaffold(
          body: SingleChildScrollView(child: BotSettingsSection()),
        ),
      ),
    );
    await tester.tap(_key('bot_worker_defaults'));
    await tester.pumpAndSettle();
    await tester.tap(_key('bot_defaults_auto_close'));
    await tester.pumpAndSettle();
    // The level belongs to the model Claude uses by default.
    await _select(tester, 'bot_defaults_claude_effort', 'xhigh_option');
    await _scrollAndTap(tester, 'bot_defaults_claude_model');
    expect(_key('bot_defaults_claude_model_default_option'), findsOneWidget);
    expect(find.text('Haiku'), findsOneWidget);
    expect(find.text('Default'), findsNothing);
    await tester.tap(_key('bot_defaults_claude_model_opus_option'));
    await tester.pumpAndSettle();
    await _select(tester, 'bot_defaults_claude_effort', 'max_option');
    await _select(
      tester,
      'bot_defaults_claude_permission',
      'bypassPermissions',
    );
    await tester.tap(_key('bot_worker_defaults_save'));
    await tester.pumpAndSettle();
    expect(cubit.commands, isEmpty);
    expect(find.textContaining('Claude\n\n'), findsOneWidget);
    await tester.tap(_key('bot_defaults_confirm_full_access'));
    await tester.pumpAndSettle();
    const empty = {'model': '', 'effort': '', 'permissionMode': ''};
    expect(cubit.commands.single, {
      'op': 'setWorkerDefaults',
      'confirmFullAccess': true,
      'workerDefaults': {
        'version': 1,
        'codex': empty,
        'antigravity': empty,
        'claude': {
          'model': 'opus',
          'effort': 'max',
          'permissionMode': 'bypassPermissions',
        },
        'autoCloseWorkers': false,
      },
    });
    expect(cubit.state.workerDefaults?.autoCloseWorkers, isFalse);
  });

  testWidgets('a bot overrides Claude and follows the shared closing', (
    tester,
  ) async {
    final bot = sampleBot();
    cubit.seed(
      bot: bot,
      defaults: const BotWorkerSettings(
        claude: BotWorkerProviderSettings(permissionMode: 'acceptEdits'),
      ),
      claude: true,
      autoClose: false,
    );
    await tester.pumpWidget(wrap(BotEditor(bot: bot)));
    await _scrollAndTap(tester, 'bot_advanced_settings');
    await _select(tester, 'bot_worker_claude_model', 'haiku_option');
    expect(find.text('共通 · Accept Edits'), findsOneWidget);
    await tester.tap(_key('bot_save'));
    await tester.pumpAndSettle();
    final config = cubit.commands.single['config'] as BotJson;
    expect(config['workerSettings']['claude'], {
      'model': 'haiku',
      'effort': '',
      'permissionMode': '',
    });
    expect(config, isNot(contains('autoCloseWorkers')));
  });

  testWidgets('a new bot shows the shared closing of workers', (tester) async {
    cubit.seed(
      bot: sampleBot(),
      defaults: BotWorkerSettings.empty,
      claude: true,
      autoClose: false,
    );
    await tester.pumpWidget(wrap(const BotEditor()));
    final close = _key('bot_auto_close_workers');
    await tester.scrollUntilVisible(
      close,
      240,
      scrollable: find.byType(Scrollable).first,
    );
    expect(tester.widget<SwitchListTile>(close).value, isFalse);
  });

  testWidgets('an older Bridge shows no Claude settings', (tester) async {
    final bot = sampleBot();
    cubit.seed(bot: bot, defaults: defaults);
    await tester.pumpWidget(wrap(BotEditor(bot: bot)));
    await _scrollAndTap(tester, 'bot_advanced_settings');
    expect(_key('bot_worker_antigravity_permission'), findsOneWidget);
    expect(_key('bot_worker_claude_permission'), findsNothing);
  });

  Future<SettingsCubit> settingsWithCopilot() async {
    final settings = SettingsCubit(await SharedPreferences.getInstance())
      ..setAgentEnabled(Provider.copilot, true);
    addTearDown(settings.close);
    bridge.copilotOn = true;
    return settings;
  }

  testWidgets('a bot and its workers can run on Copilot', (tester) async {
    cubit.seed(
      bot: sampleBot(),
      defaults: BotWorkerSettings.empty,
      claude: true,
      copilot: true,
    );
    await tester.pumpWidget(
      wrap(const BotEditor(), settings: await settingsWithCopilot()),
    );
    expect(_key('bot_provider_claude'), findsNothing);
    await tester.enterText(_key('bot_name'), 'Ada');
    await _scrollAndTap(tester, 'bot_provider_copilot');
    expect(bridge.copilotRequests, isNotEmpty);
    await _select(tester, 'bot_model', 'sonnet_option');
    await _select(tester, 'bot_effort', 'high_option');
    await _scrollAndTap(tester, 'bot_advanced_settings');
    await _scrollAndTap(tester, 'bot_worker_copilot_permission');
    expect(_key('bot_worker_copilot_permission_acceptEdits'), findsNothing);
    expect(find.textContaining('Copilot'), findsWidgets);
    await tester.tap(_key('bot_worker_copilot_permission_default'));
    await tester.pumpAndSettle();
    await tester.tap(_key('bot_save'));
    await tester.pumpAndSettle();
    final config = cubit.commands.single['config'] as BotJson;
    expect(config['provider'], 'copilot');
    expect(config['model'], 'sonnet');
    expect(config['effort'], 'high');
    expect(config['workerSettings'].keys, [
      'codex',
      'antigravity',
      'claude',
      'copilot',
    ]);
    expect(config['workerSettings']['copilot'], {
      'model': '',
      'effort': '',
      'permissionMode': 'default',
    });
  });

  testWidgets('an older Bridge is not sent Copilot settings', (tester) async {
    final bot = sampleBot();
    cubit.seed(bot: bot, defaults: defaults);
    await tester.pumpWidget(
      wrap(BotEditor(bot: bot), settings: await settingsWithCopilot()),
    );
    await _scrollAndTap(tester, 'bot_advanced_settings');
    expect(_key('bot_worker_copilot_permission'), findsNothing);
    await tester.tap(_key('bot_save'));
    await tester.pumpAndSettle();
    final config = cubit.commands.single['config'] as BotJson;
    expect(config['workerSettings'].keys, ['codex', 'antigravity']);
  });

  testWidgets('Copilot stays out of sight while it is turned off', (
    tester,
  ) async {
    cubit.seed(
      bot: sampleBot(),
      defaults: BotWorkerSettings.empty,
      copilot: true,
    );
    await tester.pumpWidget(wrap(const BotEditor()));
    expect(_key('bot_provider_copilot'), findsNothing);
    await tester.enterText(_key('bot_name'), 'Ada');
    await _scrollAndTap(tester, 'bot_advanced_settings');
    expect(_key('bot_worker_copilot_permission'), findsNothing);
    await tester.tap(_key('bot_save'));
    await tester.pumpAndSettle();
    // The Bridge knows it, so what other devices saved is passed on.
    final config = cubit.commands.single['config'] as BotJson;
    expect(config['workerSettings'].keys, contains('copilot'));
  });

  testWidgets('settings that apply show Copilot also while it is off', (
    tester,
  ) async {
    final bot = sampleBot(
      workerSettings: {
        'copilot': {'permissionMode': 'bypassPermissions'},
      },
    );
    cubit.seed(bot: bot, defaults: BotWorkerSettings.empty, copilot: true);
    await tester.pumpWidget(wrap(BotEditor(bot: bot)));
    await tester.pumpAndSettle();
    expect(find.textContaining('Copilot · Bypass'), findsOneWidget);
    await _scrollAndTap(tester, 'bot_advanced_settings');
    expect(_key('bot_worker_copilot_permission'), findsOneWidget);
    expect(bridge.copilotRequests, isEmpty);
  });

  testWidgets('models of Copilot are only read again while it is on', (
    tester,
  ) async {
    final bot = sampleBot(provider: 'copilot');
    bridge.copilotCatalog = null;
    cubit.seed(bot: bot, defaults: BotWorkerSettings.empty, copilot: true);
    await tester.pumpWidget(wrap(BotEditor(bot: bot)));
    await tester.pumpAndSettle();
    expect(_key('bot_model'), findsOneWidget);
    expect(find.text('リトライ'), findsNothing);
    expect(bridge.copilotRequests, isEmpty);

    bridge.copilotOn = true;
    await tester.pumpWidget(wrap(BotEditor(key: UniqueKey(), bot: bot)));
    await tester.pump();
    expect(bridge.copilotRequests, hasLength(1));
    await tester.pump(const Duration(seconds: 21));
    await tester.ensureVisible(find.text('リトライ').first);
    await tester.tap(find.text('リトライ').first);
    expect(bridge.copilotRequests, hasLength(2));
    await tester.pump(const Duration(seconds: 21));
  });

  testWidgets('a new worker does not go to Copilot while it is off', (
    tester,
  ) async {
    final bot = sampleBot(provider: 'copilot');
    cubit.seed(bot: bot, defaults: BotWorkerSettings.empty, copilot: true);
    Future<BotStartWorkerTarget> choose(SettingsCubit? settings) async {
      BotTargetPickerResult? result;
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        wrap(
          settings: settings,
          Builder(
            builder: (context) => TextButton(
              onPressed: () async => result = await selectRequestTarget(
                context,
                BotThread({
                  'bot': {
                    'id': bot.id,
                    'version': 1,
                    'name': bot.name,
                    'provider': 'copilot',
                    'projectIds': ['project'],
                  },
                }),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(
        _key('bot_provider_copilot'),
        settings == null ? findsNothing : findsOneWidget,
      );
      await tester.tap(_key('bot_execute'));
      await tester.pumpAndSettle();
      return (result as BotTargetSelected).target as BotStartWorkerTarget;
    }

    expect((await choose(null)).provider, 'codex');
    expect((await choose(await settingsWithCopilot())).provider, 'copilot');
  });

  testWidgets('remote defaults changes disable the stale shared draft', (
    tester,
  ) async {
    await openDefaults(tester);
    await _select(tester, 'bot_defaults_codex_permission', 'default');
    expect(
      tester.widget<TextButton>(_key('bot_worker_defaults_save')).onPressed,
      isNotNull,
    );
    cubit.seed(bot: sampleBot(), version: 2, defaults: defaults);
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextButton>(_key('bot_worker_defaults_save')).onPressed,
      isNull,
    );
    expect(find.textContaining('別の端末で変更'), findsOneWidget);
    expect(cubit.commands, isEmpty);
  });

  testWidgets(
    'policy-disabled Auto-review shows the effective mode and a disabled option',
    (tester) async {
      bridge.codexAutoReviewDisabled = true;
      await openDefaults(tester);
      expect(find.text('既定 · Default permissions'), findsOneWidget);
      await _scrollAndTap(tester, 'bot_defaults_codex_permission');
      final row = find.descendant(
        of: _key('bot_defaults_codex_permission_autoReview'),
        matching: find.byType(ListTile),
      );
      expect(tester.widget<ListTile>(row).enabled, isFalse);
      expect(cubit.commands, isEmpty);
    },
  );

  testWidgets(
    'BotEditor configures bot permissions and per-provider worker settings',
    (tester) async {
      final bot = sampleBot();
      cubit.seed(bot: bot);
      await tester.pumpWidget(wrap(BotEditor(bot: bot)));
      await tester.pumpAndSettle();

      // Advanced settings is collapsed by default.
      expect(_key('bot_advanced_settings'), findsOneWidget);
      expect(_key('bot_permission_mode'), findsNothing);

      // Expand Advanced settings.
      await _scrollAndTap(tester, 'bot_advanced_settings');
      expect(_key('bot_permission_mode'), findsOneWidget);
      expect(_key('bot_worker_codex_permission'), findsOneWidget);
      expect(_key('bot_worker_antigravity_permission'), findsOneWidget);

      // Switch Bot permission to Full access.
      await _scrollAndTap(tester, 'bot_permission_mode');
      await tester.tap(_key('bot_permission_mode_fullAccess'));
      await tester.pumpAndSettle();

      // Switch Codex worker to Full access + gpt-a + high.
      await _scrollAndTap(tester, 'bot_worker_codex_permission');
      await tester.tap(_key('bot_worker_codex_permission_fullAccess'));
      await tester.pumpAndSettle();
      await _scrollAndTap(tester, 'bot_worker_codex_model');
      await tester.tap(_key('bot_worker_codex_model_gpt-a_option'));
      await tester.pumpAndSettle();
      await _scrollAndTap(tester, 'bot_worker_codex_effort');
      await tester.tap(_key('bot_worker_codex_effort_high_option'));
      await tester.pumpAndSettle();

      // Switch Antigravity worker to Bypass All + flash + low.
      await _scrollAndTap(tester, 'bot_worker_antigravity_permission');
      await tester.tap(
        _key('bot_worker_antigravity_permission_bypassPermissions'),
      );
      await tester.pumpAndSettle();
      await _scrollAndTap(tester, 'bot_worker_antigravity_model');
      await tester.tap(_key('bot_worker_antigravity_model_flash_option'));
      await tester.pumpAndSettle();
      await _scrollAndTap(tester, 'bot_worker_antigravity_effort');
      await tester.tap(_key('bot_worker_antigravity_effort_low_option'));
      await tester.pumpAndSettle();

      await tester.tap(_key('bot_save'));
      await tester.pumpAndSettle();

      final config = cubit.commands.last['config'] as BotJson;
      expect(config['permissionMode'], 'fullAccess');
      expect(config['workerSettings'], {
        'codex': {
          'model': 'gpt-a',
          'effort': 'high',
          'permissionMode': 'fullAccess',
        },
        'antigravity': {
          'model': 'flash',
          'effort': 'low',
          'permissionMode': 'bypassPermissions',
        },
      });
    },
  );

  testWidgets(
    'BotEditor hides advanced settings and omits permission keys on older Bridges',
    (tester) async {
      final bot = sampleBot();
      cubit.seed(bot: bot, canConfigurePermissions: false);
      await tester.pumpWidget(wrap(BotEditor(bot: bot)));
      await tester.pumpAndSettle();

      expect(_key('bot_advanced_settings'), findsNothing);

      await tester.tap(_key('bot_save'));
      await tester.pumpAndSettle();

      final config = cubit.commands.last['config'] as BotJson;
      expect(config.containsKey('permissionMode'), isFalse);
      expect(config.containsKey('workerSettings'), isFalse);
    },
  );

  testWidgets(
    'switching bot provider resets bot permission while keeping worker settings',
    (tester) async {
      cubit.seed(bot: sampleBot());
      await tester.pumpWidget(wrap(const BotEditor()));
      await tester.pumpAndSettle();

      await tester.enterText(_key('bot_name'), 'Nova');
      await _scrollAndTap(tester, 'bot_advanced_settings');

      // Set Codex bot Full access and Codex worker Default.
      await _scrollAndTap(tester, 'bot_permission_mode');
      await tester.tap(_key('bot_permission_mode_fullAccess'));
      await tester.pumpAndSettle();
      await _scrollAndTap(tester, 'bot_worker_codex_permission');
      await tester.tap(_key('bot_worker_codex_permission_default'));
      await tester.pumpAndSettle();

      // Switch bot provider to Antigravity.
      await tester.scrollUntilVisible(
        _key('bot_provider_antigravity'),
        -240,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(_key('bot_provider_antigravity'));
      await tester.pumpAndSettle();

      await tester.tap(_key('bot_save'));
      await tester.pumpAndSettle();

      final config = cubit.commands.last['config'] as BotJson;
      expect(config['provider'], 'antigravity');
      expect(config['permissionMode'], '');
      expect((config['workerSettings'] as BotJson)['codex'], {
        'model': '',
        'effort': '',
        'permissionMode': 'default',
      });
    },
  );

  testWidgets(
    'collapsed advanced settings summarizes non-default permissions and busy bot shows deferred notice',
    (tester) async {
      final bot = sampleBot(
        permissionMode: 'fullAccess',
        workerSettings: {
          'codex': {'model': '', 'effort': '', 'permissionMode': 'fullAccess'},
          'antigravity': {'model': '', 'effort': '', 'permissionMode': ''},
        },
        busy: true,
      );
      cubit.seed(bot: bot);
      await tester.pumpWidget(wrap(BotEditor(bot: bot)));
      await tester.pumpAndSettle();

      expect(find.textContaining('Full access'), findsOneWidget);

      await _scrollAndTap(tester, 'bot_advanced_settings');
      await _scrollAndTap(tester, 'bot_permission_mode');
      await tester.tap(_key('bot_permission_mode_autoReview'));
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.textContaining('次の依頼'),
        -240,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.textContaining('次の依頼'), findsOneWidget);
    },
  );
}
