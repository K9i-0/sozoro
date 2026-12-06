// ignore_for_file: altive_lints_plugin/avoid_hardcoded_japanese

import '../models/messages.dart';

/// Project paths understood by the mock Bridge for the Issues / PRs screen.
///
/// The path selects the answer, so each state of the screen can be opened
/// without a real Bridge.
abstract final class MockGitHubProjects {
  static const repository = '/mock/ccpocket';
  static const ghMissing = '/mock/github-gh-missing';
  static const ghUnauthenticated = '/mock/github-gh-unauthenticated';
  static const notGithub = '/mock/github-not-github';
  static const failed = '/mock/github-failed';

  /// Answers like a Bridge that predates `github_list`.
  static const oldBridge = '/mock/github-old-bridge';
}

GitHubError? _mockGitHubError(String projectPath) => switch (projectPath) {
  MockGitHubProjects.ghMissing => const GitHubError(
    code: GitHubError.ghMissing,
    message: 'gh: command not found',
  ),
  MockGitHubProjects.ghUnauthenticated => const GitHubError(
    code: GitHubError.ghUnauthenticated,
    message: 'You are not logged into any GitHub hosts.',
  ),
  MockGitHubProjects.notGithub => const GitHubError(
    code: GitHubError.notGithub,
    message: 'origin is git@gitlab.com:example/app.git',
  ),
  MockGitHubProjects.failed => const GitHubError(
    code: GitHubError.failed,
    message: 'HTTP 502: Bad Gateway (https://api.github.com/graphql)',
  ),
  _ => null,
};

DateTime _ago(Duration duration) => DateTime.now().toUtc().subtract(duration);

List<GitHubItemSummary> mockGitHubPullRequests() => [
  GitHubItemSummary(
    number: 342,
    title: 'feat(mobile): add Issues / PRs screen',
    url: 'https://github.com/K9i-0/ccpocket/pull/342',
    author: const GitHubAuthor(login: 'K9i-0'),
    labels: const ['enhancement'],
    labelColors: const {'enhancement': 'a2eeef'},
    commentCount: 4,
    createdAt: _ago(const Duration(hours: 2)),
    updatedAt: _ago(const Duration(minutes: 20)),
    checks: GitHubChecksState.success,
  ),
  GitHubItemSummary(
    number: 340,
    title: 'WIP: rework session list grouping',
    url: 'https://github.com/K9i-0/ccpocket/pull/340',
    author: const GitHubAuthor(login: 'octocat'),
    commentCount: 1,
    createdAt: _ago(const Duration(hours: 9)),
    updatedAt: _ago(const Duration(hours: 3)),
    isDraft: true,
    checks: GitHubChecksState.pending,
  ),
  GitHubItemSummary(
    number: 338,
    title: 'chore(deps): bump vitest from 3.2.3 to 3.2.4',
    url: 'https://github.com/K9i-0/ccpocket/pull/338',
    author: const GitHubAuthor(login: 'dependabot', isBot: true),
    labels: const ['dependencies', 'javascript'],
    labelColors: const {'dependencies': '0366d6', 'javascript': 'f1e05a'},
    commentCount: 0,
    createdAt: _ago(const Duration(days: 1)),
    updatedAt: _ago(const Duration(days: 1)),
    checks: GitHubChecksState.success,
  ),
  GitHubItemSummary(
    number: 335,
    title: 'chore(deps): bump flutter_bloc from 9.1.0 to 9.1.1',
    url: 'https://github.com/K9i-0/ccpocket/pull/335',
    author: const GitHubAuthor(login: 'dependabot', isBot: true),
    labels: const ['dependencies', 'dart'],
    labelColors: const {'dependencies': '0366d6', 'dart': '00b4ab'},
    commentCount: 2,
    createdAt: _ago(const Duration(days: 2)),
    updatedAt: _ago(const Duration(days: 2)),
    checks: GitHubChecksState.failure,
  ),
  GitHubItemSummary(
    number: 331,
    title: 'fix(bridge): keep the WebSocket alive behind nginx',
    url: 'https://github.com/K9i-0/ccpocket/pull/331',
    author: const GitHubAuthor(login: 'hubot-contributor'),
    labels: const ['bug'],
    labelColors: const {'bug': 'd73a4a'},
    commentCount: 7,
    createdAt: _ago(const Duration(days: 4)),
    updatedAt: _ago(const Duration(days: 3)),
    checks: GitHubChecksState.none,
  ),
];

