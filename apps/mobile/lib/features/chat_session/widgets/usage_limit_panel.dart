import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../../../models/messages.dart';
import '../../../providers/bridge_cubits.dart';
import '../session_handoff.dart';

/// Says above the composer that the usage limit of [sessionId] is reached, and
/// offers to continue in another agent. Nothing is shown without a limit, or
/// when there is no agent to hand over to. See docs/session-handoff.md.
class UsageLimitPanel extends StatefulWidget {
  const UsageLimitPanel({
    super.key,
    required this.sessionId,
    required this.provider,
  });

  final String sessionId;
  final Provider provider;

  @override
  State<UsageLimitPanel> createState() => _UsageLimitPanelState();
}

class _UsageLimitPanelState extends State<UsageLimitPanel> {
  Timer? _timer;
  DateTime? _timerFor;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  /// Hides the panel at [resetAt]: the Bridge may send nothing then.
  void _hideAt(DateTime? resetAt) {
    if (resetAt == _timerFor) return;
    _timerFor = resetAt;
    _timer?.cancel();
    final wait = resetAt?.difference(DateTime.now());
    // Longer waits than a browser timer can hold do not matter here.
    _timer = wait == null || wait.inDays > 20
        ? null
        : Timer(wait + const Duration(seconds: 1), () {
            if (mounted) setState(() {});
          });
  }

  @override
  Widget build(BuildContext context) {
    final limit = context.select<ActiveSessionsCubit?, SessionUsageLimit?>(
      (cubit) => cubit?.state
          .where((session) => session.id == widget.sessionId)
          .firstOrNull
          ?.usageLimit,
    );
    final active = limit != null && limit.isActive(DateTime.now());
    _hideAt(active ? limit.resetAt : null);
    if (!active) return const SizedBox.shrink();
    final targets = sessionHandoffTargets(
      context,
      sessionId: widget.sessionId,
      current: widget.provider,
    );
    if (targets.isEmpty) return const SizedBox.shrink();
    final cs = Theme.of(context).colorScheme;
    final l = AppLocalizations.of(context);
    final resetAt = limit.resetAt?.toLocal();
    final locale = Localizations.localeOf(context).toString();
    return Material(
      key: const ValueKey('usage_limit_panel'),
      color: cs.surfaceContainerHighest,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 8, 4),
        child: Row(
          children: [
            Icon(Icons.hourglass_bottom, size: 18, color: cs.primary),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                resetAt == null
                    ? l.usageLimitReached
                    : l.usageLimitReachedUntil(
                        DateFormat.Md(locale).add_Hm().format(resetAt),
                      ),
                style: Theme.of(context).textTheme.labelMedium?.copyWith(
                  color: cs.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            TextButton.icon(
              key: const ValueKey('usage_limit_handoff_button'),
              onPressed: () => unawaited(
                handoffSessionFromScreen(
                  context,
                  sessionId: widget.sessionId,
                  source: widget.provider,
                ),
              ),
              icon: const Icon(Icons.swap_horiz, size: 18),
              label: Text(l.handoffConfirmAction),
            ),
          ],
        ),
      ),
    );
  }
}
