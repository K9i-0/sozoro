import 'dart:async';
import 'dart:convert';

import 'package:ccpocket/features/session_list/services/session_start_defaults_store.dart';
import 'package:ccpocket/features/session_list/session_list_screen.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/models/new_session_tab.dart';
import 'package:ccpocket/services/bridge_service.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:ccpocket/widgets/new_session_sheet.dart';
import 'package:ccpocket/widgets/new_session_sheet/acp_start_selection.dart';
import 'package:ccpocket/widgets/preview_badge.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _codexKey = 'session_start_defaults_codex_v1';

/// Bridge whose Codex catalog can change while the sheet is open, like the
/// fallback catalog a freshly restarted Bridge announces first.
class _CatalogBridge extends BridgeService {
  _CatalogBridge(this.models);

  List<String> models;
  bool connected = false;
  final _catalogController = StreamController<List<SessionInfo>>.broadcast();

  @override
  bool get isConnected => connected;

  @override
  List<String> get codexModels => models;
  @override
  Stream<List<SessionInfo>> get sessionList => _catalogController.stream;
  void publishCatalog(List<String> next) {
    models = next;
    _catalogController.add(const []);
  }

  @override
  void requestProjects() {}
  @override
  void dispose() {
    _catalogController.close();
    super.dispose();
  }
}

class _AcpCatalogBridge extends _CatalogBridge {
  _AcpCatalogBridge() : super(const []) {
    setEnabledOptInProviders(
      Provider.optional.where((provider) => provider.optIn).toSet(),
    );
  }

  @override
  bool get supportsAcpProviders => true;

  bool copilotTakesFolders = false;

  @override
  bool providerSupports(Provider provider, ProviderFeature feature) =>
      copilotTakesFolders || super.providerSupports(provider, feature);

  @override
  bool supportsProvider(Provider provider) => true;

  @override
  AcpSettings? providerCatalog(Provider provider) => AcpSettings(
    baseModel: '${provider.value}-small',
    modelOptions: [
      AcpModelOption(id: '${provider.value}-small', name: 'Small'),
      AcpModelOption(
        id: '${provider.value}-large',
        name: 'Large',
        thoughtLevels: const ['minimal', 'normal', 'intensive'],
      ),
    ],
    permissionModes: const [PermissionMode.defaultMode, PermissionMode.plan],
  );

  final requests = <Provider>[];
  @override
  void requestProviderCatalog(Provider provider) => requests.add(provider);
}

class _PendingCatalogBridge extends _AcpCatalogBridge {
  @override
  AcpSettings? providerCatalog(Provider provider) => null;
}

class _MultiProjectBridge extends _AcpCatalogBridge {
  _MultiProjectBridge([this.rootPaths = const ['/repo', '/api']]);

  final List<String> rootPaths;

  @override
  ProjectsMessage get projectsState => ProjectsMessage(
    projects: [
      WorkspaceProject(
        id: 'p1',
        name: 'App and API',
        rootPaths: rootPaths,
        createdAt: '2026-01-01T00:00:00Z',
        updatedAt: '2026-01-01T00:00:00Z',
      ),
    ],
  );
}

/// Bridge that knows what a new Antigravity session offers (`antigravity_v2`).
class _AntigravityCatalogBridge extends _CatalogBridge {
  _AntigravityCatalogBridge() : super(const ['gpt-6-astra']);

  bool available = true;

  @override
  bool supportsProvider(Provider provider) => provider == Provider.antigravity
      ? available
      : super.supportsProvider(provider);

  final _results = StreamController<AntigravityCatalogMessage>.broadcast();
  AntigravitySettings? catalog;
  int requests = 0;

  @override
  bool get supportsAntigravityCatalog => true;
  @override
  AntigravitySettings? get antigravityCatalog => catalog;
  @override
  Stream<AntigravityCatalogMessage> get antigravityCatalogResults =>
      _results.stream;
  @override
  void requestAntigravityCatalog() => requests++;

  void publish(AntigravitySettings next) {
    catalog = next;
    _results.add(AntigravityCatalogMessage(catalog: next));
  }

  @override
  void dispose() {
    _results.close();
    super.dispose();
  }
}

final _antigravityCatalog = AntigravitySettings.fromJsonOrNull({
  'model': 'gemini-3.8-flash-high',
  'models': [
    {'id': 'gemini-3.8-flash-high', 'name': 'Gemini 3.8 Flash (High)'},
  ],
  'baseModel': 'gemini-3.8-flash',
  'modelOptions': [
    {
      'id': 'gemini-3.8-flash',
      'name': 'Gemini 3.8 Flash',
      'thoughtLevels': ['high', 'medium', 'low'],
    },
    {
      'id': 'gemini-3.1-pro',
      'name': 'Gemini 3.1 Pro',
      'thoughtLevels': ['high', 'low'],
    },
  ],
  'thoughtLevel': 'high',
  'permissionModes': ['default', 'acceptEdits', 'auto', 'plan'],
  'authMode': 'login',
  'tier': {'name': 'Google AI Ultra'},
})!;

