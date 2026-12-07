import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../../../models/messages.dart';
import '../../../services/bridge_service.dart';
import '../../../theme/app_theme.dart';
import '../../../theme/markdown_style.dart';
import '../../../widgets/markdown/ccpocket_markdown.dart';
import '../../../widgets/workspace_pane_chrome.dart';
import '../state/github_item_cubit.dart';
import 'github_error_view.dart';
import 'github_item_tile.dart';
import 'github_style.dart';

/// Shows the body and latest comments of one pull request or issue.
Future<void> showGitHubItemDetailSheet(
  BuildContext context, {
  required String projectPath,
  required GitHubItemKind kind,
  required GitHubItemSummary summary,
}) {
  final bridge = context.read<BridgeService>();
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    constraints: macOSModalBottomSheetConstraints(context),
    builder: (_) => BlocProvider(
      create: (_) => GitHubItemCubit(
        bridge: bridge,
        projectPath: projectPath,
        kind: kind,
        summary: summary,
      ),
      child: GitHubItemDetailSheet(kind: kind),
    ),
  );
}

class GitHubItemDetailSheet extends StatelessWidget {
  final GitHubItemKind kind;

  const GitHubItemDetailSheet({super.key, required this.kind});

  @override
  Widget build(BuildContext context) {
    return CcpocketSelectionScope(
      allowCrossDocumentSelection: false,
      child: DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.88,
        minChildSize: 0.4,
        maxChildSize: 1,
        builder: (context, scrollController) =>
            BlocBuilder<GitHubItemCubit, GitHubItemState>(
              builder: (context, state) {
                final detail = state.detail;
                final failure = state.failure;
                final itemCount = failure != null || detail == null
                    ? 2
                    : 2 + detail.comments.length;
                return ListView.builder(
                  key: const ValueKey('github_detail_list'),
                  controller: scrollController,
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 28),
                  itemCount: itemCount,
                  itemBuilder: (context, index) {
                    if (index == 0) {
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 16),
                        child: _GitHubDetailHeader(
                          summary: state.summary,
                          detail: detail,
                          kind: kind,
                        ),
                      );
                    }
                    if (failure != null) {
                      return GitHubErrorView(
                        failure: failure,
                        onRetry: context.read<GitHubItemCubit>().load,
                      );
                    }
                    if (detail == null) {
                      return const Padding(
                        padding: EdgeInsets.symmetric(vertical: 48),
                        child: Center(child: CircularProgressIndicator()),
                      );
                    }
                    if (index == 1) {
                      return _GitHubDetailDescriptionSection(detail: detail);
                    }
                    final commentIndex = index - 2;
                    return _GitHubDetailCommentItem(
                      detail: detail,
                      commentIndex: commentIndex,
                    );
                  },
                );
              },
            ),
      ),
    );
  }
}

class _GitHubDetailHeader extends StatelessWidget {
  final GitHubItemSummary summary;
  final GitHubItemDetail? detail;
  final GitHubItemKind kind;

  const _GitHubDetailHeader({
    required this.summary,
    required this.detail,
    required this.kind,
  });

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final checks = summary.checks ?? GitHubChecksState.none;
    final created = githubRelativeTime(context, summary.createdAt);
    final uri = Uri.tryParse(summary.url);
    final totalComments = detail?.totalCommentCount ?? summary.commentCount;
    final hasPrMeta =
        kind == GitHubItemKind.pr &&
        (detail?.headRefName != null ||
            detail?.baseRefName != null ||
            detail?.additions != null ||
            checks != GitHubChecksState.none);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            _GitHubStatePill(kind: kind, isDraft: summary.isDraft),
            const SizedBox(width: 8),
            Text(
              '#${summary.number}',
              style: theme.textTheme.titleSmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
                fontWeight: FontWeight.w600,
              ),
            ),
            const Spacer(),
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
          summary.title,
          key: const ValueKey('github_detail_title'),
          style: theme.textTheme.titleLarge?.copyWith(
            fontWeight: FontWeight.w600,
            height: 1.25,
          ),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 6,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (summary.author.login.isNotEmpty) ...[
              GitHubAuthorAvatar(author: summary.author, size: 18),
              Text(
                summary.author.login,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurface,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
            if (created.isNotEmpty)
              Text(
                summary.author.login.isNotEmpty ? '· $created' : created,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            if (totalComments != null && totalComments > 0)
              Text(
                '· ${l.githubCommentsCount(totalComments)}',
                key: const ValueKey('github_detail_comment_count'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
          ],
        ),
        if (hasPrMeta) ...[
          const SizedBox(height: 10),
          _GitHubPrMetaBar(detail: detail, checks: checks),
        ],
        if (summary.labels.isNotEmpty) ...[
          const SizedBox(height: 10),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final label in summary.labels)
                GitHubLabelBadge(
                  label: label,
                  colorHex: summary.labelColors[label],
                ),
            ],
          ),
        ],
      ],
    );
  }
}

