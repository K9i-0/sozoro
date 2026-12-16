import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../models/messages.dart';
import '../../services/bridge_service.dart';
import 'state/antigravity_permissions_cubit.dart';
import 'state/antigravity_permissions_state.dart';
import 'widgets/add_rule_dialog.dart';
import 'widgets/approval_history_tab.dart';
import 'widgets/saved_rules_tab.dart';

/// Opens the Antigravity shared permission rules manager.
///
/// Wide windows display a dialog; narrow windows push a full-screen page.
Future<void> showAntigravityPermissions(
  BuildContext context, {
  required BridgeService bridge,
  String? sessionId,
}) {
  Widget screen(BuildContext _) => BlocProvider(
    create: (_) =>
        AntigravityPermissionsCubit(bridge: bridge, sessionId: sessionId),
    child: AntigravityPermissionsScreen(sessionId: sessionId),
  );
  if (MediaQuery.sizeOf(context).width >= 720) {
    return showDialog<void>(
      context: context,
      useRootNavigator: true,
      builder: (context) => Dialog(
        clipBehavior: Clip.antiAlias,
        insetPadding: const EdgeInsets.symmetric(horizontal: 40, vertical: 32),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 620, maxHeight: 740),
          child: screen(context),
        ),
      ),
    );
  }
  return Navigator.of(
    context,
    rootNavigator: true,
  ).push(MaterialPageRoute<void>(fullscreenDialog: true, builder: screen));
}

class AntigravityPermissionsScreen extends StatelessWidget {
  final String? sessionId;
  final int initialTabIndex;

  const AntigravityPermissionsScreen({
    super.key,
    this.sessionId,
    this.initialTabIndex = 0,
  });

  Future<void> _openAddDialog(
    BuildContext context, {
    String initialRule = '',
    AntigravityPermissionListType initialList =
        AntigravityPermissionListType.allow,
    List<String> candidateRules = const [],
  }) async {
    final cubit = context.read<AntigravityPermissionsCubit>();
    final result = await showAddAntigravityRuleDialog(
      context,
      initialRule: initialRule,
      initialList: initialList,
      candidateRules: candidateRules,
    );
    if (result != null && context.mounted) {
      cubit.addRule(result.list, result.rule);
    }
  }

  Future<void> _confirmClearHistory(BuildContext context) async {
    final l = AppLocalizations.of(context);
    final cubit = context.read<AntigravityPermissionsCubit>();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l.antigravityPermissionsClearHistory),
        content: Text(l.antigravityPermissionsClearHistoryConfirm),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(l.antigravityPermissionsClearHistory),
          ),
        ],
      ),
    );
    if (confirmed == true && context.mounted) {
      cubit.clearHistory();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);

    return BlocConsumer<
      AntigravityPermissionsCubit,
      AntigravityPermissionsState
    >(
      listenWhen: (prev, next) =>
          prev.actionError != next.actionError ||
          prev.lastMutationSummary != next.lastMutationSummary,
      listener: (context, state) {
        final messenger = ScaffoldMessenger.maybeOf(context);
        if (messenger == null) return;
        if (state.actionError != null) {
          messenger.showSnackBar(SnackBar(content: Text(state.actionError!)));
          context.read<AntigravityPermissionsCubit>().clearActionFeedback();
        } else if (state.lastMutationSummary != null) {
          messenger.showSnackBar(
            SnackBar(
              content: Text(
                l.antigravityPermissionsRuleAdded(state.lastMutationSummary!),
              ),
            ),
          );
          context.read<AntigravityPermissionsCubit>().clearActionFeedback();
        }
      },
      builder: (context, state) {
        final unallowedCount = state.history
            .where((item) => !item.alreadyAllowed)
            .length;
        return DefaultTabController(
          length: 2,
          initialIndex: initialTabIndex.clamp(0, 1),
          child: Scaffold(
            appBar: AppBar(
              automaticallyImplyLeading: false,
              leading: IconButton(
                key: const ValueKey('antigravity_permissions_close_button'),
                onPressed: () => Navigator.of(context).pop(),
                tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                icon: const Icon(Icons.close),
              ),
              title: Text(
                l.antigravityPermissionsTitle,
                style: Theme.of(context).textTheme.titleMedium
                    ?.copyWith(fontWeight: FontWeight.w600),
              ),
              actions: [
                IconButton(
                  key: const ValueKey('antigravity_permissions_add_button'),
                  onPressed: state.loading || state.failure != null
                      ? null
                      : () => _openAddDialog(context),
                  tooltip: l.antigravityPermissionsAddRuleTitle,
                  icon: const Icon(Icons.add),
                ),
                IconButton(
                  key: const ValueKey('antigravity_permissions_refresh_button'),
                  onPressed: state.loading
                      ? null
                      : context.read<AntigravityPermissionsCubit>().load,
                  tooltip: MaterialLocalizations.of(context)
                      .refreshIndicatorSemanticLabel,
                  icon: const Icon(Icons.refresh),
                ),
              ],
              bottom: state.loading || state.failure != null
                  ? null
                  : TabBar(
                      tabs: [
                        Tab(
                          key: const ValueKey(
                            'antigravity_permissions_history_tab',
                          ),
                          text: unallowedCount > 0
                              ? '${l.antigravityPermissionsTabHistory} ($unallowedCount)'
                              : l.antigravityPermissionsTabHistory,
                        ),
                        Tab(
                          key: const ValueKey(
                            'antigravity_permissions_saved_tab',
                          ),
                          text:
                              '${l.antigravityPermissionsTabRules} (${state.permissions.totalCount})',
                        ),
                      ],
                    ),
            ),
            body: _AntigravityPermissionsBody(
              state: state,
              sessionId: sessionId,
              onRetry: context.read<AntigravityPermissionsCubit>().load,
              onQuickAllow: (item) =>
                  context.read<AntigravityPermissionsCubit>().addRule(
                    AntigravityPermissionListType.allow,
                    item.suggestedRule,
                  ),
              onCustomize: (item) => _openAddDialog(
                context,
                initialRule: item.suggestedRule,
                candidateRules: item.candidateRules,
              ),
              onDismiss: (item) => context
                  .read<AntigravityPermissionsCubit>()
                  .dismissHistory(item.id),
              onClearHistory: () => _confirmClearHistory(context),
              onRemoveRule: (list, rule) => context
                  .read<AntigravityPermissionsCubit>()
                  .removeRule(list, rule),
              onAddManual: (list) => _openAddDialog(context, initialList: list),
            ),
          ),
        );
      },
    );
  }
}

