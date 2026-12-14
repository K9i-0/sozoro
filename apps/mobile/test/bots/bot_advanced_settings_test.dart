import 'dart:async';

import 'package:ccpocket/features/bots/bot_editor.dart';
import 'package:ccpocket/features/bots/bot_models.dart';
import 'package:ccpocket/features/bots/state/bot_cubit.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/services/bridge_service.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _TestBridge extends BridgeService {
  final _lists = StreamController<List<SessionInfo>>.broadcast();
  final _catalogs = StreamController<AntigravityCatalogMessage>.broadcast();

  @override
  List<String> codexModels = ['gpt-a', 'gpt-b'];

  @override
  Map<String, List<String>> get codexModelReasoningEfforts => {
    'gpt-a': ['low', 'high'],
    'gpt-b': ['medium', 'high'],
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

  @override
  void dispose() {
    _lists.close();
    _catalogs.close();
    super.dispose();
  }
}

class _TestCubit extends BotCubit {
  _TestCubit(BridgeService bridge, SharedPreferences prefs)
    : super(bridge, prefs, () => const {});

  final commands = <BotJson>[];

  void seed({
    required BotProfile bot,
    bool canConfigurePermissions = true,
    bool canSetEffort = true,
  }) {
    emit(
      state.copyWith(
        loaded: true,
        supported: true,
        canSetEffort: canSetEffort,
        canConfigurePermissions: canConfigurePermissions,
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

  Widget wrap(Widget child) => MultiRepositoryProvider(
    providers: [RepositoryProvider<BridgeService>.value(value: bridge)],
    child: BlocProvider<BotCubit>.value(
      value: cubit,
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
  });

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
