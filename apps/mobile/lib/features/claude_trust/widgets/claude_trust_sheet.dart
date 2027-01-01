import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../../../models/claude_project_trust.dart';
import '../../../services/bridge_service.dart';
import '../state/claude_trust_cubit.dart';

enum ClaudeTrustChoice { trusted, restricted }

/// How the user left the sheet; null when they called the start off.
typedef ClaudeTrustResult = ({
  ClaudeTrustChoice choice,
  String fingerprint,
  bool reloaded,
});

/// Shows what [review] would load and run, and asks what to do with it. For a
/// running session ([ClaudeTrustTarget.sessionId]) there is no start to
/// restrict, only the approval.
Future<ClaudeTrustResult?> showClaudeTrustSheet(
  BuildContext context, {
  required BridgeService bridge,
  required ClaudeTrustTarget target,
  required ClaudeProjectReview review,
  required int epoch,
}) => showModalBottomSheet<ClaudeTrustResult>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  builder: (_) => BlocProvider(
    create: (_) => ClaudeTrustCubit(
      bridge: bridge,
      target: target,
      review: review,
      epoch: epoch,
    ),
    child: ClaudeTrustSheet(running: target.sessionId != null),
  ),
);

class ClaudeTrustSheet extends StatelessWidget {
  const ClaudeTrustSheet({super.key, required this.running});

  final bool running;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return BlocConsumer<ClaudeTrustCubit, ClaudeTrustViewState>(
      listenWhen: (previous, current) => !previous.trusted && current.trusted,
      listener: (context, state) => Navigator.of(context).pop((
        choice: ClaudeTrustChoice.trusted,
        fingerprint: state.review.fingerprint,
        reloaded: state.reloaded,
      )),
      builder: (context, state) {
        final review = state.review;
        final changed = review.state == ClaudeTrustState.changed;
        return Padding(
          key: const ValueKey('claude_trust_sheet'),
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        changed
                            ? l.claudeTrustChangedTitle
                            : l.claudeTrustTitle,
                        style: theme.textTheme.titleLarge,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        changed
                            ? l.claudeTrustChangedBody
                            : review.runsSomething
                            ? l.claudeTrustBody
                            : l.claudeTrustInstructionsOnlyBody,
                      ),
                      for (final directory in review.directories) ...[
                        const SizedBox(height: 16),
                        _DirectoryReview(directory: directory),
                      ],
                      const SizedBox(height: 16),
                      _Hint(
                        [
                          if (!running) l.claudeTrustRestrictedHint,
                          if (review.runsSomething) l.claudeTrustScriptsHint,
                        ].join('\n'),
                      ),
                    ],
                  ),
                ),
              ),
              _FailureText(state: state),
              const SizedBox(height: 16),
              _Actions(state: state, running: running),
            ],
          ),
        );
      },
    );
  }
}

class _Actions extends StatelessWidget {
  const _Actions({required this.state, required this.running});

  final ClaudeTrustViewState state;
  final bool running;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FilledButton(
          key: const ValueKey('claude_trust_confirm_button'),
          onPressed: state.busy || !state.review.canTrust
              ? null
              : () => context.read<ClaudeTrustCubit>().trust(),
          child: Text(running ? l.claudeTrustAndReload : l.claudeTrustAndStart),
        ),
        const SizedBox(height: 8),
        if (!running) ...[
          OutlinedButton(
            key: const ValueKey('claude_trust_restricted_button'),
            onPressed: state.busy
                ? null
                : () => Navigator.of(context).pop((
                    choice: ClaudeTrustChoice.restricted,
                    fingerprint: state.review.fingerprint,
                    reloaded: false,
                  )),
            child: Text(l.claudeTrustStartRestricted),
          ),
          const SizedBox(height: 8),
        ],
        TextButton(
          key: const ValueKey('claude_trust_cancel_button'),
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l.cancel),
        ),
      ],
    );
  }
}

