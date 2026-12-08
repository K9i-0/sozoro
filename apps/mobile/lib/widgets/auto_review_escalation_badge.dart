import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../models/messages.dart';
import '../theme/app_theme.dart';

/// Converts a snake_case, kebab-case, or camelCase identifier into a concise
/// sentence-case label for fallback display.
String humanizeAutoReviewIdentifier(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return '';
  final withSpaces = trimmed
      .replaceAllMapped(
        RegExp(r'([a-z0-9])([A-Z])'),
        (m) => '${m.group(1)} ${m.group(2)}',
      )
      .replaceAll(RegExp(r'[_-]+'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim()
      .toLowerCase();
  if (withSpaces.isEmpty) return '';
  return withSpaces[0].toUpperCase() + withSpaces.substring(1);
}

/// Formats an `autoReview.mode` value into a readable permission mode label.
String? formatAutoReviewMode(String? raw) {
  final value = raw?.trim();
  if (value == null || value.isEmpty) return null;
  return switch (value) {
    'accept-edits' || 'acceptEdits' => PermissionMode.acceptEdits.label,
    'auto' => PermissionMode.auto.label,
    'default' => PermissionMode.defaultMode.label,
    'plan' => PermissionMode.plan.label,
    'bypass-permissions' ||
    'bypassPermissions' => PermissionMode.bypassPermissions.label,
    _ => humanizeAutoReviewIdentifier(value),
  };
}

/// Localized badge prefix, e.g. `Auto Review (Accept Edits)` or `Auto Review`.
String formatAutoReviewPrefix(
  PermissionAutoReview autoReview,
  AppLocalizations l,
) {
  final mode = formatAutoReviewMode(autoReview.mode);
  return mode != null
      ? l.autoReviewEscalatedWithMode(mode)
      : l.autoReviewEscalated;
}

/// Localized explanation for why auto-review escalated a permission request.
String formatAutoReviewReason(
  PermissionAutoReview autoReview,
  AppLocalizations l,
) {
  final rule = autoReview.triggerRule?.trim();
  final hasRule = rule != null && rule.isNotEmpty;
  final explicit = autoReview.effectiveReason;
  if (explicit != null) {
    if (hasRule && !explicit.contains(rule)) {
      return '$explicit · ${l.autoReviewTriggerRule(rule)}';
    }
    return explicit;
  }

  final triggerType = autoReview.triggerType?.trim();
  if (triggerType != null && triggerType.isNotEmpty) {
    final normalized = triggerType.toLowerCase();
    final known = switch (normalized) {
      'default_fallback' => l.autoReviewTriggerDefaultFallback,
      'outside_workspace' => l.autoReviewTriggerOutsideWorkspace,
      'destructive' ||
      'destructive_command' ||
      'high_risk' => l.autoReviewTriggerHighRisk,
      'policy_rule' ||
      'rule' ||
      'deny_rule' ||
      'ask_rule' => hasRule ? l.autoReviewTriggerRule(rule) : null,
      _ => null,
    };
    if (known != null) {
      if (hasRule &&
          normalized != 'policy_rule' &&
          normalized != 'rule' &&
          normalized != 'deny_rule' &&
          normalized != 'ask_rule') {
        return '$known · ${l.autoReviewTriggerRule(rule)}';
      }
      return known;
    }
    final humanized = humanizeAutoReviewIdentifier(triggerType);
    if (humanized.isNotEmpty) {
      return hasRule
          ? '$humanized · ${l.autoReviewTriggerRule(rule)}'
          : humanized;
    }
  }

  if (hasRule) {
    return l.autoReviewTriggerRule(rule);
  }
  return l.autoReviewEscalatedFallback;
}

/// Compact hint explaining why an `auto` / `accept-edits` permission request
/// was escalated for manual approval.
class AutoReviewEscalationBadge extends StatelessWidget {
  final PermissionAutoReview autoReview;
  final AppColors? appColors;

  const AutoReviewEscalationBadge({
    super.key = const ValueKey('auto_review_escalation_badge'),
    required this.autoReview,
    this.appColors,
  });

  @override
  Widget build(BuildContext context) {
    if (!autoReview.isEscalated) return const SizedBox.shrink();

    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final resolvedAppColors = appColors ?? theme.extension<AppColors>();
    final iconColor = resolvedAppColors?.permissionIcon ?? cs.primary;
    final l = AppLocalizations.of(context);
    final prefix = formatAutoReviewPrefix(autoReview, l);
    final reason = formatAutoReviewReason(autoReview, l);

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: isDark
            ? cs.onSurface.withValues(alpha: 0.06)
            : cs.surfaceContainerLow,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: cs.outlineVariant.withValues(alpha: isDark ? 0.65 : 0.8),
          width: 0.75,
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1.5),
            child: Icon(Icons.auto_mode_outlined, size: 13.5, color: iconColor),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: prefix,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: cs.onSurface,
                      height: 1.35,
                    ),
                  ),
                  TextSpan(
                    text: ' · $reason',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w400,
                      color: cs.onSurfaceVariant,
                      height: 1.35,
                    ),
                  ),
                ],
              ),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}
