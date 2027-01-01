import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../../../services/bridge_service.dart';
import '../../chat_session/state/chat_session_cubit.dart';
import '../claude_trust_gate.dart';

/// The chat's notice that a session started without its project's settings.
/// It stays in the history, also after the settings were loaded.
class ClaudeUntrustedCard extends StatefulWidget {
  const ClaudeUntrustedCard({
    super.key,
    required this.notice,
    required this.textColor,
  });

  /// The Bridge's text, which names what was left out and, for a Bridge that
  /// the app cannot ask, the command that trusts the folder.
  final String notice;
  final Color textColor;

  @override
  State<ClaudeUntrustedCard> createState() => _ClaudeUntrustedCardState();
}

class _ClaudeUntrustedCardState extends State<ClaudeUntrustedCard> {
  bool _busy = false;

  /// What the review led to, once the project is trusted.
  String? _outcome;

  Future<void> _review(BridgeService bridge, ChatSessionCubit chat) async {
    setState(() => _busy = true);
    try {
      final outcome = await reviewRunningClaudeSession(
        context,
        bridge,
        sessionId: chat.sessionId,
        projectPath: chat.state.worktreePath ?? chat.state.projectPath ?? '.',
      );
      if (mounted && outcome != null) setState(() => _outcome = outcome);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final bridge = context.read<BridgeService?>();
    final chat = context.read<ChatSessionCubit?>();
    final canReview =
        bridge != null && chat != null && bridge.supportsClaudeProjectTrust;
    final style = TextStyle(color: widget.textColor, fontSize: 13);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.shield_outlined, size: 18, color: widget.textColor),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                l.claudeTrustNoticeTitle,
                style: style.copyWith(fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          _outcome ?? (canReview ? l.claudeTrustNoticeBody : widget.notice),
          style: style.copyWith(fontSize: 12),
        ),
        if (canReview && _outcome == null) ...[
          const SizedBox(height: 8),
          OutlinedButton(
            key: const ValueKey('claude_trust_review_button'),
            onPressed: _busy ? null : () => _review(bridge, chat),
            child: Text(l.claudeTrustReview),
          ),
        ],
      ],
    );
  }
}
