/// Data models for the Issues / PRs screen (`github_list` / `github_item`).
///
/// The wire contract is defined in `docs/github-triage.md`.
library;

enum GitHubItemKind {
  pr('pr'),
  issue('issue');

  final String value;
  const GitHubItemKind(this.value);

  static GitHubItemKind fromWire(Object? raw) =>
      raw == 'issue' ? GitHubItemKind.issue : GitHubItemKind.pr;
}

/// Combined CI state of a pull request (`statusCheckRollup`).
enum GitHubChecksState {
  success,
  failure,
  pending,
  none;

  static GitHubChecksState fromWire(Object? raw) => switch (raw) {
    'success' => GitHubChecksState.success,
    'failure' => GitHubChecksState.failure,
    'pending' => GitHubChecksState.pending,
    _ => GitHubChecksState.none,
  };
}

class GitHubAuthor {
  final String login;
  final bool isBot;

  const GitHubAuthor({required this.login, this.isBot = false});

  factory GitHubAuthor.fromJson(Object? json) {
    if (json is! Map) return const GitHubAuthor(login: '');
    return GitHubAuthor(
      login: json['login'] as String? ?? '',
      isBot: json['isBot'] as bool? ?? false,
    );
  }

  bool get isDependabot => isBot && login.startsWith('dependabot');
}

class GitHubItemSummary {
  final int number;
  final String title;
  final String url;
  final GitHubAuthor author;
  final List<String> labels;

  /// Optional map of label name to 6-digit hex color without leading `#`.
  final Map<String, String> labelColors;

  /// Number of comments on the issue or pull request, when reported.
  final int? commentCount;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  /// Pull requests only.
  final bool isDraft;

  /// Pull requests only. `null` when the Bridge did not report a state.
  final GitHubChecksState? checks;

  const GitHubItemSummary({
    required this.number,
    required this.title,
    this.url = '',
    this.author = const GitHubAuthor(login: ''),
    this.labels = const [],
    this.labelColors = const {},
    this.commentCount,
    this.createdAt,
    this.updatedAt,
    this.isDraft = false,
    this.checks,
  });

  factory GitHubItemSummary.fromJson(Map<String, dynamic> json) {
    final commentCount = (json['commentCount'] as num?)?.toInt();
    return GitHubItemSummary(
      number: (json['number'] as num?)?.toInt() ?? 0,
      title: json['title'] as String? ?? '',
      url: json['url'] as String? ?? '',
      author: GitHubAuthor.fromJson(json['author']),
      labels: _stringList(json['labels']),
      labelColors: _stringMap(json['labelColors']),
      commentCount: commentCount != null && commentCount >= 0
          ? commentCount
          : null,
      createdAt: _parseTime(json['createdAt']),
      updatedAt: _parseTime(json['updatedAt']),
      isDraft: json['isDraft'] as bool? ?? false,
      checks: json['checks'] == null
          ? null
          : GitHubChecksState.fromWire(json['checks']),
    );
  }

  bool get isDependabot => author.isDependabot;
}

class GitHubComment {
  final GitHubAuthor author;
  final String body;
  final DateTime? createdAt;

  const GitHubComment({
    required this.author,
    required this.body,
    this.createdAt,
  });

  factory GitHubComment.fromJson(Map<String, dynamic> json) => GitHubComment(
    author: GitHubAuthor.fromJson(json['author']),
    body: json['body'] as String? ?? '',
    createdAt: _parseTime(json['createdAt']),
  );
}

class GitHubItemDetail {
  final GitHubItemSummary summary;
  final String body;

  /// Latest comments, oldest first.
  final List<GitHubComment> comments;

  /// Pull requests only.
  final String? baseRefName;
  final String? headRefName;
  final int? additions;
  final int? deletions;
  final int? changedFiles;

  const GitHubItemDetail({
    required this.summary,
    this.body = '',
    this.comments = const [],
    this.baseRefName,
    this.headRefName,
    this.additions,
    this.deletions,
    this.changedFiles,
  });

  factory GitHubItemDetail.fromJson(Map<String, dynamic> json) {
    final comments = json['comments'];
    final baseRef = json['baseRefName'] as String?;
    final headRef = json['headRefName'] as String?;
    return GitHubItemDetail(
      summary: GitHubItemSummary.fromJson(json),
      body: json['body'] as String? ?? '',
      comments: comments is List
          ? [
              for (final comment in comments)
                if (comment is Map)
                  GitHubComment.fromJson(Map<String, dynamic>.from(comment)),
            ]
          : const [],
      baseRefName: baseRef != null && baseRef.isNotEmpty ? baseRef : null,
      headRefName: headRef != null && headRef.isNotEmpty ? headRef : null,
      additions: (json['additions'] as num?)?.toInt(),
      deletions: (json['deletions'] as num?)?.toInt(),
      changedFiles: (json['changedFiles'] as num?)?.toInt(),
    );
  }

