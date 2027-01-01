/// Names the session, running or about to start, whose directories the
/// Bridge judges (docs/claude-project-trust.md).
class ClaudeTrustTarget {
  const ClaudeTrustTarget({
    required this.projectPath,
    this.sessionId,
    this.claudeSessionId,
    this.projectId,
    this.worktreePath,
    this.additionalDirectories,
  });

  final String projectPath;

  /// A running session. The Bridge reads its directories itself.
  final String? sessionId;

  /// The conversation that is about to be resumed.
  final String? claudeSessionId;
  final String? projectId;
  final String? worktreePath;
  final List<String>? additionalDirectories;
}

enum ClaudeTrustState { trusted, unconfirmed, changed }

/// What the untrusted directories of a session would load into Claude Code.
class ClaudeProjectReview {
  const ClaudeProjectReview({
    required this.state,
    required this.fingerprint,
    this.empty = false,
    this.canTrust = false,
    this.directories = const [],
  });

  factory ClaudeProjectReview.fromJson(Map<String, dynamic> json) =>
      ClaudeProjectReview(
        // An unknown state is one that needs the user.
        state:
            ClaudeTrustState.values.asNameMap()[json['state']] ??
            ClaudeTrustState.unconfirmed,
        fingerprint: json['fingerprint'] as String? ?? '',
        empty: json['empty'] as bool? ?? false,
        canTrust: json['canTrust'] as bool? ?? false,
        directories: _objects(json['directories'])
            .map(ClaudeTrustDirectory.fromJson)
            .toList(),
      );

  final ClaudeTrustState state;

  /// Stands for the content shown; an approval names it.
  final String fingerprint;

  /// There is nothing to load, so nothing to ask.
  final bool empty;
  final bool canTrust;
  final List<ClaudeTrustDirectory> directories;

  bool get needsConfirmation => state != ClaudeTrustState.trusted && !empty;
  bool get runsSomething =>
      directories.any((directory) => directory.files.isNotEmpty);
}

class ClaudeTrustDirectory {
  const ClaudeTrustDirectory({
    required this.path,
    required this.project,
    this.files = const [],
    this.other = const [],
  });

  factory ClaudeTrustDirectory.fromJson(Map<String, dynamic> json) {
    final path = json['path'] as String? ?? '';
    return ClaudeTrustDirectory(
      path: path,
      project: json['project'] as String? ?? path,
      files: _objects(json['files']).map(ClaudeTrustFile.fromJson).toList(),
      other: (json['other'] as List?)?.whereType<String>().toList() ?? const [],
    );
  }

  final String path;

  /// What the approval is recorded for: for a worktree, its project.
  final String project;
  final List<ClaudeTrustFile> files;

  /// Instructions, skills and so on, which are loaded with the settings.
  final List<String> other;
}

class ClaudeTrustFile {
  const ClaudeTrustFile({
    required this.path,
    this.approved = false,
    this.entries = const [],
    this.content,
    this.withheld = false,
  });

  factory ClaudeTrustFile.fromJson(Map<String, dynamic> json) =>
      ClaudeTrustFile(
        path: json['path'] as String? ?? '',
        approved: json['approved'] as bool? ?? false,
        entries: _objects(json['entries'])
            .map(ClaudeTrustEntry.fromJson)
            .toList(),
        content: json['content'] as String?,
        withheld: json['withheld'] as bool? ?? false,
      );

  final String path;

  /// This content was approved before.
  final bool approved;
  final List<ClaudeTrustEntry> entries;

  /// Null when the Bridge cannot show the file.
  final String? content;

  /// Outside the directories the Bridge lets the app read: names only.
  final bool withheld;
}

/// A hook, an MCP server or another setting of a [ClaudeTrustFile].
class ClaudeTrustEntry {
  const ClaudeTrustEntry({
    required this.kind,
    required this.name,
    required this.detail,
  });

  factory ClaudeTrustEntry.fromJson(Map<String, dynamic> json) =>
      ClaudeTrustEntry(
        kind: json['kind'] as String? ?? '',
        name: json['name'] as String? ?? '',
        detail: json['detail'] as String? ?? '',
      );

  final String kind;
  final String name;
  final String detail;
}

Iterable<Map<String, dynamic>> _objects(Object? value) =>
    value is List ? value.whereType<Map<String, dynamic>>() : const [];
