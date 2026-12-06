import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../../../models/messages.dart';
import '../../../theme/app_theme.dart';

/// Resolved foreground, background, and border colors for a GitHub label pill.
class GitHubLabelColors {
  final Color foreground;
  final Color background;
  final Color border;

  const GitHubLabelColors({
    required this.foreground,
    required this.background,
    required this.border,
  });
}

/// Parses a 6-digit hex color string (with or without leading `#`).
Color? parseGitHubHexColor(String? hex) {
  if (hex == null || hex.isEmpty) return null;
  final cleaned = hex.startsWith('#') ? hex.substring(1) : hex;
  if (cleaned.length != 6) return null;
  final value = int.tryParse(cleaned, radix: 16);
  if (value == null) return null;
  return Color(0xFF000000 | value);
}

/// Computes theme-aware GitHub-style label colors from an optional hex string.
GitHubLabelColors resolveGitHubLabelColors(ThemeData theme, String? hex) {
  final base = parseGitHubHexColor(hex);
  final colorScheme = theme.colorScheme;
  if (base == null) {
    return GitHubLabelColors(
      foreground: colorScheme.onSecondaryContainer,
      background: colorScheme.secondaryContainer.withValues(alpha: 0.7),
      border: colorScheme.outlineVariant,
    );
  }
  final hsl = HSLColor.fromColor(base);
  final isDark = theme.brightness == Brightness.dark;
  if (isDark) {
    final fg = hsl
        .withLightness(hsl.lightness.clamp(0.74, 0.88))
        .withSaturation(hsl.saturation.clamp(0.35, 0.85))
        .toColor();
    return GitHubLabelColors(
      foreground: fg,
      background: base.withValues(alpha: 0.18),
      border: fg.withValues(alpha: 0.42),
    );
  }
  final fg = hsl
      .withLightness(hsl.lightness.clamp(0.22, 0.36))
      .withSaturation(hsl.saturation.clamp(0.45, 0.9))
      .toColor();
  return GitHubLabelColors(
    foreground: fg,
    background: base.withValues(alpha: 0.13),
    border: base.withValues(alpha: 0.38),
  );
}

/// Formats a workflow run / job / step duration like GitHub Actions (`5m 34s`).
String formatGitHubDuration(Duration? duration) {
  if (duration == null) return '';
  final totalSeconds = duration.inSeconds;
  if (totalSeconds <= 0) return '< 1s';
  final hours = duration.inHours;
  final minutes = duration.inMinutes.remainder(60);
  final seconds = totalSeconds.remainder(60);
  if (hours > 0) {
    return minutes > 0 ? '${hours}h ${minutes}m' : '${hours}h';
  }
  if (minutes > 0) {
    return '${minutes}m ${seconds}s';
  }
  return '${seconds}s';
}

/// GitHub-style monospace branch/ref badge (e.g. `main`).
class GitHubBranchBadge extends StatelessWidget {
  final String branch;

  const GitHubBranchBadge({super.key, required this.branch});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final foreground = isDark
        ? const Color(0xFF79C0FF)
        : const Color(0xFF0969DA);
    final background = isDark
        ? const Color(0xFF388BFD).withValues(alpha: 0.16)
        : const Color(0xFF0969DA).withValues(alpha: 0.10);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        branch,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.labelSmall?.copyWith(
          color: foreground,
          fontFamily: 'monospace',
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }
}

/// Compact circular avatar generated deterministically from a GitHub login.
class GitHubAuthorAvatar extends StatelessWidget {
  final GitHubAuthor author;
  final double size;

  const GitHubAuthorAvatar({super.key, required this.author, this.size = 20});

  static const _palette = [
    Color(0xFF2F81F7),
    Color(0xFF3FB950),
    Color(0xFFA371F7),
    Color(0xFFD29922),
    Color(0xFFF778BA),
    Color(0xFF39C5CF),
  ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    if (author.isBot) {
      return Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: colorScheme.tertiaryContainer,
          shape: BoxShape.circle,
        ),
        child: Icon(
          Icons.smart_toy_outlined,
          size: size * 0.62,
          color: colorScheme.onTertiaryContainer,
        ),
      );
    }
    final login = author.login.trim();
    final initial = login.isNotEmpty
        ? login.substring(0, 1).toUpperCase()
        : '?';
    final hash = login.codeUnits.fold<int>(0, (acc, c) => acc * 31 + c);
    final accent = _palette[hash.abs() % _palette.length];
    final isDark = theme.brightness == Brightness.dark;
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: accent.withValues(alpha: isDark ? 0.24 : 0.16),
        shape: BoxShape.circle,
        border: Border.all(color: accent.withValues(alpha: 0.45), width: 0.75),
      ),
      child: Text(
        initial,
        style: TextStyle(
          fontSize: size * 0.54,
          fontWeight: FontWeight.w700,
          height: 1,
          color: isDark
              ? accent
              : HSLColor.fromColor(accent).withLightness(0.32).toColor(),
        ),
      ),
    );
  }
}

/// Status icon for a GitHub Actions run, job, or step.
class GitHubRunStatusIcon extends StatelessWidget {
  final GitHubRunVisualState state;
  final double size;

  const GitHubRunStatusIcon({super.key, required this.state, this.size = 20});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final appColors = theme.extension<AppColors>()!;
    final colorScheme = theme.colorScheme;
    final l = AppLocalizations.of(context);
    final label = githubRunStatusLabel(l, state);
    final (icon, color) = switch (state) {
      GitHubRunVisualState.success => (
        Icons.check_circle,
        appColors.statusOnline,
      ),
      GitHubRunVisualState.failure => (Icons.cancel, colorScheme.error),
      GitHubRunVisualState.cancelled => (
        Icons.do_not_disturb_on,
        colorScheme.outline,
      ),
      GitHubRunVisualState.skipped => (
        Icons.skip_next_rounded,
        colorScheme.outline,
      ),
      GitHubRunVisualState.inProgress => (
        Icons.motion_photos_on,
        appColors.statusApproval,
      ),
      GitHubRunVisualState.queued => (Icons.schedule, appColors.statusApproval),
    };
    return Tooltip(
      message: label,
      child: Icon(icon, size: size, color: color, semanticLabel: label),
    );
  }
}

String githubRunStatusLabel(AppLocalizations l, GitHubRunVisualState state) =>
    switch (state) {
      GitHubRunVisualState.success => l.githubRunStatusSuccess,
      GitHubRunVisualState.failure => l.githubRunStatusFailure,
      GitHubRunVisualState.cancelled => l.githubRunStatusCancelled,
      GitHubRunVisualState.skipped => l.githubRunStatusSkipped,
      GitHubRunVisualState.inProgress => l.githubRunStatusInProgress,
      GitHubRunVisualState.queued => l.githubRunStatusQueued,
    };
