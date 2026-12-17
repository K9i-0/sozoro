import 'dart:typed_data';

typedef BotJson = Map<String, dynamic>;

enum BotDisplay { hidden, stories, tabs }

List<BotJson> botRows(Object? value) =>
    (value as List? ?? const []).whereType<BotJson>().toList(growable: false);
List<String> botIds(Object? value) =>
    (value as List? ?? const []).whereType<String>().toList(growable: false);

class BotArtwork {
  const BotArtwork(this.bytes, {required this.animated});
  final Uint8List bytes;
  final bool animated;
}

class BotProject {
  BotProject(BotJson json)
    : id = json['id'] as String,
      name = json['name'] as String,
      folder = json['folderPath'] != null,
      roots = botIds(json['roots']);
  final bool folder;
  final String id;
  final String name;
  final List<String> roots;
}

class BotNote {
  const BotNote(this.id, this.text, {this.projectId});
  final String id, text;
  final String? projectId;
}

class BotWorkerProviderSettings {
  const BotWorkerProviderSettings({
    this.model = '',
    this.effort = '',
    this.permissionMode = '',
  });

  factory BotWorkerProviderSettings.fromJson(Object? value) {
    if (value is! Map) return empty;
    return BotWorkerProviderSettings(
      model: value['model'] as String? ?? '',
      effort: value['effort'] as String? ?? '',
      permissionMode: value['permissionMode'] as String? ?? '',
    );
  }

  static const empty = BotWorkerProviderSettings();

  final String model;
  final String effort;
  final String permissionMode;

  bool get isDefault =>
      model.isEmpty && effort.isEmpty && permissionMode.isEmpty;

  BotWorkerProviderSettings copyWith({
    String? model,
    String? effort,
    String? permissionMode,
  }) => BotWorkerProviderSettings(
    model: model ?? this.model,
    effort: effort ?? this.effort,
    permissionMode: permissionMode ?? this.permissionMode,
  );

  BotJson toJson() => {
    'model': model,
    'effort': effort,
    'permissionMode': permissionMode,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is BotWorkerProviderSettings &&
          other.model == model &&
          other.effort == effort &&
          other.permissionMode == permissionMode;

  @override
  int get hashCode => Object.hash(model, effort, permissionMode);
}

/// A snapshot belongs to one Bridge. Its revision is independent of the
/// versions of individual bots.
typedef BotWorkerDefaults = ({int version, BotWorkerSettings settings});

BotWorkerDefaults? botWorkerDefaults(Object? value) {
  if (value is! BotJson || value['version'] is! int) return null;
  for (final name in ['codex', 'antigravity']) {
    final provider = value[name];
    if (provider is! BotJson ||
        provider['model'] is! String ||
        provider['effort'] is! String ||
        provider['permissionMode'] is! String) {
      return null;
    }
  }
  return (
    version: value['version'] as int,
    settings: BotWorkerSettings.fromJson(value),
  );
}

class BotWorkerSettings {
  const BotWorkerSettings({
    this.codex = BotWorkerProviderSettings.empty,
    this.antigravity = BotWorkerProviderSettings.empty,
  });

  factory BotWorkerSettings.fromJson(Object? value) {
    if (value is! Map) return empty;
    return BotWorkerSettings(
      codex: BotWorkerProviderSettings.fromJson(value['codex']),
      antigravity: BotWorkerProviderSettings.fromJson(value['antigravity']),
    );
  }

  static const empty = BotWorkerSettings();

  final BotWorkerProviderSettings codex;
  final BotWorkerProviderSettings antigravity;

  bool get isDefault => codex.isDefault && antigravity.isDefault;

  BotWorkerSettings copyWith({
    BotWorkerProviderSettings? codex,
    BotWorkerProviderSettings? antigravity,
  }) => BotWorkerSettings(
    codex: codex ?? this.codex,
    antigravity: antigravity ?? this.antigravity,
  );

  BotJson toJson() => {
    'codex': codex.toJson(),
    'antigravity': antigravity.toJson(),
  };

  BotJson toDefaultsJson(int version) => {'version': version, ...toJson()};

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is BotWorkerSettings &&
          other.codex == codex &&
          other.antigravity == antigravity;