List<GitHubItemSummary> mockGitHubIssues() => [
  GitHubItemSummary(
    number: 341,
    title: 'Approval sheet is cut off on small phones',
    url: 'https://github.com/K9i-0/ccpocket/issues/341',
    author: const GitHubAuthor(login: 'octocat'),
    labels: const ['bug', 'mobile'],
    labelColors: const {'bug': 'd73a4a', 'mobile': '5319e7'},
    commentCount: 5,
    createdAt: _ago(const Duration(minutes: 40)),
    updatedAt: _ago(const Duration(minutes: 40)),
  ),
  GitHubItemSummary(
    number: 339,
    title: 'Support opening a session from a notification on macOS',
    url: 'https://github.com/K9i-0/ccpocket/issues/339',
    author: const GitHubAuthor(login: 'mona'),
    labels: const ['enhancement'],
    labelColors: const {'enhancement': 'a2eeef'},
    commentCount: 2,
    createdAt: _ago(const Duration(hours: 20)),
    updatedAt: _ago(const Duration(hours: 5)),
  ),
  GitHubItemSummary(
    number: 327,
    title: 'Bridgeの自動起動がmacOS 27で失敗する',
    url: 'https://github.com/K9i-0/ccpocket/issues/327',
    author: const GitHubAuthor(login: 'hubot-contributor'),
    commentCount: 0,
    createdAt: _ago(const Duration(days: 6)),
    updatedAt: _ago(const Duration(days: 1)),
  ),
];

/// Answer of the mock Bridge to `github_list`.
ServerMessage mockGitHubListResult({
  required String? requestId,
  required String projectPath,
  required GitHubItemKind kind,
}) {
  if (projectPath == MockGitHubProjects.oldBridge) {
    return const ErrorMessage(
      message: 'github_list',
      errorCode: 'unsupported_message',
    );
  }
  final error = _mockGitHubError(projectPath);
  if (error != null) {
    return GitHubListResultMessage(
      requestId: requestId,
      projectPath: projectPath,
      kind: kind,
      error: error,
    );
  }
  return GitHubListResultMessage(
    requestId: requestId,
    projectPath: projectPath,
    kind: kind,
    repository: 'K9i-0/ccpocket',
    items: switch (kind) {
      GitHubItemKind.pr => mockGitHubPullRequests(),
      GitHubItemKind.issue => mockGitHubIssues(),
    },
  );
}