  /// Total comment count reported by the Bridge, falling back to loaded count.
  int get totalCommentCount => summary.commentCount ?? comments.length;
}

/// Visual state bucket for a GitHub Actions run, job, or step.
enum GitHubRunVisualState {
  success,
  failure,
  cancelled,
  skipped,
  inProgress,
  queued;

  static GitHubRunVisualState resolve({
    required String status,
    String? conclusion,
  }) {
    final normalizedStatus = status.toLowerCase();
    final normalizedConclusion = (conclusion ?? '').toLowerCase();
    if (normalizedStatus == 'in_progress') {
      return GitHubRunVisualState.inProgress;
    }
    if (normalizedStatus != 'completed') {
      return GitHubRunVisualState.queued;
    }
    return switch (normalizedConclusion) {
      'success' => GitHubRunVisualState.success,
      'failure' ||
      'timed_out' ||
      'startup_failure' ||
      'action_required' => GitHubRunVisualState.failure,
      'cancelled' => GitHubRunVisualState.cancelled,
      'skipped' || 'neutral' => GitHubRunVisualState.skipped,
      _ => GitHubRunVisualState.cancelled,
    };
  }
}

class GitHubWorkflowRunSummary {
  final int id;
  final int number;
  final String workflowName;
  final String displayTitle;
  final String status;
  final String? conclusion;
  final String event;
  final String headBranch;
  final String headSha;
  final String url;
  final DateTime? createdAt;
  final DateTime? startedAt;
  final DateTime? updatedAt;
  final int? attempt;

  const GitHubWorkflowRunSummary({
    required this.id,
    this.number = 0,
    required this.workflowName,
    required this.displayTitle,
    required this.status,
    this.conclusion,
    this.event = '',
    this.headBranch = '',
    this.headSha = '',
    this.url = '',
    this.createdAt,
    this.startedAt,
    this.updatedAt,
    this.attempt,
  });

  factory GitHubWorkflowRunSummary.fromJson(Map<String, dynamic> json) {
    final workflowName = json['workflowName'] as String? ?? '';
    final displayTitle = json['displayTitle'] as String? ?? '';
    final conclusion = json['conclusion'] as String?;
    return GitHubWorkflowRunSummary(
      id: (json['id'] as num?)?.toInt() ?? 0,
      number: (json['number'] as num?)?.toInt() ?? 0,
      workflowName: workflowName,
      displayTitle: displayTitle.isNotEmpty ? displayTitle : workflowName,
      status: (json['status'] as String? ?? '').toLowerCase(),
      conclusion: conclusion != null && conclusion.isNotEmpty
          ? conclusion.toLowerCase()
          : null,
      event: json['event'] as String? ?? '',
      headBranch: json['headBranch'] as String? ?? '',
      headSha: json['headSha'] as String? ?? '',
      url: json['url'] as String? ?? '',
      createdAt: _parseTime(json['createdAt']),
      startedAt: _parseTime(json['startedAt']),
      updatedAt: _parseTime(json['updatedAt']),
      attempt: (json['attempt'] as num?)?.toInt(),
    );
  }

  bool get isActive => status != 'completed';

  GitHubRunVisualState get visualState =>
      GitHubRunVisualState.resolve(status: status, conclusion: conclusion);

  String get shortSha => headSha.length > 7 ? headSha.substring(0, 7) : headSha;

  Duration? durationAt(DateTime now) {
    final start = startedAt ?? createdAt;
    if (start == null) return null;
    final end = isActive ? now : updatedAt;
    if (end == null) return null;
    final diff = end.difference(start);
    return diff.isNegative ? Duration.zero : diff;
  }
}

class GitHubWorkflowStep {
  final int number;
  final String name;
  final String status;
  final String? conclusion;
  final DateTime? startedAt;
  final DateTime? completedAt;

  const GitHubWorkflowStep({
    required this.number,
    required this.name,
    required this.status,
    this.conclusion,
    this.startedAt,
    this.completedAt,
  });

