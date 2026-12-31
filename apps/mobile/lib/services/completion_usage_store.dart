import 'dart:async';
import 'dart:math' as math;

import '../models/messages.dart';
import '../widgets/slash_command_sheet.dart'
    show SlashCommand, SlashCommandCategory;
import 'bridge_service.dart';

/// How often each composer completion is chosen, as counted by the connected
/// Bridge for all devices (docs/completion-ranking.md).
///
/// Kept in memory only: without a Bridge that counts, everything is unused and
/// completions keep their usual order.
class CompletionUsageStore {
  /// The app-wide instance; null in tests that do not set one up.
  static CompletionUsageStore? instance;

  static const _prefix = 'completion_use/';

  /// The Bridge decays with the same half-life (`completion-usage.ts`).
  static const halfLife = Duration(days: 30);

  /// Below this a completion counts as unused: a single use fades out after
  /// about four months.
  static const _minimum = 0.05;

  final BridgeService _bridge;
  final DateTime Function() _clock;
  final _uses = <String, ({double score, int usedAt})>{};
  late final StreamSubscription<ServerMessage> _messageSub;
  late final StreamSubscription<bool> _readySub;

  CompletionUsageStore({
    required BridgeService bridge,
    DateTime Function() clock = DateTime.now,
  }) : _bridge = bridge,
       _clock = clock {
    _messageSub = bridge.sharedStateMessages.listen((message) {
      switch (message) {
        case SharedStateMessage(:final entries):
          _uses.clear();
          entries.forEach(_apply);
        case SharedStateChangedMessage(:final key, :final value):
          _apply(key, value);
        default:
          break;
      }
    });
    _readySub = bridge.sharedStateReady.listen((supported) {
      // Another Bridge's counts must not outlive a switch to an older one.
      if (!supported) _uses.clear();
    });
  }

  void _apply(String key, Object? value) {
    if (!key.startsWith(_prefix)) return;
    if (value case {'score': final num score, 'usedAt': final num usedAt}) {
      _uses[key] = (score: score.toDouble(), usedAt: usedAt.toInt());
    } else {
      _uses.remove(key);
    }
  }

  /// `/review` and `$review` are the same command. Null for what is not
  /// counted (mentions of sessions).
  static ({String kind, String name})? _identify(SlashCommand command) {
    if (command.sessionProvider != null || command.command.length < 2) {
      return null;
    }
    return (
      kind: switch (command.category) {
        SlashCommandCategory.app => 'app',
        SlashCommandCategory.plugin => 'plugin',
        SlashCommandCategory.builtin ||
        SlashCommandCategory.project ||
        SlashCommandCategory.skill => 'command',
      },
      name: command.command.substring(1),
    );
  }

  /// The decayed number of uses of [command]; 0 when unused.
  double usageOf(SlashCommand command) {
    final id = _identify(command);
    final use = id == null ? null : _uses['$_prefix${id.kind}:${id.name}'];
    if (use == null) return 0;
    final age = math.max(0, _clock().millisecondsSinceEpoch - use.usedAt);
    final decay = math.pow(0.5, age / halfLife.inMilliseconds).toDouble();
    final score = use.score * decay;
    return score < _minimum ? 0 : score;
  }

  /// Tell the Bridge that [command] was chosen. The new count comes back as
  /// a shared state change.
  void record(SlashCommand command) {
    final id = _identify(command);
    if (id == null || !_bridge.supportsCompletionUsage) return;
    _bridge.send(
      ClientMessage.recordCompletionUse(kind: id.kind, name: id.name),
    );
  }

  void dispose() {
    unawaited(_messageSub.cancel());
    unawaited(_readySub.cancel());
    if (identical(instance, this)) instance = null;
  }
}