  @override
  int get hashCode => Object.hash(codex, antigravity);
}

class BotTtsConfig {
  const BotTtsConfig({
    this.enabled = true,
    this.voice = '',
    this.model = '',
    this.instructions = '',
    this.speed = 1.0,
    this.extraParams = '',
  });

  factory BotTtsConfig.fromJson(Object? value) {
    if (value is! Map) return empty;
    final rawSpeed = value['speed'];
    final speed = rawSpeed is num && rawSpeed.isFinite
        ? rawSpeed.toDouble().clamp(0.25, 4.0)
        : 1.0;
    return BotTtsConfig(
      enabled: value['enabled'] != false,
      voice: value['voice'] as String? ?? '',
      model: value['model'] as String? ?? '',
      instructions: value['instructions'] as String? ?? '',
      speed: speed,
      extraParams: value['extraParams'] as String? ?? '',
    );
  }

  static const empty = BotTtsConfig();

  final bool enabled;
  final String voice;
  final String model;
  final String instructions;
  final double speed;
  final String extraParams;

  bool get isDefault =>
      enabled &&
      voice.isEmpty &&
      model.isEmpty &&
      instructions.isEmpty &&
      speed == 1.0 &&
      extraParams.isEmpty;

  BotTtsConfig copyWith({
    bool? enabled,
    String? voice,
    String? model,
    String? instructions,
    double? speed,
    String? extraParams,
  }) => BotTtsConfig(
    enabled: enabled ?? this.enabled,
    voice: voice ?? this.voice,
    model: model ?? this.model,
    instructions: instructions ?? this.instructions,
    speed: speed ?? this.speed,
    extraParams: extraParams ?? this.extraParams,
  );

  BotJson toJson() => {
    'enabled': enabled,
    'voice': voice.trim(),
    'model': model.trim(),
    'instructions': instructions.trim(),
    'speed': speed,
    'extraParams': extraParams.trim(),
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is BotTtsConfig &&
          other.enabled == enabled &&
          other.voice == voice &&
          other.model == model &&
          other.instructions == instructions &&
          other.speed == speed &&
          other.extraParams == extraParams;

  @override
  int get hashCode =>
      Object.hash(enabled, voice, model, instructions, speed, extraParams);
}

class BotTtsVoices {
  const BotTtsVoices({
    this.models = const [],
    this.voices = const [],
    this.defaultModel = '',
    this.defaultVoice = '',
    this.reachable = false,
  });

  factory BotTtsVoices.fromJson(BotJson json) => BotTtsVoices(
    models: botIds(json['models']),
    voices: botIds(json['voices']),
    defaultModel: json['defaultModel'] as String? ?? '',
    defaultVoice: json['defaultVoice'] as String? ?? '',
    reachable: json['reachable'] == true,
  );

  final List<String> models;
  final List<String> voices;
  final String defaultModel;
  final String defaultVoice;
  final bool reachable;
}

class BotTtsSpeech {
  const BotTtsSpeech({
    required this.url,
    required this.mimeType,
    required this.sizeBytes,
    required this.cached,
    required this.truncated,
  });

  factory BotTtsSpeech.fromJson(BotJson json) => BotTtsSpeech(
    url: json['url'] as String? ?? '',
    mimeType: json['mimeType'] as String? ?? 'audio/mpeg',
    sizeBytes: (json['sizeBytes'] as num?)?.toInt() ?? 0,
    cached: json['cached'] == true,
    truncated: json['truncated'] == true,
  );

