import 'package:ccpocket/mock/mock_bots.dart';
import 'package:ccpocket/mock/store_screenshot_data.dart';
import 'package:ccpocket/services/mock_bridge_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the first two manual sessions group cross-provider workers', () {
    final sessions = storeHomeRunningSessions();
    final parents = sessions.where((s) => !s.isWorker).take(2).toList();
    expect(parents, hasLength(2));
    for (final parent in parents) {
      final workers = sessions.where(
        (s) => s.workerOrigin?.parentSessionId == parent.id,
      );
      expect(
        {parent.provider, ...workers.map((s) => s.provider)},
        {'codex', 'claude', 'antigravity'},
      );
    }
  });

  test(
    'hidden screenshot bots stay hidden in standalone and embedded lists',
    () async {
      SharedPreferences.setMockInitialValues({});
      final bridge = MockBridgeService();
      addTearDown(bridge.dispose);
      final prefs = await SharedPreferences.getInstance();
      final bots = ScreenshotBotCubit(bridge, prefs, hidden: true);
      addTearDown(bots.close);
      for (final embedded in [true, false]) {
        expect(bots.state.showStories(embedded), isFalse);
        expect(bots.state.showTabs(embedded), isFalse);
      }
    },
  );
}