/// Answer of the mock Bridge to `github_item`.
ServerMessage mockGitHubItemResult({
  required String? requestId,
  required String projectPath,
  required GitHubItemKind kind,
  required int number,
}) {
  if (projectPath == MockGitHubProjects.oldBridge) {
    return const ErrorMessage(
      message: 'github_item',
      errorCode: 'unsupported_message',
    );
  }
  final items = switch (kind) {
    GitHubItemKind.pr => mockGitHubPullRequests(),
    GitHubItemKind.issue => mockGitHubIssues(),
  };
  final summary = items.where((item) => item.number == number).firstOrNull;
  final error = _mockGitHubError(projectPath);
  if (error != null || summary == null) {
    return GitHubItemResultMessage(
      requestId: requestId,
      projectPath: projectPath,
      kind: kind,
      number: number,
      error:
          error ??
          GitHubError(
            code: GitHubError.failed,
            message: 'Could not resolve #$number',
          ),
    );
  }
  return GitHubItemResultMessage(
    requestId: requestId,
    projectPath: projectPath,
    kind: kind,
    number: number,
    item: GitHubItemDetail(
      summary: summary,
      body:
          '## Summary\n\n'
          '${summary.title}\n\n'
          '- Reproduced on the latest release\n'
          '- See `packages/bridge/src/websocket.ts`\n\n'
          '```sh\nnpx sozoro-bridge@latest\n```\n\n'
          'Related: [docs](https://github.com/K9i-0/ccpocket#readme)',
      baseRefName: kind == GitHubItemKind.pr ? 'main' : null,
      headRefName: kind == GitHubItemKind.pr ? 'feat/pr-$number' : null,
      additions: kind == GitHubItemKind.pr ? 184 : null,
      deletions: kind == GitHubItemKind.pr ? 42 : null,
      changedFiles: kind == GitHubItemKind.pr ? 7 : null,
      comments: [
        GitHubComment(
          author: const GitHubAuthor(login: 'K9i-0'),
          body:
              'Thanks for the report. Could you share the **Bridge version**?',
          createdAt: _ago(const Duration(hours: 5)),
        ),
        GitHubComment(
          author: const GitHubAuthor(login: 'github-actions', isBot: true),
          body: 'CI finished: `flutter test` passed.',
          createdAt: _ago(const Duration(hours: 1)),
        ),
      ],
    ),
  );
}

List<GitHubWorkflowRunSummary> mockGitHubWorkflowRuns() => [
  GitHubWorkflowRunSummary(
    id: 47592000001,
    number: 380,
    workflowName: 'Release App',
    displayTitle: 'chore: bump version to 1.210.0+380',
    status: 'in_progress',
    event: 'push',
    headBranch: 'ios/v1.210.0+380',
    headSha: 'a7303dc3f1e2b3c4d5e6f7a8b9c0d1e2f3a4b5c6',
    url: 'https://github.com/K9i-0/ccpocket/actions/runs/47592000001',
    createdAt: _ago(const Duration(minutes: 4, seconds: 12)),
    startedAt: _ago(const Duration(minutes: 4, seconds: 5)),
    updatedAt: _ago(const Duration(seconds: 10)),
    attempt: 1,
  ),
  GitHubWorkflowRunSummary(
    id: 47591291554,
    number: 2029,
    workflowName: 'Test',
    displayTitle: 'fix(mobile): prevent transient empty history states during recent sessions',
    status: 'completed',
    conclusion: 'success',
    event: 'push',
    headBranch: 'main',
    headSha: 'c176fdb32d4d909df19a65a7912efe33ce6ca02e',
    url: 'https://github.com/K9i-0/ccpocket/actions/runs/47591291554',
    createdAt: _ago(const Duration(minutes: 28)),
    startedAt: _ago(const Duration(minutes: 28)),
    updatedAt: _ago(const Duration(minutes: 22, seconds: 26)),
    attempt: 1,
  ),
  GitHubWorkflowRunSummary(
    id: 47588448475,
    number: 35,
    workflowName: 'Flutter Stable Check',
    displayTitle: 'Flutter Stable Check',
    status: 'completed',
    conclusion: 'success',
    event: 'schedule',
    headBranch: 'main',
    headSha: 'a4c758fea47ec94bb742733976dcfbeb458591c2',
    url: 'https://github.com/K9i-0/ccpocket/actions/runs/47588448475',
    createdAt: _ago(const Duration(hours: 1)),
    startedAt: _ago(const Duration(hours: 1)),
    updatedAt: _ago(const Duration(minutes: 59, seconds: 45)),
    attempt: 1,
  ),
  GitHubWorkflowRunSummary(
    id: 47585000002,
    number: 2028,
    workflowName: 'Test',
    displayTitle: 'chore(deps): bump flutter_bloc from 9.1.0 to 9.1.1',
    status: 'completed',
    conclusion: 'failure',
    event: 'pull_request',
    headBranch: 'dependabot/pub/flutter_bloc-9.1.1',
    headSha: '9f8e7d6c5b4a3210fedcba9876543210abcdef12',
    url: 'https://github.com/K9i-0/ccpocket/actions/runs/47585000002',
    createdAt: _ago(const Duration(hours: 5)),
    startedAt: _ago(const Duration(hours: 5)),
    updatedAt: _ago(const Duration(hours: 4, minutes: 56, seconds: 10)),
    attempt: 1,
  ),
];