  final String url;
  final String mimeType;
  final int sizeBytes;
  final bool cached;
  final bool truncated;
}

class BotProfile {
  BotProfile(BotJson json)
    : id = json['id'] as String,
      name = json['name'] as String,
      version = json['version'] as int,
      provider = json['provider'] as String,
      model = json['model'] as String? ?? '',
      effort = json['effort'] as String? ?? '',
      permissionMode = json['permissionMode'] as String? ?? '',
      workerSettings = BotWorkerSettings.fromJson(json['workerSettings']),
      projectIds = botIds(json['projectIds']),
      role = json['role'] as String? ?? '',
      persona = json['persona'] as String? ?? '',
      memory = json['memory'] as String? ?? '',
      tts = BotTtsConfig.fromJson(json['tts']),
      autoCloseWorkers = json['autoCloseWorkers'] != false,
      sozoroAssistant = json['sozoroAssistant'] == true,
      autoMemory = json.containsKey('notes'),
      notes = [
        if ((json['role'] as String? ?? '').isNotEmpty)
          BotNote('role', json['role'] as String),
        if ((json['memory'] as String? ?? '').isNotEmpty)
          BotNote('memory', json['memory'] as String),
        for (final note in botRows(json['notes']))
          BotNote(
            note['id'] as String,
            note['text'] as String,
            projectId: note['projectId'] as String?,
          ),
      ],
      iconKind = json['icon']?['kind'] as String?,
      icon = json['icon']?['revision'] as String?,
      lastMessage = json['lastMessage'] as String?,
      unread = json['unread'] as String?,
      issueToken = json['issueToken'] as String?,
      errorId = json['errorId'] as String?,
      workerIssueToken = json['workerIssueToken'] as String?,
      workerIssueId = json['workerIssueId'] as String?,
      workerIssueStatus = json['workerIssueStatus'] as String?,
      reportSessionId = json['reportSessionId'] as String?,
      interruptedReason = json['interruptedReason'] as String?,
      error = json['error'] as String?,
      busy = json['busy'] == true,
      waiting = json['waiting'] == true,
      calling = json['calling'] == true,
      workers = json['workers'] as int? ?? 0,
      pending = json['pending'] as int? ?? 0,
      watchCount =
          (json['watchCount'] as int?) ?? (json['scheduleCount'] as int? ?? 0),
      scheduleCount =
          (json['scheduleCount'] as int?) ?? (json['watchCount'] as int? ?? 0),
      sessionIds = botIds(json['sessionIds']);

  final String id,
      name,
      provider,
      model,
      effort,
      permissionMode,
      role,
      persona,
      memory;
  final BotWorkerSettings workerSettings;
  final BotTtsConfig tts;
  final String? lastMessage, icon, iconKind, unread, reportSessionId, error;
  final String? issueToken, errorId, workerIssueToken;
  final String? workerIssueId, workerIssueStatus, interruptedReason;
  final int version, workers, pending, watchCount, scheduleCount;
  final bool autoCloseWorkers;
  final bool busy, waiting, calling, autoMemory, sozoroAssistant;
  final List<BotNote> notes;
  final List<String> projectIds, sessionIds;

  bool get isCodex => provider == 'codex';
  bool get hasIssue => workerIssueId != null || (error?.isNotEmpty ?? false);
  bool get needsAttention => hasIssue || waiting || unread != null;
  String get providerName => botProviderName(provider);

