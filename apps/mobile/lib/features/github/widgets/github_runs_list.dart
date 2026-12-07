import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../../../theme/app_theme.dart';
import '../state/github_list_cubit.dart';
import '../state/github_list_state.dart';
import 'github_error_view.dart';
import 'github_run_detail_sheet.dart';
import 'github_run_tile.dart';

/// Filter bar for the Actions tab (workflow filter + auto-refresh indicator).
class GitHubRunsFilterBar extends StatelessWidget {
  final String? selectedWorkflow;
  final List<String> workflows;
  final bool autoRefreshing;
  final ValueChanged<String?> onWorkflowChanged;

  const GitHubRunsFilterBar({
    super.key,
    required this.selectedWorkflow,
    required this.workflows,
    required this.autoRefreshing,
    required this.onWorkflowChanged,
  });

  @override
  Widget build(BuildContext context) {
    if (workflows.isEmpty && !autoRefreshing) return const SizedBox.shrink();
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final appColors = theme.extension<AppColors>()!;
    return Align(
      alignment: AlignmentDirectional.centerStart,
      heightFactor: 1,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Row(
          spacing: 8,
          children: [
            if (workflows.isNotEmpty)
              MenuAnchor(
                menuChildren: [
                  MenuItemButton(
                    key: const ValueKey('github_filter_workflow_all'),
                    onPressed: () => onWorkflowChanged(null),
                    child: Text(l.githubFilterAllWorkflows),
                  ),
                  for (final workflow in workflows)
                    MenuItemButton(
                      key: ValueKey('github_filter_workflow_$workflow'),
                      onPressed: () => onWorkflowChanged(workflow),
                      child: Text(workflow),
                    ),
                ],
                builder: (context, controller, _) => FilterChip(
                  key: const ValueKey('github_filter_workflow_chip'),
                  avatar: const Icon(Icons.play_circle_outline, size: 16),
                  label: Text(selectedWorkflow ?? l.githubFilterWorkflow),
                  selected: selectedWorkflow != null,
                  showCheckmark: false,
                  onSelected: (_) => controller.isOpen
                      ? controller.close()
                      : controller.open(),
                ),
              ),
            if (autoRefreshing)
              Container(
                key: const ValueKey('github_runs_auto_refresh_badge'),
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: appColors.statusApproval.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: appColors.statusApproval.withValues(alpha: 0.35),
                    width: 0.75,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.sync, size: 13, color: appColors.statusApproval),
                    const SizedBox(width: 5),
                    Text(
                      l.githubAutoRefreshing,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: appColors.statusApproval,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Actions workflow runs tab list with pull-to-refresh and auto-refresh for
/// in-progress / queued runs.
class GitHubRunsList extends StatefulWidget {
  final String projectPath;
  final bool active;
  final Duration autoRefreshInterval;

  const GitHubRunsList({
    super.key,
    required this.projectPath,
    required this.active,
    this.autoRefreshInterval = const Duration(seconds: 15),
  });

  @override
  State<GitHubRunsList> createState() => _GitHubRunsListState();
}

class _GitHubRunsListState extends State<GitHubRunsList> {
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
      final cubit = context.read<GitHubListCubit>();
      _syncAutoRefresh(cubit.state);
      if (widget.active &&
          cubit.state.hasActiveRuns &&
          cubit.state.runs.failure == null &&
          !cubit.state.runs.loading) {
        unawaited(cubit.refreshRuns());
      }
    }
  }

  void _syncAutoRefresh(GitHubListState state) {
    final shouldPoll =
        !_isBackgrounded &&
        widget.active &&
        state.hasActiveRuns &&
        state.runs.failure == null;
    if (shouldPoll && _autoRefreshTimer == null) {
      _autoRefreshTimer = Timer.periodic(widget.autoRefreshInterval, (_) {
        if (!mounted || _isBackgrounded) return;
        final cubit = context.read<GitHubListCubit>();
        if (!cubit.state.runs.loading) unawaited(cubit.refreshRuns());
      });
    } else if (!shouldPoll && _autoRefreshTimer != null) {
      _autoRefreshTimer?.cancel();
      _autoRefreshTimer = null;
    }
  }

  @override
  void didUpdateWidget(covariant GitHubRunsList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active) {
      _syncAutoRefresh(context.read<GitHubListCubit>().state);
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
    final cubit = context.read<GitHubListCubit>();
    return BlocBuilder<GitHubListCubit, GitHubListState>(
      builder: (context, state) {
        _syncAutoRefresh(state);
        final tab = state.runs;
        final failure = tab.failure;
        final runs = state.visibleRuns;
        final Widget child;
        if (failure != null && !tab.loaded) {
          child = _ScrollableCenter(
            child: GitHubErrorView(
              failure: failure,
              onRetry: () => unawaited(cubit.refreshRuns()),
            ),
          );
        } else if (!tab.loaded) {
          child = const _ScrollableCenter(child: CircularProgressIndicator());
        } else if (runs.isEmpty) {
          child = _ScrollableCenter(
            child: _RunsEmptyState(filtered: tab.runs.isNotEmpty),
          );
        } else {
          child = ListView.separated(
            physics: const AlwaysScrollableScrollPhysics(),
            itemCount: runs.length,
            separatorBuilder: (_, _) => const Divider(height: 1),
            itemBuilder: (context, index) {
              final run = runs[index];
              return GitHubRunTile(
                run: run,
                onTap: () => unawaited(
                  showGitHubRunDetailSheet(
                    context,
                    projectPath: widget.projectPath,
                    summary: run,
                  ),
                ),
              );
            },
          );
        }
        return Column(
          children: [
            if (tab.loading && tab.loaded)
              const LinearProgressIndicator(minHeight: 2),
            if (failure != null && tab.loaded)
              _RunsStaleBanner(
                failure: failure,
                onRetry: () => unawaited(cubit.refreshRuns()),
              ),
            Expanded(
              child: RefreshIndicator(
                onRefresh: cubit.refreshRuns,
                child: child,
              ),
            ),
          ],
        );
      },
    );
  }
}

class _ScrollableCenter extends StatelessWidget {
  final Widget child;

  const _ScrollableCenter({required this.child});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: constraints.maxHeight),
          child: Center(child: child),
        ),
      ),
    );
  }
}

