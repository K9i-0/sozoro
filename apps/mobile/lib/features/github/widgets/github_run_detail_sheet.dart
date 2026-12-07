import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../../../models/messages.dart';
import '../../../services/bridge_service.dart';
import '../../../theme/app_theme.dart';
import '../../../theme/markdown_style.dart';
import '../../../widgets/workspace_pane_chrome.dart';
import '../state/github_run_cubit.dart';
import 'github_error_view.dart';
import 'github_item_tile.dart';
import 'github_style.dart';

/// Shows jobs and steps of one GitHub Actions workflow run.
Future<void> showGitHubRunDetailSheet(
  BuildContext context, {
  required String projectPath,
  required GitHubWorkflowRunSummary summary,
}) {
  final bridge = context.read<BridgeService>();
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    constraints: macOSModalBottomSheetConstraints(context),
    builder: (_) => BlocProvider(
      create: (_) => GitHubRunCubit(
        bridge: bridge,
        projectPath: projectPath,
        summary: summary,
      ),
      child: const GitHubRunDetailSheet(),
    ),
  );
}

class GitHubRunDetailSheet extends StatefulWidget {
  final Duration autoRefreshInterval;

  const GitHubRunDetailSheet({
    super.key,
    this.autoRefreshInterval = const Duration(seconds: 10),
  });

  @override
  State<GitHubRunDetailSheet> createState() => _GitHubRunDetailSheetState();
}

class _GitHubRunDetailSheetState extends State<GitHubRunDetailSheet> {
  Timer? _autoRefreshTimer;
  late final AppLifecycleListener _lifecycleListener;
  bool _isBackgrounded = false;

  static bool _isBackgroundState(AppLifecycleState? state) =>
      state == AppLifecycleState.hidden ||
      state == AppLifecycleState.paused ||
      state == AppLifecycleState.detached;

  @override
  void initState() {
    super.initState();
    _isBackgrounded = _isBackgroundState(
      WidgetsBinding.instance.lifecycleState,
    );
    _lifecycleListener = AppLifecycleListener(
      onStateChange: _handleLifecycleState,
    );
  }

  void _handleLifecycleState(AppLifecycleState state) {
    if (_isBackgroundState(state)) {
      _isBackgrounded = true;
      _autoRefreshTimer?.cancel();
      _autoRefreshTimer = null;
      return;
    }
    if (state == AppLifecycleState.resumed && _isBackgrounded) {
      _isBackgrounded = false;
      if (!mounted) return;
      final cubit = context.read<GitHubRunCubit>();
      _syncAutoRefresh(cubit.state);
      if (cubit.state.summary.isActive &&
          cubit.state.failure == null &&
          !cubit.state.loading) {
        cubit.load();
      }
    }
  }

  void _syncAutoRefresh(GitHubRunState state) {
    final shouldPoll =
        !_isBackgrounded && state.summary.isActive && state.failure == null;
    if (shouldPoll && _autoRefreshTimer == null) {
      _autoRefreshTimer = Timer.periodic(widget.autoRefreshInterval, (_) {
        if (!mounted || _isBackgrounded) return;
        final cubit = context.read<GitHubRunCubit>();
        if (!cubit.state.loading) cubit.load();
      });
    } else if (!shouldPoll && _autoRefreshTimer != null) {
      _autoRefreshTimer?.cancel();
      _autoRefreshTimer = null;
    }
  }

  @override
  void dispose() {
    _autoRefreshTimer?.cancel();
    _lifecycleListener.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return BlocListener<GitHubRunCubit, GitHubRunState>(
      listener: (_, state) => _syncAutoRefresh(state),
      child: DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.88,
        minChildSize: 0.4,
        maxChildSize: 1,
        builder: (context, scrollController) =>
            BlocBuilder<GitHubRunCubit, GitHubRunState>(
              builder: (context, state) {
                _syncAutoRefresh(state);
                final detail = state.detail;
                final failure = state.failure;
                return ListView(
                  key: const ValueKey('github_run_detail_list'),
                  controller: scrollController,
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 28),
                  children: [
                    _GitHubRunDetailHeader(
                      summary: state.summary,
                      loading: state.loading,
                      onRefresh: context.read<GitHubRunCubit>().load,
                    ),
                    const SizedBox(height: 16),
                    if (failure != null && detail == null)
                      GitHubErrorView(
                        failure: failure,
                        onRetry: context.read<GitHubRunCubit>().load,
                      )
                    else if (detail == null)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 48),
                        child: Center(child: CircularProgressIndicator()),
                      )
                    else
                      _GitHubRunJobsSection(jobs: detail.jobs),
                  ],
                );
              },
            ),
      ),
    );
  }
}

class _GitHubRunDetailHeader extends StatelessWidget {
  final GitHubWorkflowRunSummary summary;
  final bool loading;
  final VoidCallback onRefresh;

