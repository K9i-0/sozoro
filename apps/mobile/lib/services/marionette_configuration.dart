import 'package:marionette_cupertino/marionette_cupertino.dart';
import 'package:marionette_flutter/marionette_flutter.dart';
import 'package:marionette_material/marionette_material.dart';

import '../core/logger.dart';

/// What Marionette needs to drive this app: the `material_ui`
/// and `cupertino_ui` widget rules, without which their buttons, fields and
/// toggles are not listed as controls, and the app log for `get_logs`.
///
/// The preview app turns [compaction] off to compare sizes across devices.
MarionetteConfiguration ccpocketMarionetteConfiguration({
  CompactionMode compaction = CompactionMode.compact,
}) => MarionetteConfiguration(
  compaction: compaction,
  logCollector: AppLoggerLogCollector(logger),
).withMaterialUi().withCupertinoUi();

/// Forwards the entries of an [AppLogger] to Marionette's `get_logs`.
class AppLoggerLogCollector implements LogCollector {
  AppLoggerLogCollector(this._logger);

  final AppLogger _logger;
  void Function(String log)? _onLog;
  int _lastId = 0;

  @override
  void start(void Function(String log) onLog) {
    _onLog = onLog;
    for (final entry in _logger.entries) {
      _forward(entry);
    }
    _logger.listenable.addListener(_forwardLatest);
  }

  @override
  void dispose() {
    _logger.listenable.removeListener(_forwardLatest);
    _onLog = null;
  }

  // The logger notifies synchronously after every entry, and also when it is
  // cleared.
  void _forwardLatest() {
    final entry = _logger.latest;
    if (entry != null) _forward(entry);
  }

  void _forward(AppLogEntry entry) {
    if (entry.id <= _lastId) return;
    _lastId = entry.id;
    _onLog?.call(entry.format());
  }
}