class _AntigravityPermissionsBody extends StatelessWidget {
  final AntigravityPermissionsState state;
  final String? sessionId;
  final VoidCallback onRetry;
  final ValueChanged<AntigravityApprovalHistoryItem> onQuickAllow;
  final ValueChanged<AntigravityApprovalHistoryItem> onCustomize;
  final ValueChanged<AntigravityApprovalHistoryItem> onDismiss;
  final VoidCallback onClearHistory;
  final void Function(AntigravityPermissionListType list, String rule)
  onRemoveRule;
  final ValueChanged<AntigravityPermissionListType> onAddManual;

  const _AntigravityPermissionsBody({
    required this.state,
    required this.sessionId,
    required this.onRetry,
    required this.onQuickAllow,
    required this.onCustomize,
    required this.onDismiss,
    required this.onClearHistory,
    required this.onRemoveRule,
    required this.onAddManual,
  });

  @override
  Widget build(BuildContext context) {
    if (state.loading) {
      return const Center(child: CircularProgressIndicator());
    }
    final failure = state.failure;
    if (failure != null) {
      return _AntigravityPermissionsError(
        failure: failure,
        message: state.failureMessage,
        onRetry: onRetry,
      );
    }
    return Column(
      children: [
        if (state.mutating) const LinearProgressIndicator(minHeight: 2),
        Expanded(
          child: TabBarView(
            children: [
              ApprovalHistoryTab(
                history: state.history,
                sessionId: sessionId,
                mutating: state.mutating,
                onQuickAllow: onQuickAllow,
                onCustomize: onCustomize,
                onDismiss: onDismiss,
                onClearAll: onClearHistory,
              ),
              SavedRulesTab(
                permissions: state.permissions,
                configPath: state.configPath,
                mutating: state.mutating,
                onRemove: onRemoveRule,
                onAddManual: onAddManual,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _AntigravityPermissionsError extends StatelessWidget {
  final AntigravityPermissionsFailure failure;
  final String message;
  final VoidCallback onRetry;

  const _AntigravityPermissionsError({
    required this.failure,
    required this.message,
    required this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final (icon, title, body) = switch (failure) {
      AntigravityPermissionsFailure.unsupported => (
        Icons.system_update_alt,
        l.githubErrorUnsupportedTitle,
        l.antigravityPermissionsUnsupportedBody,
      ),
      AntigravityPermissionsFailure.disconnected => (
        Icons.cloud_off,
        l.antigravityPermissionsErrorTitle,
        l.aiSettingsFilesDisconnectedBody,
      ),
      AntigravityPermissionsFailure.timeout => (
        Icons.cloud_off,
        l.antigravityPermissionsErrorTitle,
        l.githubErrorTimeoutBody,
      ),
      AntigravityPermissionsFailure.failed => (
        Icons.error_outline,
        l.antigravityPermissionsErrorTitle,
        message,
      ),
    };
    return Center(
      child: SingleChildScrollView(
        key: ValueKey('antigravity_permissions_error_${failure.name}'),
        padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 40, color: cs.onSurfaceVariant),
            const SizedBox(height: 12),
            Text(
              title,
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium,
            ),
            if (body.isNotEmpty) ...[
              const SizedBox(height: 8),
              SelectableText(
                body,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
              ),
            ],
            if (failure != AntigravityPermissionsFailure.unsupported) ...[
              const SizedBox(height: 16),
              FilledButton.tonal(
                key: const ValueKey('antigravity_permissions_retry_button'),
                onPressed: onRetry,
                child: Text(l.retry),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