class _FailureText extends StatelessWidget {
  const _FailureText({required this.state});

  final ClaudeTrustViewState state;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = switch (state.failure) {
      ClaudeTrustFailure.contentChanged => l.claudeTrustContentChanged,
      ClaudeTrustFailure.noResponse => l.claudeTrustNoResponse,
      ClaudeTrustFailure.connectionChanged => l.claudeTrustConnectionChanged,
      ClaudeTrustFailure.refused => state.errorDetail ?? '',
      null => state.review.canTrust ? null : l.claudeTrustCannotTrust,
    };
    if (text == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Text(
        text,
        key: const ValueKey('claude_trust_error'),
        style: TextStyle(color: Theme.of(context).colorScheme.error),
      ),
    );
  }
}

class _DirectoryReview extends StatelessWidget {
  const _DirectoryReview({required this.directory});

  final ClaudeTrustDirectory directory;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Monospace(directory.path, bold: true),
        if (directory.project != directory.path) ...[
          const SizedBox(height: 4),
          _Hint(l.claudeTrustWorktreeOf(directory.project)),
        ],
        for (final file in directory.files) ...[
          const SizedBox(height: 8),
          _FileReview(file: file, directory: directory.path),
        ],
        if (directory.other.isNotEmpty) ...[
          const SizedBox(height: 8),
          _Hint(l.claudeTrustOther(directory.other.join(', '))),
        ],
      ],
    );
  }
}

class _FileReview extends StatelessWidget {
  const _FileReview({required this.file, required this.directory});

  final ClaudeTrustFile file;
  final String directory;

  /// A file above the directory keeps its full path.
  String get _name => file.path.startsWith(directory)
      ? file.path
            .substring(directory.length)
            .replaceFirst(RegExp(r'^[/\\]'), '')
      : file.path;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final colors = Theme.of(context).colorScheme;
    final content = file.content;
    return Material(
      color: colors.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 8,
              children: [
                Row(
                  children: [
                    Expanded(child: _Monospace(_name, bold: true)),
                    if (!file.approved)
                      Text(
                        l.claudeTrustNew,
                        style: TextStyle(
                          color: colors.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                  ],
                ),
                for (final entry in file.entries) _EntryReview(entry: entry),
                if (content == null)
                  _Hint(
                    file.withheld
                        ? l.claudeTrustFileWithheld
                        : l.claudeTrustFileUnreadable,
                  ),
              ],
            ),
          ),
          if (content != null)
            ExpansionTile(
              key: ValueKey('claude_trust_content_${file.path}'),
              title: Text(
                l.claudeTrustFileContent,
                style: Theme.of(context).textTheme.bodyMedium,
              ),
              dense: true,
              shape: const Border(),
              collapsedShape: const Border(),
              // Without the details of a file, its text is the review.
              initiallyExpanded: file.entries.isEmpty,
              tilePadding: const EdgeInsets.symmetric(horizontal: 12),
              childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
              children: [_Monospace(content)],
            ),
        ],
      ),
    );
  }
}

class _EntryReview extends StatelessWidget {
  const _EntryReview({required this.entry});

  final ClaudeTrustEntry entry;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(switch (entry.kind) {
        'hook' => 'Hook · ${entry.name}',
        'mcp' => 'MCP · ${entry.name}',
        _ => entry.name,
      }, style: Theme.of(context).textTheme.labelMedium),
      if (entry.detail.isNotEmpty) _Monospace(entry.detail),
    ],
  );
}

class _Hint extends StatelessWidget {
  const _Hint(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Text(
      text,
      style: theme.textTheme.bodySmall?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
      ),
    );
  }
}

class _Monospace extends StatelessWidget {
  const _Monospace(this.text, {this.bold = false});

  final String text;
  final bool bold;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: TextStyle(
      fontFamily: 'monospace',
      fontSize: 13,
      fontWeight: bold ? FontWeight.w600 : null,
    ),
  );
}
