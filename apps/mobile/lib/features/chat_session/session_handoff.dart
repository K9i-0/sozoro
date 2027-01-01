import 'dart:convert';

import 'package:auto_route/auto_route.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../models/messages.dart';
import '../../models/new_session_tab.dart';
import '../../services/bridge_service.dart';
import '../session_list/services/session_start_defaults_store.dart';
import '../session_list/session_list_screen.dart';
import '../session_list/workspace_shell_screen.dart';
import '../settings/state/settings_cubit.dart';
import '../../widgets/app_toast.dart';
import '../../widgets/new_session_sheet.dart';

/// Session handoff: continue the task of a session in another agent.
/// The Bridge does the work (`handoff_session`); see docs/session-handoff.md.

/// Value of [handoffSessionMenuItem].
const handoffMenuValue = 'handoff';

/// Agents [current] can hand a session over to, in menu order.
///
/// They are the agents of the new session sheet ([visibleTabs]) other than
/// [current]. Empty when the Bridge predates handoff ([supportsHandoff]).
/// A session that spans several folders passes [takesExtraDirectories], and
/// is offered only to agents for which it holds.
List<Provider> handoffTargets({
  required Provider current,
  required bool supportsHandoff,
  required List<NewSessionTab> visibleTabs,
  bool Function(Provider provider)? takesExtraDirectories,
}) {
  if (!supportsHandoff) return const [];
  return visibleTabs
      .where((provider) => provider != current)
      .where((provider) => takesExtraDirectories?.call(provider) ?? true)
      .toList();
}

/// Agents the session [sessionId] of [current] can be handed over to now.
List<Provider> sessionHandoffTargets(
  BuildContext context, {
  required String sessionId,
  required Provider current,
}) {
  final bridge = context.read<BridgeService>();
  final settings = context.read<SettingsCubit>().state;
  final session = bridge.sessions.where((s) => s.id == sessionId).firstOrNull;
  final spansFolders =
      session != null &&
      (session.workspaceRootPaths.length > 1 ||
          session.codexAdditionalWritableRoots.isNotEmpty);
  return handoffTargets(
    current: current,
    supportsHandoff: bridge.supportsSessionHandoff,
    visibleTabs: settings.visibleSessionTabs(bridge.availableOptionalProviders),
    takesExtraDirectories: spansFolders
        ? (provider) => bridge.providerSupports(
            provider,
            ProviderFeature.extraDirectories,
          )
        : null,
  );
}

/// The handoff entry of a chat's overflow menu, or null when there is no
/// agent to hand the session over to. The dialog asks for the agent.
PopupMenuItem<String>? handoffSessionMenuItem(
  BuildContext context, {
  required String sessionId,
  required Provider current,
}) {
  final targets = sessionHandoffTargets(
    context,
    sessionId: sessionId,
    current: current,
  );
  if (targets.isEmpty) return null;
  return PopupMenuItem(
    key: const ValueKey('menu_handoff'),
    value: handoffMenuValue,
    child: ListTile(
      leading: const Icon(Icons.swap_horiz, size: 20),
      title: Text(AppLocalizations.of(context).handoffToOtherAgent),
      dense: true,
      contentPadding: EdgeInsets.zero,
    ),
  );
}

