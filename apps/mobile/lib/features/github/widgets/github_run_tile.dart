import 'package:material_ui/material_ui.dart';

import '../../../models/messages.dart';
import 'github_item_tile.dart';
import 'github_style.dart';

/// One GitHub Actions workflow run row, modeled after GitHub's mobile Actions list.
class GitHubRunTile extends StatelessWidget {
  final GitHubWorkflowRunSummary run;
  final VoidCallback onTap;

  const GitHubRunTile({super.key, required this.run, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final mutedStyle = theme.textTheme.bodySmall?.copyWith(
      color: colorScheme.onSurfaceVariant,
    );
    final relativeTime = githubRelativeTime(
      context,
      run.startedAt ?? run.createdAt,
    );
    final duration = formatGitHubDuration(run.durationAt(DateTime.now()));
    final subtitleParts = <String>[
      if (run.workflowName.isNotEmpty)
        run.number > 0
            ? '${run.workflowName} #${run.number}'
            : run.workflowName,
      if (run.event.isNotEmpty) _formatEvent(run.event),
      if (run.shortSha.isNotEmpty) run.shortSha,
    ];
    return InkWell(
      key: ValueKey('github_run_${run.id}'),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 2, right: 12),
              child: GitHubRunStatusIcon(state: run.visualState, size: 20),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    run.displayTitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyLarge?.copyWith(
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  if (subtitleParts.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      subtitleParts.join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: mutedStyle,
                    ),
                  ],
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 10,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (run.headBranch.isNotEmpty)
                        GitHubBranchBadge(branch: run.headBranch),
                      if (relativeTime.isNotEmpty)
                        _RunMetaLabel(
                          icon: Icons.calendar_today_outlined,
                          text: relativeTime,
                        ),
                      if (duration.isNotEmpty)
                        _RunMetaLabel(
                          icon: Icons.timer_outlined,
                          text: duration,
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _formatEvent(String event) => switch (event) {
    'pull_request' => 'PR',
    'workflow_dispatch' => 'manual',
    'schedule' => 'scheduled',
    _ => event,
  };
}

class _RunMetaLabel extends StatelessWidget {
  final IconData icon;
  final String text;

  const _RunMetaLabel({required this.icon, required this.text});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = theme.colorScheme.onSurfaceVariant;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 13, color: color),
        const SizedBox(width: 4),
        Text(text, style: theme.textTheme.bodySmall?.copyWith(color: color)),
      ],
    );
  }
}