  const _GitHubRunDetailHeader({
    required this.summary,
    required this.loading,
    required this.onRefresh,
  });

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final appColors = theme.extension<AppColors>()!;
    final uri = Uri.tryParse(summary.url);
    final created = githubRelativeTime(
      context,
      summary.startedAt ?? summary.createdAt,
    );
    final duration = formatGitHubDuration(summary.durationAt(DateTime.now()));
    final subtitleParts = <String>[
      if (summary.workflowName.isNotEmpty)
        summary.number > 0
            ? '${summary.workflowName} #${summary.number}'
            : summary.workflowName,
      if (summary.event.isNotEmpty) summary.event,
      if (summary.shortSha.isNotEmpty) summary.shortSha,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            GitHubRunStatusIcon(state: summary.visualState, size: 20),
            const SizedBox(width: 6),
            Text(
              githubRunStatusLabel(l, summary.visualState),
              style: theme.textTheme.labelLarge?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            if (summary.isActive) ...[
              const SizedBox(width: 8),
              Container(
                key: const ValueKey('github_run_auto_refresh_badge'),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: appColors.statusApproval.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: appColors.statusApproval.withValues(alpha: 0.35),
                    width: 0.75,
                  ),
                ),
                child: Text(
                  l.githubAutoRefreshing,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: appColors.statusApproval,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
            const Spacer(),
            IconButton(
              key: const ValueKey('github_run_refresh_button'),
              tooltip: l.refresh,
              onPressed: onRefresh,
              icon: const Icon(Icons.refresh, size: 20),
              visualDensity: VisualDensity.compact,
            ),
            if (uri != null && uri.hasScheme)
              IconButton(
                key: const ValueKey('github_open_on_github_button'),
                tooltip: l.githubOpenOnGitHub,
                onPressed: () => unawaited(launchMarkdownUri(uri)),
                icon: const Icon(Icons.open_in_new, size: 20),
                visualDensity: VisualDensity.compact,
              ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          summary.displayTitle,
          key: const ValueKey('github_run_detail_title'),
          style: theme.textTheme.titleLarge?.copyWith(
            fontWeight: FontWeight.w600,
            height: 1.25,
          ),
        ),
        if (subtitleParts.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(
            subtitleParts.join(' · '),
            style: theme.textTheme.bodySmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
        ],
        const SizedBox(height: 10),
        Wrap(
          spacing: 10,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (summary.headBranch.isNotEmpty)
              GitHubBranchBadge(branch: summary.headBranch),
            if (created.isNotEmpty)
              Text(
                created,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            if (duration.isNotEmpty)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.timer_outlined,
                    size: 13,
                    color: colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    duration,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
          ],
        ),
      ],
    );
  }
}

class _GitHubRunJobsSection extends StatelessWidget {
  final List<GitHubWorkflowJob> jobs;

  const _GitHubRunJobsSection({required this.jobs});

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '${l.githubRunJobs} (${jobs.length})',
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 10),
        if (jobs.isEmpty)
          Text(
            l.githubNoJobs,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          )
        else
          for (final job in jobs) ...[
            _GitHubJobCard(key: ValueKey('github_job_${job.id}'), job: job),
            const SizedBox(height: 10),
          ],
      ],
    );
  }
}

class _GitHubJobCard extends StatefulWidget {
  final GitHubWorkflowJob job;

  const _GitHubJobCard({super.key, required this.job});

  @override
  State<_GitHubJobCard> createState() => _GitHubJobCardState();
}

class _GitHubJobCardState extends State<_GitHubJobCard> {
  late bool _expanded;

  @override
  void initState() {
    super.initState();
    _expanded =
        widget.job.isActive ||
        widget.job.visualState == GitHubRunVisualState.failure;
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final job = widget.job;
    final duration = formatGitHubDuration(job.durationAt(DateTime.now()));
    final uri = Uri.tryParse(job.url);
    final hasSteps = job.steps.isNotEmpty;
    return Container(
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colorScheme.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          InkWell(
            onTap: hasSteps
                ? () => setState(() => _expanded = !_expanded)
                : null,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(
                children: [
                  GitHubRunStatusIcon(state: job.visualState, size: 18),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      job.name,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (duration.isNotEmpty) ...[
                    const SizedBox(width: 8),
                    Text(
                      duration,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                        fontFamily: 'monospace',
                      ),
                    ),
                  ],
                  if (uri != null && uri.hasScheme)
                    IconButton(
                      tooltip: l.githubOpenOnGitHub,
                      onPressed: () => unawaited(launchMarkdownUri(uri)),
                      icon: const Icon(Icons.open_in_new, size: 16),
                      visualDensity: VisualDensity.compact,
                      constraints: const BoxConstraints(
                        minWidth: 32,
                        minHeight: 32,
                      ),
                      padding: EdgeInsets.zero,
                    ),
                  if (hasSteps)
                    Icon(
                      _expanded ? Icons.expand_less : Icons.expand_more,
                      size: 18,
                      color: colorScheme.onSurfaceVariant,
                    ),
                ],
              ),
            ),
          ),
          if (_expanded && hasSteps) ...[
            Divider(height: 1, color: colorScheme.outlineVariant),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Column(
                children: [
                  for (final step in job.steps) _GitHubStepRow(step: step),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _GitHubStepRow extends StatelessWidget {
  final GitHubWorkflowStep step;

  const _GitHubStepRow({required this.step});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final duration = formatGitHubDuration(step.durationAt(DateTime.now()));
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
      child: Row(
        children: [
          GitHubRunStatusIcon(state: step.visualState, size: 15),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              step.name,
              style: theme.textTheme.bodySmall?.copyWith(
                color: step.visualState == GitHubRunVisualState.skipped
                    ? colorScheme.onSurfaceVariant
                    : colorScheme.onSurface,
              ),
            ),
          ),
          if (duration.isNotEmpty) ...[
            const SizedBox(width: 8),
            Text(
              duration,
              style: theme.textTheme.labelSmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
                fontFamily: 'monospace',
              ),
            ),
          ],
        ],
      ),
    );
  }
}