/// Ask how to hand over [sessionId] from [source], and request it.
/// The dialog starts with [instruction].
///
/// The Bridge answers with `session_created` carrying `handoff`; the chat
/// screen then opens the new session with [openHandoffSession].
Future<void> handoffSessionFromScreen(
  BuildContext context, {
  required String sessionId,
  required Provider source,
  String instruction = '',
}) async {
  final targets = sessionHandoffTargets(
    context,
    sessionId: sessionId,
    current: source,
  );
  if (targets.isEmpty) return;
  final bridge = context.read<BridgeService>();
  final session = bridge.sessions.where((s) => s.id == sessionId).firstOrNull;
  final canKeepSource = bridge.supportsHandoffKeepSource;
  final choice = await showHandoffDialog(
    context,
    source: source,
    targets: targets,
    instruction: instruction,
    canKeepSource: canKeepSource,
    keepSource: session?.usageLimit?.isActive(DateTime.now()) ?? false,
    hasQueuedMessage: canKeepSource && session?.queuedInput != null,
  );
  if (choice == null || !context.mounted) return;
  final target = choice.target;
  final start = await rememberedStartOptions(
    target,
    acpPermissionModes: acpStartPermissionModes(bridge, target),
    supportsAcpProviders: bridge.supportsAcpProviders,
  );
  if (!context.mounted) return;
  // The agent can be turned off, or its CLI removed, while the dialog is open.
  if (!checkSessionProviderAvailability(context, bridge, target)) return;
  // Without the capability the request would stop the session. It is also
  // gone while disconnected, when the request would wait and be sent later.
  if (choice.keepSource && !bridge.supportsHandoffKeepSource) {
    AppToast.of(context).show(AppLocalizations.of(context).reconnecting);
    return;
  }
  bridge.send(
    ClientMessage.handoffSession(
      sessionId,
      target: target,
      instruction: choice.instruction.trim(),
      start: start,
      keepSource: choice.keepSource,
    ),
  );
  final l = AppLocalizations.of(context);
  AppToast.of(context).show(l.handoffStarted(target.label));
}

/// The `start` message a new [target] session would be started with, from
/// the settings remembered for that agent (model, effort, permission mode).
/// Null when nothing is remembered; the Bridge then uses its own defaults.
///
/// The Bridge ignores the project, worktree and prompt in it.
Future<Map<String, dynamic>?> rememberedStartOptions(
  Provider target, {
  List<PermissionMode>? acpPermissionModes,
  bool supportsAcpProviders = false,
  SessionStartDefaultsStore store = const SessionStartDefaultsStore(),
}) async {
  final defaults = await store.loadFor(target);
  if (defaults == null || defaults.provider != target) return null;
  final message = sessionStartMessage(
    defaults,
    autoRename: false,
    acpPermissionModes: acpPermissionModes,
    supportsAcpProviders: supportsAcpProviders,
    requestId: '',
  );
  return jsonDecode(message.toJson()) as Map<String, dynamic>;
}

/// What the user chose in the handoff dialog.
typedef HandoffChoice = ({
  Provider target,
  bool keepSource,

  /// Empty to continue the task.
  String instruction,
});

/// Asks for the agent, the way to hand over and an instruction. Returns null
/// when the dialog was cancelled.
///
/// [canKeepSource] offers to leave the session open, chosen at first with
/// [keepSource].
Future<HandoffChoice?> showHandoffDialog(
  BuildContext context, {
  required Provider source,
  required List<Provider> targets,
  String instruction = '',
  bool canKeepSource = false,
  bool keepSource = false,
  bool hasQueuedMessage = false,
}) {
  return showDialog<HandoffChoice>(
    context: context,
    builder: (ctx) => _HandoffDialog(
      source: source,
      targets: targets,
      instruction: instruction,
      canKeepSource: canKeepSource,
      keepSource: canKeepSource && keepSource,
      hasQueuedMessage: hasQueuedMessage,
    ),
  );
}

class _HandoffDialog extends StatefulWidget {
  final Provider source;
  final List<Provider> targets;
  final String instruction;
  final bool canKeepSource;
  final bool keepSource;
  final bool hasQueuedMessage;

  const _HandoffDialog({
    required this.source,
    required this.targets,
    required this.instruction,
    required this.canKeepSource,
    required this.keepSource,
    required this.hasQueuedMessage,
  });

  @override
  State<_HandoffDialog> createState() => _HandoffDialogState();
}

