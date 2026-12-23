import 'package:ccpocket/core/logger.dart';
import 'package:ccpocket/services/marionette_configuration.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:marionette_flutter/marionette_flutter.dart';

void main() {
  test('configures both UI libraries and a log collector', () {
    final configuration = ccpocketMarionetteConfiguration();

    expect(
      configuration.uiLibraries,
      unorderedEquals([
        MarionetteUiLibrary.materialUi,
        MarionetteUiLibrary.cupertinoUi,
      ]),
    );
    expect(configuration.logCollector, isNotNull);
  });

  group('AppLoggerLogCollector', () {
    late AppLogger logger;
    late AppLoggerLogCollector collector;
    late List<String> logs;

    setUp(() {
      logger = AppLogger(useConsoleLogs: false);
      collector = AppLoggerLogCollector(logger);
      logs = [];
    });

    test('forwards earlier and new entries once each', () {
      logger.info('before');
      collector.start(logs.add);
      logger.error('after', StateError('boom'));

      expect(logs, hasLength(2));
      expect(logs.first, contains('[INFO] before'));
      expect(logs.last, contains('[ERROR] after'));
      expect(logs.last, contains('boom'));
    });

    test('keeps forwarding after the logger is cleared', () {
      collector.start(logs.add);
      logger.info('one');
      logger.clear();
      logger.info('two');

      expect(logs, hasLength(2));
    });

    test('stops after dispose', () {
      collector.start(logs.add);
      collector.dispose();
      logger.info('late');

      expect(logs, isEmpty);
    });
  });
}