  /// Use plain text for the short card preview. The full report uses Markdown.
  String? get preview => lastMessage
      ?.replaceAllMapped(RegExp(r'\[([^\]]+)\]\([^)]+\)'), (match) => match[1]!)
      .replaceAll(RegExp(r'\*\*|`+|^#{1,6}\s+', multiLine: true), '')
      .trim();
}

String botProviderName(String provider) => switch (provider) {
  'antigravity' => 'Antigravity',
  'codex' => 'Codex',
  'claude' => 'Claude',
  _ => provider,
};

class BotSource {
  BotSource(BotJson json)
    : id = json['sessionId'] as String,
      name = json['name'] as String,
      conversationId = json['conversationId'] as String?,
      provider = json['provider'] as String,
      projectId = json['projectId'] as String?,
      project = json['projectName'] as String,
      checkedAt = json['checkedAt'] as int,
      status = json['status'] as String?,
      lastMessage = json['lastMessage'] as String?,
      owned = json['owned'] == true,
      canSend = json['canSend'] == true;
  final String id, name, provider, project;
  final String? projectId, conversationId, status, lastMessage;
  final int checkedAt;
  final bool owned, canSend;
  bool get isClaude => provider == 'claude';
  String get label => '$project · $name';
  String get uniqueLabel =>
      name == id || name.endsWith('-$id') ? label : '$label · $id';
}

class BotPost {
  BotPost(BotJson json)
    : id = json['id'] as String,
      role = json['role'] as String,
      text = json['text'] as String,
      at = json['at'] as int,
      interruptedReason = json['interruptedReason'] as String?,
      operationId = json['operationId'] as String?,
      watchId = json['watchId'] as String?,
      scheduleId = json['scheduleId'] as String? ?? json['watchId'] as String?,
      speaker = json['speaker'] as String?,
      imageCount = json['imageCount'] as int? ?? 0,
      fileNames = botIds(json['fileNames']),
      remembered = botIds(json['remembered']),
      sources = botRows(json['sources']).map(BotSource.new).toList();
  final String id, text, role;
  final String? interruptedReason, operationId, watchId, scheduleId, speaker;
  final int imageCount;
  final List<String> fileNames;
  final List<String> remembered;
  final int at;
  final List<BotSource> sources;
  bool get rememberedPersona => remembered.contains('persona');
  bool get rememberedMemory => remembered.any((id) => id != 'persona');
}

class BotOperation {
  BotOperation(BotJson json)
    : id = json['id'] as String,
      action = json['action'] as BotJson,
      status = json['status'] as String,
      createdAt = json['createdAt'] as int,
      updatedAt = json['updatedAt'] as int,
      expiresAt = json['expiresAt'] as int?,
      imageCount = json['imageCount'] as int? ?? 0,
      imagePreviews = botIds(json['imagePreviews']),
      roots = botIds(json['roots']),
      project = json['projectName'] as String?,
      worktree = json['worktreePath'] as String?,
      target = json['target'] is BotJson
          ? BotSource(json['target'] as BotJson)
          : null,
      reportId = json['reportId'] as String?,
      reply = json['reply'] as String?,
      error = json['error'] as String?,
      live = json['live'] == true,
      voice = json['voice'] == true,
      issueDismissed = json['issueDismissed'] == true,
      workerIssueToken = json['workerIssueToken'] as String?,
      approval = json['approval'] == true,
      providerReview = json['providerReview'] == true,
      executionMode = json['executionMode'] as String?,
      interruptedReason = json['interruptedReason'] as String?,
      reconnected = json['reconnected'] == true,
      check = json['check'] as BotJson?;

  final String id, status;
  final BotJson action;
  final String? project,
      worktree,
      reportId,
      reply,
      error,
      executionMode,
      interruptedReason;
  final int createdAt, updatedAt;
  final int imageCount;
  final List<String> imagePreviews;
  final int? expiresAt;
  final List<String> roots;
  final BotSource? target;
  final bool live, approval, voice, reconnected, issueDismissed;
  final String? workerIssueToken;
  final BotJson? check;
  String get kind => action['kind'] as String;
  final bool providerReview;
  bool get isAuto => executionMode == 'auto';
  bool get isInterruptedByRestart => interruptedReason == 'bridge_restart';
  bool get proposed => status == 'proposed';
  bool get waiting =>
      const {'starting', 'queued', 'sent', 'deferred'}.contains(status);
  bool get pending => waiting || proposed;
}

class BotWatch {
  BotWatch(BotJson json)
    : id = json['id'] as String,
      version = json['version'] as int,
      state = json['state'] as String,
      spec = json['spec'] as BotJson,
      check = json['check'] as BotJson,
      roots = botIds(json['roots']),
      nextAt = json['nextAt'] as int,
      lastRun = json['lastRun'] as int?,
      error = json['error'] as String?,
      pending = json['pending'] != null;
  final String id, state;
  final int version, nextAt;
  final int? lastRun;
  final String? error;
  final bool pending;
  final BotJson spec, check;
  final List<String> roots;
}

int? _parseEpochMs(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) {
    final parsed = DateTime.tryParse(value);
    if (parsed != null) return parsed.millisecondsSinceEpoch;
  }
  return null;
}

List<int> _parseIntList(Object? value) => (value as List? ?? const [])
    .whereType<num>()
    .map((n) => n.toInt())
    .toList();

sealed class ScheduleTiming {
  const ScheduleTiming();

  String get kind;
  BotJson toJson();

