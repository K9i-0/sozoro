import 'package:ccpocket/services/notification_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('local notification fallback', () {
    test('stays silent while the app is foregrounded', () {
      expect(
        shouldUseLocalNotificationFallback(
          isBackground: false,
          remoteNotificationsReady: false,
        ),
        isFalse,
      );
    });

    test('notifies in the background when remote push is unavailable', () {
      expect(
        shouldUseLocalNotificationFallback(
          isBackground: true,
          remoteNotificationsReady: false,
        ),
        isTrue,
      );
    });

    test('defers to remote push in the background when enabled', () {
      expect(
        shouldUseLocalNotificationFallback(
          isBackground: true,
          remoteNotificationsReady: true,
        ),
        isFalse,
      );
    });
  });

  group('notification platform settings', () {
    test('initialization settings configure all five native platforms', () {
      final settings = buildNotificationInitializationSettings();
      expect(settings.android, isNotNull);
      expect(settings.iOS, isNotNull);
      expect(settings.macOS, isNotNull);
      expect(settings.linux, isNotNull);
      expect(settings.windows, isNotNull);
      expect(settings.windows!.appName, 'Sozoro');
      expect(settings.windows!.appUserModelId, isNotEmpty);
      expect(
        RegExp(
          r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
        ).hasMatch(settings.windows!.guid),
        isTrue,
      );
    });

    test('notification details configure all five native platforms', () {
      final details = buildNotificationDetails();
      expect(details.android, isNotNull);
      expect(details.iOS, isNotNull);
      expect(details.macOS, isNotNull);
      expect(details.linux, isNotNull);
      expect(details.windows, isNotNull);
    });
  });
}