class _RunsEmptyState extends StatelessWidget {
  final bool filtered;

  const _RunsEmptyState({required this.filtered});

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.all(32),
      child: Text(
        filtered ? l.githubEmptyFiltered : l.githubEmptyRuns,
        key: const ValueKey('github_runs_empty_message'),
        textAlign: TextAlign.center,
        style: theme.textTheme.bodyMedium?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

class _RunsStaleBanner extends StatelessWidget {
  final GitHubFailure failure;
  final VoidCallback onRetry;

  const _RunsStaleBanner({required this.failure, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    return Material(
      color: colorScheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.only(left: 16, right: 4),
        child: Row(
          children: [
            Expanded(
              child: Text(
                switch (failure.kind) {
                  GitHubFailureKind.ghMissing => l.githubErrorGhMissingTitle,
                  GitHubFailureKind.ghUnauthenticated =>
                    l.githubErrorUnauthenticatedTitle,
                  GitHubFailureKind.notGithub => l.githubErrorNotGithubTitle,
                  GitHubFailureKind.unsupported =>
                    l.githubErrorUnsupportedTitle,
                  GitHubFailureKind.timeout ||
                  GitHubFailureKind.disconnected ||
                  GitHubFailureKind.failed => l.githubErrorFailedTitle,
                },
                key: const ValueKey('github_runs_stale_banner'),
                style: TextStyle(color: colorScheme.onErrorContainer),
              ),
            ),
            TextButton(onPressed: onRetry, child: Text(l.retry)),
          ],
        ),
      ),
    );
  }
}