Future<void> _pumpSheet(
  WidgetTester tester, {
  required BridgeService bridge,
  required NewSessionParams initialParams,
  Map<Provider, NewSessionParams> providerDefaults = const {},
  List<NewSessionTab> visibleTabs = defaultNewSessionTabs,
  bool lockProvider = false,
  required void Function(NewSessionParams?) onResult,
}) async {
  tester.view.physicalSize = const Size(1080, 1920);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.darkTheme,
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: const Locale('en'),
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              onResult(
                await showNewSessionSheet(
                  context: context,
                  recentProjects: const [],
                  bridge: bridge,
                  initialParams: initialParams,
                  providerDefaults: providerDefaults,
                  visibleTabs: visibleTabs,
                  lockProvider: lockProvider,
                ),
              );
            },
            child: const Text('Open'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open'));
  await tester.pumpAndSettle();
}

Future<void> _start(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('dialog_start_button')));
  await tester.pumpAndSettle();
}

Future<void> _pressStart(WidgetTester tester) async {
  Focus.of(tester.element(find.byType(PageView))).requestFocus();
  await tester.pump();
  // Which one counts depends on the machine that runs the test.
  for (final modifier in [
    LogicalKeyboardKey.controlLeft,
    LogicalKeyboardKey.metaLeft,
  ]) {
    await tester.sendKeyDownEvent(modifier);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(modifier);
  }
  await tester.pumpAndSettle();
}

SystemMessage _created({
  String provider = 'claude',
  String projectPath = '/workspace/app',
  String? permissionMode,
}) => SystemMessage(
  subtype: 'session_created',
  sessionId: 's1',
  provider: provider,
  projectPath: projectPath,
  permissionMode: permissionMode,
);

