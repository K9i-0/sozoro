import '../../models/messages.dart';

enum WorkerAutonomy {
  defaultMode('default'),
  proactive('proactive'),
  onRequest('on_request');

  const WorkerAutonomy(this.value);
  final String value;

  static WorkerAutonomy fromWire(String? raw) => switch (raw) {
    'proactive' => WorkerAutonomy.proactive,
    'on_request' => WorkerAutonomy.onRequest,
    _ => WorkerAutonomy.defaultMode,
  };
}

class WorkerPolicyRule {
  const WorkerPolicyRule({this.id, required this.text, this.updatedAt = 0});

  final String? id;
  final String text;
  final int updatedAt;

  factory WorkerPolicyRule.fromJson(Map<String, dynamic> json) =>
      WorkerPolicyRule(
        id: json['id'] as String?,
        text: json['text'] as String? ?? '',
        updatedAt: (json['updatedAt'] as num?)?.toInt() ?? 0,
      );

  Map<String, dynamic> toJson() => {if (id != null) 'id': id, 'text': text};

  @override
  bool operator ==(Object other) =>
      other is WorkerPolicyRule && other.id == id && other.text == text;

  @override
  int get hashCode => Object.hash(id, text);
}

class WorkerPolicyScope {
  const WorkerPolicyScope({
    this.disabledProviders = const [],
    this.autonomy = WorkerAutonomy.defaultMode,
    this.rules = const [],
  });

  final List<Provider> disabledProviders;
  final WorkerAutonomy autonomy;
  final List<WorkerPolicyRule> rules;

  bool get isEmpty =>
      disabledProviders.isEmpty &&
      autonomy == WorkerAutonomy.defaultMode &&
      rules.isEmpty;

  factory WorkerPolicyScope.fromJson(Map<String, dynamic>? json) {
    if (json == null) return const WorkerPolicyScope();
    final disabled = <Provider>[];
    final rawDisabled = json['disabledProviders'];
    if (rawDisabled is List) {
      for (final item in rawDisabled) {
        if (item == 'claude') disabled.add(Provider.claude);
        if (item == 'codex') disabled.add(Provider.codex);
        if (item == 'antigravity') disabled.add(Provider.antigravity);
        if (item == 'copilot') disabled.add(Provider.copilot);
      }
    }
    final rules = <WorkerPolicyRule>[];
    final rawRules = json['rules'];
    if (rawRules is List) {
      for (final item in rawRules) {
        if (item is Map<String, dynamic>) {
          final parsed = WorkerPolicyRule.fromJson(item);
          if (parsed.text.isNotEmpty) rules.add(parsed);
        }
      }
    }
    return WorkerPolicyScope(
      disabledProviders: disabled,
      autonomy: WorkerAutonomy.fromWire(json['autonomy'] as String?),
      rules: rules,
    );
  }

  WorkerPolicyScope copyWith({
    List<Provider>? disabledProviders,
    WorkerAutonomy? autonomy,
    List<WorkerPolicyRule>? rules,
  }) => WorkerPolicyScope(
    disabledProviders: disabledProviders ?? this.disabledProviders,
    autonomy: autonomy ?? this.autonomy,
    rules: rules ?? this.rules,
  );

  bool sameAs(WorkerPolicyScope other) {
    if (autonomy != other.autonomy) return false;
    if (disabledProviders.length != other.disabledProviders.length) {
      return false;
    }
    for (var i = 0; i < disabledProviders.length; i++) {
      if (disabledProviders[i] != other.disabledProviders[i]) return false;
    }
    if (rules.length != other.rules.length) return false;
    for (var i = 0; i < rules.length; i++) {
      if (rules[i] != other.rules[i]) return false;
    }
    return true;
  }
}

class WorkerPolicySnapshot {
  const WorkerPolicySnapshot({
    required this.version,
    required this.global,
    this.grants = const [],
    this.projects = const {},
    this.bots = const {},
  });

  final int version;
  final List<Map<String, dynamic>> grants;
  final WorkerPolicyScope global;
  final Map<String, WorkerPolicyScope> projects;
  final Map<String, WorkerPolicyScope> bots;

  factory WorkerPolicySnapshot.fromJson(Map<String, dynamic> json) {
    final projects = <String, WorkerPolicyScope>{};
    if (json['projects'] case final Map<String, dynamic> rawProjects) {
      for (final entry in rawProjects.entries) {
        if (entry.value is Map<String, dynamic>) {
          projects[entry.key] = WorkerPolicyScope.fromJson(
            entry.value as Map<String, dynamic>,
          );
        }
      }
    }
    final bots = <String, WorkerPolicyScope>{};
    if (json['bots'] case final Map<String, dynamic> rawBots) {
      for (final entry in rawBots.entries) {
        if (entry.value is Map<String, dynamic>) {
          bots[entry.key] = WorkerPolicyScope.fromJson(
            entry.value as Map<String, dynamic>,
          );
        }
      }
    }
    return WorkerPolicySnapshot(
      grants:
          (json['grants'] as List?)?.cast<Map<String, dynamic>>() ?? const [],
      version: (json['version'] as num?)?.toInt() ?? 0,
      global: WorkerPolicyScope.fromJson(
        json['global'] as Map<String, dynamic>?,
      ),
      projects: projects,
      bots: bots,
    );
  }

  WorkerPolicyScope scopeFor(String scope, [String? scopeKey]) =>
      switch (scope) {
        'global' => global,
        'project' =>
          (scopeKey != null ? projects[scopeKey] : null) ??
              const WorkerPolicyScope(),
        'bot' =>
          (scopeKey != null ? bots[scopeKey] : null) ??
              const WorkerPolicyScope(),
        _ => const WorkerPolicyScope(),
      };
}