/// Answer of the mock Bridge to `github_runs`.
ServerMessage mockGitHubRunsResult({
  required String? requestId,
  required String projectPath,
}) {
  if (projectPath == MockGitHubProjects.oldBridge) {
    return const ErrorMessage(
      message: 'github_runs',
      errorCode: 'unsupported_message',
    );
  }
  final error = _mockGitHubError(projectPath);
  if (error != null) {
    return GitHubRunsResultMessage(
      requestId: requestId,
      projectPath: projectPath,
      error: error,
    );
  }
  return GitHubRunsResultMessage(
    requestId: requestId,
    projectPath: projectPath,
    repository: 'K9i-0/ccpocket',
    runs: mockGitHubWorkflowRuns(),
  );
}

/// Answer of the mock Bridge to `github_run`.
ServerMessage mockGitHubRunResult({
  required String? requestId,
  required String projectPath,
  required int runId,
}) {
  if (projectPath == MockGitHubProjects.oldBridge) {
    return const ErrorMessage(
      message: 'github_run',
      errorCode: 'unsupported_message',
    );
  }
  final runs = mockGitHubWorkflowRuns();
  final summary = runs.where((run) => run.id == runId).firstOrNull;
  final error = _mockGitHubError(projectPath);
  if (error != null || summary == null) {
    return GitHubRunResultMessage(
      requestId: requestId,
      projectPath: projectPath,
      runId: runId,
      error:
          error ??
          GitHubError(
            code: GitHubError.failed,
            message: 'Could not resolve run #$runId',
          ),
    );
  }
  return GitHubRunResultMessage(
    requestId: requestId,
    projectPath: projectPath,
    runId: runId,
    run: GitHubWorkflowRunDetail(
      summary: summary,
      jobs: [
        GitHubWorkflowJob(
          id: 9001,
          name: 'Build & Sign iOS',
          status: summary.isActive ? 'in_progress' : 'completed',
          conclusion: summary.isActive ? null : summary.conclusion,
          startedAt: _ago(const Duration(minutes: 4)),
          completedAt: summary.isActive
              ? null
              : _ago(const Duration(minutes: 1)),
          url: '${summary.url}/job/9001',
          steps: [
            GitHubWorkflowStep(
              number: 1,
              name: 'Checkout',
              status: 'completed',
              conclusion: 'success',
              startedAt: _ago(const Duration(minutes: 4)),
              completedAt: _ago(const Duration(minutes: 3, seconds: 52)),
            ),
            GitHubWorkflowStep(
              number: 2,
              name: 'Setup Flutter',
              status: 'completed',
              conclusion: 'success',
              startedAt: _ago(const Duration(minutes: 3, seconds: 52)),
              completedAt: _ago(const Duration(minutes: 3, seconds: 10)),
            ),
            GitHubWorkflowStep(
              number: 3,
              name: 'Build IPA & Upload to TestFlight',
              status: summary.isActive ? 'in_progress' : 'completed',
              conclusion: summary.isActive ? null : summary.conclusion,
              startedAt: _ago(const Duration(minutes: 3, seconds: 10)),
              completedAt: summary.isActive
                  ? null
                  : _ago(const Duration(minutes: 1)),
            ),
          ],
        ),
        GitHubWorkflowJob(
          id: 9002,
          name: 'Upload Release Notes',
          status: summary.isActive ? 'queued' : 'completed',
          conclusion: summary.isActive ? null : 'success',
          startedAt: summary.isActive ? null : _ago(const Duration(minutes: 1)),
          completedAt: summary.isActive
              ? null
              : _ago(const Duration(seconds: 40)),
          url: '${summary.url}/job/9002',
          steps: const [],
        ),
      ],
    ),
  );
}