  factory ScheduleTiming.fromJson(BotJson json) {
    final kind = json['kind'] as String? ?? 'once';
    return switch (kind) {
      'interval' => IntervalScheduleTiming(
        everyMinutes: (json['everyMinutes'] as num?)?.toInt() ?? 60,
        startAt: _parseEpochMs(json['startAt']),
      ),
      'weekly' => WeeklyScheduleTiming(
        days: _parseIntList(json['days']),
        times: botIds(json['times']),
      ),
      'monthly' => MonthlyScheduleTiming(
        dayOfMonth: (json['dayOfMonth'] as num?)?.toInt() ?? 1,
        times: botIds(json['times']),
      ),
      _ => OnceScheduleTiming(
        at:
            _parseEpochMs(json['at']) ??
            DateTime.now().add(const Duration(hours: 1)).millisecondsSinceEpoch,
      ),
    };
  }
}

final class OnceScheduleTiming extends ScheduleTiming {
  const OnceScheduleTiming({required this.at});
  final int at;

  @override
  String get kind => 'once';

  @override
  BotJson toJson() => {'kind': 'once', 'at': at};
}

final class IntervalScheduleTiming extends ScheduleTiming {
  const IntervalScheduleTiming({required this.everyMinutes, this.startAt});
  final int everyMinutes;
  final int? startAt;

  @override
  String get kind => 'interval';

  @override
  BotJson toJson() => {
    'kind': 'interval',
    'everyMinutes': everyMinutes,
    'startAt': ?startAt,
  };
}

final class WeeklyScheduleTiming extends ScheduleTiming {
  const WeeklyScheduleTiming({required this.days, required this.times});

  /// 0 = Sunday .. 6 = Saturday.
  final List<int> days;

  /// List of "HH:MM" strings.
  final List<String> times;

  @override
  String get kind => 'weekly';

  @override
  BotJson toJson() => {'kind': 'weekly', 'days': days, 'times': times};
}

final class MonthlyScheduleTiming extends ScheduleTiming {
  const MonthlyScheduleTiming({required this.dayOfMonth, required this.times});

  /// 1..31 or -1 for last day of month.
  final int dayOfMonth;

  /// List of "HH:MM" strings.
  final List<String> times;

  @override
  String get kind => 'monthly';

  @override
  BotJson toJson() => {
    'kind': 'monthly',
    'dayOfMonth': dayOfMonth,
    'times': times,
  };
}

sealed class ScheduleRun {
  const ScheduleRun();

  String get kind;
  BotJson toJson();

  factory ScheduleRun.fromJson(BotJson json) {
    final kind = json['kind'] as String? ?? 'prompt';
    if (kind == 'script') {
      return ScriptScheduleRun(
        runtime: json['runtime'] as String? ?? 'bash',
        script: json['script'] as String? ?? '',
        prompt: json['prompt'] as String?,
        trigger: json['trigger'] as String? ?? 'on_output',
        timeoutSec: (json['timeoutSec'] as num?)?.toInt(),
      );
    }
    return PromptScheduleRun(prompt: json['prompt'] as String? ?? '');
  }
}

final class ScriptScheduleRun extends ScheduleRun {
  const ScriptScheduleRun({
    required this.runtime,
    required this.script,
    this.prompt,
    required this.trigger,
    this.timeoutSec,
  });

  /// "bash" | "node" | "python3"
  final String runtime;
  final String script;
  final String? prompt;

  /// "always" | "on_change" | "on_output" | "on_alert"
  final String trigger;
  final int? timeoutSec;

  @override
  String get kind => 'script';

  @override
  BotJson toJson() => {
    'kind': 'script',
    'runtime': runtime,
    'script': script,
    if (prompt != null && prompt!.trim().isNotEmpty) 'prompt': prompt,
    'trigger': trigger,
    'timeoutSec': ?timeoutSec,
  };
}

final class PromptScheduleRun extends ScheduleRun {
  const PromptScheduleRun({required this.prompt});
  final String prompt;

  @override
  String get kind => 'prompt';

  @override
  BotJson toJson() => {'kind': 'prompt', 'prompt': prompt};
}

class ScheduleSpec {
  const ScheduleSpec({
    required this.name,
    this.projectId,
    required this.timeZone,
    required this.timing,
    required this.run,
  });