class _GitHubStatePill extends StatelessWidget {
  final GitHubItemKind kind;
  final bool isDraft;

  const _GitHubStatePill({required this.kind, required this.isDraft});

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final appColors = theme.extension<AppColors>()!;
    final background = isDraft
        ? colorScheme.surfaceContainerHighest
        : appColors.statusOnline;
    final foreground = isDraft ? colorScheme.onSurfaceVariant : Colors.white;
    final icon = switch (kind) {
      GitHubItemKind.pr => Icons.merge_type,
      GitHubItemKind.issue => Icons.adjust,
    };
    return Container(
      key: const ValueKey('github_detail_state_pill'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: foreground),
          const SizedBox(width: 4),
          Text(
            isDraft ? l.githubDraft : l.githubOpen,
            style: theme.textTheme.labelMedium?.copyWith(
              color: foreground,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _GitHubPrMetaBar extends StatelessWidget {
  final GitHubItemDetail? detail;
  final GitHubChecksState checks;

  const _GitHubPrMetaBar({required this.detail, required this.checks});

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final appColors = theme.extension<AppColors>()!;
    final headRef = detail?.headRefName;
    final baseRef = detail?.baseRefName;
    final additions = detail?.additions;
    final deletions = detail?.deletions;
    final changedFiles = detail?.changedFiles;
    return Wrap(
      spacing: 8,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (headRef != null && baseRef != null)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(child: GitHubBranchBadge(branch: headRef)),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Icon(
                  Icons.arrow_forward,
                  size: 13,
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
              Flexible(child: GitHubBranchBadge(branch: baseRef)),
            ],
          ),
        if (additions != null && deletions != null)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '+$additions',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: appColors.statusOnline,
                  fontFamily: 'monospace',
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(width: 4),
              Text(
                '-$deletions',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: colorScheme.error,
                  fontFamily: 'monospace',
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (changedFiles != null) ...[
                const SizedBox(width: 4),
                Text(
                  '· ${l.githubFilesChanged(changedFiles)}',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
        if (checks != GitHubChecksState.none) _GitHubChecksPill(state: checks),
      ],
    );
  }
}

class _GitHubChecksPill extends StatelessWidget {
  final GitHubChecksState state;

  const _GitHubChecksPill({required this.state});

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final appColors = theme.extension<AppColors>()!;
    final (icon, color, label) = switch (state) {
      GitHubChecksState.success => (
        Icons.check_circle_outline,
        appColors.statusOnline,
        l.githubChecksSuccess,
      ),
      GitHubChecksState.failure => (
        Icons.cancel_outlined,
        theme.colorScheme.error,
        l.githubChecksFailure,
      ),
      GitHubChecksState.pending => (
        Icons.schedule,
        appColors.statusApproval,
        l.githubChecksPending,
      ),
      GitHubChecksState.none => (Icons.remove, Colors.transparent, ''),
    };
    if (state == GitHubChecksState.none) return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.35), width: 0.75),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: color),
          const SizedBox(width: 4),
          Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(
              color: color,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _GitHubDetailDescriptionSection extends StatelessWidget {
  final GitHubItemDetail detail;

  const _GitHubDetailDescriptionSection({required this.detail});

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final muted = theme.textTheme.bodyMedium?.copyWith(
      color: colorScheme.onSurfaceVariant,
      fontStyle: FontStyle.italic,
    );
    final totalComments = detail.totalCommentCount;
    final shownComments = detail.comments.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _GitHubTimelineBox(
          key: const ValueKey('github_detail_description_card'),
          author: detail.summary.author,
          createdAt: detail.summary.createdAt,
          roleBadge: l.githubAuthorBadge,
          highlighted: true,
          child: detail.body.trim().isEmpty
              ? Text(l.githubNoDescription, style: muted)
              : GitHubMarkdown(
                  key: const ValueKey('github_detail_body'),
                  data: detail.body,
                  documentId: 'github:${detail.summary.number}:body',
                  documentOrder: 0,
                ),
        ),
        const _GitHubTimelineConnector(height: 16),
        Row(
          children: [
            Icon(
              Icons.chat_bubble_outline,
              size: 16,
              color: colorScheme.onSurfaceVariant,
            ),
            const SizedBox(width: 6),
            Text(
              totalComments > 0
                  ? l.githubCommentsCount(totalComments)
                  : l.githubRecentComments,
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
        if (totalComments > shownComments && shownComments > 0) ...[
          const SizedBox(height: 4),
          Text(
            l.githubLatestCommentsShown(shownComments, totalComments),
            style: theme.textTheme.bodySmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
        ],
        const SizedBox(height: 10),
        if (detail.comments.isEmpty)
          Padding(
            padding: const EdgeInsets.only(left: 4),
            child: Text(
              l.githubNoComments,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ),
      ],
    );
  }
}

class _GitHubDetailCommentItem extends StatelessWidget {
  final GitHubItemDetail detail;
  final int commentIndex;

  const _GitHubDetailCommentItem({
    required this.detail,
    required this.commentIndex,
  });

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final comment = detail.comments[commentIndex];
    final itemAuthorLogin = detail.summary.author.login;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        _GitHubTimelineBox(
          author: comment.author,
          createdAt: comment.createdAt,
          roleBadge: _roleBadgeForComment(l, comment.author, itemAuthorLogin),
          child: GitHubMarkdown(
            data: comment.body,
            documentId: 'github:${detail.summary.number}:comment:$commentIndex',
            documentOrder: commentIndex + 1,
          ),
        ),
        if (commentIndex < detail.comments.length - 1)
          const _GitHubTimelineConnector(height: 12),
      ],
    );
  }

  String? _roleBadgeForComment(
    AppLocalizations l,
    GitHubAuthor author,
    String itemAuthorLogin,
  ) {
    if (author.isBot) return 'bot';
    if (itemAuthorLogin.isNotEmpty && author.login == itemAuthorLogin) {
      return l.githubAuthorBadge;
    }
    return null;
  }
}

/// GitHub-style bordered conversation card with header bar and markdown body.
class _GitHubTimelineBox extends StatelessWidget {
  final GitHubAuthor author;
  final DateTime? createdAt;
  final String? roleBadge;
  final bool highlighted;
  final Widget child;

  const _GitHubTimelineBox({
    super.key,
    required this.author,
    required this.createdAt,
    this.roleBadge,
    this.highlighted = false,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final created = githubRelativeTime(context, createdAt);
    final borderColor = highlighted
        ? colorScheme.primary.withValues(alpha: 0.32)
        : colorScheme.outlineVariant;
    final headerColor = highlighted
        ? colorScheme.primaryContainer.withValues(alpha: 0.22)
        : colorScheme.surfaceContainerHighest.withValues(alpha: 0.45);
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: headerColor,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(11),
              ),
              border: Border(
                bottom: BorderSide(color: borderColor, width: 0.8),
              ),
            ),
            child: Row(
              children: [
                GitHubAuthorAvatar(author: author, size: 20),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    author.login.isNotEmpty ? author.login : 'ghost',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: colorScheme.onSurface,
                    ),
                  ),
                ),
                if (roleBadge != null) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 1,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: colorScheme.outlineVariant),
                    ),
                    child: Text(
                      roleBadge!,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                        fontSize: 10,
                      ),
                    ),
                  ),
                ],
                if (created.isNotEmpty) ...[
                  const SizedBox(width: 8),
                  Text(
                    created,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
          Padding(padding: const EdgeInsets.all(14), child: child),
        ],
      ),
    );
  }
}

class _GitHubTimelineConnector extends StatelessWidget {
  final double height;

  const _GitHubTimelineConnector({required this.height});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: 20),
      child: Container(
        width: 2,
        height: height,
        color: Theme.of(context).colorScheme.outlineVariant,
      ),
    );
  }
}

/// GitHub Markdown rendered with the app's chat Markdown style.
class GitHubMarkdown extends StatelessWidget {
  final String data;
  final String? documentId;
  final int documentOrder;

  const GitHubMarkdown({
    super.key,
    required this.data,
    this.documentId,
    this.documentOrder = 0,
  });

  @override
  Widget build(BuildContext context) {
    return CcpocketMarkdown(
      data: data,
      documentId: documentId,
      documentOrder: documentOrder,
    );
  }
}
