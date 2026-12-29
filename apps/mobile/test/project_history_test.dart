import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/services/bridge_service.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:ccpocket/widgets/new_session_sheet.dart';

class _ProjectHistoryBridge extends BridgeService {
  _ProjectHistoryBridge({
    List<String> projectHistory = const [],
    List<String> removedProjectHistory = const [],
  }) : _history = List.of(projectHistory),
       _removed = List.of(removedProjectHistory);

  List<String> _history;
  List<String> _removed;
  final List<String> removedCalls = [];
  final _historyController = StreamController<List<String>>.broadcast();

  @override
  List<String> get projectHistory => _history;

  @override
  List<String> get removedProjectHistory => _removed;

  @override
  Stream<List<String>> get projectHistoryStream => _historyController.stream;

  @override
  void requestProjects() {}

  @override
  void removeProjectHistory(String path) {
    removedCalls.add(path);
    _history = _history.where((p) => p != path).toList();
    if (!_removed.contains(path)) {
      _removed = [path, ..._removed];
    }
    _historyController.add(_history);
  }

  void publishHistory(
    List<String> nextHistory, {
    List<String> nextRemoved = const [],
  }) {
    _history = List.of(nextHistory);
    _removed = List.of(nextRemoved);
    _historyController.add(_history);
  }

  @override
  void dispose() {
    _historyController.close();
    super.dispose();
  }
}

void main() {
  group('ProjectHistoryMessage', () {
    test('parses from JSON', () {
      final json = {
        'type': 'project_history',
        'projects': ['/path/a', '/path/b'],
      };
      final msg = ServerMessage.fromJson(json);
      expect(msg, isA<ProjectHistoryMessage>());
      final historyMsg = msg as ProjectHistoryMessage;
      expect(historyMsg.projects, ['/path/a', '/path/b']);
      expect(historyMsg.removedProjects, isEmpty);
    });

    test('parses removedProjects when present', () {
      final json = {
        'type': 'project_history',
        'projects': ['/path/a'],
        'removedProjects': ['/path/old'],
      };
      final msg = ServerMessage.fromJson(json);
      expect(msg, isA<ProjectHistoryMessage>());
      final historyMsg = msg as ProjectHistoryMessage;
      expect(historyMsg.projects, ['/path/a']);
      expect(historyMsg.removedProjects, ['/path/old']);
    });

    test('parses empty projects list', () {
      final json = {'type': 'project_history', 'projects': <String>[]};
      final msg = ServerMessage.fromJson(json);
      expect(msg, isA<ProjectHistoryMessage>());
      final historyMsg = msg as ProjectHistoryMessage;
      expect(historyMsg.projects, isEmpty);
    });
  });

  group('ClientMessage.listProjectHistory', () {
    test('serializes correctly', () {
      final msg = ClientMessage.listProjectHistory();
      final json = jsonDecode(msg.toJson()) as Map<String, dynamic>;
      expect(json['type'], 'list_project_history');
    });
  });

  group('ClientMessage.removeProjectHistory', () {
    test('serializes correctly', () {
      final msg = ClientMessage.removeProjectHistory('/path/to/project');
      final json = jsonDecode(msg.toJson()) as Map<String, dynamic>;
      expect(json['type'], 'remove_project_history');
      expect(json['projectPath'], '/path/to/project');
    });
  });

  group('NewSessionSheet removedProjectHistory', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    Future<void> openSheet(
      WidgetTester tester, {
      required BridgeService bridge,
      required List<({String path, String name})> recentProjects,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme,
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () {
                  unawaited(
                    showNewSessionSheet(
                      context: context,
                      recentProjects: recentProjects,
                      bridge: bridge,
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

    testWidgets(
      'excludes removed projects even when present in session-derived recentProjects',
      (tester) async {
        final bridge = _ProjectHistoryBridge(
          projectHistory: const ['/Users/test/k9i-app'],
          removedProjectHistory: const ['/Users/test/k9i.app'],
        );
        addTearDown(bridge.dispose);

        await openSheet(
          tester,
          bridge: bridge,
          recentProjects: const [
            (path: '/Users/test/k9i-app', name: 'k9i-app'),
            (path: '/Users/test/k9i.app', name: 'k9i.app'),
          ],
        );

        expect(find.text('k9i-app'), findsOneWidget);
        expect(find.text('k9i.app'), findsNothing);
      },
    );

    testWidgets(
      'hides a session-derived project immediately when projectHistoryStream updates with removedProjects',
      (tester) async {
        final bridge = _ProjectHistoryBridge(
          projectHistory: const ['/Users/test/k9i-app'],
        );
        addTearDown(bridge.dispose);

        await openSheet(
          tester,
          bridge: bridge,
          recentProjects: const [
            (path: '/Users/test/k9i-app', name: 'k9i-app'),
            (path: '/Users/test/k9i.app', name: 'k9i.app'),
          ],
        );

        expect(find.text('k9i.app'), findsOneWidget);

        bridge.publishHistory(
          const ['/Users/test/k9i-app'],
          nextRemoved: const ['/Users/test/k9i.app'],
        );
        await tester.pumpAndSettle();

        expect(find.text('k9i.app'), findsNothing);
      },
    );
  });
}