  factory ScheduleSpec.fromJson(BotJson json) => ScheduleSpec(
    name: json['name'] as String? ?? '',
    projectId: json['projectId'] as String?,
    timeZone: json['timeZone'] as String? ?? 'UTC',
    timing: ScheduleTiming.fromJson(
      (json['timing'] as BotJson?) ?? const <String, dynamic>{},
    ),
    run: ScheduleRun.fromJson(
      (json['run'] as BotJson?) ?? const <String, dynamic>{},
    ),
  );

  final String name;
  final String? projectId;
  final String timeZone;
  final ScheduleTiming timing;
  final ScheduleRun run;

  BotJson toJson() => {
    'name': name,
    if (projectId != null && projectId!.isNotEmpty) 'projectId': projectId,
    'timeZone': timeZone,
    'timing': timing.toJson(),
    'run': run.toJson(),
  };
}

class BotSchedule {
  BotSchedule(BotJson json)
    : id = json['id'] as String,
      version = (json['version'] as num?)?.toInt() ?? 1,
      spec = ScheduleSpec.fromJson(
        (json['spec'] as BotJson?) ?? const <String, dynamic>{},
      ),
      roots = botIds(json['roots']),
      nextAt = _parseEpochMs(json['nextAt']),
      state = json['state'] as String? ?? 'active',
      lastRun = _parseEpochMs(json['lastRun']),
      lastSuccess = _parseEpochMs(json['lastSuccess']),
      consecutiveFailures = (json['consecutiveFailures'] as num?)?.toInt() ?? 0,
      pending =
          json['pending'] == true ||
          (json['pending'] != null && json['pending'] != false),
      error = json['error'] as String?,
      lastOutputPreview = json['lastOutputPreview'] as String?;

  final String id, state;
  final int version, consecutiveFailures;
  final int? nextAt, lastRun, lastSuccess;
  final String? error, lastOutputPreview;
  final bool pending;
  final ScheduleSpec spec;
  final List<String> roots;
}

class ScheduleDryRunResult {
  ScheduleDryRunResult(BotJson json)
    : ok = json['ok'] == true,
      exitCode = (json['exitCode'] as num?)?.toInt(),
      stdout = json['stdout'] as String? ?? '',
      stderr = json['stderr'] as String? ?? '',
      durationMs = (json['durationMs'] as num?)?.toInt() ?? 0,
      error = json['error'] as String?,
      truncated = json['truncated'] == true;

  final bool ok, truncated;
  final int? exitCode;
  final int durationMs;
  final String stdout, stderr;
  final String? error;
}

class BotThread {
  BotThread(BotJson json)
    : supportsChatFiles = json['supportsChatFiles'] == true,
      supportsChatMedia = json['supportsChatMedia'] == true,
      bot = BotProfile(json['bot'] as BotJson),
      posts = botRows(json['messages']).map(BotPost.new).toList(),
      targets = botRows(json['targets']).map(BotSource.new).toList(),
      operations = botRows(json['operations']).map(BotOperation.new).toList(),
      schedules = botRows(json['schedules']).map(BotSchedule.new).toList(),
      watches = botRows(json['watches']).map(BotWatch.new).toList();
  final bool supportsChatFiles, supportsChatMedia;
  final BotProfile bot;
  final List<BotPost> posts;
  final List<BotSource> targets;
  final List<BotOperation> operations;
  final List<BotSchedule> schedules;
  final List<BotWatch> watches;
  BotSource? target(String id) => targets.where((t) => t.id == id).firstOrNull;

  /// A report can outlive its worker. A reused session ID alone is not
  /// enough to send another message or stop a session from an older card.
  BotSource? liveTarget(BotOperation op) {
    final source = op.target;
    if (!op.live || source == null) return null;
    final live = target(source.id);
    if (live == null ||
        live.provider != source.provider ||
        live.conversationId != source.conversationId ||
        live.projectId != source.projectId) {
      return null;
    }
    return live;
  }

  bool canInstruct(BotSource worker) =>
      worker.canSend &&
      worker.status != 'waiting_approval' &&
      (worker.status == 'running' || !waitingFor(worker.id));

  BotOperation? operation(String? id) =>
      operations.where((op) => op.id == id).firstOrNull;
  BotSchedule? schedule(String? id) =>
      id == null ? null : schedules.where((s) => s.id == id).firstOrNull;
  bool waitingFor(String id) =>
      operations.any((op) => op.waiting && op.target?.id == id);
}