  factory GitHubWorkflowStep.fromJson(Map<String, dynamic> json) {
    final conclusion = json['conclusion'] as String?;
    return GitHubWorkflowStep(
      number: (json['number'] as num?)?.toInt() ?? 0,
      name: json['name'] as String? ?? '',
      status: (json['status'] as String? ?? '').toLowerCase(),
      conclusion: conclusion != null && conclusion.isNotEmpty
          ? conclusion.toLowerCase()
          : null,
      startedAt: _parseTime(json['startedAt']),
      completedAt: _parseTime(json['completedAt']),
    );
  }

  bool get isActive => status != 'completed';

  GitHubRunVisualState get visualState =>
      GitHubRunVisualState.resolve(status: status, conclusion: conclusion);

  Duration? durationAt(DateTime now) {
    final start = startedAt;
    if (start == null) return null;
    final end = status == 'in_progress' ? now : completedAt;
    if (end == null) return null;
    final diff = end.difference(start);
    return diff.isNegative ? Duration.zero : diff;
  }
}

class GitHubWorkflowJob {
  final int id;
  final String name;
  final String status;
  final String? conclusion;
  final DateTime? startedAt;
  final DateTime? completedAt;
  final String url;
  final List<GitHubWorkflowStep> steps;

  const GitHubWorkflowJob({
    required this.id,
    required this.name,
    required this.status,
    this.conclusion,
    this.startedAt,
    this.completedAt,
    this.url = '',
    this.steps = const [],
  });

  factory GitHubWorkflowJob.fromJson(Map<String, dynamic> json) {
    final conclusion = json['conclusion'] as String?;
    final steps = json['steps'];
    return GitHubWorkflowJob(
      id: (json['id'] as num?)?.toInt() ?? 0,
      name: json['name'] as String? ?? '',
      status: (json['status'] as String? ?? '').toLowerCase(),
      conclusion: conclusion != null && conclusion.isNotEmpty
          ? conclusion.toLowerCase()
          : null,
      startedAt: _parseTime(json['startedAt']),
      completedAt: _parseTime(json['completedAt']),
      url: json['url'] as String? ?? '',
      steps: steps is List
          ? [
              for (final step in steps)
                if (step is Map)
                  GitHubWorkflowStep.fromJson(Map<String, dynamic>.from(step)),
            ]
          : const [],
    );
  }

  bool get isActive => status != 'completed';

  GitHubRunVisualState get visualState =>
      GitHubRunVisualState.resolve(status: status, conclusion: conclusion);

  Duration? durationAt(DateTime now) {
    final start = startedAt;
    if (start == null) return null;
    final end = status == 'in_progress' ? now : completedAt;
    if (end == null) return null;
    final diff = end.difference(start);
    return diff.isNegative ? Duration.zero : diff;
  }
}

class GitHubWorkflowRunDetail {
  final GitHubWorkflowRunSummary summary;
  final List<GitHubWorkflowJob> jobs;

  const GitHubWorkflowRunDetail({required this.summary, this.jobs = const []});

  factory GitHubWorkflowRunDetail.fromJson(Map<String, dynamic> json) {
    final jobs = json['jobs'];
    return GitHubWorkflowRunDetail(
      summary: GitHubWorkflowRunSummary.fromJson(json),
      jobs: jobs is List
          ? [
              for (final job in jobs)
                if (job is Map)
                  GitHubWorkflowJob.fromJson(Map<String, dynamic>.from(job)),
            ]
          : const [],
    );
  }
}

/// Typed failure reported by the Bridge's `gh` wrapper.
class GitHubError {
  static const ghMissing = 'gh_missing';
  static const ghUnauthenticated = 'gh_unauthenticated';
  static const notGithub = 'not_github';
  static const failed = 'failed';

  final String code;
  final String message;

  const GitHubError({required this.code, this.message = ''});

  static GitHubError? fromJson(Object? json) {
    if (json == null) return null;
    // Tolerate a bare string so an unexpected shape still surfaces as an error.
    if (json is String) return GitHubError(code: failed, message: json);
    if (json is! Map) return const GitHubError(code: failed);
    return GitHubError(
      code: json['code'] as String? ?? failed,
      message: json['message'] as String? ?? '',
    );
  }
}

List<String> _stringList(Object? raw) => raw is List
    ? [
        for (final value in raw)
          if (value is String) value,
      ]
    : const [];

Map<String, String> _stringMap(Object? raw) => raw is Map
    ? {
        for (final entry in raw.entries)
          if (entry.key is String && entry.value is String)
            entry.key as String: entry.value as String,
      }
    : const {};

DateTime? _parseTime(Object? raw) =>
    raw is String ? DateTime.tryParse(raw) : null;
