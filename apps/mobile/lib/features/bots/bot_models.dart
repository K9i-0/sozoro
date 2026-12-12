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

class BotProfile {
  BotProfile(BotJson json)
    : id = json['id'] as String,
      name = json['name'] as String,
      version = json['version'] as int,
      provider = json['provider'] as String,
      model = json['model'] as String? ?? '',
      effort = json['effort'] as String? ?? '',
      projectIds = botIds(json['projectIds']),
      role = json['role'] as String? ?? '',
      memory = json['memory'] as String? ?? '',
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
      icon = json['icon']?['revision'] as String?,
      lastMessage = json['lastMessage'] as String?,
      unread = json['unread'] as String?,
      reportSessionId = json['reportSessionId'] as String?,
      error = json['error'] as String?,
      busy = json['busy'] == true,
      waiting = json['waiting'] == true,
      calling = json['calling'] == true,
      workers = json['workers'] as int? ?? 0,
      pending = json['pending'] as int? ?? 0,
      watchCount = json['watchCount'] as int? ?? 0,
      sessionIds = botIds(json['sessionIds']);

  final String id, name, provider, model, effort, role, memory;
  final String? lastMessage, icon, unread, reportSessionId, error;
  final int version, workers, pending, watchCount;
  final bool busy, waiting, calling, autoMemory;
  final List<BotNote> notes;
  final List<String> projectIds, sessionIds;

  bool get isCodex => provider == 'codex';
  bool get needsAttention => waiting || unread != null || error != null;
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
      operationId = json['operationId'] as String?,
      watchId = json['watchId'] as String?,
      speaker = json['speaker'] as String?,
      remembered = botIds(json['remembered']),
      sources = botRows(json['sources']).map(BotSource.new).toList();
  final String id, text, role;
  final String? operationId, watchId, speaker;
  final List<String> remembered;
  final int at;
  final List<BotSource> sources;
}

class BotOperation {
  BotOperation(BotJson json)
    : id = json['id'] as String,
      action = json['action'] as BotJson,
      status = json['status'] as String,
      createdAt = json['createdAt'] as int,
      updatedAt = json['updatedAt'] as int,
      expiresAt = json['expiresAt'] as int?,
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
      approval = json['approval'] == true,
      check = json['check'] as BotJson?;

  final String id, status;
  final BotJson action;
  final String? project, worktree, reportId, reply, error;
  final int createdAt, updatedAt;
  final int? expiresAt;
  final List<String> roots;
  final BotSource? target;
  final bool live, approval, voice;
  final BotJson? check;
  String get kind => action['kind'] as String;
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

class BotThread {
  BotThread(BotJson json)
    : bot = BotProfile(json['bot'] as BotJson),
      posts = botRows(json['messages']).map(BotPost.new).toList(),
      targets = botRows(json['targets']).map(BotSource.new).toList(),
      operations = botRows(json['operations']).map(BotOperation.new).toList(),
      watches = botRows(json['watches']).map(BotWatch.new).toList();
  final BotProfile bot;
  final List<BotPost> posts;
  final List<BotSource> targets;
  final List<BotOperation> operations;
  final List<BotWatch> watches;
  BotSource? target(String id) => targets.where((t) => t.id == id).firstOrNull;
  BotOperation? operation(String? id) =>
      operations.where((op) => op.id == id).firstOrNull;
  bool waitingFor(String id) =>
      operations.any((op) => op.waiting && op.target?.id == id);
}