class _HandoffDialogState extends State<_HandoffDialog> {
  late final _controller = TextEditingController(text: widget.instruction);
  late Provider? _target = widget.targets.length == 1
      ? widget.targets.single
      : null;
  late bool _keepSource = widget.keepSource;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final target = _target;
    final labelStyle = theme.textTheme.labelMedium;
    final noteStyle = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    return AlertDialog(
      key: const ValueKey('handoff_dialog'),
      title: Text(l.handoffToOtherAgent),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(l.handoffTargetLabel, style: labelStyle),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  for (final provider in widget.targets)
                    ChoiceChip(
                      key: ValueKey('handoff_target_${provider.value}'),
                      label: Text(provider.label),
                      selected: provider == target,
                      onSelected: (_) => setState(() => _target = provider),
                    ),
                ],
              ),
              const SizedBox(height: 16),
              if (widget.canKeepSource) ...[
                Text(l.handoffMethodLabel, style: labelStyle),
                RadioGroup<bool>(
                  groupValue: _keepSource,
                  onChanged: (value) =>
                      setState(() => _keepSource = value ?? _keepSource),
                  child: Column(
                    children: [
                      RadioListTile<bool>(
                        key: const ValueKey('handoff_with_note'),
                        value: false,
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(l.handoffWithNote),
                        subtitle: Text(
                          l.handoffWithNoteBody(widget.source.label),
                        ),
                      ),
                      RadioListTile<bool>(
                        key: const ValueKey('handoff_keep_source'),
                        value: true,
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(l.handoffKeepSource),
                        subtitle: Text(l.handoffKeepSourceBody),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
              ] else ...[
                Text(
                  l.handoffWithNoteBody(widget.source.label),
                  style: noteStyle,
                ),
                const SizedBox(height: 4),
              ],
              Text(
                [
                  l.handoffSameDirectory,
                  if (widget.hasQueuedMessage) l.handoffQueuedMessage,
                ].join('\n'),
                style: noteStyle,
              ),
              const SizedBox(height: 16),
              Text(l.handoffInstructionLabel, style: labelStyle),
              const SizedBox(height: 6),
              TextField(
                key: const ValueKey('handoff_instruction_field'),
                controller: _controller,
                minLines: 1,
                maxLines: 4,
                textInputAction: TextInputAction.newline,
                decoration: InputDecoration(hintText: l.handoffInstructionHint),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l.cancel),
        ),
        FilledButton(
          key: const ValueKey('handoff_confirm_button'),
          onPressed: target == null
              ? null
              : () => Navigator.pop(context, (
                  target: target,
                  keepSource: _keepSource,
                  instruction: _controller.text,
                )),
          child: Text(l.handoffConfirmAction),
        ),
      ],
    );
  }
}

/// Replace the chat of the source session with the session that
/// continues it. The provider differs, so the screen itself is replaced
/// rather than switched in place.
///
/// [hostedByShell] is true when the chat is a pane of the workspace shell
/// and false when it is a route of its own.
void openHandoffSession(
  BuildContext context,
  SystemMessage msg, {
  required bool hostedByShell,
}) {
  final sessionId = msg.sessionId;
  if (sessionId == null) return;
  final provider = Provider.fromValue(msg.provider);
  final shell = WorkspaceShellScreen.maybeOf(context);
  if (hostedByShell && shell != null) {
    shell.selectSession(
      WorkspaceSessionSelection(
        sessionId: sessionId,
        projectPath: msg.projectPath,
        workspace: msg.workspace,
        gitBranch: msg.worktreeBranch,
        worktreePath: msg.worktreePath,
        provider: provider,
        permissionMode: msg.permissionMode,
        sandboxMode: msg.sandboxMode,
        approvalPolicy: msg.approvalPolicy,
        approvalsReviewer: msg.approvalsReviewer,
      ),
    );
    return;
  }
  context.router.replace(
    chatRouteForProvider(
      provider,
      sessionId: sessionId,
      projectPath: msg.projectPath,
      workspace: msg.workspace,
      gitBranch: msg.worktreeBranch,
      worktreePath: msg.worktreePath,
      permissionMode: msg.permissionMode,
      sandboxMode: msg.sandboxMode,
      approvalPolicy: msg.approvalPolicy,
      approvalsReviewer: msg.approvalsReviewer,
    ),
  );
}
