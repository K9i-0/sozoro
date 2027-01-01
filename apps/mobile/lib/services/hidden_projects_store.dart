import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/messages.dart';
import 'shared_state_sync.dart';

/// Projects hidden from the recent-session history (docs/hidden-projects.md).
///
/// The Bridge stores and applies the setting; [patterns] are paths or globs
/// (`*`, `**`, `?`, leading `~/`), and [tempDirs] also hides the system temp
/// directories of the Bridge machine.
@immutable
class HiddenProjectsSetting {
  final List<String> patterns;
  final bool tempDirs;

  const HiddenProjectsSetting({this.patterns = const [], this.tempDirs = true});

  /// What the Bridge applies when nothing is stored.
  static const defaults = HiddenProjectsSetting();

  factory HiddenProjectsSetting.fromJson(Object? value) {
    if (value is! Map) return defaults;
    final rawPatterns = value['patterns'];
    return HiddenProjectsSetting(
      patterns: [
        if (rawPatterns is List)
          for (final pattern in rawPatterns)
            if (pattern is String && pattern.trim().isNotEmpty) pattern.trim(),
      ],
      tempDirs: value['tempDirs'] != false,
    );
  }

  Map<String, Object> toJson() => {'patterns': patterns, 'tempDirs': tempDirs};

  HiddenProjectsSetting copyWith({List<String>? patterns, bool? tempDirs}) =>
      HiddenProjectsSetting(
        patterns: patterns ?? this.patterns,
        tempDirs: tempDirs ?? this.tempDirs,
      );

  @override
  bool operator ==(Object other) =>
      other is HiddenProjectsSetting &&
      other.tempDirs == tempDirs &&
      listEquals(other.patterns, patterns);

  @override
  int get hashCode => Object.hash(tempDirs, Object.hashAll(patterns));
}

/// Holds the connected Bridge's hidden-project setting and writes changes
/// through [SharedStateSync].
///
/// Not seeded: the patterns are paths of one Bridge machine, so a device
/// must not carry them to another Bridge.
class HiddenProjectsStore extends SharedStateAdapter {
  static const key = 'hidden_projects';

  /// The app-wide instance; null in tests that do not set one up.
  static HiddenProjectsStore? instance;

  /// [sharedStateMessages] resets the setting when a Bridge's snapshot has
  /// none, so another Bridge's patterns are not shown after switching.
  HiddenProjectsStore({
    Stream<ServerMessage>? sharedStateMessages,
    SharedStateSync? Function()? sync,
  }) : _sync = sync ?? (() => SharedStateSync.instance) {
    _snapshotSub = sharedStateMessages?.listen((message) {
      if (message is SharedStateMessage &&
          !message.entries.containsKey(HiddenProjectsStore.key)) {
        setting.value = HiddenProjectsSetting.defaults;
      }
    });
  }

  final SharedStateSync? Function() _sync;
  StreamSubscription<ServerMessage>? _snapshotSub;

  void dispose() {
    _snapshotSub?.cancel();
    setting.dispose();
  }

  /// The current setting; [HiddenProjectsSetting.defaults] until the Bridge
  /// reports one.
  final ValueNotifier<HiddenProjectsSetting> setting = ValueNotifier(
    HiddenProjectsSetting.defaults,
  );

  @override
  bool owns(String key) => key == HiddenProjectsStore.key;

  @override
  bool get seedable => false;

  @override
  Future<Map<String, Object>> readLocal() async => const {};

  @override
  Future<void> applyRemote(String key, Object? value) async {
    setting.value = HiddenProjectsSetting.fromJson(value);
  }

  @override
  Future<void> clearLocal() async {
    setting.value = HiddenProjectsSetting.defaults;
  }

  void _write(HiddenProjectsSetting next) {
    setting.value = next;
    _sync()?.set(key, next.toJson());
  }

  /// Hide [pattern] (a path or glob). Does nothing when already listed.
  void addPattern(String pattern) {
    final trimmed = pattern.trim();
    final current = setting.value;
    if (trimmed.isEmpty || current.patterns.contains(trimmed)) return;
    _write(current.copyWith(patterns: [...current.patterns, trimmed]));
  }

  void removePattern(String pattern) {
    final current = setting.value;
    if (!current.patterns.contains(pattern)) return;
    _write(
      current.copyWith(
        patterns: [
          for (final p in current.patterns)
            if (p != pattern) p,
        ],
      ),
    );
  }

  void setTempDirs(bool enabled) {
    final current = setting.value;
    if (current.tempDirs == enabled) return;
    _write(current.copyWith(tempDirs: enabled));
  }
}
