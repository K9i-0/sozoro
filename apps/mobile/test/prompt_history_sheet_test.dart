import 'dart:async';

import 'package:ccpocket/features/prompt_history/widgets/prompt_history_sheet.dart';
import 'package:ccpocket/features/prompt_history/widgets/prompt_history_tile.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/models/messages.dart' show PromptHistorySessionStat;
import 'package:ccpocket/services/bridge_service.dart';
import 'package:ccpocket/services/database_service.dart';
import 'package:ccpocket/services/prompt_history_service.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'Bot history isolates session stats and leaves project defaults alone',
    (tester) async {
      final entry = _entry(id: 'a', text: 'Bot prompt', projectPath: '/repo')
          .copyWith(
            sessionStats: const {
              'bot:a': PromptHistorySessionStat(useCount: 1, lastUsedAt: ''),
            },
          );
      expect(
        PromptHistoryService.matchesFilters(
          entry,
          clientId: '',
          currentBotSessionId: 'bot:a',
          currentBridgeId: 'bridge-b',
          filters: const PromptHistoryFilters(currentProjectOnly: true),
        ),
        isFalse,
      );
      final service = _FakePromptHistoryService(
        defaultFilters: const PromptHistoryFilters(),
        filtersExpanded: true,
        entries: [
          entry,
          _entry(id: 'b', text: 'Another prompt', projectPath: '/repo'),
        ],
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: PromptHistorySheet(
              service: service,
              currentBotSessionId: 'bot:a',
              currentBridgeId: 'bridge-a',
              onSelect: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Bot prompt'), findsOneWidget);
      expect(find.text('Another prompt'), findsNothing);
      await tester.tap(find.text('This Bot'));
      await tester.pumpAndSettle();
      expect(find.text('Another prompt'), findsOneWidget);
      expect(service.savedFilters, isNull);
    },
  );

  testWidgets('does not implicitly filter to the open project', (tester) async {
    final service = _FakePromptHistoryService(
      defaultFilters: const PromptHistoryFilters(),
      entries: [
        _entry(id: 'current', text: 'current prompt', projectPath: '/repo/a'),
        _entry(id: 'other', text: 'other prompt', projectPath: '/repo/b'),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: PromptHistorySheet(
            service: service,
            currentProjectPath: '/repo/a',
            onSelect: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(service.lastProjectPath, isNull);
    expect(service.projectPathsRequestCount, 0);
    expect(find.text('current prompt'), findsOneWidget);
    expect(find.text('other prompt'), findsOneWidget);
    expect(find.text('All'), findsNothing);
  });

  testWidgets('restores expanded filter controls preference', (tester) async {
    final service = _FakePromptHistoryService(
      defaultFilters: const PromptHistoryFilters(),
      filtersExpanded: true,
      entries: [
        _entry(id: 'current', text: 'current prompt', projectPath: '/repo/a'),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: PromptHistorySheet(
            service: service,
            currentProjectPath: '/repo/a',
            onSelect: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('prompt_history_self_filter_chip')),
      findsOneWidget,
    );
  });

  testWidgets('persists expanded filter controls preference', (tester) async {
    final service = _FakePromptHistoryService(
      defaultFilters: const PromptHistoryFilters(),
      entries: [
        _entry(id: 'current', text: 'current prompt', projectPath: '/repo/a'),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: PromptHistorySheet(
            service: service,
            currentProjectPath: '/repo/a',
            onSelect: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('prompt_history_filter_button')),
    );
    await tester.pumpAndSettle();

    expect(service.lastFiltersExpanded, isTrue);
    expect(
      find.byKey(const ValueKey('prompt_history_self_filter_chip')),
      findsOneWidget,
    );
  });

  testWidgets('filters to the open project when persisted filter is on', (
    tester,
  ) async {
    final service = _FakePromptHistoryService(
      defaultFilters: const PromptHistoryFilters(currentProjectOnly: true),
      entries: [
        _entry(id: 'current', text: 'current prompt', projectPath: '/repo/a'),
        _entry(id: 'other', text: 'other prompt', projectPath: '/repo/b'),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: PromptHistorySheet(
            service: service,
            currentProjectPath: '/repo/a',
            onSelect: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(service.lastProjectPath, isNull);
    expect(find.text('current prompt'), findsOneWidget);
    expect(find.text('other prompt'), findsNothing);
  });

  testWidgets('hides project labels in history rows', (tester) async {
    final service = _FakePromptHistoryService(
      defaultFilters: const PromptHistoryFilters(),
      entries: [
        _entry(
          id: 'current',
          text: 'current prompt',
          projectPath: '/repo/alpha-project',
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: PromptHistorySheet(
            service: service,
            currentProjectPath: '/repo/alpha-project',
            onSelect: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('current prompt'), findsOneWidget);
    expect(find.text('alpha-project'), findsNothing);
  });

  testWidgets('applies favorite and delete to all merged sources', (
    tester,
  ) async {
    final sources = const [
      PromptHistorySource(id: 'ph_a', bridgeId: 'bridge-a'),
      PromptHistorySource(id: 'ph_b', bridgeId: 'bridge-b'),
    ];
    final service = _FakePromptHistoryService(
      defaultFilters: const PromptHistoryFilters(),
      entries: [
        _entry(
          id: 'merged',
          text: 'LGTMコミットして',
          projectPath: '/repo/a',
          sources: sources,
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: PromptHistorySheet(service: service, onSelect: (_) {}),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('prompt_history_item_merged')),
        matching: find.byIcon(Icons.star_border),
      ),
    );
    await tester.pumpAndSettle();

    expect(service.lastFavoriteId, 'merged');
    expect(service.lastFavoriteSources, sources);

    await tester.drag(
      find.byKey(const ValueKey('prompt_history_item_merged')),
      const Offset(-300, 0),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.delete_outline));
    await tester.pumpAndSettle();

    expect(service.lastDeleteId, 'merged');
    expect(service.lastDeleteSources, sources);
  });

  testWidgets('shows open project hint when project filter has no results', (
    tester,
  ) async {
    final service = _FakePromptHistoryService(
      defaultFilters: const PromptHistoryFilters(currentProjectOnly: true),
      entries: [_entry(id: 'old', text: 'old prompt', projectPath: '')],
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: PromptHistorySheet(
            service: service,
            currentProjectPath: '/repo/a',
            onSelect: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('old prompt'), findsNothing);
    expect(
      find.byKey(const ValueKey('prompt_history_open_project_empty_hint')),
      findsOneWidget,
    );
  });

  group('keyboard', () {
    Future<List<String>> pumpSheet(
      WidgetTester tester,
      _FakePromptHistoryService service,
    ) async {
      final selected = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showModalBottomSheet<void>(
                  context: context,
                  builder: (_) => PromptHistorySheet(
                    service: service,
                    currentProjectPath: '/repo/a',
                    onSelect: selected.add,
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      return selected;
    }

    _FakePromptHistoryService threePrompts() => _FakePromptHistoryService(
      defaultFilters: const PromptHistoryFilters(),
      entries: [
        _entry(id: 'a', text: 'fix the login bug', projectPath: '/repo/a'),
        _entry(id: 'b', text: 'write release notes', projectPath: '/repo/a'),
        _entry(id: 'c', text: 'fix flaky test', projectPath: '/repo/a'),
      ],
    );

    testWidgets('Enter inserts the first prompt without moving', (
      tester,
    ) async {
      final selected = await pumpSheet(tester, threePrompts());

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      expect(selected, ['fix the login bug']);
      expect(find.byType(PromptHistorySheet), findsNothing);
    });

    testWidgets('arrows and Ctrl+N / Ctrl+P move the selection', (
      tester,
    ) async {
      final selected = await pumpSheet(tester, threePrompts());

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyN); // stays on the last
      await tester.sendKeyEvent(LogicalKeyboardKey.keyP);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      expect(selected, ['write release notes']);
    });

    testWidgets('typing narrows the list and restarts the selection', (
      tester,
    ) async {
      final selected = await pumpSheet(tester, threePrompts());

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.enterText(
        find.byKey(const ValueKey('prompt_history_search_field')),
        'FIX test',
      );
      await tester.pumpAndSettle();

      expect(find.text('fix flaky test'), findsOneWidget);
      expect(find.text('fix the login bug'), findsNothing);
      expect(find.text('write release notes'), findsNothing);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(selected, ['fix flaky test']);
    });

    testWidgets('on a phone nothing is selected until a key moves it', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      try {
        final selected = await pumpSheet(tester, threePrompts());

        expect(
          find.byKey(const ValueKey('prompt_history_keyboard_hint')),
          findsNothing,
        );
        // The on-screen keyboard stays down: the search field is not focused.
        expect(tester.testTextInput.isVisible, isFalse);

        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(selected, isEmpty);

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(selected, ['write release notes']);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('a search without matches says so and Enter does nothing', (
      tester,
    ) async {
      final selected = await pumpSheet(tester, threePrompts());

      await tester.enterText(
        find.byKey(const ValueKey('prompt_history_search_field')),
        'nothing like this',
      );
      await tester.pumpAndSettle();
      expect(find.text('No matching prompts'), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(selected, isEmpty);
      expect(find.byType(PromptHistorySheet), findsOneWidget);
    });
  });

  group('instant cache and UX improvements', () {
    testWidgets(
      'renders immediately on frame 0 with zero spinner when memory cache is warm',
      (tester) async {
        final service = _WarmMemoryPromptHistoryService(
          entries: [
            _entry(id: 'a', text: 'instant prompt', projectPath: '/repo/a'),
            _entry(id: 'b', text: 'second prompt', projectPath: '/repo/a'),
          ],
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.lightTheme,
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: PromptHistorySheet(
                service: service,
                currentProjectPath: '/repo/a',
                onSelect: (_) {},
              ),
            ),
          ),
        );

        // No pumpAndSettle needed: rendered synchronously on the very first frame.
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(find.text('instant prompt'), findsOneWidget);
        expect(find.text('second prompt'), findsOneWidget);

        // Background sync updates flow in silently without showing a spinner.
        service.pushExternalEntry(
          _entry(id: 'c', text: 'synced from desktop', projectPath: '/repo/a'),
        );
        await tester.pump();
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(find.text('synced from desktop'), findsOneWidget);

        service.disposeWarm();
      },
    );

    testWidgets('search clear button clears query and restores all prompts', (
      tester,
    ) async {
      final service = _WarmMemoryPromptHistoryService(
        entries: [
          _entry(id: 'a', text: 'fix login bug', projectPath: '/repo/a'),
          _entry(id: 'b', text: 'deploy release', projectPath: '/repo/a'),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: PromptHistorySheet(service: service, onSelect: (_) {}),
          ),
        ),
      );

      expect(
        find.byKey(const ValueKey('prompt_history_search_clear_button')),
        findsNothing,
      );

      await tester.enterText(
        find.byKey(const ValueKey('prompt_history_search_field')),
        'deploy',
      );
      await tester.pump();

      expect(find.text('deploy release'), findsOneWidget);
      expect(find.text('fix login bug'), findsNothing);
      expect(
        find.byKey(const ValueKey('prompt_history_search_clear_button')),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(const ValueKey('prompt_history_search_clear_button')),
      );
      await tester.pump();

      expect(find.text('deploy release'), findsOneWidget);
      expect(find.text('fix login bug'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('prompt_history_search_clear_button')),
        findsNothing,
      );

      service.disposeWarm();
    });

    testWidgets('shows inline Undo banner after delete and restores on tap', (
      tester,
    ) async {
      final service = _WarmMemoryPromptHistoryService(
        entries: [
          _entry(id: 'del_1', text: 'delete me please', projectPath: '/repo/a'),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: PromptHistorySheet(service: service, onSelect: (_) {}),
          ),
        ),
      );

      await tester.drag(
        find.byKey(const ValueKey('prompt_history_item_del_1')),
        const Offset(-300, 0),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.delete_outline));
      await tester.pumpAndSettle();

      expect(find.text('delete me please'), findsNothing);
      expect(
        find.byKey(const ValueKey('prompt_history_undo_banner')),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(const ValueKey('prompt_history_undo_button')),
      );
      await tester.pumpAndSettle();

      expect(service.restoredIds, ['del_1']);
      expect(find.text('delete me please'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('prompt_history_undo_banner')),
        findsNothing,
      );

      service.disposeWarm();
    });

    testWidgets(
      'shows active filter badge and one-tap Clear filters on empty results',
      (tester) async {
        final service = _WarmMemoryPromptHistoryService(
          defaultFilters: const PromptHistoryFilters(currentProjectOnly: true),
          entries: [
            _entry(
              id: 'other',
              text: 'other repo prompt',
              projectPath: '/repo/b',
            ),
          ],
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.lightTheme,
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: PromptHistorySheet(
                service: service,
                currentProjectPath: '/repo/a',
                onSelect: (_) {},
              ),
            ),
          ),
        );

        expect(
          find.byKey(const ValueKey('prompt_history_filter_badge')),
          findsOneWidget,
        );
        expect(find.text('other repo prompt'), findsNothing);
        expect(
          find.byKey(const ValueKey('prompt_history_clear_filters_button')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const ValueKey('prompt_history_clear_filters_button')),
        );
        await tester.pump();

        expect(find.text('other repo prompt'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('prompt_history_filter_badge')),
          findsNothing,
        );

        service.disposeWarm();
      },
    );

    testWidgets('persists sort order preference when cycling sort', (
      tester,
    ) async {
      final service = _WarmMemoryPromptHistoryService(
        defaultSortOrder: PromptSortOrder.recency,
        entries: [
          _entry(id: 'a', text: 'first prompt', projectPath: '/repo/a'),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: PromptHistorySheet(service: service, onSelect: (_) {}),
          ),
        ),
      );

      expect(find.text('Recent'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('prompt_history_sort_button')),
      );
      await tester.pump();

      expect(service.savedSortOrder, PromptSortOrder.favoritesFirst);
      expect(find.text('Favorite'), findsOneWidget);

      service.disposeWarm();
    });

    test(
      'computeHighlightRanges merges overlapping matches case-insensitively',
      () {
        expect(computeHighlightRanges('Fix the Login Bug', ['login', 'fix']), [
          (0, 3),
          (8, 13),
        ]);
        expect(computeHighlightRanges('foobar', ['foo', 'ooba']), [(0, 5)]);
        expect(computeHighlightRanges('hello', []), isEmpty);
      },
    );

    test('formatCompactRelativeTime formats recent and older timestamps', () {
      final now = DateTime.utc(2026, 6, 10, 12, 0);
      expect(
        formatCompactRelativeTime(
          DateTime.fromMillisecondsSinceEpoch(0),
          now: now,
        ),
        isNull,
      );
      expect(
        formatCompactRelativeTime(
          now.subtract(const Duration(seconds: 20)),
          now: now,
        ),
        '<1m',
      );
      expect(
        formatCompactRelativeTime(
          now.subtract(const Duration(minutes: 15)),
          now: now,
        ),
        '15m',
      );
      expect(
        formatCompactRelativeTime(
          now.subtract(const Duration(hours: 3)),
          now: now,
        ),
        '3h',
      );
      expect(
        formatCompactRelativeTime(
          now.subtract(const Duration(days: 4)),
          now: now,
        ),
        '4d',
      );
    });
  });
}

class _WarmMemoryPromptHistoryService extends PromptHistoryService {
  final _warmChanges = StreamController<void>.broadcast();
  final List<PromptHistoryEntry> _liveEntries;
  final List<String> restoredIds = [];
  PromptHistoryFilters _filters;
  PromptSortOrder _sortOrder;
  PromptSortOrder? savedSortOrder;

  _WarmMemoryPromptHistoryService({
    required List<PromptHistoryEntry> entries,
    PromptHistoryFilters defaultFilters = const PromptHistoryFilters(),
    PromptSortOrder defaultSortOrder = PromptSortOrder.frequency,
  }) : _liveEntries = List<PromptHistoryEntry>.from(entries),
       _filters = defaultFilters,
       _sortOrder = defaultSortOrder,
       super(DatabaseService());

  void pushExternalEntry(PromptHistoryEntry entry) {
    _liveEntries.insert(0, entry);
    _warmChanges.add(null);
  }

  void disposeWarm() {
    unawaited(_warmChanges.close());
  }

  @override
  Stream<void> get changes => _warmChanges.stream;

  @override
  bool get isMemoryCacheReady => true;

  @override
  PromptHistoryFilters get cachedDefaultFilters => _filters;

  @override
  bool get cachedFiltersExpanded => false;

  @override
  PromptSortOrder get cachedSortOrder => _sortOrder;

  @override
  Future<void> setDefaultFilters(PromptHistoryFilters filters) async {
    _filters = filters;
  }

  @override
  Future<void> setDefaultSortOrder(PromptSortOrder sortOrder) async {
    _sortOrder = sortOrder;
    savedSortOrder = sortOrder;
  }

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
    final matching = _liveEntries
        .where(
          (entry) => PromptHistoryService.matchesFilters(
            entry,
            projectPath: projectPath,
            filters: filters,
            clientId: 'phone',
            currentProjectPath: currentProjectPath,
            currentProjectId: currentProjectId,
            currentBotSessionId: currentBotSessionId,
            currentBridgeId: currentBridgeId,
          ),
        )
        .where((entry) => PromptHistoryService.matchesQuery(entry.text, query))
        .toList();
    final page = matching.skip(offset).take(limit).toList();
    return PromptHistoryPage(
      entries: page,
      totalCount: matching.length,
      hasMore: offset + page.length < matching.length,
    );
  }

  @override
  Future<void> delete(
    String id, {
    List<PromptHistorySource> sources = const [],
    BridgeService? bridgeService,
  }) async {
    _liveEntries.removeWhere((e) => e.id == id);
    _warmChanges.add(null);
  }

  @override
  Future<void> restore(
    PromptHistoryEntry entry, {
    BridgeService? bridgeService,
  }) async {
    restoredIds.add(entry.id);
    _liveEntries.add(entry);
    _warmChanges.add(null);
  }
}

class _FakePromptHistoryService extends PromptHistoryService {
  final PromptHistoryFilters defaultFilters;
  final bool filtersExpanded;
  final List<PromptHistoryEntry> entries;

  String? lastProjectPath;
  PromptHistoryFilters? lastFilters;
  PromptHistoryFilters? savedFilters;
  bool? lastFiltersExpanded;
  String? lastFavoriteId;
  List<PromptHistorySource>? lastFavoriteSources;
  String? lastDeleteId;
  List<PromptHistorySource>? lastDeleteSources;
  int projectPathsRequestCount = 0;

  _FakePromptHistoryService({
    required this.defaultFilters,
    this.filtersExpanded = false,
    required this.entries,
  }) : super(DatabaseService());

  @override
  Future<PromptHistoryFilters> getDefaultFilters() async => defaultFilters;

  @override
  Future<void> setDefaultFilters(PromptHistoryFilters filters) async {
    savedFilters = filters;
  }

  @override
  Future<bool> getFiltersExpanded() async => filtersExpanded;

  @override
  Future<void> setFiltersExpanded(bool value) async {
    lastFiltersExpanded = value;
  }

  @override
  Future<bool> toggleFavorite(
    String id, {
    List<PromptHistorySource> sources = const [],
    BridgeService? bridgeService,
  }) async {
    lastFavoriteId = id;
    lastFavoriteSources = sources;
    return true;
  }

  @override
  Future<void> delete(
    String id, {
    List<PromptHistorySource> sources = const [],
    BridgeService? bridgeService,
  }) async {
    lastDeleteId = id;
    lastDeleteSources = sources;
  }

  @override
  Future<List<String>> getProjectPaths() async {
    projectPathsRequestCount += 1;
    return entries.map((entry) => entry.projectPath).toSet().toList();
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
    lastProjectPath = projectPath;
    lastFilters = filters;
    return entries
        .where(
          (entry) => PromptHistoryService.matchesFilters(
            entry,
            projectPath: projectPath,
            filters: filters,
            clientId: 'phone',
            currentProjectPath: currentProjectPath,
            currentProjectId: currentProjectId,
            currentBotSessionId: currentBotSessionId,
            currentBridgeId: currentBridgeId,
          ),
        )
        .where((entry) => PromptHistoryService.matchesQuery(entry.text, query))
        .skip(offset)
        .take(limit)
        .toList();
  }
}

PromptHistoryEntry _entry({
  required String id,
  required String text,
  required String projectPath,
  List<PromptHistorySource>? sources,
}) {
  return PromptHistoryEntry(
    id: id,
    text: text,
    projectPath: projectPath,
    useCount: 1,
    isFavorite: false,
    createdAt: DateTime.utc(2026),
    lastUsedAt: DateTime.utc(2026),
    updatedAt: DateTime.utc(2026),
    commandKind: 'none',
    bridgeIds: const ['bridge-a'],
    bridgeNames: const ['Bridge A'],
    clientStats: const {},
    sessionStats: const {},
    sources: sources ?? [PromptHistorySource(id: id, bridgeId: 'bridge-a')],
  );
}
