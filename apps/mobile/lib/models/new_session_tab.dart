import 'dart:convert';

import '../l10n/app_localizations.dart';
import 'provider_descriptor.dart';

/// Every agent has exactly one tab and uses the same persisted ID.
typedef NewSessionTab = Provider;

extension NewSessionTabL10n on NewSessionTab {
  String localizedLabel(AppLocalizations l) => switch (this) {
    Provider.codex => l.newSessionTabCodex,
    Provider.claude => l.newSessionTabClaudeCode,
    _ => label,
  };
}

/// Default tab order when no user preference is saved.
const defaultNewSessionTabs = [NewSessionTab.codex, NewSessionTab.claude];

/// The selector and recent filters keep their fixed order even after a reorder.
final selectableNewSessionTabs = List<NewSessionTab>.unmodifiable([
  ...defaultNewSessionTabs,
  ...Provider.optional,
]);

/// The agents to list in settings. An opt-in CLI is left out while the Bridge
/// does not detect it, unless it is on and may have to be turned off.
List<NewSessionTab> listedAgents({
  required List<NewSessionTab> enabled,
  required bool Function(NewSessionTab agent) isDetected,
}) => [
  for (final agent in selectableNewSessionTabs)
    if (!agent.optIn || enabled.contains(agent) || isDetected(agent)) agent,
];

/// The agents turned on in settings, without opt-in CLIs that the Bridge does
/// not detect. Only their switch stays, in [listedAgents]. When no other agent
/// is on, they are kept, so that settings never name an agent that is off.
List<NewSessionTab> detectedAgents(
  List<NewSessionTab> enabled, {
  required bool Function(NewSessionTab agent) isDetected,
}) {
  final detected = [
    for (final agent in enabled)
      if (!agent.optIn || isDetected(agent)) agent,
  ];
  return detected.isEmpty ? enabled : detected;
}

/// Optional tabs in the saved list are position markers. Their switches, and
/// the capabilities of the connected Bridge, are independent of that list.
class SessionTabOrder<T> {
  const SessionTabOrder({required this.defaults, required this.optional});

  final List<T> defaults;
  final List<T> optional;

  List<T> resolve(List<T> savedTabs, Set<T> availableOptionalTabs) {
    final saved = savedTabs.isEmpty ? defaults : savedTabs;
    final tabs = <T>{
      for (final tab in saved)
        if (!optional.contains(tab) || availableOptionalTabs.contains(tab)) tab,
      ...optional.where(availableOptionalTabs.contains),
    };
    return tabs.isEmpty ? defaults : tabs.toList();
  }

  /// Only built-ins store their enabled state in the order itself. Preserve
  /// existing markers, even for CLIs that are currently unavailable.
  List<T> withAgent(List<T> savedTabs, T agent, bool enabled) {
    final saved = savedTabs.isEmpty ? defaults : savedTabs;
    if (optional.contains(agent)) return saved;
    if (enabled) return saved.contains(agent) ? saved : [...saved, agent];
    final rest = saved.where((tab) => tab != agent).toList();
    // Empty means "nothing saved" on disk. Keep markers when the user has
    // turned off the last built-in and uses only optional agents.
    return rest.isEmpty ? optional : rest;
  }
}

final _order = SessionTabOrder(
  defaults: defaultNewSessionTabs,
  optional: Provider.optional,
);

/// The agents enabled in settings, independent of the connected Bridge.
List<NewSessionTab> enabledAgents(
  List<NewSessionTab> savedTabs, {
  required Set<NewSessionTab> enabledOptionalTabs,
}) => _order.resolve(savedTabs, enabledOptionalTabs);

/// Pass only optional agents that are both enabled and supported. If none
/// remain and no built-in was selected, offer the defaults for this Bridge.
List<NewSessionTab> visibleNewSessionTabs(
  List<NewSessionTab> savedTabs, {
  required Set<NewSessionTab> availableOptionalTabs,
}) => _order.resolve(savedTabs, availableOptionalTabs);

List<NewSessionTab> tabsWithAgent(
  List<NewSessionTab> savedTabs,
  NewSessionTab agent,
  bool enabled,
) => _order.withAgent(savedTabs, agent, enabled);

/// Serialize a tab list to a JSON string for SharedPreferences.
String tabsToJson(List<NewSessionTab> tabs) =>
    jsonEncode(tabs.map((t) => t.value).toList());

/// Deserialize a JSON string to a tab list.
/// Returns null if the JSON is invalid or the result is empty.
List<NewSessionTab>? tabsFromJson(String json) {
  try {
    final list = (jsonDecode(json) as List).cast<String>();
    final tabs = list
        .map(NewSessionTab.fromValue)
        .whereType<NewSessionTab>()
        .toSet()
        .toList();
    return tabs.isEmpty ? null : tabs;
  } catch (_) {
    return null;
  }
}
