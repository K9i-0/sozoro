import 'dart:async';

import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/services/hidden_projects_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('HiddenProjectsSetting', () {
    test('defaults to temp dirs only for missing or malformed values', () {
      expect(
        HiddenProjectsSetting.fromJson(null),
        HiddenProjectsSetting.defaults,
      );
      expect(
        HiddenProjectsSetting.fromJson(['/a']),
        HiddenProjectsSetting.defaults,
      );
      expect(HiddenProjectsSetting.defaults.tempDirs, isTrue);
    });

    test('keeps string patterns and an explicit tempDirs switch', () {
      final setting = HiddenProjectsSetting.fromJson({
        'patterns': [' /a ', 3, '', '/b/**'],
        'tempDirs': false,
      });
      expect(setting.patterns, ['/a', '/b/**']);
      expect(setting.tempDirs, isFalse);
      expect(HiddenProjectsSetting.fromJson(setting.toJson()), setting);
    });
  });

  group('HiddenProjectsStore', () {
    test('adds, dedupes and removes patterns', () {
      final store = HiddenProjectsStore(sync: () => null);
      addTearDown(store.dispose);
      store
        ..addPattern(' /tmp/x ')
        ..addPattern('/tmp/x')
        ..addPattern('')
        ..addPattern('*-e2e');
      expect(store.setting.value.patterns, ['/tmp/x', '*-e2e']);
      store.removePattern('/tmp/x');
      expect(store.setting.value.patterns, ['*-e2e']);
      store.setTempDirs(false);
      expect(store.setting.value.tempDirs, isFalse);
    });

    test('takes remote values and is never seeded', () async {
      final store = HiddenProjectsStore(sync: () => null);
      addTearDown(store.dispose);
      expect(store.seedable, isFalse);
      expect(store.owns('hidden_projects'), isTrue);
      expect(await store.readLocal(), isEmpty);
      await store.applyRemote('hidden_projects', {
        'patterns': ['/p'],
        'tempDirs': false,
      });
      expect(store.setting.value.patterns, ['/p']);
      await store.applyRemote('hidden_projects', null);
      expect(store.setting.value, HiddenProjectsSetting.defaults);
    });

    test('resets when a Bridge snapshot has no setting', () async {
      final messages = StreamController<ServerMessage>.broadcast();
      addTearDown(messages.close);
      final store = HiddenProjectsStore(
        sharedStateMessages: messages.stream,
        sync: () => null,
      );
      addTearDown(store.dispose);
      store.addPattern('/other-bridge');
      messages.add(const SharedStateMessage(storeId: 's', entries: {}));
      await Future<void>.delayed(Duration.zero);
      expect(store.setting.value, HiddenProjectsSetting.defaults);
    });
  });
}