void main() {
  // Seed preferences before BridgeService starts restoring pending messages.
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('Copilot does not start in a multi-project', (tester) async {
    final bridge = _MultiProjectBridge();
    addTearDown(bridge.dispose);
    var closed = false;
    await _pumpSheet(
      tester,
      bridge: bridge,
      initialParams: NewSessionParams(
        projectPath: '/repo',
        projectId: 'p1',
        workspaceKind: 'project',
        provider: Provider.claude,
      ),
      visibleTabs: [Provider.claude, Provider.copilot],
      onResult: (_) => closed = true,
    );
    FilledButton start() => tester.widget<FilledButton>(
      find.byKey(const ValueKey('dialog_start_button')),
    );
    TextButton multi() => tester.widget<TextButton>(
      find.byKey(const ValueKey('manage_projects_button')),
    );
    const note = ValueKey('single_folder_note_copilot');
    expect(start().onPressed, isNotNull);
    expect(multi().onPressed, isNotNull);
    expect(find.byKey(note), findsNothing);

    await tester.tap(find.byKey(const ValueKey('new_session_tab_copilot')));
    await tester.pumpAndSettle();
    expect(find.byKey(note), findsOneWidget);
    expect(start().onPressed, isNull);
    expect(multi().onPressed, isNull);

    // The keyboard shortcut does not get around it.
    await _pressStart(tester);
    expect(closed, isFalse);
    await tester.tap(find.byKey(const ValueKey('new_session_tab_claude')));
    await tester.pumpAndSettle();
    await _pressStart(tester);
    expect(closed, isTrue);
  });

  testWidgets('Copilot starts in a multi-project with a Bridge that adds the '
      'other folders', (tester) async {
    final bridge = _MultiProjectBridge()..copilotTakesFolders = true;
    addTearDown(bridge.dispose);
    NewSessionParams? result;
    await _pumpSheet(
      tester,
      bridge: bridge,
      initialParams: NewSessionParams(
        projectPath: '/repo',
        projectId: 'p1',
        workspaceKind: 'project',
        provider: Provider.copilot,
      ),
      visibleTabs: [Provider.claude, Provider.copilot],
      onResult: (value) => result = value,
    );
    expect(
      find.byKey(const ValueKey('single_folder_note_copilot')),
      findsNothing,
    );
    await _pressStart(tester);
    expect(result?.provider, Provider.copilot);
    expect(result?.projectId, 'p1');
  });

  testWidgets('Copilot takes extra folders with a Bridge that adds them', (
    tester,
  ) async {
    final bridge = _AcpCatalogBridge()..copilotTakesFolders = true;
    addTearDown(bridge.dispose);
    NewSessionParams? result;
    await _pumpSheet(
      tester,
      bridge: bridge,
      initialParams: NewSessionParams(
        projectPath: '/repo',
        provider: Provider.copilot,
        additionalWritableRoots: const ['/api'],
      ),
      visibleTabs: [Provider.claude, Provider.copilot],
      onResult: (value) => result = value,
    );
    await _pressStart(tester);
    expect(result?.additionalWritableRoots, ['/api']);
  });

  testWidgets('no start while the saved project is not known', (tester) async {
    final bridge = _AcpCatalogBridge();
    addTearDown(bridge.dispose);
    var closed = false;
    await _pumpSheet(
      tester,
      bridge: bridge,
      initialParams: NewSessionParams(
        projectPath: '/repo',
        projectId: 'p1',
        workspaceKind: 'project',
        provider: Provider.copilot,
      ),
      visibleTabs: [Provider.claude, Provider.copilot],
      onResult: (_) => closed = true,
    );
    await _pressStart(tester);
    expect(closed, isFalse);
  });

  for (final provider in Provider.optional) {
    testWidgets('resuming a ${provider.value} session offers what it applies', (
      tester,
    ) async {
      final bridge = _AcpCatalogBridge();
      addTearDown(bridge.dispose);
      await _pumpSheet(
        tester,
        bridge: bridge,
        initialParams: NewSessionParams(
          projectPath: '/repo',
          provider: provider,
        ),
        visibleTabs: [provider],
        lockProvider: true,
        onResult: (_) {},
      );
      final id = provider.value;
      expect(
        find.byKey(ValueKey('dialog_${id}_permission_mode')),
        findsOneWidget,
      );
      expect(
        find.byKey(ValueKey('dialog_${id}_settings')),
        provider == Provider.copilot ? findsNothing : findsOneWidget,
      );
    });
  }

  testWidgets('Copilot starts in a multi-project of one folder', (
    tester,
  ) async {
    final bridge = _MultiProjectBridge(const ['/repo']);
    addTearDown(bridge.dispose);
    NewSessionParams? result;
    await _pumpSheet(
      tester,
      bridge: bridge,
      initialParams: NewSessionParams(
        projectPath: '/repo',
        projectId: 'p1',
        workspaceKind: 'project',
        provider: Provider.copilot,
      ),
      visibleTabs: [Provider.claude, Provider.copilot],
      onResult: (params) => result = params,
    );
    expect(
      find.byKey(const ValueKey('single_folder_note_copilot')),
      findsNothing,
    );
    await tester.tap(find.byKey(const ValueKey('dialog_start_button')));
    await tester.pumpAndSettle();
    expect(result?.provider, Provider.copilot);
    expect(result?.projectId, 'p1');
  });

  testWidgets('Copilot starts in the saved mode before its modes are known', (
    tester,
  ) async {
    final bridge = _PendingCatalogBridge();
    addTearDown(bridge.dispose);
    NewSessionParams? result;
    await _pumpSheet(
      tester,
      bridge: bridge,
      initialParams: NewSessionParams(
        projectPath: '/repo',
        provider: Provider.copilot,
        acpPermissionMode: PermissionMode.plan,
      ),
      visibleTabs: [Provider.claude, Provider.copilot],
      onResult: (params) => result = params,
    );
    await tester.tap(find.byKey(const ValueKey('dialog_start_button')));
    await tester.pumpAndSettle();
    expect(result?.acpPermissionMode, PermissionMode.plan);
  });

  for (final provider in Provider.optional) {
    testWidgets(
      '${provider.value} keeps its own ACP choices across tabs and start defaults',
      (tester) async {
        final bridge = _AcpCatalogBridge();
        addTearDown(bridge.dispose);
        NewSessionParams? result;
        final id = provider.value;
        await _pumpSheet(
          tester,
          bridge: bridge,
          initialParams: NewSessionParams(
            projectPath: '/repo',
            provider: provider,
          ),
          visibleTabs: [Provider.claude, ...Provider.optional],
          onResult: (value) => result = value,
        );
        expect(bridge.requests, Provider.optional);
        expect(
          find.byKey(ValueKey('dialog_${id}_permission_mode')),
          provider.supportsPermissionMode ? findsOneWidget : findsNothing,
        );
        await tester.tap(
          find.byKey(ValueKey('dialog_${id}_model_label_button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(ValueKey('${id}_model_option_$id-large')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(ValueKey('dialog_${id}_effort_slider')));
        await tester.pumpAndSettle();
        final other =
            Provider.optional.where((p) => p != provider).firstOrNull ??
            Provider.claude;
        await tester.tap(
          find.byKey(ValueKey('new_session_tab_${other.value}')),
        );
        await tester.pumpAndSettle();
        if (other.isOptional) {
          expect(
            find.byKey(ValueKey('dialog_${other.value}_effort_slider')),
            findsNothing,
          );
        }
        await tester.tap(find.byKey(ValueKey('new_session_tab_$id')));
        await tester.pumpAndSettle();
        await _start(tester);

        final restored = sessionStartDefaultsFromJson(
          sessionStartDefaultsToJson(result!),
        )!;
        expect(restored.acpModel, '$id-large');
        expect(restored.acpThoughtLevel, 'normal');
        expect(restored.copyWith(provider: other).acpModel, isNull);
        final start = jsonDecode(
          sessionStartMessage(
            restored,
            autoRename: false,
            supportsAcpProviders: true,
            acpPermissionModes: acpStartPermissionModes(bridge, provider),
            requestId: 'r1',
          ).toJson(),
        ) as Map<String, dynamic>;
        expect(start['provider'], id);
        expect(start['model'], '$id-large');
        expect(start['thoughtLevel'], 'normal');
        expect(start.containsKey('effort'), isFalse);
        expect(
          start.containsKey('permissionMode'),
          provider.supportsPermissionMode,
        );
      },
    );
  }

  group('new session sheet Antigravity tab', () {
    final withAntigravity = visibleNewSessionTabs(
      defaultNewSessionTabs,
      availableOptionalTabs: const {Provider.antigravity},
    );

    testWidgets(
      'three provider tabs leave room for the form above a keyboard',
      (tester) async {
        final bridge = _CatalogBridge(const ['gpt-6-astra']);
        addTearDown(bridge.dispose);
        await _pumpSheet(
          tester,
          bridge: bridge,
          initialParams: NewSessionParams(projectPath: '/workspace/app'),
          visibleTabs: withAntigravity,
          onResult: (_) {},
        );
        tester.view.physicalSize = const Size(320, 568);
        tester.platformDispatcher.textScaleFactorTestValue = 1.1;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        tester.view.viewInsets = const FakeViewPadding(bottom: 236);
        addTearDown(tester.view.resetViewInsets);
        await tester.pumpAndSettle();
        final centers = {
          for (final tab in withAntigravity)
            tester
                .getCenter(find.byKey(ValueKey('new_session_tab_${tab.value}')))
                .dy,
        };
        expect(centers, hasLength(1));
        expect(tester.getSize(find.byType(PageView)).height, greaterThan(48));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('editing a recent session keeps a hidden but available CLI', (
      tester,
    ) async {
      final bridge = _AntigravityCatalogBridge()
        ..connected = true
        ..catalog = _antigravityCatalog;
      addTearDown(bridge.dispose);
      NewSessionParams? result;
      await _pumpSheet(
        tester,
        bridge: bridge,
        initialParams: NewSessionParams(
          projectPath: '/workspace/app',
          provider: Provider.antigravity,
        ),
        lockProvider: true,
        onResult: (value) => result = value,
      );

      expect(
        find.byKey(const ValueKey('dialog_antigravity_permission_mode')),
        findsOneWidget,
      );
      await _start(tester);
      expect(result?.provider, Provider.antigravity);
    });

    testWidgets('editing a recent session starts from its own model', (
      tester,
    ) async {
      final bridge = _AntigravityCatalogBridge()
        ..connected = true
        ..catalog = _antigravityCatalog;
      addTearDown(bridge.dispose);
      final session = RecentSession.fromJson({
        'sessionId': 'agy-1',
        'provider': 'antigravity',
        'projectPath': '/workspace/app',
        'model': 'gemini-3.1-pro-low',
      });
      NewSessionParams? result;
      await _pumpSheet(
        tester,
        bridge: bridge,
        initialParams: NewSessionParams(
          projectPath: '/workspace/app',
          provider: Provider.antigravity,
          acpModel: session.acpModel,
        ),
        lockProvider: true,
        onResult: (value) => result = value,
      );
      await _start(tester);

      expect(result?.acpModel, 'gemini-3.1-pro');
      expect(result?.acpThoughtLevel, 'low');
      // Only the mode may have been edited: the model must not change then.
      expect(acpResumeModel(bridge, result!), 'gemini-3.1-pro-low');
    });

    test('a resumed session gets the edited model', () {
      final bridge = _AntigravityCatalogBridge()..catalog = _antigravityCatalog;
      addTearDown(bridge.dispose);
      String? model(Provider provider, String? model, [String? level]) =>
          acpResumeModel(
            bridge,
            NewSessionParams(
              projectPath: '/workspace/app',
              provider: provider,
              acpModel: model,
              acpThoughtLevel: level,
            ),
          );

      expect(
        model(Provider.antigravity, 'gemini-3.8-flash', 'medium'),
        'gemini-3.8-flash-medium',
      );
      // A level the model does not have keeps the model's default.
      expect(
        model(Provider.antigravity, 'gemini-3.1-pro', 'medium'),
        'gemini-3.1-pro',
      );
      expect(model(Provider.antigravity, 'other-model'), 'other-model');
      expect(model(Provider.antigravity, null), isNull);
      expect(model(Provider.copilot, 'gpt', 'low'), isNull);
    });

    test('a session keeps its model when settings hide it', () {
      final saved = NewSessionParams(
        projectPath: '/workspace/app',
        provider: Provider.antigravity,
        acpModel: 'gemini-3.1-pro-low',
      );
      AcpStartSelection select({required bool keepsModel}) => AcpStartSelection(
        Provider.antigravity,
        const {'gemini-3.8-flash'},
        saved,
        keepsModel: keepsModel,
      )..applyCatalog(_antigravityCatalog);

      expect(select(keepsModel: true).model, 'gemini-3.1-pro');
      expect(select(keepsModel: true).effectiveThoughtLevel, 'low');
      expect(select(keepsModel: false).model, 'gemini-3.8-flash');
    });

    testWidgets('an unavailable locked CLI never falls back to another agent', (
      tester,
    ) async {
      final bridge = _CatalogBridge(const ['gpt-6-astra'])..connected = true;
      addTearDown(bridge.dispose);
      final results = <NewSessionParams?>[];
      await _pumpSheet(
        tester,
        bridge: bridge,
        initialParams: NewSessionParams(
          projectPath: '/workspace/app',
          provider: Provider.antigravity,
        ),
        lockProvider: true,
        onResult: results.add,
      );

      expect(find.byKey(const ValueKey('dialog_start_button')), findsNothing);
      expect(results, [null]);
      await tester.pumpAndSettle(const Duration(seconds: 5));
    });

    testWidgets(
      'rechecks capability on submit and still allows offline queuing',
      (tester) async {
        final bridge = _AntigravityCatalogBridge()
          ..connected = true
          ..catalog = _antigravityCatalog;
        addTearDown(bridge.dispose);
        final results = <NewSessionParams?>[];
        await _pumpSheet(
          tester,
          bridge: bridge,
          initialParams: NewSessionParams(
            projectPath: '/workspace/app',
            provider: Provider.antigravity,
          ),
          lockProvider: true,
          onResult: results.add,
        );
        bridge.available = false;
        await _start(tester);
        expect(results, isEmpty);
        expect(
          find.textContaining('Antigravity is unavailable'),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('dialog_start_button')),
          findsOneWidget,
        );
        await tester.pumpAndSettle(const Duration(seconds: 5));

        bridge.connected = false;
        await _start(tester);
        expect(results.single?.provider, Provider.antigravity);
      },
    );

    testWidgets('is hidden without the Bridge capability', (tester) async {
      final bridge = _CatalogBridge(const ['gpt-6-astra']);
      addTearDown(bridge.dispose);
      await _pumpSheet(
        tester,
        bridge: bridge,
        initialParams: NewSessionParams(projectPath: '/workspace/app'),
        visibleTabs: visibleNewSessionTabs(
          defaultNewSessionTabs,
          availableOptionalTabs: const {},
        ),
        onResult: (_) {},
      );

      expect(find.byKey(const ValueKey('new_session_tab_codex')), findsOne);
      expect(find.byKey(const ValueKey('new_session_tab_claude')), findsOne);
      expect(
        find.byKey(const ValueKey('new_session_tab_antigravity')),
        findsNothing,
      );
    });

    testWidgets('offers only a permission mode and starts with it', (
      tester,
    ) async {
      final bridge = _CatalogBridge(const ['gpt-6-astra']);
      addTearDown(bridge.dispose);
      NewSessionParams? result;
      await _pumpSheet(
        tester,
        bridge: bridge,
        initialParams: NewSessionParams(
          projectPath: '/workspace/app',
          provider: Provider.codex,
          model: 'gpt-6-astra',
        ),
        providerDefaults: {
          Provider.claude: NewSessionParams(
            projectPath: '/workspace/other',
            provider: Provider.claude,
            claudePermissionMode: PermissionMode.bypassPermissions,
            claudeModel: 'opus',
          ),
        },
        visibleTabs: withAntigravity,
        onResult: (value) => result = value,
      );

      await tester.tap(
        find.byKey(const ValueKey('new_session_tab_antigravity')),
      );
      await tester.pumpAndSettle();

      // No model picker and none of the Claude / Codex options.
      expect(
        find.byKey(const ValueKey('dialog_antigravity_model_note')),
        findsOne,
      );
      // Antigravity is a regular agent: no preview badge.
      expect(find.byType(PreviewBadge), findsNothing);
      expect(
        find.byKey(const ValueKey('dialog_advanced_antigravity')),
        findsNothing,
      );
      // Claude's bypass default does not leak into this tab.
      expect(find.text('Default'), findsWidgets);

      await tester.tap(
        find.byKey(const ValueKey('dialog_antigravity_permission_mode')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Bypass All'), findsNothing);
      expect(find.text('Auto'), findsNothing);
      await tester.tap(find.text('Plan').last);
      await tester.pumpAndSettle();
      await _start(tester);

      expect(result?.provider, Provider.antigravity);
      expect(result?.permissionMode, PermissionMode.plan);
      expect(result?.model, isNull);
      expect(result?.claudeModel, isNull);
      expect(result?.sandboxMode, isNull);
      expect(result?.projectPath, '/workspace/app');
    });

    testWidgets('offers the model, thinking level and account modes', (
      tester,
    ) async {
      final bridge = _AntigravityCatalogBridge();
      addTearDown(bridge.dispose);
      NewSessionParams? result;
      await _pumpSheet(
        tester,
        bridge: bridge,
        initialParams: NewSessionParams(
          projectPath: '/workspace/app',
          provider: Provider.antigravity,
          // Saved on another account; this one has no bypass mode.
          antigravityPermissionMode: PermissionMode.bypassPermissions,
          antigravityModel: 'gone-model',
        ),
        visibleTabs: withAntigravity,
        onResult: (value) => result = value,
      );
      expect(bridge.requests, 1);
      // Until the Bridge answers there is nothing to pick a model from.
      expect(
        find.byKey(const ValueKey('dialog_antigravity_settings')),
        findsNothing,
      );

      bridge._results.add(
        const AntigravityCatalogMessage(error: 'unsupported_message'),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('dialog_antigravity_bridge_update')),
        findsOneWidget,
      );

      bridge.publish(_antigravityCatalog);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('dialog_antigravity_bridge_update')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('dialog_antigravity_settings')),
        findsOne,
      );
      expect(find.text('Gemini 3.8 Flash'), findsOne);
      expect(find.text('High'), findsOne);
      expect(find.text('Google AI Ultra'), findsOne);

      await tester.tap(
        find.byKey(const ValueKey('dialog_antigravity_model_label_button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('antigravity_model_option_gemini-3.1-pro')),
      );
      await tester.pumpAndSettle();
      // Pro has only low and high (no medium).
      final proSlider = tester.widget<Slider>(
        find.byKey(const ValueKey('dialog_antigravity_effort_slider')),
      );
      expect(proSlider.max, 1.0);
      await tester.tap(
        find.byKey(const ValueKey('dialog_antigravity_advanced')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('dialog_antigravity_effort_row')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('antigravity_thought_level_medium')),
        findsNothing,
      );
      await tester.tap(
        find.byKey(const ValueKey('antigravity_thought_level_low')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Gemini 3.1 Pro'), findsWidgets);
      expect(find.text('Low'), findsWidgets);

      await tester.tap(
        find.byKey(const ValueKey('dialog_antigravity_permission_mode')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Bypass All'), findsNothing);
      await tester.tap(find.text('Auto').last);
      await tester.pumpAndSettle();
      await _start(tester);

      expect(result?.provider, Provider.antigravity);
      expect(result?.permissionMode, PermissionMode.auto);
      expect(result?.antigravityModel, 'gemini-3.1-pro');
      expect(result?.antigravityThoughtLevel, 'low');
    });

    testWidgets('with nothing saved it starts like the agy CLI', (
      tester,
    ) async {
      final bridge = _AntigravityCatalogBridge()..catalog = _antigravityCatalog;
      addTearDown(bridge.dispose);
      NewSessionParams? result;
      await _pumpSheet(
        tester,
        bridge: bridge,
        initialParams: NewSessionParams(
          projectPath: '/workspace/app',
          provider: Provider.codex,
          model: 'gpt-6-astra',
        ),
        visibleTabs: withAntigravity,
        onResult: (value) => result = value,
      );
      await tester.tap(
        find.byKey(const ValueKey('new_session_tab_antigravity')),
      );
      await tester.pumpAndSettle();
      await _start(tester);

      // The account's default model, and auto because the account has it.
      expect(result?.permissionMode, PermissionMode.auto);
      expect(result?.antigravityModel, 'gemini-3.8-flash');
      expect(result?.antigravityThoughtLevel, 'high');
    });

    testWidgets('saved Antigravity defaults do not leak into Claude', (
      tester,
    ) async {
      final bridge = _CatalogBridge(const ['gpt-6-astra']);
      addTearDown(bridge.dispose);
      NewSessionParams? result;
      await _pumpSheet(
        tester,
        bridge: bridge,
        initialParams: NewSessionParams(
          projectPath: '/workspace/app',
          provider: Provider.antigravity,
          permissionMode: PermissionMode.plan,
        ),
        providerDefaults: {
          Provider.claude: NewSessionParams(
            projectPath: '/workspace/other',
            provider: Provider.claude,
            claudePermissionMode: PermissionMode.acceptEdits,
          ),
        },
        visibleTabs: withAntigravity,
        onResult: (value) => result = value,
      );

      await tester.tap(find.byKey(const ValueKey('new_session_tab_claude')));
      await tester.pumpAndSettle();
      await _start(tester);

      expect(result?.provider, Provider.claude);
      expect(result?.permissionMode, PermissionMode.acceptEdits);
      expect(result?.planMode, isFalse);
    });
  });

  group('new session sheet provider defaults', () {
    testWidgets('Claude tab uses saved Claude defaults when opened on Codex', (
      tester,
    ) async {
      final bridge = _CatalogBridge(const ['gpt-6-astra']);
      addTearDown(bridge.dispose);
      NewSessionParams? result;
      await _pumpSheet(
        tester,
        bridge: bridge,
        initialParams: NewSessionParams(
          projectPath: '/workspace/app',
          provider: Provider.codex,
          model: 'gpt-6-astra',
        ),
        providerDefaults: {
          Provider.claude: NewSessionParams(
            projectPath: '/workspace/other',
            provider: Provider.claude,
            claudePermissionMode: PermissionMode.auto,
          ),
        },
        onResult: (value) => result = value,
      );

      await tester.tap(find.text('Claude').first);
      await tester.pumpAndSettle();
      await _start(tester);

      expect(result?.provider, Provider.claude);
      expect(result?.permissionMode, PermissionMode.auto);
      // The project still follows the defaults the sheet opened with.
      expect(result?.projectPath, '/workspace/app');
    });

    testWidgets('Codex tab uses saved Codex model when opened on Claude', (
      tester,
    ) async {
      final bridge = _CatalogBridge(const ['gpt-5.6-sol', 'gpt-6-astra']);
      addTearDown(bridge.dispose);
      NewSessionParams? result;
      await _pumpSheet(
        tester,
        bridge: bridge,
        initialParams: NewSessionParams(
          projectPath: '/workspace/app',
          provider: Provider.claude,
          claudePermissionMode: PermissionMode.auto,
        ),
        providerDefaults: {
          Provider.codex: NewSessionParams(
            projectPath: '/workspace/app',
            provider: Provider.codex,
            model: 'gpt-6-astra',
          ),
        },
        onResult: (value) => result = value,
      );

      await tester.tap(find.text('Codex').first);
      await tester.pumpAndSettle();
      await _start(tester);

      expect(result?.provider, Provider.codex);
      expect(result?.model, 'gpt-6-astra');
    });

    testWidgets('saved model is restored when the real catalog arrives', (
      tester,
    ) async {
      // A restarted Bridge first announces its fallback catalog.
      final bridge = _CatalogBridge(const ['gpt-5.6-sol', 'gpt-5.5']);
      addTearDown(bridge.dispose);
      NewSessionParams? result;
      await _pumpSheet(
        tester,
        bridge: bridge,
        initialParams: NewSessionParams(
          projectPath: '/workspace/app',
          provider: Provider.codex,
          model: 'gpt-6-astra',
        ),
        onResult: (value) => result = value,
      );

      bridge.publishCatalog(const ['gpt-5.6-sol', 'gpt-6-astra']);
      await tester.pumpAndSettle();
      await _start(tester);

      expect(result?.model, 'gpt-6-astra');
      expect(result?.codexModelOverridden, isFalse);
    });
  });

  test('loadAll preserves per-provider keys, legacy migration and last selection', () async {
    const store = SessionStartDefaultsStore();
    const claude =
        '{"provider":"claude","projectPath":"/app","claudeModel":"opus"}';
    const codex =
        '{"provider":"codex","projectPath":"/app","model":"gpt-6-astra"}';
    const agy =
        '{"provider":"antigravity","projectPath":"/app","antigravityModel":"gemini","antigravityThoughtLevel":"low"}';
    SharedPreferences.setMockInitialValues({
      'session_start_defaults_last_provider_v1': 'codex',
      'session_start_defaults_claude_v1': claude,
      'session_start_defaults_codex_v1': codex,
      'session_start_defaults_v1': agy,
    });

    final all = await store.loadAll();
    expect(all[Provider.claude]?.claudeModel, 'opus');
    expect(all[Provider.codex]?.model, 'gpt-6-astra');
    expect(all[Provider.antigravity]?.antigravityModel, 'gemini');
    expect(all[Provider.antigravity]?.antigravityThoughtLevel, 'low');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.containsKey('session_start_defaults_v1'), isFalse);
    expect(prefs.getString('session_start_defaults_last_provider_v1'), 'codex');
    expect(prefs.getString('session_start_defaults_claude_v1'), claude);
    expect(prefs.getString('session_start_defaults_codex_v1'), codex);
    final migrated = jsonDecode(
      prefs.getString('session_start_defaults_antigravity_v1')!,
    ) as Map;
    expect(migrated['provider'], 'antigravity');
    expect(migrated['antigravityModel'], 'gemini');
    expect(migrated['antigravityThoughtLevel'], 'low');
    expect((await store.loadInitial())?.provider, Provider.codex);
  });

  group('SessionStartDefaultsStore Codex model', () {
    const store = SessionStartDefaultsStore();

    setUp(() {
      SharedPreferences.setMockInitialValues({
        _codexKey: jsonEncode(
          sessionStartDefaultsToJson(
            NewSessionParams(
              projectPath: '/workspace/app',
              provider: Provider.codex,
              model: 'gpt-6-astra',
            ),
          ),
        ),
      });
    });

    test('keeps the saved model when the sheet fell back to another', () async {
      await store.save(
        NewSessionParams(
          projectPath: '/workspace/app',
          provider: Provider.codex,
          model: 'gpt-5.6-sol',
        ),
      );

      final loaded = await store.loadFor(Provider.codex);
      expect(loaded?.model, 'gpt-6-astra');
    });

    test('saves a model the user picked in the sheet', () async {
      await store.save(
        NewSessionParams(
          projectPath: '/workspace/app',
          provider: Provider.codex,
          model: 'gpt-5.6-sol',
          codexModelOverridden: true,
        ),
      );

      final loaded = await store.loadFor(Provider.codex);
      expect(loaded?.model, 'gpt-5.6-sol');
    });
  });

  group('claudeDefaultsCorrectionFor', () {
    final pending = NewSessionParams(
      projectPath: '/workspace/app',
      provider: Provider.claude,
      claudePermissionMode: PermissionMode.auto,
    );

    test('ignores session_created of other sessions', () {
      for (final msg in [
        _created(provider: 'codex', permissionMode: 'default'),
        _created(projectPath: '/workspace/other', permissionMode: 'default'),
        const SystemMessage(subtype: 'init', provider: 'claude'),
      ]) {
        final decision = claudeDefaultsCorrectionFor(pending, msg);
        expect(decision.matched, isFalse);
        expect(decision.corrected, isNull);
      }
    });

    test('keeps Auto when the Bridge does not report the mode', () {
      final decision = claudeDefaultsCorrectionFor(pending, _created());
      expect(decision.matched, isTrue);
      expect(decision.corrected, isNull);
    });

    test('keeps Auto when the session started in Auto', () {
      final decision = claudeDefaultsCorrectionFor(
        pending,
        _created(permissionMode: 'auto'),
      );
      expect(decision.matched, isTrue);
      expect(decision.corrected, isNull);
    });

    test('records the fallback mode reported for this session', () {
      final decision = claudeDefaultsCorrectionFor(
        pending,
        _created(permissionMode: 'default'),
      );
      expect(decision.matched, isTrue);
      expect(decision.corrected?.permissionMode, PermissionMode.defaultMode);
    });
  });

  group('Antigravity new-session model/level handling', () {
    final withAntigravity = visibleNewSessionTabs(
      defaultNewSessionTabs,
      availableOptionalTabs: const {Provider.antigravity},
    );

    testWidgets(
      'preserves saved model and thought level when started before catalog arrives',
      (tester) async {
        final bridge = _AntigravityCatalogBridge();
        addTearDown(bridge.dispose);
        NewSessionParams? result;
        await _pumpSheet(
          tester,
          bridge: bridge,
          visibleTabs: withAntigravity,
          initialParams: NewSessionParams(
            projectPath: '/workspace/app',
            provider: Provider.antigravity,
            antigravityPermissionMode: PermissionMode.acceptEdits,
            antigravityModel: 'gemini-3.8-flash',
            antigravityThoughtLevel: 'medium',
          ),
          onResult: (value) => result = value,
        );

        await _start(tester);

        expect(result?.antigravityModel, 'gemini-3.8-flash');
        expect(result?.antigravityThoughtLevel, 'medium');
      },
    );

    testWidgets(
      'clears thought level to null when switching to a model without thought levels',
      (tester) async {
        final bridge = _AntigravityCatalogBridge();
        addTearDown(bridge.dispose);
        bridge.catalog = AntigravitySettings.fromJsonOrNull({
          'model': 'gemini-3.8-flash-high',
          'models': [
            {'id': 'gemini-3.8-flash-high', 'name': 'Gemini 3.8 Flash (High)'},
            {'id': 'gpt-oss-120b', 'name': 'GPT-OSS 120B'},
          ],
          'baseModel': 'gemini-3.8-flash',
          'modelOptions': [
            {
              'id': 'gemini-3.8-flash',
              'name': 'Gemini 3.8 Flash',
              'thoughtLevels': ['high', 'low'],
            },
            {
              'id': 'gpt-oss-120b',
              'name': 'GPT-OSS 120B',
              'thoughtLevels': <String>[],
            },
          ],
          'thoughtLevel': 'high',
          'thoughtLevels': ['high', 'low'],
          'permissionModes': ['default', 'acceptEdits', 'plan'],
          'authMode': 'login',
        });

        NewSessionParams? result;
        await _pumpSheet(
          tester,
          bridge: bridge,
          visibleTabs: withAntigravity,
          initialParams: NewSessionParams(
            projectPath: '/workspace/app',
            provider: Provider.antigravity,
            antigravityPermissionMode: PermissionMode.defaultMode,
            antigravityModel: 'gemini-3.8-flash',
            antigravityThoughtLevel: 'high',
          ),
          onResult: (value) => result = value,
        );

        await tester.ensureVisible(
          find.byKey(const ValueKey('dialog_antigravity_model_label_button')),
        );
        await tester.tap(
          find.byKey(const ValueKey('dialog_antigravity_model_label_button')),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey('antigravity_model_option_gpt-oss-120b')),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('dialog_antigravity_effort_slider')),
          findsNothing,
        );

        await _start(tester);

        expect(result?.antigravityModel, 'gpt-oss-120b');
        expect(result?.antigravityThoughtLevel, isNull);
      },
    );
  });
}
