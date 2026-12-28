import 'package:freezed_annotation/freezed_annotation.dart';

import '../../../models/messages.dart' show Provider;
import '../bot_models.dart';

part 'bot_state.freezed.dart';

@freezed
abstract class BotState with _$BotState {
  const BotState._();

  const factory BotState({
    @Default(BotDisplay.hidden) BotDisplay display,
    @Default(false) bool botsFirst,
    @Default(false) bool botsSelected,
    @Default(false) bool supported,
    @Default(false) bool checkingSupport,

    /// Keep the last snapshot on screen until the same Bridge supplies a
    /// fresh list and the details of the open conversations.
    @Default(false) bool restoring,
    @Default(false) bool canCall,
    @Default(false) bool canWatch,
    @Default(false) bool canAutoCloseWorkers,
    @Default(false) bool canSetEffort,
    @Default(false) bool canSetPersona,
    @Default(false) bool canSchedule,
    @Default(false) bool canAutoDelegate,
    @Default(false) bool canResume,
    @Default(false) bool canConfigurePermissions,

    /// The Bridge runs Claude workers. It also offers the shared worker
    /// settings while its bots are off or hidden on this device.
    @Default(false) bool canUseClaudeWorkers,

    /// The Bridge runs Copilot as a worker and as the bot itself.
    @Default(false) bool canUseCopilot,
    BotWorkerDefaults? workerDefaults,
    @Default(false) bool loaded,
    @Default(<BotProfile>[]) List<BotProfile> bots,
    @Default(<BotProject>[]) List<BotProject> projects,
    @Default(<String, BotThread>{}) Map<String, BotThread> threads,
    BotCallState? activeCall,
    String? error,
    String? callError,
  }) = _BotState;

  bool get canRefresh => supported && display != BotDisplay.hidden;
  bool get visible => canRefresh || restoring;
  bool get ready => canRefresh && !restoring;
  bool get canEditWorkerDefaults =>
      !restoring &&
      (canUseClaudeWorkers || (ready && loaded && workerDefaults != null));

  /// The agents the Bridge runs workers on, in the order settings show them.
  List<Provider> get workerProviders => [
    ...BotWorkerSettings.baseProviders,
    if (canUseClaudeWorkers) Provider.claude,
    if (canUseCopilot) Provider.copilot,
  ];

  /// The agents a bot itself can run on.
  List<Provider> get botProviders => [
    ...BotWorkerSettings.baseProviders,
    if (canUseCopilot) Provider.copilot,
  ];
  bool get canManageSchedules => canSchedule || canWatch;
  // The first list after a reconnect or a display change is a snapshot.
  // Only newly arrived reports are eligible for local notifications.
  Iterable<BotProfile> newReportsSince(BotState before) sync* {
    if (!ready || !loaded || !before.ready || !before.loaded) return;
    for (final profile in bots) {
      final previous = before.bot(profile.id);
      if (previous != null &&
          profile.unread != null &&
          previous.unread != profile.unread) {
        yield profile;
      }
    }
  }

  BotProfile? bot(String id) => bots.where((b) => b.id == id).firstOrNull;
  // Reserve layout during negotiation without enabling commands.
  bool showTabs(bool embedded) =>
      (supported || checkingSupport) && !embedded && display == BotDisplay.tabs;
  bool showStories(bool embedded) =>
      (visible || (checkingSupport && display != BotDisplay.hidden)) &&
      !showTabs(embedded);
  List<BotProject> assigned(BotProfile bot) =>
      projects.where((p) => bot.projectIds.contains(p.id)).toList();
}

@freezed
abstract class BotCallState with _$BotCallState {
  const factory BotCallState({
    required String botId,
    required String id,
    @Default(<String>[]) List<String> targets,
    @Default(false) bool muted,
    @Default(false) bool connected,
    @Default(false) bool changing,
  }) = _BotCallState;
}
