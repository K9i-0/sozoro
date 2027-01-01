import 'package:flutter/foundation.dart' show kIsWeb;

import '../../widgets/shortcut_tooltip.dart';

import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../constants/app_constants.dart';
import '../bots/bot_list.dart';
import '../bots/bot_tabs.dart';
import '../bots/state/bot_cubit.dart';
import '../../l10n/app_localizations.dart';
import '../../utils/network_endpoint.dart';
import '../../utils/platform_helper.dart';

import '../../models/claude_project_trust.dart';
import '../../models/messages.dart';
import '../../models/machine.dart';
import '../../models/offline_pending_action.dart';
import '../../models/protocol_version.dart';
import '../../models/usage_summary_items.dart';
import '../../providers/bridge_cubits.dart';
import '../../providers/machine_manager_cubit.dart';
import '../../providers/unseen_sessions_cubit.dart';
import '../../router/app_router.dart';
import '../../services/app_update_service.dart';
import '../../services/bridge_endpoint_probe.dart';
import '../../services/pairing/bridge_key_proof.dart';
import '../../services/bridge_service.dart';
import '../../services/hidden_projects_store.dart';
import '../../services/machine_manager_service.dart'
    show SavedMachineChangeRefused;
import '../../services/draft_service.dart';
import '../../services/connect_deep_link_scope.dart';
import '../../services/connection_url_parser.dart';
import '../../services/platform_environment_service.dart';
import '../../services/ssh_bridge_tunnel_service.dart';
import '../../services/ssh_host_keys.dart';
import '../../widgets/workspace_pane_chrome.dart';
import '../../widgets/adaptive_context_menu.dart';
import '../../theme/provider_style.dart';
import '../../widgets/new_session_sheet.dart';
import '../../widgets/rename_session_dialog.dart';
import '../../widgets/session_visual_status.dart';
import '../../widgets/soft_keyboard_dismissal.dart';
import '../chat_session/widgets/reconnect_banner.dart'
    show kReconnectIndicatorDelay;
import '../settings/state/settings_cubit.dart';
import '../settings/state/settings_state.dart';
import '../../widgets/duo/duo_control_strip.dart';
import 'services/clipboard_connect_helper.dart';
import '../claude_trust/claude_trust_gate.dart';
import 'services/codex_project_profile_store.dart';
import 'state/archive_request_tracker.dart';
import 'state/session_list_cubit.dart';
import 'widgets/worker_visibility.dart';
import 'state/session_list_state.dart';
import 'services/session_start_defaults_store.dart';
import 'widgets/connect_form.dart';
import 'widgets/bridge_pairing_dialog.dart';
import 'widgets/external_connection_dialog.dart';
import 'widgets/home_content.dart';
import 'widgets/machine_edit_sheet.dart';
import 'widgets/machine_quick_connect_sheet.dart';
import 'widgets/session_list_app_bar.dart';
import 'widgets/usage_summary.dart';
import 'widgets/session_list_loading_view.dart';
import 'widgets/ssh_host_key_dialog.dart';
import 'workspace_shell_screen.dart';

export 'services/session_resume_coordinator.dart'
    show CodexRecentResumeSettings, factualCodexResumeSettings;

import 'services/session_resume_coordinator.dart';
import '../../models/logo_style.dart';
import '../../utils/bridge_link_kind.dart';
import '../../widgets/app_toast.dart';

// ---- Testable helpers (top-level) ----

bool _sessionIsActiveOrHasBackground(SessionInfo session) {
  final visualStatus = session.visualStatus;
  return visualStatus.primary != SessionPrimaryStatus.ready ||
      session.backgroundTaskCount > 0 ||
      session.backgroundAgentCount > 0;
}

/// Whether stopping [session] should ask for user confirmation first.
///
/// Confirmation is requested when the session is actively working or waiting
/// for user input, when background tasks/agents are still running, or when
/// any descendant worker is active.
bool sessionNeedsStopConfirmation(
  SessionInfo session, {
  Iterable<SessionInfo> descendantWorkers = const [],
}) {
  if (_sessionIsActiveOrHasBackground(session)) return true;
  return descendantWorkers.any(_sessionIsActiveOrHasBackground);
}

/// Project name → session count, preserving first-seen order.
Map<String, int> projectCounts(List<RecentSession> sessions) {
  final counts = <String, int>{};
  for (final s in sessions) {
    counts[s.projectName] = (counts[s.projectName] ?? 0) + 1;
  }
  return counts;
}

/// Filter sessions by project name (null = no filter).
List<RecentSession> filterByProject(
  List<RecentSession> sessions,
  String? projectName,
) {
  if (projectName == null) return sessions;
  return sessions.where((s) => s.projectName == projectName).toList();
}

/// Unique project paths in first-seen order.
List<({String path, String name})> recentProjects(
  List<RecentSession> sessions,
) {
  final seen = <String>{};
  final result = <({String path, String name})>[];
  for (final s in sessions) {
    if (seen.add(s.projectPath)) {
      result.add((path: s.projectPath, name: s.projectName));
    }
  }
  return result;
}

Future<Machine?> findAutoConnectMachine(
  MachineManagerCubit? cubit,
  Uri uri, {
  Duration loadTimeout = const Duration(seconds: 3),
}) async {
  if (cubit == null) return null;
  await cubit.waitUntilLoaded(timeout: loadTimeout);
  return cubit.findByHostPort(uri.host, uri.hasPort ? uri.port : 8765);
}

/// Shorten absolute path by replacing $HOME with ~.
String shortenPath(String path) {
  final home = getHomeDirectory();
  if (home.isNotEmpty && path.startsWith(home)) {
    return '~${path.substring(home.length)}';
  }
  return path;
}

/// Claude and Antigravity title their own sessions. For the others the Bridge
/// asks for a name, which one setting turns off.
bool autoRenameForProvider(SettingsState settings, Provider provider) =>
    (provider == Provider.codex || provider == Provider.copilot) &&
    settings.autoRenameCodexSessions;

/// The model to resume a stored session on after its settings were edited.
/// The thinking level goes in the id, which every Bridge applies on resume.
/// Null for Copilot: the sheet does not offer its model, so it must stay.
@visibleForTesting
String? acpResumeModel(BridgeService bridge, NewSessionParams edited) {
  final model = edited.acpModel;
  if (model == null || edited.provider == Provider.copilot) return null;
  final catalog = bridge.providerCatalog(edited.provider);
  return catalog?.fullModelId(model, edited.acpThoughtLevel) ?? model;
}

/// Only use a mode the optional provider and its account support.
PermissionMode? _acpStartMode(
  NewSessionParams params,
  List<PermissionMode>? available,
) {
  if (!params.provider.supportsPermissionMode) return null;
  if (params.provider == Provider.antigravity) {
    return antigravityStartPermissionMode(
      params.permissionMode,
      available: available,
    );
  }
  // The modes are unknown while disconnected. Send the chosen one then, so
  // that a queued start does not run in a looser mode; the Bridge checks it.
  return available == null || available.contains(params.permissionMode)
      ? params.permissionMode
      : null;
}

ClientMessage _optionalCliStartMessage(
  NewSessionParams params, {
  String? initialPrompt,
  String? projectName,
  List<PermissionMode>? permissionModes,
  required bool autoRename,
  required bool supportsAcpProviders,
  required String requestId,
}) {
  final message = ClientMessage.start(
    params.projectPath,
    initialPrompt: initialPrompt?.isNotEmpty == true ? initialPrompt : null,
    projectId: params.projectId,
    projectName: projectName,
    workspaceKind: params.workspaceKind,
    permissionMode: _acpStartMode(params, permissionModes)?.value,
    model: params.acpModel,
    thoughtLevel: params.acpThoughtLevel,
    additionalWritableRoots: params.additionalWritableRoots.isEmpty
        ? null
        : params.additionalWritableRoots,
    useWorktree: params.useWorktree ? true : null,
    worktreeBranch: params.worktreeBranch,
    existingWorktreePath: params.existingWorktreePath,
    provider: params.provider.value,
    // Antigravity titles its own sessions.
    autoRename: autoRename && params.provider == Provider.copilot ? true : null,
    requestId: requestId,
  );
  return supportsAcpProviders ? message : message.forLegacyAntigravityStart();
}

/// `start` for a new session with [result], for any provider.
///
/// [acpPermissionModes] is the current account's list from the Bridge.
/// Older callers may still pass [antigravityPermissionModes].
ClientMessage sessionStartMessage(
  NewSessionParams result, {
  String? initialPrompt,
  String? projectName,
  required bool autoRename,
  bool supportsAcpProviders = false,
  List<PermissionMode>? acpPermissionModes,
  List<PermissionMode>? antigravityPermissionModes,
  required String requestId,
}) {
  final useCodexProfile =
      result.provider == Provider.codex &&
      (result.codexProfile?.isNotEmpty ?? false);
  final useCodexCustomPermissions =
      result.provider == Provider.codex &&
      (useCodexProfile ||
          result.codexPermissionsMode == CodexPermissionsMode.custom);
  return result.provider.isOptional
      ? _optionalCliStartMessage(
          result,
          initialPrompt: initialPrompt,
          projectName: projectName,
          autoRename: autoRename,
          supportsAcpProviders: supportsAcpProviders,
          permissionModes:
              acpPermissionModes ??
              (result.provider == Provider.antigravity
                  ? antigravityPermissionModes
                  : null),
          requestId: requestId,
        )
      : ClientMessage.start(
          result.projectPath,
          initialPrompt: initialPrompt?.isNotEmpty == true
              ? initialPrompt
              : null,
          projectId: result.projectId,
          projectName: projectName,
          workspaceKind: result.workspaceKind,
          permissionMode: result.provider == Provider.codex && useCodexProfile
              ? null
              : result.permissionMode.value,
          executionMode: result.provider == Provider.codex && useCodexProfile
              ? null
              : result.executionMode.value,
          approvalPolicy: result.provider == Provider.codex
              ? (useCodexCustomPermissions
                    ? null
                    : result.codexApprovalPolicy.value)
              : null,
          approvalsReviewer: result.provider == Provider.codex
              ? (useCodexCustomPermissions
                    ? null
                    : result.codexApprovalsReviewer)
              : null,
          codexPermissionsMode: result.provider == Provider.codex
              ? (useCodexCustomPermissions
                    ? CodexPermissionsMode.custom.value
                    : result.codexPermissionsMode.value)
              : null,
          planMode: result.provider == Provider.codex && useCodexProfile
              ? null
              : result.planMode,
          effort: result.provider == Provider.claude
              ? result.claudeEffort?.value
              : null,
          claudeFastMode: result.provider == Provider.claude
              ? result.claudeFastMode
              : null,
          claudeUltracode: result.provider == Provider.claude
              ? result.claudeUltracode
              : null,
          maxTurns: result.provider == Provider.claude
              ? result.claudeMaxTurns
              : null,
          maxBudgetUsd: result.provider == Provider.claude
              ? result.claudeMaxBudgetUsd
              : null,
          fallbackModel: result.provider == Provider.claude
              ? result.claudeFallbackModel
              : null,
          // --fork-session applies to resume/continue only.
          forkSession: null,
          persistSession: result.provider == Provider.claude
              ? result.claudePersistSession
              : null,
          useWorktree: result.useWorktree ? true : null,
          worktreeBranch: result.worktreeBranch,
          existingWorktreePath: result.existingWorktreePath,
          provider: result.provider.value,
          profile: result.provider == Provider.codex
              ? result.codexProfile
              : null,
          model: result.provider == Provider.claude
              ? result.claudeModel
              : (useCodexProfile ? null : result.model),
          sandboxMode:
              result.provider == Provider.codex && useCodexCustomPermissions
              ? null
              : result.sandboxMode?.value,
          modelReasoningEffort:
              result.provider == Provider.codex && useCodexProfile
              ? null
              : result.modelReasoningEffort?.value,
          serviceTier: result.provider == Provider.codex
              ? result.codexSpeed.value
              : null,
          networkAccessEnabled:
              result.provider == Provider.codex && useCodexCustomPermissions
              ? null
              : result.networkAccessEnabled,
          webSearchMode: result.provider == Provider.codex && useCodexProfile
              ? null
              : result.webSearchMode?.value,
          additionalWritableRoots:
              result.provider == Provider.claude ||
                  result.projectId != null ||
                  !useCodexCustomPermissions
              ? result.additionalWritableRoots
              : null,
          autoRename: autoRename,
          requestId: requestId,
        );
}

List<PermissionMode>? acpStartPermissionModes(
  BridgeService bridge,
  Provider provider,
) {
  if (!provider.isOptional || !provider.supportsPermissionMode) return null;
  final catalog = bridge.providerCatalog(provider);
  if (catalog != null) return catalog.permissionModesFor(provider);
  // Antigravity validates the requested mode at startup on catalog-capable
  // Bridges. Older Bridges only support the safe fixed set.
  return provider == Provider.antigravity &&
          bridge.supportsProviderCatalog(provider)
      ? PermissionMode.values
      : null;
}

/// Route of the chat screen for a session of [provider].
///
/// Older Bridges only ran Claude. Keep that fallback for a missing provider,
/// and carry the actual provider through the shared chat route.
PageRouteInfo<dynamic> chatRouteForProvider(
  Provider? provider, {
  required String sessionId,
  String? projectPath,
  SessionWorkspaceInfo? workspace,
  String? gitBranch,
  String? worktreePath,
  bool isPending = false,
  String? permissionMode,
  String? sandboxMode,
  String? approvalPolicy,
  String? approvalsReviewer,
  ValueNotifier<SystemMessage?>? pendingSessionCreated,
}) => switch ((provider ?? Provider.claude).sessionScreen) {
  ProviderSessionScreen.generic => ClaudeSessionRoute(
    sessionId: sessionId,
    provider: provider ?? Provider.claude,
    projectPath: projectPath,
    workspace: workspace,
    gitBranch: gitBranch,
    worktreePath: worktreePath,
    isPending: isPending,
    initialPermissionMode: permissionMode,
    initialSandboxMode: sandboxMode,
    pendingSessionCreated: pendingSessionCreated,
  ),
  ProviderSessionScreen.codex => CodexSessionRoute(
    sessionId: sessionId,
    projectPath: projectPath,
    workspace: workspace,
    gitBranch: gitBranch,
    worktreePath: worktreePath,
    isPending: isPending,
    initialSandboxMode: sandboxMode,
    initialPermissionMode: permissionMode,
    initialApprovalPolicy: approvalPolicy,
    initialApprovalsReviewer: approvalsReviewer,
    pendingSessionCreated: pendingSessionCreated,
  ),
};

/// Quote a shell argument so it can be pasted safely into POSIX shells.
String shellQuote(String value) {
  return "'${value.replaceAll("'", r"'\''")}'";
}

/// Only legacy sessions with no provider field implicitly belong to Claude.
Provider? _recentProvider(RecentSession session) => session.provider == null
    ? Provider.claude
    : Provider.fromValue(session.provider);

/// Build a provider-specific CLI resume command for handoff to another machine.
/// Uses resumeCwd (worktree path) when available so the CLI finds the session
/// in the correct project slug directory.
String? buildResumeCommand(RecentSession session) {
  final cwd = (session.resumeCwd?.isNotEmpty ?? false)
      ? session.resumeCwd!
      : session.projectPath;
  final provider = _recentProvider(session);

  String resumeCommand;
  final additionalRoots = (session.workspace?.rootPaths ?? const <String>[])
      .skip(1)
      .where((root) => root.isNotEmpty && root != cwd)
      .toList();
  if (provider != null && provider.resumeArgument != null) {
    resumeCommand =
        '${provider.executable} ${provider.resumeArgument} ${shellQuote(session.sessionId)}';
  } else if (provider == Provider.codex) {
    final addDirs = additionalRoots
        .map((root) => '--add-dir ${shellQuote(root)}')
        .join(' ');
    resumeCommand = [
      'codex',
      if (addDirs.isNotEmpty) addDirs,
      'resume ${shellQuote(session.sessionId)}',
    ].join(' ');
  } else if (provider == Provider.claude) {
    final buf = StringBuffer(
      'claude --resume ${shellQuote(session.sessionId)}',
    );
    final pm = session.effectivePermissionMode;
    for (final root in additionalRoots) {
      buf.write(' --add-dir ${shellQuote(root)}');
    }
    if (pm == PermissionMode.bypassPermissions.value) {
      buf.write(' --dangerously-skip-permissions');
    } else if (pm == PermissionMode.auto.value) {
      buf.write(' --permission-mode auto');
    } else if (pm == PermissionMode.acceptEdits.value) {
      buf.write(' --permission-mode acceptEdits');
    } else if (pm == PermissionMode.plan.value) {
      buf.write(' --permission-mode plan');
    }
    resumeCommand = buf.toString();
  } else {
    return null;
  }

  return 'cd ${shellQuote(cwd)} && $resumeCommand';
}

/// Filter sessions by text query (matches name, firstPrompt, lastPrompt and summary).
List<RecentSession> filterByQuery(List<RecentSession> sessions, String query) {
  if (query.isEmpty) return sessions;
  final q = query.toLowerCase();
  return sessions.where((s) {
    return (s.name?.toLowerCase().contains(q) ?? false) ||
        s.firstPrompt.toLowerCase().contains(q) ||
        (s.lastPrompt?.toLowerCase().contains(q) ?? false) ||
        (s.summary?.toLowerCase().contains(q) ?? false);
  }).toList();
}

List<RecentSession> preserveFactualRecentSessions(
  List<RecentSession> sessions,
) => sessions;

NewSessionParams? mergeCodexDefaultsIntoInitialSessionDefaults(
  NewSessionParams? defaults,
  NewSessionParams? codexDefaults,
) {
  if (defaults == null) return codexDefaults;
  if (defaults.provider == Provider.codex || codexDefaults == null) {
    return defaults;
  }
  return defaults.copyWith(
    codexApprovalPolicy: codexDefaults.codexApprovalPolicy,
    codexPermissionsMode: codexDefaults.codexPermissionsMode,
    codexAutoReviewEnabled: codexDefaults.codexAutoReviewEnabled,
    codexApprovalPolicyOverridden: codexDefaults.codexApprovalPolicyOverridden,
    codexAutoReviewOverridden: codexDefaults.codexAutoReviewOverridden,
  );
}

/// Decides how a `session_created` message affects a pending Claude start.
///
/// Returns `matched: false` for messages that belong to other sessions (other
/// clients, Codex, restarts of unrelated projects), so the pending start keeps
/// waiting for its own message. A matched message only yields [corrected]
/// defaults when the Bridge explicitly reports that Auto fell back to another
/// mode; a missing `permissionMode` means "unknown" and keeps the defaults.
({bool matched, NewSessionParams? corrected}) claudeDefaultsCorrectionFor(
  NewSessionParams pending,
  SystemMessage msg,
) {
  const unmatched = (matched: false, corrected: null);
  if (pending.provider != Provider.claude ||
      msg.subtype != 'session_created' ||
      msg.provider != Provider.claude.value ||
      msg.projectPath != pending.projectPath) {
    return unmatched;
  }
  const noChange = (matched: true, corrected: null);
  if (pending.permissionMode != PermissionMode.auto) return noChange;
  final actualMode = permissionModeFromRaw(msg.permissionMode);
  if (actualMode == null || actualMode == PermissionMode.auto) return noChange;
  return (
    matched: true,
    corrected: pending.copyWith(claudePermissionMode: actualMode),
  );
}

// ---- Screen ----

class SessionListScreen extends StatefulWidget {
  final ValueNotifier<ConnectionParams?>? deepLinkNotifier;

  /// Pre-populated sessions for UI testing (skips bridge connection).
  final List<RecentSession>? debugRecentSessions;
  final bool embedded;
  final ValueChanged<WorkspaceSessionSelection>? onSelectWorkspaceSession;

  /// Whether another pane fully covers this list (compact workspace with a
  /// chat or tool pane in front).
  ///
  /// While obscured, data changes do not rebuild the list content: the
  /// previously built subtree is reused as-is, and the first build after the
  /// list becomes visible again picks up the current state. Listeners and
  /// subscriptions (unseen tracking, connection handling, bridge messages)
  /// keep running regardless.
  final bool obscured;

  /// Optional clipboard reader override for testing Universal Clipboard connect.
  final ClipboardTextReader? clipboardReader;

  const SessionListScreen({
    super.key,
    this.deepLinkNotifier,
    this.debugRecentSessions,
    this.embedded = false,
    this.onSelectWorkspaceSession,
    this.obscured = false,
    this.clipboardReader,
  });

  @override
  State<SessionListScreen> createState() => _SessionListScreenState();
}

class _SessionListScreenState extends State<SessionListScreen>
    with WidgetsBindingObserver {
  bool _isAutoConnecting = false;

  /// Connect deep-link source: the constructor argument when provided,
  /// otherwise the app-level notifier from [ConnectDeepLinkScope].
  ValueNotifier<ConnectionParams?>? _deepLinkNotifier;

  /// Completes when the connection parameters from outside the app that are
  /// being handled now are done with. Later ones wait for it, so that their
  /// confirmation cannot appear under a tap meant for an open one.
  Future<void> _externalConnection = Future.value();

  /// Key to access HomeContent state for programmatic search (Cmd+K).
  final _homeContentKey = GlobalKey<HomeContentState>();

  // Debug screen: 5 consecutive taps on title
  int _debugTapCount = 0;
  DateTime? _lastDebugTapTime;

  // Cache for resume navigation
  String? _pendingResumeProjectPath;
  String? _pendingResumeGitBranch;
  SessionWorkspaceInfo? _pendingResumeWorkspace;
  String? _pendingResumeSessionId;
  String? _pendingResumeRequestId;
  bool _confirmingClaudeTrust = false;
  String? _failedResumeSessionId;
  String? _failedResumeRequestId;
  NewSessionParams? _pendingClaudeDefaultsCorrection;

  // Flag: already navigated to chat for pending session creation
  bool _pendingNavigation = false;

  // Notifier for session_created that fires before chat screen listens.
  // When session_created arrives while _pendingNavigation is true,
  // we store the message here so the chat screen can replay it.
  final _pendingSessionCreated = ValueNotifier<SystemMessage?>(null);

  // Only subscription that remains: session_created navigation
  StreamSubscription<ServerMessage>? _messageSub;
  late final ArchiveRequestTracker _archiveRequests;

  // macOS app update
  AppUpdateInfo? _appUpdateInfo;
  bool _showMacOSNativeAppBanner = false;

  // Unseen session tracking
  final _unseenCubit = UnseenSessionsCubit();
  StreamSubscription<List<SessionInfo>>? _activeSessionsSub;
  StreamSubscription<Provider>? _providerAvailabilitySub;

  // Last built list content, reused while [SessionListScreen.obscured] so
  // data changes behind a covering chat do not rebuild the whole list.
  Widget? _lastVisibleBody;
  Widget? _lastVisibleHomeContent;
  WorkspaceShellScreenState? _attachedShell;
  Timer? _reconnectingIndicatorTimer;
  bool _showReconnectingIndicator = false;

  static const _prefKeyUrl = 'bridge_url';
  static const _prefKeyMacOSNativeAppBannerDismissed =
      'macos_native_app_banner.dismissed';
  static const _codexProjectProfileStore = CodexProjectProfileStore();
  static const _sessionStartDefaultsStore = SessionStartDefaultsStore();

  @override
  void initState() {
    super.initState();
    _archiveRequests = ArchiveRequestTracker(
      timeout: const Duration(seconds: 20),
      onTimeout: _handleArchiveTimeout,
    );
    WidgetsBinding.instance.addObserver(this);
    // session_created navigation (the only manual subscription)
    final bridge = context.read<BridgeService>();
    if (widget.debugRecentSessions == null) {
      final connectionCubit = context.read<ConnectionCubit?>();
      if (connectionCubit != null) {
        _syncReconnectingIndicator(connectionCubit.state, notify: false);
      }
    }
    if (bridge.isConnected && bridge.lastUsageResult == null) {
      bridge.requestUsage();
    }
    _usageTimer = Timer.periodic(const Duration(minutes: 5), (_) {
      if (_wasBackgrounded) return;
      final currentBridge = context.read<BridgeService>();
      if (currentBridge.isConnected) currentBridge.requestUsage();
    });
    // Optional CLI filters can change after the initial connection.
    _providerAvailabilitySub = bridge.providerAvailabilityChanged.listen((_) {
      if (mounted) setState(() {});
    });
    _messageSub = bridge.messages.listen((msg) {
      if (!mounted) return;
      if (msg is SystemMessage && msg.subtype == 'session_created') {
        unawaited(_syncPendingClaudeDefaultsWithSessionCreated(msg));
        bridge.requestSessionList();
        final matchesPendingResume = _matchesPendingResumeSuccess(msg);
        // Clear-context recreation and session restarts (permission mode /
        // sandbox mode / rewind) are handled inside the active chat screen.
        // Navigating from the hidden session list stacks a second chat route.
        if (msg.clearContext ||
            (!matchesPendingResume &&
                (msg.sourceSessionId != null || msg.resumeRequestId != null))) {
          return;
        }
        if (msg.sessionId != null) {
          // Mark the newly created session as seen so it doesn't
          // appear as unseen when the user returns to the list.
          _unseenCubit.markSeen(msg.sessionId!);
          if (_pendingNavigation) {
            // Chat screen may not have its listener yet — store for replay.
            _pendingNavigation = false;
            _pendingSessionCreated.value = msg;
          } else {
            // A directly linked pending page owns its resolution as well. The
            // always-mounted list must not replace that page on the same event.
            final shell = WorkspaceShellScreen.maybeOf(context);
            final pending = shell?.selectedSession;
            final ownedByPendingPage =
                pending?.isPending == true &&
                shell?.liveSessionId == pending?.sessionId &&
                (msg.requestId == null ||
                    msg.requestId == pending!.sessionId) &&
                (pending!.projectPath == null ||
                    msg.projectPath == null ||
                    pending.projectPath == msg.projectPath);
            if (ownedByPendingPage) return;
            _navigateToChat(
              msg.sessionId!,
              projectPath: msg.projectPath ?? _pendingResumeProjectPath,
              workspace: msg.workspace ?? _pendingResumeWorkspace,
              gitBranch: _pendingResumeGitBranch,
              worktreePath: msg.worktreePath,
              provider: Provider.fromValue(msg.provider),
              permissionMode: msg.permissionMode,
              sandboxMode: msg.sandboxMode,
              approvalPolicy: msg.approvalPolicy,
              approvalsReviewer: msg.approvalsReviewer,
            );
          }
          _clearPendingResumeState();
          _clearFailedResumeCorrelation();
        }
        return;
      }

      if (msg is ErrorMessage &&
          _pendingClaudeDefaultsCorrection != null &&
          (msg.message.startsWith('Failed to start session:') ||
              msg.message.startsWith(
                'Failed to load Claude session history:',
              ))) {
        _pendingClaudeDefaultsCorrection = null;
        _clearPendingResumeState();
        _clearFailedResumeCorrelation();
        _pendingNavigation = false;
      }

      if (msg is SystemMessage &&
          msg.subtype == 'session_resume_failed' &&
          _matchesPendingResumeFailure(msg)) {
        _failedResumeSessionId = msg.sourceSessionId;
        _failedResumeRequestId = msg.resumeRequestId;
        _clearPendingResumeState();
        return;
      }

      if (msg is ErrorMessage && _matchesFailedResumeError(msg)) {
        _clearFailedResumeCorrelation();
        if (mounted) {
          // A rejected resume never opens a chat screen, so this list is the
          // only place that can tell the user why the tap did nothing.
          final l = AppLocalizations.of(context);
          final text = switch (msg.errorCode) {
            'codex_thread_writer_conflict' => l.codexWriterConflictGuidance,
            'path_not_allowed' => l.resumePathNotAllowed(msg.path ?? ''),
            _ => msg.message,
          };
          AppToast.of(context).show(text);
        }
        return;
      }

      if (msg is ArchiveResultMessage) {
        if (_archiveRequests.complete(msg.sessionId) && mounted) {
          setState(() {});
        }
        if (!mounted) return;
        final l = AppLocalizations.of(context);
        final text = msg.success
            ? l.sessionArchived
            : (msg.error?.isNotEmpty == true
                  ? l.archiveFailedWithError(msg.error!)
                  : l.archiveFailed);
        AppToast.of(context).show(text);
      }
    });
    _deepLinkNotifier =
        widget.deepLinkNotifier ?? ConnectDeepLinkScope.maybeOf(context);
    _deepLinkNotifier?.addListener(_onDeepLink);
    if (_deepLinkNotifier?.value != null) {
      // A link arrived before this screen subscribed (e.g. cold start).
      // It is handled before auto-connecting to the saved URL, which is
      // resumed if the user declines the link.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _onDeepLink(resumeAutoConnectIfDeclined: true);
      });
    } else {
      _loadPreferencesAndAutoConnect();
    }

    // Feed active session updates to the unseen tracker.
    final activeCubit = context.read<ActiveSessionsCubit>();
    _unseenCubit.updateSessions(activeCubit.state);
    _activeSessionsSub = activeCubit.stream.listen(_unseenCubit.updateSessions);
    unawaited(_loadMacOSNativeAppBannerState());
    _checkAppUpdate();
  }

  Future<void> _loadMacOSNativeAppBannerState() async {
    final isIOSAppOnMac = await PlatformEnvironmentService.instance
        .isIOSAppOnMac();
    if (!isIOSAppOnMac) return;

    final prefs = await SharedPreferences.getInstance();
    final dismissed =
        prefs.getBool(_prefKeyMacOSNativeAppBannerDismissed) ?? false;
    if (!mounted || dismissed) return;
    setState(() => _showMacOSNativeAppBanner = true);
  }

  Future<void> _checkAppUpdate() async {
    final update = await AppUpdateService.instance.checkForUpdate();
    if (update != null &&
        !AppUpdateService.instance.isDismissedByUser &&
        mounted) {
      setState(() => _appUpdateInfo = update);
    }
  }

  void _dismissAppUpdate() {
    AppUpdateService.instance.dismissUpdate();
    setState(() => _appUpdateInfo = null);
  }

  Future<void> _dismissMacOSNativeAppBanner() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefKeyMacOSNativeAppBannerDismissed, true);
    if (!mounted) return;
    setState(() => _showMacOSNativeAppBanner = false);
  }

  void _onDeepLink({bool resumeAutoConnectIfDeclined = false}) {
    final params = _deepLinkNotifier?.value;
    if (params == null) return;
    // Reset notifier to avoid re-triggering
    _deepLinkNotifier?.value = null;
    unawaited(
      _connectFromParams(
        params,
        resumeAutoConnectIfDeclined: resumeAutoConnectIfDeclined,
      ),
    );
  }

  /// Entry point for connection parameters that were not typed into this
  /// screen: deep links, scanned QR codes, copied or pasted links and the
  /// Local Bridge screen. Only the last is acted on without asking.
  ///
  /// [addedByHand] marks an address pasted into the add-machine sheet. Like
  /// one typed there it may be a bare `host[:port]`, and what it adds is kept
  /// as a favorite.
  Future<void> _connectFromParams(
    ConnectionParams params, {
    bool resumeAutoConnectIfDeclined = false,
    bool addedByHand = false,
  }) async {
    if (params.origin == ConnectionParamsOrigin.inApp) {
      await _connectWithParams(params.serverUrl, params.token);
      return;
    }
    // One at a time: wait until the parameters before these are done with.
    final previous = _externalConnection;
    final done = Completer<void>();
    _externalConnection = done.future;
    await previous;
    try {
      final accepted =
          mounted &&
          (params.pairingSecret == null
              ? await _confirmExternalConnection(
                  params,
                  addedByHand: addedByHand,
                )
              : await _connectWithPairingQrCode(params));
      if (!accepted && resumeAutoConnectIfDeclined && mounted) {
        unawaited(_loadPreferencesAndAutoConnect());
      }
    } finally {
      done.complete();
    }
  }

  /// Connects with a one-time QR code read by the scanner inside the app.
  ///
  /// Scanning is the user's decision to connect to the address in the code, so
  /// there is no further question. Whoever answers there has proven to know
  /// the secret of the code. A saved machine still keeps a stricter transport,
  /// and a different stored API key until the user agrees to replace it.
  Future<bool> _connectWithPairingQrCode(ConnectionParams params) async {
    final endpoint = Uri.parse(params.serverUrl);
    final useSsl = endpoint.scheme == 'wss';
    final port = endpoint.hasPort ? endpoint.port : (useSsl ? 443 : 80);
    final outcome = await showBridgePairingDialog(
      context,
      wsUrl: params.serverUrl,
      secret: params.pairingSecret,
    );
    if (outcome is! BridgePaired || !mounted) return false;
    return _usePairedKey(
      url: params.serverUrl,
      host: endpoint.host,
      port: port,
      useSsl: useSsl,
      apiKey: outcome.apiKey,
    );
  }

  /// Stores the key a Bridge handed over and connects with it.
  Future<bool> _usePairedKey({
    required String url,
    required String host,
    required int port,
    required bool useSsl,
    required String apiKey,
  }) async {
    final cubit = context.read<MachineManagerCubit?>();
    await cubit?.waitUntilLoaded();
    final saved = cubit?.findByHostPort(host, port);
    final storedKey = saved == null ? null : await cubit!.getApiKey(saved.id);
    if (!mounted) return false;
    final changes = saved == null
        ? const <SavedMachineChange>{}
        : savedMachineChangesFor(
            saved: saved,
            storedApiKey: storedKey,
            useSsl: useSsl,
            connectionMode: useSsl
                ? BridgeConnectionMode.secureOnly
                : BridgeConnectionMode.standardOnly,
            apiKey: apiKey,
          );
    if (saved == null || changes.isEmpty) {
      await _connectWithParams(
        url,
        apiKey,
        approvedSavedMachineChanges: const {},
      );
      return true;
    }
    if (changes.contains(SavedMachineChange.apiKeyReplacement)) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (_) =>
            ReplaceSavedApiKeyDialog(machineName: saved.displayName),
      );
      if (confirmed != true || !mounted) return false;
    }
    await cubit!.recordConnection(
      host: saved.host,
      port: saved.port,
      apiKey: apiKey,
      approvedSavedMachineChanges: const {SavedMachineChange.apiKeyReplacement},
    );
    if (!mounted) return true;
    await _connectToMachineConfig(cubit.getMachine(saved.id) ?? saved);
    return true;
  }

  /// Pairs again with the Bridge that rejected the connection: it needs a key
  /// the app does not have, or has a new one. The code entered at the Bridge
  /// is the user's consent to replace a stored key.
  Future<void> _pairRejectedBridge(MachineWithStatus rejectedMachine) async {
    final machine = rejectedMachine.machine;
    final rejected = Uri.tryParse(context.read<BridgeService>().lastUrl ?? '');
    if (rejected == null || rejected.host.isEmpty) return;
    final url = rejected
        .replace(
          queryParameters: {...rejected.queryParameters}..remove('token'),
        )
        .toString()
        .replaceFirst(RegExp(r'\?$'), '');
    final outcome = await showBridgePairingDialog(context, wsUrl: url);
    if (!mounted) return;
    switch (outcome) {
      case BridgePaired(:final apiKey):
        final cubit = context.read<MachineManagerCubit>();
        await cubit.recordConnection(
          host: machine.host,
          port: machine.port,
          apiKey: apiKey,
          approvedSavedMachineChanges: const {
            SavedMachineChange.apiKeyReplacement,
          },
        );
        if (!mounted) return;
        await _connectToMachineConfig(cubit.getMachine(machine.id) ?? machine);
      case BridgePairingManual():
        _editMachine(rejectedMachine);
      case null:
        break;
    }
  }

  /// Asks the user before acting on [params] from outside the app, and
  /// connects if they accept. Returns false when they did not; until then
  /// nothing is contacted, saved, disconnected or overwritten.
  ///
  /// A machine that is already saved for the same host and port never gets a
  /// weaker transport from [params], and its stored API key is replaced only
  /// after a second confirmation that a deep link is never offered.
  Future<bool> _confirmExternalConnection(
    ConnectionParams params, {
    bool addedByHand = false,
  }) async {
    final url = params.serverUrl.trim();
    final hasScheme = url.startsWith('ws://') || url.startsWith('wss://');
    // Only the add-machine sheet passes on an address without a scheme. Its
    // transport is found by probing, as for a typed one.
    if (!hasScheme && !addedByHand) return false;
    // Host and port as _connectWithParams records them.
    final endpoint = Uri.tryParse(
      hasScheme
          ? url
                .replaceFirst('ws://', 'http://')
                .replaceFirst('wss://', 'https://')
          : 'ws://$url',
    );
    if (endpoint == null || endpoint.host.isEmpty) return false;
    final useSsl = hasScheme ? endpoint.scheme == 'https' : null;
    final port = (hasScheme ? endpoint.port != 0 : endpoint.hasPort)
        ? endpoint.port
        : 8765;
    final token = params.token?.trim() ?? '';

    final cubit = context.read<MachineManagerCubit?>();
    await cubit?.waitUntilLoaded();
    final saved = cubit?.findByHostPort(endpoint.host, port);
    final storedKey = saved == null
        ? ''
        : (await cubit!.getApiKey(saved.id))?.trim() ?? '';
    if (!mounted) return false;
    final changes = saved == null
        ? const <SavedMachineChange>{}
        : savedMachineChangesFor(
            saved: saved,
            storedApiKey: storedKey,
            useSsl: useSsl,
            connectionMode: switch (useSsl) {
              null => null,
              true => BridgeConnectionMode.secureOnly,
              false => BridgeConnectionMode.standardOnly,
            },
            apiKey: token,
          );
    final keepsSavedApiKey = changes.contains(
      SavedMachineChange.apiKeyReplacement,
    );
    final canReplaceApiKey =
        keepsSavedApiKey && params.origin != ConnectionParamsOrigin.deepLink;

    final choice = await showDialog<ExternalConnectionChoice>(
      context: context,
      builder: (_) => ExternalConnectionDialog(
        origin: params.origin,
        host: endpoint.host,
        port: port,
        useSsl: useSsl,
        savesApiKey: token.isNotEmpty && storedKey.isEmpty,
        savedMachineName: saved?.displayName,
        keepsSavedTransport: changes.contains(
          SavedMachineChange.transportDowngrade,
        ),
        keepsSavedApiKey: keepsSavedApiKey,
        canReplaceApiKey: canReplaceApiKey,
      ),
    );
    if (choice == null || !mounted) return false;

    var approved = const <SavedMachineChange>{};
    if (choice == ExternalConnectionChoice.replaceApiKey) {
      if (saved == null || !canReplaceApiKey) return false;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (_) =>
            ReplaceSavedApiKeyDialog(machineName: saved.displayName),
      );
      if (confirmed != true || !mounted) return false;
      approved = const {SavedMachineChange.apiKeyReplacement};
    }

    if (saved == null || changes.isEmpty) {
      // A new machine, or nothing saved would be weakened or replaced.
      await _connectWithParams(
        params.serverUrl,
        params.token,
        markFavorite: addedByHand,
        approvedSavedMachineChanges: const {},
      );
      return true;
    }

    // The link conflicts with what is saved, so it only chooses which saved
    // machine to open. Its transport is not applied. Its key is stored when
    // the machine has none, or when the user confirmed the replacement.
    if (token.isNotEmpty && (storedKey.isEmpty || approved.isNotEmpty)) {
      try {
        await cubit!.recordConnection(
          host: saved.host,
          port: saved.port,
          apiKey: token,
          approvedSavedMachineChanges: approved,
        );
      } on SavedMachineChangeRefused {
        // A key was saved after the user was asked. Keep it.
      }
      if (!mounted) return true;
    }
    await _connectToMachineConfig(cubit!.getMachine(saved.id) ?? saved);
    return true;
  }

  Future<void> _loadPreferencesAndAutoConnect() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    final url = prefs.getString(_prefKeyUrl);
    if (url != null && url.isNotEmpty) {
      setState(() => _isAutoConnecting = true);
      // Try to get API key from SecureStorage via MachineManagerCubit.
      Machine? machine;
      MachineManagerCubit? cubit;
      try {
        final uri = Uri.tryParse(url);
        if (uri != null) {
          cubit = context.read<MachineManagerCubit?>();
          machine = await findAutoConnectMachine(cubit, uri);
        }
      } catch (_) {
        // Ignore lookup failures — legacy preferences remain available below.
      }
      if (machine != null) {
        final started = await _connectToMachineConfig(
          cubit?.getMachine(machine.id) ?? machine,
          shouldConnect: () => _isAutoConnecting,
        );
        if (!started && mounted) {
          setState(() => _isAutoConnecting = false);
        }
        return;
      }
      if (!mounted || !_isAutoConnecting) return;
      final attempted = await context.read<BridgeService>().autoConnect(
        shouldConnect: () => mounted && _isAutoConnecting,
      );
      if (!attempted && mounted) {
        setState(() => _isAutoConnecting = false);
      }
    }
  }

  Future<void> _connectWithParams(
    String rawUrl,
    String? apiKey, {
    BridgeConnectionMode? requestedConnectionMode,
    bool markFavorite = false,

    /// Non-null when the values came from outside the app and the user
    /// confirmed them; see [MachineManagerService.recordConnection].
    Set<SavedMachineChange>? approvedSavedMachineChanges,
  }) async {
    var url = rawUrl.trim();
    if (url.isEmpty) return;
    if (!mounted) return;
    final machineManagerCubit = context.read<MachineManagerCubit?>();
    final hasExplicitScheme =
        url.startsWith('ws://') || url.startsWith('wss://');
    var connectionMode =
        requestedConnectionMode ?? BridgeConnectionMode.automatic;
    // Allow shorthand: just IP or host:port without ws:// prefix
    if (!hasExplicitScheme) {
      url = 'ws://$url';
      final candidate = Uri.tryParse(url);
      if (candidate != null && candidate.host.isNotEmpty) {
        final port = candidate.hasPort ? candidate.port : 8765;
        final existing = machineManagerCubit?.findByHostPort(
          candidate.host,
          port,
        );
        connectionMode =
            requestedConnectionMode ??
            existing?.connectionMode ??
            BridgeConnectionMode.automatic;
        final probeMode = switch (connectionMode) {
          BridgeConnectionMode.secureOnly => BridgeConnectionMode.secureOnly,
          BridgeConnectionMode.standardOnly =>
            BridgeConnectionMode.standardOnly,
          BridgeConnectionMode.automatic =>
            existing?.hasResolvedTransport == true && existing?.useSsl == true
                ? BridgeConnectionMode.secureOnly
                : BridgeConnectionMode.automatic,
        };
        final probe = await BridgeEndpointProbe().probe(
          host: candidate.host,
          port: port,
          mode: probeMode,
        );
        final useSsl = probe.isReachable
            ? probe.useSsl
            : probeMode == BridgeConnectionMode.secureOnly;
        url = formatUriOrigin(
          scheme: useSsl ? 'wss' : 'ws',
          host: candidate.host,
          port: port,
        );
      }
    } else if (requestedConnectionMode == null) {
      connectionMode = url.startsWith('wss://')
          ? BridgeConnectionMode.secureOnly
          : BridgeConnectionMode.standardOnly;
    }

    if (!mounted) return;

    if (machineManagerCubit != null) {
      unawaited(machineManagerCubit.refreshLatestBridgeVersionIfStale());
    }

    // Health check before connecting
    final health = await BridgeService.checkHealth(url);
    if (health == null && mounted) {
      final shouldConnect = await _showSetupGuide(url);
      if (shouldConnect != true) return;
    }

    if (!mounted) return;
    // No key in hand, but the Bridge wants one: use the stored key of the
    // machine, or get one from the Bridge.
    if ((apiKey?.trim() ?? '').isEmpty && health != null) {
      final endpoint = Uri.parse(url);
      final useSsl = endpoint.scheme == 'wss';
      final saved = machineManagerCubit?.findByHostPort(
        endpoint.host,
        endpoint.hasPort ? endpoint.port : (useSsl ? 443 : 80),
      );
      final stored = saved == null || (saved.useSsl && !useSsl)
          ? null
          : await machineManagerCubit!.getApiKey(saved.id);
      if (!mounted) return;
      if (stored != null && stored.trim().isNotEmpty) {
        apiKey = stored;
      } else if (health['auth'] == 'required') {
        final outcome = await showBridgePairingDialog(context, wsUrl: url);
        if (outcome == null || !mounted) return;
        if (outcome is BridgePaired) apiKey = outcome.apiKey;
      }
    } else if (approvedSavedMachineChanges == null &&
        (apiKey?.trim() ?? '').isNotEmpty) {
      // Entered by hand for this address.
      final endpoint = Uri.parse(url);
      await BridgeKeyProof.forget(
        endpoint.host,
        endpoint.hasPort ? endpoint.port : 80,
      );
      if (!mounted) return;
    }
    // Auto-save to Machines on successful health check (or user choosing to connect)
    final trimmedApiKey = apiKey?.trim() ?? '';
    if (shouldConfirmAutomaticWsWithApiKey(
      connectionMode: connectionMode,
      useSsl: url.startsWith('wss://'),
      usesEncryptedTunnel: false,
      apiKey: trimmedApiKey,
    )) {
      final shouldContinue = await _confirmAutomaticWsWithApiKey();
      if (shouldContinue != true || !mounted) return;
    }
    if (machineManagerCubit != null) {
      // Parse host and port from URL
      final uri = Uri.tryParse(
        url.replaceFirst('ws://', 'http://').replaceFirst('wss://', 'https://'),
      );
      if (uri != null) {
        try {
          await machineManagerCubit.recordConnection(
            host: uri.host,
            port: uri.port != 0 ? uri.port : 8765,
            apiKey: trimmedApiKey.isNotEmpty ? trimmedApiKey : null,
            useSsl: uri.scheme == 'https',
            connectionMode: connectionMode,
            markFavorite: markFavorite,
            approvedSavedMachineChanges: approvedSavedMachineChanges,
          );
        } on SavedMachineChangeRefused catch (refused) {
          // What is saved for this machine would be weakened or replaced
          // after all: it changed after the user was asked, or the probe of
          // a bare address found a weaker transport. Keep it and connect
          // through the saved configuration.
          if (mounted) await _connectToMachineConfig(refused.machine);
          return;
        }
      }
    }

    if (!mounted) return;
    final tunnelService = context.read<SshBridgeTunnelService?>();
    if (tunnelService != null) {
      await tunnelService.closeAll();
    }
    if (!mounted) return;
    var connectUrl = url;
    if (trimmedApiKey.isNotEmpty) {
      final sep = connectUrl.contains('?') ? '&' : '?';
      connectUrl = '$connectUrl${sep}token=$trimmedApiKey';
    }
    final bridge = context.read<BridgeService>();
    await WorkspaceShellScreen.maybeOf(context)
        ?.prepareForBridgeConnection(connectUrl);
    if (!mounted) return;
    bridge.connect(connectUrl);
    bridge.savePreferences(url);
  }

  Future<bool?> _confirmAutomaticWsWithApiKey() {
    return showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final l = AppLocalizations.of(dialogContext);
        return AlertDialog(
          title: Text(l.machineAutomaticWsApiKeyWarningTitle),
          content: Text(l.machineAutomaticWsApiKeyWarningBody),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: Text(l.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: Text(l.machineAutomaticWsApiKeyWarningConnect),
            ),
          ],
        );
      },
    );
  }

  /// Show setup guide when health check fails. Returns true if user wants
  /// to try connecting anyway.
  Future<bool?> _showSetupGuide(String url) {
    return showDialog<bool>(
      context: context,
      builder: (ctx) {
        final l = AppLocalizations.of(ctx);
        final cs = Theme.of(ctx).colorScheme;
        final troubleshootingUrl = AppConstants.troubleshootingUrlForLocale(
          Localizations.localeOf(ctx).languageCode,
        );
        return AlertDialog(
          title: Row(
            children: [
              Icon(Icons.warning_amber_rounded, color: cs.primary),
              const SizedBox(width: 8),
              Expanded(child: Text(l.serverUnreachable)),
            ],
          ),
          content: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  l.serverUnreachableBody,
                  style: TextStyle(color: cs.onSurfaceVariant),
                ),
                const SizedBox(height: 4),
                SelectableText(
                  url,
                  style: TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: cs.primary,
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  l.setupSteps,
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: cs.onSurface,
                  ),
                ),
                const SizedBox(height: 8),
                _SetupStep(
                  number: '1',
                  title: l.serverUnreachableMacStepTitle,
                  detail: l.serverUnreachableMacStepBody,
                ),
                _SetupStep(
                  number: '2',
                  title: l.setupStep1Title,
                  command: l.setupStep1Command,
                ),
                const SizedBox(height: 8),
                Text(
                  l.setupNetworkHint,
                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton.icon(
                      key: const ValueKey(
                        'unreachable_open_setup_guide_button',
                      ),
                      style: OutlinedButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                      ),
                      onPressed: () {
                        Navigator.pop(ctx, false);
                        context.router.push(SetupGuideRoute());
                      },
                      icon: const Icon(Icons.lightbulb_outline, size: 16),
                      label: Text(l.setupGuide),
                    ),
                    OutlinedButton.icon(
                      key: const ValueKey(
                        'unreachable_open_troubleshooting_button',
                      ),
                      style: OutlinedButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                      ),
                      onPressed: () => launchUrl(
                        Uri.parse(troubleshootingUrl),
                        mode: LaunchMode.externalApplication,
                      ),
                      icon: const Icon(Icons.menu_book_rounded, size: 16),
                      label: Text(l.openTroubleshootingDocs),
                    ),
                  ],
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(l.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(l.connectAnyway),
            ),
          ],
        );
      },
    );
  }

  Future<void> _scanQrCode() async {
    final result = await context.router.push<ConnectionParams>(
      const QrScanRoute(),
    );
    if (result != null && mounted) {
      unawaited(_connectFromParams(result));
    }
  }

  Future<void> _connectFromClipboard() async {
    await handleClipboardConnect(
      context,
      readClipboard: widget.clipboardReader ?? defaultClipboardTextReader,
      onConnect: (params) => unawaited(_connectFromParams(params)),
    );
  }

  bool _wasBackgrounded = false;
  late final Timer _usageTimer;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _wasBackgrounded = true;
      return;
    }
    if (state == AppLifecycleState.resumed) {
      if (!_wasBackgrounded) return;
      _wasBackgrounded = false;
      final bridge = context.read<BridgeService>();
      bridge.ensureConnected();
      if (bridge.isConnected) {
        bridge.requestSessionList();
        bridge.requestRecentSessions(projectPath: bridge.currentProjectFilter);
        bridge.requestUsage();
      }
    }
  }

  @override
  void dispose() {
    _usageTimer.cancel();
    final shell = _attachedShell;
    if (shell != null) {
      shell.newSessionHandler = null;
      shell.openSearchHandler = null;
      shell.revealHistoryHandler = null;
      shell.refreshHandler = null;
      shell.disconnectHandler = null;
      shell.selectSessionByIndexHandler = null;
      _attachedShell = null;
    }
    _archiveRequests.dispose();
    _reconnectingIndicatorTimer?.cancel();
    _reconnectingIndicatorTimer = null;
    WidgetsBinding.instance.removeObserver(this);
    _deepLinkNotifier?.removeListener(_onDeepLink);
    _messageSub?.cancel();
    _activeSessionsSub?.cancel();
    _providerAvailabilitySub?.cancel();
    _unseenCubit.close();
    super.dispose();
  }

  void _syncReconnectingIndicator(
    BridgeConnectionState state, {
    bool notify = true,
  }) {
    if (state == BridgeConnectionState.reconnecting) {
      if (_showReconnectingIndicator || _reconnectingIndicatorTimer != null) {
        return;
      }
      _reconnectingIndicatorTimer = Timer(kReconnectIndicatorDelay, () {
        _reconnectingIndicatorTimer = null;
        if (!mounted) return;
        if (context.read<ConnectionCubit>().state ==
            BridgeConnectionState.reconnecting) {
          setState(() => _showReconnectingIndicator = true);
        }
      });
      return;
    }
    _reconnectingIndicatorTimer?.cancel();
    _reconnectingIndicatorTimer = null;
    if (_showReconnectingIndicator) {
      if (notify) {
        setState(() => _showReconnectingIndicator = false);
      } else {
        _showReconnectingIndicator = false;
      }
    }
  }

  void _onTitleTap() {
    final now = DateTime.now();
    if (_lastDebugTapTime != null &&
        now.difference(_lastDebugTapTime!).inMilliseconds > 3000) {
      _debugTapCount = 0;
    }
    _lastDebugTapTime = now;
    _debugTapCount++;
    if (_debugTapCount >= 5) {
      _debugTapCount = 0;
      context.router.push(const DebugRoute());
    }
  }

  void _disconnect() {
    if (_isAutoConnecting) {
      setState(() => _isAutoConnecting = false);
    }
    context.read<BridgeService>().disconnect();
    final tunnelService = context.read<SshBridgeTunnelService?>();
    if (tunnelService != null) {
      unawaited(tunnelService.closeAll());
    }
    context.read<SessionListCubit>().resetFilters();
  }

  /// Opens settings. While the badge shows a pending app update, it jumps
  /// straight to the update card so the badge's meaning is obvious.
  Future<void> _openSettings() async {
    final hasAppUpdate = AppUpdateService.instance.cachedUpdate != null;
    final shell = WorkspaceShellScreen.maybeOf(context);
    if (shell != null) {
      shell.openSettingsCenter(focusAppUpdate: hasAppUpdate);
      return;
    }
    await context.router.push(SettingsRoute(focusAppUpdate: hasAppUpdate));
  }

  void _openSupportSettings() {
    final shell = WorkspaceShellScreen.maybeOf(context);
    if (shell != null) {
      shell.openSettingsCenter(focusSupport: true);
      return;
    }
    context.pushRoute(SettingsRoute(focusSupport: true));
  }

  void _openBridgeSettings() {
    final shell = WorkspaceShellScreen.maybeOf(context);
    if (shell != null) {
      shell.openSettingsCenter(focusConnection: true);
      return;
    }
    context.pushRoute(SettingsRoute(focusConnection: true));
  }

  void _openUsage() {
    final shell = WorkspaceShellScreen.maybeOf(context);
    if (shell != null) {
      shell.openUsageCenter();
      return;
    }
    context.pushRoute(UsageRoute());
  }

  void _refresh() {
    context.read<SessionListCubit>().refresh();
    final bridge = context.read<BridgeService>();
    if (bridge.isConnected) {
      bridge.requestUsage();
    }
    final machineManagerCubit = context.read<MachineManagerCubit?>();
    if (machineManagerCubit != null) {
      unawaited(machineManagerCubit.refreshLatestBridgeVersionIfStale());
    }
  }

  void _handleWorkspaceReload({
    required bool showConnectedUI,
    required MachineManagerCubit? machineManagerCubit,
  }) {
    final bridge = context.read<BridgeService>();
    if (showConnectedUI) {
      _refresh();
      final liveSessionId = _attachedShell?.liveSessionId;
      if (liveSessionId != null && bridge.isConnected) {
        bridge.requestSessionHistory(liveSessionId);
      }
      return;
    }
    machineManagerCubit?.refreshAll();
    if (bridge.lastUrl != null && !bridge.isConnected) {
      bridge.ensureConnected();
    }
  }

  void _selectVisibleSessionByIndex(
    int index, {
    required List<SessionInfo> sessions,
    required List<RecentSession> recentSessionsList,
    required SessionListState slState,
  }) {
    if (index < 0) return;
    final pinnedIdentities = pinIdentitiesOf(slState.pinnedSessionKeys);
    // Must match the running sessions order HomeContent shows.
    final orderedRunning = [
      for (final group in runningGroups(
        sessions,
        hideWorkers: slState.runningManualOnly,
        prioritizePins: context
            .read<SettingsCubit>()
            .state
            .prioritizePinnedRunningSessions,
        pinnedSessionKeys: slState.pinnedSessionKeys,
        pinnedProjectPaths: slState.pinnedProjectPaths,
      ))
        ...group.members,
    ];
    if (index < orderedRunning.length) {
      final session = orderedRunning[index];
      _navigateToChat(
        session.id,
        projectPath: session.projectPath,
        workspace: session.workspace,
        gitBranch: session.worktreePath != null
            ? session.worktreeBranch
            : session.gitBranch,
        worktreePath: session.worktreePath,
        provider: Provider.fromValue(session.provider),
        permissionMode: session.permissionMode,
        sandboxMode: session.codexSandboxMode,
        approvalPolicy: session.codexApprovalPolicy,
        approvalsReviewer: session.codexApprovalsReviewer,
      );
      return;
    }

    final runningIds = sessions
        .expand(
          (s) => [s.id, if (s.claudeSessionId != null) s.claudeSessionId!],
        )
        .toSet();
    final dedupedRecent = recentSessionsList.where((rs) {
      if (runningIds.contains(rs.sessionId)) return false;
      for (final s in sessions) {
        if (s.provider == rs.provider &&
            s.projectPath == rs.projectPath &&
            s.createdAt == rs.created) {
          return false;
        }
      }
      return true;
    });
    final orderedRecent = prioritizePinned(
      dedupedRecent,
      isPinned: (session) =>
          pinnedIdentities.contains(recentSessionPinIdentity(session)),
      isProjectPinned: (session) =>
          slState.pinnedProjectPaths.contains(session.workspaceGroupKey),
    );
    final recentIndex = index - orderedRunning.length;
    if (recentIndex >= 0 && recentIndex < orderedRecent.length) {
      _resumeSession(orderedRecent[recentIndex]);
    }
  }

  void _showNewSessionDialog() async {
    final defaults = await _loadInitialNewSessionDefaults();
    final providerDefaults = await _sessionStartDefaultsStore.loadAll();
    if (!mounted) return;
    final result = await _openNewSessionSheet(
      initialParams: defaults,
      providerDefaults: providerDefaults,
    );

    if (result == null || !mounted) return;
    if (!result.isNewProject) await _sessionStartDefaultsStore.save(result);
    _trackPendingClaudeDefaultsCorrection(result);
    await _saveProjectCodexProfileFromParams(result);
    if (!mounted) return;
    _startNewSession(result);
  }

  Future<NewSessionParams?> _openNewSessionSheet({
    NewSessionParams? initialParams,
    Map<Provider, NewSessionParams> providerDefaults = const {},
    bool lockProvider = false,
    bool lockProject = false,
    bool multiProjectOnly = false,
  }) async {
    final sessions =
        widget.debugRecentSessions ??
        context.read<SessionListCubit>().state.sessions;
    final history = context.read<ProjectHistoryCubit>().state;
    final bridge = context.read<BridgeService>();
    final settings = context.read<SettingsCubit>().state;
    return showNewSessionSheet(
      context: context,
      recentProjects: recentProjects(sessions),
      projectHistory: history,
      bridge: bridge,
      initialParams: initialParams,
      providerDefaults: providerDefaults,
      lockProvider: lockProvider,
      lockProject: lockProject,
      multiProjectOnly: multiProjectOnly,
      visibleTabs: settings.visibleSessionTabs(
        bridge.availableOptionalProviders,
      ),
      showExtendedCodexEfforts: settings.showExtendedCodexEfforts,
      showCodexPersistent: settings.showCodexPersistent,
      showHiddenDirectories: settings.showHiddenDirectories,
      modelPickerStyle: settings.modelPickerStyle,
      enabledModelsByProvider: settings.enabledModelsByProvider,
    );
  }

  /// Issues / PRs entry of a project: the screen always works for a session,
  /// so this starts one in the project of [session] with no message. The
  /// user picks the agent and its options as for any new session, and the
  /// new chat then opens the Issues / PRs screen by itself.
  Future<void> _openProjectGitHub(RecentSession session) async {
    // The Bridge reads the repository from the project's first root.
    final projectPath = session.workspaceRootPaths.first;
    if (!mounted) return;
    final defaults = await _loadInitialNewSessionDefaults();
    final providerDefaults = await _sessionStartDefaultsStore.loadAll();
    final projectId = session.workspaceKind == 'project'
        ? session.workspace?.projectId
        : null;
    final savedProfile = await _loadProjectCodexProfile(
      projectPath,
      projectId: projectId,
    );
    if (!mounted) return;
    final codexProfiles = context.read<BridgeService>().codexProfiles;
    final target = (defaults ?? NewSessionParams(projectPath: projectPath))
        .forProject(
          projectPath: projectPath,
          projectId: projectId,
          workspaceKind: projectId == null ? null : 'project',
        )
        .copyWith(
          codexProfile:
              savedProfile != null &&
                  savedProfile.isNotEmpty &&
                  (codexProfiles.isEmpty ||
                      codexProfiles.contains(savedProfile))
              ? savedProfile
              : null,
        );
    final result = await _openNewSessionSheet(
      initialParams: target,
      providerDefaults: providerDefaults,
      // The Issues / PRs screen that follows shows this repository.
      lockProject: true,
    );
    if (result == null || !mounted) return;
    await _sessionStartDefaultsStore.save(result);
    _trackPendingClaudeDefaultsCorrection(result);
    await _saveProjectCodexProfileFromParams(result);
    if (!mounted) return;
    _startNewSession(result, openGitHub: true);
  }

  /// Checked first, so that every other start goes out without a delay.
  bool _needsClaudeTrustCheck(Provider provider) {
    final bridge = context.read<BridgeService>();
    return provider == Provider.claude &&
        bridge.isConnected &&
        bridge.supportsClaudeProjectTrust;
  }

  /// Asks about the project's Claude settings before a start or resume.
  /// Only one at a time: a second tap must not start the session twice.
  Future<bool> _confirmClaudeTrust(ClaudeTrustTarget target) async {
    if (_confirmingClaudeTrust) return false;
    _confirmingClaudeTrust = true;
    try {
      final proceed = await confirmClaudeProjectTrust(
        context,
        context.read<BridgeService>(),
        target,
      );
      return proceed && mounted;
    } finally {
      _confirmingClaudeTrust = false;
    }
  }

  Future<void> _startNewSession(
    NewSessionParams result, {
    String? initialPrompt,
    bool openGitHub = false,
  }) async {
    initialPrompt ??= result.initialPrompt;
    final bridge = context.read<BridgeService>();
    // A start can follow an asynchronous save, or come straight from history.
    if (!checkSessionProviderAvailability(context, bridge, result.provider)) {
      return;
    }
    final workspace = _workspaceForNewSession(result);
    // The project of a recent session can have got more folders since.
    if ((workspace?.rootPaths.length ?? 0) > 1 &&
        !bridge.providerSupports(
          result.provider,
          ProviderFeature.extraDirectories,
        )) {
      AppToast.of(context).show(
        AppLocalizations.of(context)
            .providerSingleFolderOnly(result.provider.label),
      );
      return;
    }
    if (_needsClaudeTrustCheck(result.provider)) {
      final proceed = await _confirmClaudeTrust(
        ClaudeTrustTarget(
          projectPath: result.projectPath,
          projectId: workspace?.projectId,
          worktreePath: result.existingWorktreePath,
          additionalDirectories: result.additionalWritableRoots,
        ),
      );
      if (!proceed || !mounted) return;
    }
    final settings = context.read<SettingsCubit>().state;
    final isOffline = !bridge.isConnected;
    final pendingId = 'pending_${DateTime.now().millisecondsSinceEpoch}';
    _clearFailedResumeCorrelation();
    _pendingResumeProjectPath = result.projectPath;
    _pendingResumeGitBranch = result.worktreeBranch;
    _pendingResumeWorkspace = workspace;
    _pendingResumeSessionId = null;
    _pendingResumeRequestId = null;
    final permissionModes = acpStartPermissionModes(bridge, result.provider);
    bridge.send(
      sessionStartMessage(
        result,
        initialPrompt: initialPrompt,
        projectName: workspace?.projectName,
        autoRename: autoRenameForProvider(settings, result.provider),
        // Queued starts are adapted to the peer on reconnect.
        supportsAcpProviders: isOffline || bridge.supportsAcpProviders,
        acpPermissionModes: permissionModes,
        requestId: pendingId,
      ),
    );
    final catalog = bridge.providerCatalog(result.provider);
    if (!isOffline && result.provider.isOptional && catalog != null) {
      bridge.rememberAcpStartSettings(
        result.provider,
        pendingId,
        catalog.forNewSession(
          model: result.acpModel,
          thoughtLevel: result.acpThoughtLevel,
          permissionMode: _acpStartMode(result, permissionModes),
        ),
      );
    }
    if (isOffline) {
      AppToast.of(context)
          .show(AppLocalizations.of(context).sessionQueuedForReconnect);
      return;
    }
    if (_hasPendingStart(bridge, result)) {
      return;
    }
    if (openGitHub) {
      // Consumed by the chat once it is ready; see `EmptyChatGitHubButton`.
      context.read<DraftService>().githubSelection.requestOpen(pendingId);
    }
    // Navigate immediately to chat with pending state
    _pendingNavigation = true;
    _navigateToChat(
      pendingId,
      projectPath: result.projectPath,
      workspace: workspace,
      gitBranch: result.worktreeBranch,
      worktreePath: result.existingWorktreePath,
      isPending: true,
      provider: result.provider,
      permissionMode:
          result.provider.isOptional && !result.provider.supportsPermissionMode
          ? null
          : result.permissionMode.value,
      sandboxMode: result.provider.isOptional
          ? null
          : result.sandboxMode?.value,
      approvalPolicy: result.provider == Provider.codex
          ? result.codexApprovalPolicy.value
          : null,
      approvalsReviewer: result.provider == Provider.codex
          ? result.codexApprovalsReviewer
          : null,
    );
  }

  SessionWorkspaceInfo? _workspaceForNewSession(NewSessionParams params) {
    final projectId = params.projectId;
    if (projectId == null || params.workspaceKind != 'project') return null;
    final project = context
        .read<BridgeService>()
        .projectsState
        .projects
        .where((item) => item.id == projectId)
        .firstOrNull;
    return SessionWorkspaceInfo(
      kind: 'project',
      projectId: projectId,
      projectName: project?.name,
      rootPaths:
          project?.rootPaths ??
          [params.projectPath, ...params.additionalWritableRoots],
    );
  }

  void _trackPendingClaudeDefaultsCorrection(NewSessionParams params) {
    _pendingClaudeDefaultsCorrection = params.provider == Provider.claude
        ? params
        : null;
  }

  Future<void> _syncPendingClaudeDefaultsWithSessionCreated(
    SystemMessage msg,
  ) async {
    final pending = _pendingClaudeDefaultsCorrection;
    if (pending == null) return;
    final decision = claudeDefaultsCorrectionFor(pending, msg);
    if (!decision.matched) return;
    _pendingClaudeDefaultsCorrection = null;
    final corrected = decision.corrected;
    if (corrected == null) return;
    await _sessionStartDefaultsStore.save(corrected);
  }

  Future<NewSessionParams?> _loadInitialNewSessionDefaults() async {
    final defaults = await _sessionStartDefaultsStore.loadInitial();
    final codexDefaults = await _sessionStartDefaultsStore.loadFor(
      Provider.codex,
    );
    final mergedDefaults = mergeCodexDefaultsIntoInitialSessionDefaults(
      defaults,
      codexDefaults,
    );
    if (mergedDefaults == null) return null;
    if (mergedDefaults.provider != Provider.codex) {
      return mergedDefaults;
    }
    final savedProfile = await _loadProjectCodexProfile(
      mergedDefaults.projectPath,
      projectId: mergedDefaults.projectId,
    );
    if (savedProfile == null || savedProfile.isEmpty) return mergedDefaults;
    if (!mounted) return mergedDefaults;
    final available = context.read<BridgeService>().codexProfiles;
    if (available.isNotEmpty && !available.contains(savedProfile)) {
      return mergedDefaults;
    }
    return mergedDefaults.copyWith(codexProfile: savedProfile);
  }

  Future<String?> _loadProjectCodexProfile(
    String projectPath, {
    String? projectId,
  }) => _codexProjectProfileStore.load(projectPath, projectId: projectId);

  Future<void> _saveProjectCodexProfileFromParams(NewSessionParams params) {
    if (params.provider != Provider.codex) {
      return Future.value();
    }
    final available = context.read<BridgeService>().codexProfiles;
    final selected = params.codexProfile;
    if (available.isNotEmpty &&
        selected != null &&
        selected.isNotEmpty &&
        !available.contains(selected)) {
      return _codexProjectProfileStore.save(
        params.projectPath,
        null,
        projectId: params.projectId,
      );
    }
    return _codexProjectProfileStore.save(
      params.projectPath,
      selected,
      projectId: params.projectId,
    );
  }

  List<RecentSession> _factualRecentSessions(List<RecentSession> sessions) {
    return preserveFactualRecentSessions(sessions);
  }

  // ---- Per-session Claude settings persistence ----

  static Future<void> saveClaudeSessionSettings(
    String sessionId,
    Map<String, dynamic> settings,
  ) async {
    await const ClaudeSessionSettingsStore().save(sessionId, settings);
  }

  static Future<Map<String, dynamic>?> loadClaudeSessionSettings(
    String sessionId,
  ) => const ClaudeSessionSettingsStore().load(sessionId);

  /// Build a settings map from NewSessionParams (Claude fields only).
  static Map<String, dynamic> _claudeSettingsFromParams(
    NewSessionParams params,
  ) {
    return <String, dynamic>{
      'permissionMode': params.permissionMode.value,
      'executionMode': params.executionMode.value,
      'planMode': params.planMode,
      if (params.sandboxMode != null) 'sandboxMode': params.sandboxMode!.value,
      if (params.claudeModel != null) 'claudeModel': params.claudeModel,
      if (params.claudeEffort != null)
        'claudeEffort': params.claudeEffort!.value,
      if (params.claudeFastMode != null)
        'claudeFastMode': params.claudeFastMode,
      if (params.claudeUltracode != null)
        'claudeUltracode': params.claudeUltracode,
      if (params.claudeFallbackModel != null)
        'claudeFallbackModel': params.claudeFallbackModel,
      if (params.claudeForkSession != null)
        'claudeForkSession': params.claudeForkSession,
      if (params.claudePersistSession != null)
        'claudePersistSession': params.claudePersistSession,
    };
  }

  Future<NewSessionParams> _newSessionFromRecentSession(
    RecentSession session,
  ) async {
    final provider = providerFromRaw(session.provider);
    final bridge = context.read<BridgeService>();
    final codexModels = bridge.codexModels;
    final model =
        normalizeCodexModelForAvailableList(session.codexModel, codexModels) ??
        session.codexModel;
    final effort = reasoningEffortFromRaw(session.codexModelReasoningEffort);
    final allowPersistent =
        context.read<SettingsCubit>().state.showCodexPersistent &&
        model == session.codexModel &&
        (bridge.codexModelReasoningEfforts[model]?.contains('persistent') ??
            false);
    final existingWorktreePath = session.resumeCwd;
    final hasExistingWorktree =
        existingWorktreePath != null && existingWorktreePath.isNotEmpty;
    if (provider.isOptional) {
      // Optional CLI rows carry no Claude or Codex start settings.
      final lastModel = session.acpModel;
      final split = lastModel == null
          ? null
          : bridge.providerCatalog(provider)?.splitModelId(lastModel);
      return NewSessionParams(
        projectPath: session.projectPath,
        projectId: session.workspace?.projectId,
        workspaceKind: session.workspaceKind == 'unassigned'
            ? null
            : session.workspaceKind,
        provider: provider,
        // The sheet checks it against the account's modes once it knows them.
        permissionMode:
            permissionModeFromRaw(session.rawPermissionMode) ??
            PermissionMode.defaultMode,
        acpModel: split?.model ?? lastModel,
        acpThoughtLevel: split?.thoughtLevel,
        useWorktree: hasExistingWorktree,
        worktreeBranch: session.gitBranch.isNotEmpty ? session.gitBranch : null,
        existingWorktreePath: hasExistingWorktree ? existingWorktreePath : null,
        additionalWritableRoots: session.workspaceRootPaths.skip(1).toList(),
      );
    }

    // Load per-session Claude settings (saved from previous runs).
    final sessionSettings = provider == Provider.claude
        ? await loadClaudeSessionSettings(session.sessionId)
        : null;
    final codexApprovalPolicy =
        codexApprovalPolicyFromRaw(session.codexApprovalPolicy) ??
        codexApprovalPolicyFromLegacyExecutionMode(
          sessionSettings?['executionMode'] as String?,
        );
    final codexAutoReviewEnabled = isCodexAutoReviewApprovalsReviewer(
      session.codexApprovalsReviewer,
    );
    final codexPermissionsMode = codexPermissionsModeFromSettings(
      codexPermissionsMode: session.codexPermissionsMode,
      approvalPolicy: session.codexApprovalPolicy,
      approvalsReviewer: session.codexApprovalsReviewer,
      sandboxMode: session.codexSandboxMode,
    );

    return NewSessionParams(
      projectPath: session.projectPath,
      projectId: session.workspace?.projectId,
      workspaceKind: session.workspaceKind == 'unassigned'
          ? null
          : session.workspaceKind,
      provider: provider,
      executionMode: deriveExecutionMode(
        provider: provider.value,
        executionMode: sessionSettings?['executionMode'] as String?,
        permissionMode: sessionSettings?['permissionMode'] as String?,
        approvalPolicy: session.codexApprovalPolicy,
      ),
      codexPermissionsMode: codexPermissionsMode,
      codexApprovalPolicy: codexApprovalPolicy,
      codexAutoReviewEnabled: codexAutoReviewEnabled,
      codexProfile: provider == Provider.codex ? session.codexProfile : null,
      codexApprovalPolicyOverridden: provider == Provider.codex,
      codexAutoReviewOverridden: provider == Provider.codex,
      codexModelOverridden: provider == Provider.codex,
      codexSandboxModeOverridden: provider == Provider.codex,
      codexReasoningEffortOverridden: provider == Provider.codex,
      codexNetworkAccessOverridden: provider == Provider.codex,
      codexWebSearchModeOverridden: provider == Provider.codex,
      planMode: derivePlanMode(
        planMode: sessionSettings?['planMode'] as bool?,
        permissionMode: sessionSettings?['permissionMode'] as String?,
      ),
      useWorktree: hasExistingWorktree,
      worktreeBranch: session.gitBranch.isNotEmpty ? session.gitBranch : null,
      existingWorktreePath: hasExistingWorktree ? existingWorktreePath : null,
      model: model,
      sandboxMode: provider == Provider.codex
          ? sandboxModeFromRaw(session.codexSandboxMode)
          : sandboxModeFromRaw(sessionSettings?['sandboxMode'] as String?),
      modelReasoningEffort:
          effort == ReasoningEffort.persistent && !allowPersistent
          ? null
          : effort,
      codexSpeed: codexSpeedFromRaw(session.codexServiceTier),
      networkAccessEnabled: session.codexNetworkAccessEnabled,
      webSearchMode: webSearchModeFromRaw(session.codexWebSearchMode),
      additionalWritableRoots: session.workspaceRootPaths.skip(1).toList(),
      claudeModel: sessionSettings?['claudeModel'] as String?,
      claudeEffort: claudeEffortFromRaw(
        sessionSettings?['claudeEffort'] as String?,
      ),
      claudeFastMode: sessionSettings?['claudeFastMode'] as bool?,
      claudeUltracode: sessionSettings?['claudeUltracode'] as bool?,
      claudeFallbackModel: sessionSettings?['claudeFallbackModel'] as String?,
      claudeForkSession: sessionSettings?['claudeForkSession'] as bool?,
      claudePersistSession: sessionSettings?['claudePersistSession'] as bool?,
    );
  }

  void _showRunningSessionActions(
    SessionInfo session, [
    Offset? position,
  ]) async {
    final l = AppLocalizations.of(context);
    final sessions = context.read<ActiveSessionsCubit>().state;
    final hasWorkers = descendantWorkersOf(session, sessions).isNotEmpty;
    final action = await showAdaptiveActionMenu<String>(
      context: context,
      position: position,
      items: [
        AdaptiveActionMenuItem(
          value: 'rename',
          icon: Icons.label_outline,
          label: l.rename,
        ),
        AdaptiveActionMenuItem(
          value: 'stop',
          icon: Icons.stop_circle_outlined,
          label: l.stopSession,
          destructive: true,
        ),
        if (hasWorkers)
          AdaptiveActionMenuItem(
            value: 'stop_keep_workers',
            icon: Icons.stop_circle_outlined,
            label: l.stopSessionKeepWorkers,
            destructive: true,
          ),
      ],
    );
    if (action == null || !mounted) return;

    if (action == 'rename') {
      await _renameRunningSession(session);
      return;
    }

    if (action == 'stop') {
      await _stopSessionFromExplicitAction(session.id);
      return;
    }

    if (action == 'stop_keep_workers') {
      _stopSingleSessionImmediately(session.id);
    }
  }

  Future<void> _renameRunningSession(SessionInfo session) async {
    final newName = await showRenameSessionDialog(
      context,
      currentName: session.name,
      provider: session.provider,
    );
    if (newName == null || !mounted) return;
    context.read<BridgeService>().renameSession(
      sessionId: session.id,
      name: newName.isEmpty ? null : newName,
    );
    // Running session list will auto-update via broadcastSessionList
  }

  Future<void> _renameRecentSession(RecentSession session) async {
    final newName = await showRenameSessionDialog(
      context,
      currentName: session.name,
      provider: session.provider,
    );
    if (newName == null || !mounted) return;
    final effectiveName = newName.isEmpty ? null : newName;
    // Optimistically update the local state for instant UI feedback
    context.read<SessionListCubit>().updateSessionName(
      session.sessionId,
      effectiveName,
    );
    context.read<BridgeService>().renameSession(
      sessionId: session.sessionId,
      name: effectiveName,
      provider: session.provider,
      providerSessionId: session.sessionId,
      projectPath: session.projectPath,
    );
    // Also refresh from server to confirm persistence
    context.read<BridgeService>().requestRecentSessions();
  }

  void _showRecentSessionActions(
    RecentSession session, [
    Offset? position,
  ]) async {
    final l = AppLocalizations.of(context);
    final bridge = context.read<BridgeService>();
    final provider = _recentProvider(session);
    final canStart =
        provider != null && bridge.canStartOrQueueSession(provider);
    final resumeCommand = buildResumeCommand(session);
    final hiddenProjects = HiddenProjectsStore.instance;
    final canHideProject =
        hiddenProjects != null && bridge.supportsHiddenProjects;
    final action = await showAdaptiveActionMenu<String>(
      context: context,
      position: position,
      items: [
        if (bridge.canRenameStored(session))
          AdaptiveActionMenuItem(
            value: 'rename',
            icon: Icons.label_outline,
            label: l.rename,
          ),
        if (canStart)
          AdaptiveActionMenuItem(
            value: 'start_same',
            icon: Icons.play_arrow,
            label: l.startNewWithSameSettings,
          ),
        if (resumeCommand != null)
          AdaptiveActionMenuItem(
            value: 'copy_resume_command',
            icon: Icons.terminal,
            label: l.copyResumeCommand,
            subtitle: l.copyResumeCommandSubtitle,
          ),
        if (canStart)
          AdaptiveActionMenuItem(
            value: 'start_edit',
            icon: Icons.tune,
            label: l.editSettingsThenStart,
          ),
        AdaptiveActionMenuItem(
          key: const ValueKey('recent_session_github_action'),
          value: 'github',
          icon: Icons.fact_check_outlined,
          label: l.githubIssuesAndPrs,
        ),
        if (canHideProject)
          AdaptiveActionMenuItem(
            key: const ValueKey('recent_session_hide_project_action'),
            value: 'hide_project',
            icon: Icons.visibility_off_outlined,
            label: l.hideProjectFromHistory,
          ),
        AdaptiveActionMenuItem(
          value: 'archive',
          icon: Icons.archive_outlined,
          label: l.archive,
          destructive: true,
        ),
      ],
    );
    if (action == null || !mounted) return;

    if (action == 'hide_project') {
      // A Project's sessions (worktrees included) hide by its primary root.
      hiddenProjects?.addPattern(session.workspaceRootPaths.first);
      AppToast.of(context).show(l.hiddenProjectAdded(session.projectName));
      return;
    }

    if (action == 'rename') {
      await _renameRecentSession(session);
      return;
    }

    if (action == 'github') {
      await _openProjectGitHub(session);
      return;
    }

    if (action == 'start_same') {
      final params = await _newSessionFromRecentSession(session);
      if (!mounted) return;
      // Don't save as defaults — these are session-specific settings from a
      // recent session, not user-chosen defaults for future sessions.
      _startNewSession(params);
      return;
    }

    if (action == 'copy_resume_command' && resumeCommand != null) {
      await Clipboard.setData(ClipboardData(text: resumeCommand));
      if (!mounted) return;
      AppToast.of(context).show(l.resumeCommandCopied);
      return;
    }

    if (action == 'start_edit') {
      final initialParams = await _newSessionFromRecentSession(session);
      if (!mounted) return;
      final edited = await _openNewSessionSheet(
        initialParams: initialParams,
        lockProvider: true,
      );
      if (edited == null || !mounted) return;
      // The sheet does not offer Copilot's model here, so it has none to save.
      if (edited.provider != Provider.copilot) {
        await _sessionStartDefaultsStore.save(edited);
      }
      _trackPendingClaudeDefaultsCorrection(edited);
      await _saveProjectCodexProfileFromParams(edited);
      if (!mounted) return;
      _resumeSessionWithParams(session, edited);
      return;
    }

    if (action == 'archive') {
      _archiveSession(session);
    }
  }

  void _archiveSession(RecentSession session) {
    if (_archiveRequests.contains(session.sessionId)) return;
    setState(() => _archiveRequests.start(session.sessionId));
    context.read<BridgeService>().archiveSession(
      sessionId: session.sessionId,
      provider: session.provider ?? 'claude',
      projectPath: session.projectPath,
    );
  }

  void _handleArchiveTimeout(String _) {
    if (!mounted) return;
    setState(() {});
    final bridge = context.read<BridgeService>();
    bridge.requestRecentSessions(projectPath: bridge.currentProjectFilter);
    AppToast.of(context).show(AppLocalizations.of(context).responseTimedOut);
  }

  void _navigateToChat(
    String sessionId, {
    String? projectPath,
    SessionWorkspaceInfo? workspace,
    String? gitBranch,
    String? worktreePath,
    bool isPending = false,
    Provider? provider,
    String? permissionMode,
    String? sandboxMode,
    String? approvalPolicy,
    String? approvalsReviewer,
  }) {
    // Mark session as seen when navigating into it.
    _unseenCubit.markSeen(sessionId);
    // Reset the notifier for this navigation.
    if (isPending) {
      _pendingSessionCreated.value = null;
    }
    final pendingNotifier = isPending ? _pendingSessionCreated : null;
    if (widget.onSelectWorkspaceSession != null) {
      widget.onSelectWorkspaceSession!.call(
        WorkspaceSessionSelection(
          sessionId: sessionId,
          projectPath: projectPath,
          workspace: workspace,
          gitBranch: gitBranch,
          worktreePath: worktreePath,
          isPending: isPending,
          provider: provider,
          permissionMode: permissionMode,
          sandboxMode: sandboxMode,
          approvalPolicy: approvalPolicy,
          approvalsReviewer: approvalsReviewer,
          pendingSessionCreated: pendingNotifier,
        ),
      );
      return;
    }

    final navigation = context.router.push(
      chatRouteForProvider(
        provider,
        sessionId: sessionId,
        projectPath: projectPath,
        workspace: workspace,
        gitBranch: gitBranch,
        worktreePath: worktreePath,
        isPending: isPending,
        permissionMode: permissionMode,
        sandboxMode: sandboxMode,
        approvalPolicy: approvalPolicy,
        approvalsReviewer: approvalsReviewer,
        pendingSessionCreated: pendingNotifier,
      ),
    );
    navigation.then((_) {
      if (!mounted) return;
      final isConnected =
          context.read<ConnectionCubit>().state ==
          BridgeConnectionState.connected;
      if (isConnected) {
        _refresh();
      }
    });
  }

  void _resumeSession(RecentSession session) async {
    final bridge = context.read<BridgeService>();
    final provider = _recentProvider(session);
    if (provider != null &&
        !checkSessionProviderAvailability(context, bridge, provider)) {
      return;
    }
    final projectPath = session.resumeCwd ?? session.projectPath;
    if (_needsClaudeTrustCheck(provider ?? Provider.claude)) {
      final proceed = await _confirmClaudeTrust(
        ClaudeTrustTarget(
          projectPath: projectPath,
          claudeSessionId: session.sessionId,
          projectId: session.workspace?.projectId,
          additionalDirectories: session.workspaceRootPaths.skip(1).toList(),
        ),
      );
      if (!proceed || !mounted) return;
    }
    final resumeRequestId = _beginPendingResume(
      sessionId: session.sessionId,
      projectPath: projectPath,
      gitBranch: session.gitBranch,
      workspace: session.workspace,
    );
    final result = await SessionResumeCoordinator(bridge: bridge)
        .resume(session, resumeRequestId: resumeRequestId);
    if (!mounted) return;
    if (result.disposition == SessionResumeDisposition.alreadyQueued) {
      if (_pendingResumeRequestId == resumeRequestId) {
        _clearPendingResumeState();
      }
      AppToast.of(context)
          .show(AppLocalizations.of(context).resumeAlreadyQueued);
      return;
    }
    if (!bridge.isConnected) {
      AppToast.of(context)
          .show(AppLocalizations.of(context).resumeQueuedForReconnect);
    }
  }

  /// Resume session with user-edited settings (from "Edit settings then start")
  Future<void> _resumeSessionWithParams(
    RecentSession session,
    NewSessionParams edited,
  ) async {
    final bridge = context.read<BridgeService>();
    if (!checkSessionProviderAvailability(context, bridge, edited.provider)) {
      return;
    }
    if (_isResumePending(bridge, session)) {
      AppToast.of(context)
          .show(AppLocalizations.of(context).resumeAlreadyQueued);
      return;
    }
    final resumeProjectPath = session.resumeCwd ?? session.projectPath;
    final workspace = _workspaceForNewSession(edited);
    if (_needsClaudeTrustCheck(edited.provider)) {
      final proceed = await _confirmClaudeTrust(
        ClaudeTrustTarget(
          projectPath: resumeProjectPath,
          claudeSessionId: session.sessionId,
          projectId: edited.projectId,
          additionalDirectories: edited.additionalWritableRoots,
        ),
      );
      if (!proceed || !mounted) return;
    }
    final resumeRequestId = _beginPendingResume(
      sessionId: session.sessionId,
      projectPath: resumeProjectPath,
      gitBranch: session.gitBranch,
      workspace: workspace,
    );

    if (edited.provider.isOptional) {
      // The Bridge restores the conversation. Only send an edited mode if
      // this CLI supports changing it.
      bridge.resumeSession(
        session.sessionId,
        resumeProjectPath,
        permissionMode: edited.provider.supportsPermissionMode
            ? edited.permissionMode.value
            : null,
        model: acpResumeModel(bridge, edited),
        provider: edited.provider.value,
        additionalWritableRoots: edited.additionalWritableRoots,
        projectId: edited.projectId,
        projectName: workspace?.projectName,
        workspaceKind: edited.workspaceKind,
        resumeRequestId: resumeRequestId,
      );
      if (!bridge.isConnected) {
        AppToast.of(context)
            .show(AppLocalizations.of(context).resumeQueuedForReconnect);
      }
      return;
    }
    final isCodex = edited.provider == Provider.codex;
    final useCodexProfile =
        isCodex && (edited.codexProfile?.isNotEmpty ?? false);
    final useCodexCustomPermissions =
        isCodex &&
        (useCodexProfile ||
            edited.codexPermissionsMode == CodexPermissionsMode.custom);
    bridge.resumeSession(
      session.sessionId,
      resumeProjectPath,
      permissionMode: isCodex && useCodexProfile
          ? null
          : edited.permissionMode.value,
      executionMode: isCodex && useCodexProfile
          ? null
          : edited.executionMode.value,
      approvalPolicy: isCodex
          ? (useCodexCustomPermissions
                ? null
                : edited.codexApprovalPolicy.value)
          : null,
      approvalsReviewer: isCodex
          ? (useCodexCustomPermissions ? null : edited.codexApprovalsReviewer)
          : null,
      codexPermissionsMode: isCodex
          ? (useCodexCustomPermissions
                ? CodexPermissionsMode.custom.value
                : edited.codexPermissionsMode.value)
          : null,
      planMode: isCodex && useCodexProfile ? null : edited.planMode,
      effort: !isCodex ? edited.claudeEffort?.value : null,
      claudeFastMode: !isCodex ? edited.claudeFastMode : null,
      claudeUltracode: !isCodex ? edited.claudeUltracode : null,
      maxTurns: !isCodex ? edited.claudeMaxTurns : null,
      maxBudgetUsd: !isCodex ? edited.claudeMaxBudgetUsd : null,
      fallbackModel: !isCodex ? edited.claudeFallbackModel : null,
      forkSession: !isCodex ? edited.claudeForkSession : null,
      persistSession: !isCodex ? edited.claudePersistSession : null,
      profile: isCodex ? edited.codexProfile : null,
      provider: session.provider,
      sandboxMode: isCodex && useCodexCustomPermissions
          ? null
          : edited.sandboxMode?.value,
      model: isCodex
          ? (useCodexProfile
                ? null
                : (normalizeCodexModelForAvailableList(
                        edited.model,
                        context.read<BridgeService>().codexModels,
                      ) ??
                      edited.model))
          : edited.claudeModel,
      modelReasoningEffort: isCodex && useCodexProfile
          ? null
          : (isCodex ? edited.modelReasoningEffort?.value : null),
      serviceTier: isCodex ? edited.codexSpeed.value : null,
      networkAccessEnabled: isCodex && useCodexCustomPermissions
          ? null
          : (isCodex ? edited.networkAccessEnabled : null),
      webSearchMode: isCodex && useCodexProfile
          ? null
          : (isCodex ? edited.webSearchMode?.value : null),
      additionalWritableRoots: !isCodex || !useCodexCustomPermissions
          ? edited.additionalWritableRoots
          : null,
      projectId: edited.projectId,
      projectName: workspace?.projectName,
      workspaceKind: edited.workspaceKind,
      resumeRequestId: resumeRequestId,
    );
    if (!bridge.isConnected) {
      AppToast.of(context)
          .show(AppLocalizations.of(context).resumeQueuedForReconnect);
    }

    // Persist per-session Claude settings for future resumes.
    if (!isCodex) {
      unawaited(
        saveClaudeSessionSettings(
          session.sessionId,
          _claudeSettingsFromParams(edited),
        ),
      );
    } else {
      unawaited(_saveProjectCodexProfileFromParams(edited));
    }
  }

  bool _isResumePending(BridgeService bridge, RecentSession session) {
    final provider = session.provider ?? Provider.claude.value;
    return bridge.offlinePendingActions.any((action) {
      return action.kind == OfflinePendingActionKind.resume &&
          action.sessionId == session.sessionId &&
          action.provider == provider;
    });
  }

  String _beginPendingResume({
    required String sessionId,
    required String projectPath,
    required String gitBranch,
    SessionWorkspaceInfo? workspace,
  }) {
    final requestId =
        'session-list:$sessionId:${DateTime.now().microsecondsSinceEpoch}';
    _clearFailedResumeCorrelation();
    _pendingResumeSessionId = sessionId;
    _pendingResumeRequestId = requestId;
    _pendingResumeProjectPath = projectPath;
    _pendingResumeGitBranch = gitBranch;
    _pendingResumeWorkspace = workspace;
    return requestId;
  }

  bool _matchesPendingResumeFailure(SystemMessage message) {
    if (_pendingResumeSessionId == null || _pendingResumeRequestId == null) {
      return false;
    }
    if (message.sourceSessionId != _pendingResumeSessionId) return false;
    return message.resumeRequestId == _pendingResumeRequestId;
  }

  bool _matchesPendingResumeSuccess(SystemMessage message) {
    if (_pendingResumeRequestId == null) return false;
    return message.resumeRequestId == _pendingResumeRequestId;
  }

  bool _matchesFailedResumeError(ErrorMessage message) {
    if (_failedResumeSessionId == null || _failedResumeRequestId == null) {
      return false;
    }
    // Bridge 1.106.0 and older send path_not_allowed for a rejected resume
    // without sessionId/requestId, right after session_resume_failed.
    if (message.errorCode == 'path_not_allowed' &&
        message.sessionId == null &&
        message.requestId == null) {
      return true;
    }
    if (message.sessionId != _failedResumeSessionId) return false;
    return message.requestId == _failedResumeRequestId;
  }

  void _clearPendingResumeState() {
    _pendingResumeProjectPath = null;
    _pendingResumeGitBranch = null;
    _pendingResumeWorkspace = null;
    _pendingResumeSessionId = null;
    _pendingResumeRequestId = null;
  }

  void _clearFailedResumeCorrelation() {
    _failedResumeSessionId = null;
    _failedResumeRequestId = null;
  }

  bool _hasPendingStart(BridgeService bridge, NewSessionParams params) {
    return bridge.offlinePendingActions.any((action) {
      return action.kind == OfflinePendingActionKind.start &&
          action.projectPath == params.projectPath &&
          action.provider == params.provider.value;
    });
  }

  void _stopSingleSessionImmediately(String sessionId) {
    context.read<BridgeService>().stopSession(sessionId);
  }

  void _stopSessionWithWorkersImmediately(String sessionId) {
    final bridge = context.read<BridgeService>();
    final sessions = context.read<ActiveSessionsCubit>().state;
    SessionInfo? target;
    for (final session in sessions) {
      if (session.id == sessionId) {
        target = session;
        break;
      }
    }
    if (target != null) {
      for (final worker in descendantWorkersOf(target, sessions)) {
        bridge.stopSession(worker.id);
      }
    }
    bridge.stopSession(sessionId);
  }

  Future<void> _stopSessionFromExplicitAction(String sessionId) =>
      _stopSession(sessionId, confirmParentState: false);

  Future<void> _stopSession(
    String sessionId, {
    bool confirmParentState = true,
  }) async {
    final sessions = context.read<ActiveSessionsCubit>().state;
    SessionInfo? target;
    for (final session in sessions) {
      if (session.id == sessionId) {
        target = session;
        break;
      }
    }
    if (target != null) {
      final workers = descendantWorkersOf(target, sessions);
      final hasActiveWorkers = workers.any(_sessionIsActiveOrHasBackground);
      final needsConfirm = confirmParentState
          ? sessionNeedsStopConfirmation(target, descendantWorkers: workers)
          : hasActiveWorkers;
      if (needsConfirm) {
        final confirmed = await _confirmStopSession(
          target,
          includeParentState: confirmParentState,
          hasActiveWorkers: hasActiveWorkers,
        );
        if (!confirmed || !mounted) return;
      }
    }
    _stopSessionWithWorkersImmediately(sessionId);
  }

  Future<bool> _confirmStopSession(
    SessionInfo session, {
    bool includeParentState = true,
    bool hasActiveWorkers = false,
  }) async {
    final l = AppLocalizations.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    final visualStatus = session.visualStatus;
    final isActive =
        includeParentState &&
        (visualStatus.primary == SessionPrimaryStatus.working ||
            visualStatus.primary == SessionPrimaryStatus.needsYou);
    final hasBackgroundTasks =
        includeParentState &&
        (session.backgroundTaskCount > 0 || session.backgroundAgentCount > 0);
    final message = switch ((isActive, hasBackgroundTasks, hasActiveWorkers)) {
      (true, true, true) => l.stopSessionConfirmActiveBackgroundAndWorkers,
      (true, true, false) => l.stopSessionConfirmActiveAndBackground,
      (true, false, true) => l.stopSessionConfirmActiveAndWorkers,
      (true, false, false) => l.stopSessionConfirmActive,
      (false, true, true) => l.stopSessionConfirmBackgroundAndWorkers,
      (false, true, false) => l.stopSessionConfirmBackground,
      (false, false, true) => l.stopSessionConfirmWorkers,
      (false, false, false) => l.stopSessionConfirmActive,
    };
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l.stopSession),
        content: Text(message),
        actions: [
          TextButton(
            key: const ValueKey('cancel_stop_session_button'),
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(l.cancel),
          ),
          FilledButton(
            key: const ValueKey('confirm_stop_session_button'),
            style: FilledButton.styleFrom(
              backgroundColor: colorScheme.error,
              foregroundColor: colorScheme.onError,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(l.stop),
          ),
        ],
      ),
    );
    return confirmed ?? false;
  }

  String? _connectedBridgeLabel({
    required SettingsState settingsState,
    required MachineManagerState? machineState,
  }) {
    if (widget.debugRecentSessions != null) return null;
    if (!settingsState.showBridgeNameInSessionList) return null;

    final machines = machineState?.machines ?? const <MachineWithStatus>[];

    final activeMachineId = settingsState.activeMachineId;
    if (activeMachineId != null) {
      for (final item in machines) {
        if (item.machine.id == activeMachineId) {
          return item.machine.displayName;
        }
      }
    }

    final url = context.read<BridgeService>().lastUrl;
    final machine = _machineForBridgeUrl(machines, url);
    if (machine != null) return machine.displayName;
    return _bridgeLabelFromUrl(url);
  }

  /// Status line under the Bridge name: how the app reaches the Bridge, or
  /// that it is reconnecting.
  String _connectionStatusLabel(
    AppLocalizations l,
    BridgeConnectionState connectionState,
    MachineManagerState? machineState,
  ) {
    if (connectionState == BridgeConnectionState.reconnecting) {
      return l.bridgeStatusReconnecting;
    }
    final url = context.read<BridgeService>().lastUrl;
    final machine = _machineForBridgeUrl(
      machineState?.machines ?? const <MachineWithStatus>[],
      url,
    );
    return switch (bridgeLinkKindOf(
      url,
      sshEnabled: machine?.sshEnabled ?? false,
    )) {
      BridgeLinkKind.local => l.bridgeStatusLocal,
      BridgeLinkKind.lan => l.bridgeStatusLan,
      BridgeLinkKind.tailscale => l.bridgeStatusTailscale,
      BridgeLinkKind.ssh => l.bridgeStatusSsh,
      BridgeLinkKind.other => l.bridgeStatusConnected,
    };
  }

  /// Whether the list header has room for the connection status. The iPhone
  /// Duo strip header and the macOS pane header have no title line, so there
  /// the reconnect banner stays.
  bool _headerShowsStatus(BuildContext context) {
    if (DuoStripScope.hasStrip(context)) return false;
    if (!widget.embedded) return true;
    return !resolveWorkspacePaneChrome(
      platform: Theme.of(context).platform,
      isAdaptiveWorkspace: true,
      isLeftPaneVisible: true,
      slot: WorkspacePaneSlot.left,
    ).useMacOSAdaptiveChrome;
  }

  Machine? _machineForBridgeUrl(List<MachineWithStatus> machines, String? url) {
    final uri = _bridgeUri(url);
    if (uri == null) return null;
    final port = uri.hasPort ? uri.port : 8765;
    for (final item in machines) {
      final machine = item.machine;
      if (endpointIdentityKey(machine.host, machine.port) ==
          endpointIdentityKey(uri.host, port)) {
        return machine;
      }
    }
    return null;
  }

  String? _bridgeLabelFromUrl(String? url) {
    final uri = _bridgeUri(url);
    if (uri == null || uri.host.isEmpty) return null;
    final port = uri.hasPort ? uri.port : 8765;
    return formatHostPort(uri.host, port);
  }

  /// Clear a stale health-check error on the machine card once the Bridge
  /// WebSocket (re)connects successfully.
  void _markConnectedMachineOnline() {
    final cubit = context.read<MachineManagerCubit?>();
    if (cubit == null) return;
    final uri = _bridgeUri(context.read<BridgeService>().lastUrl);
    if (uri == null || uri.host.isEmpty) return;
    cubit.markConnected(uri.host, uri.hasPort ? uri.port : 8765);
  }

  Uri? _bridgeUri(String? url) {
    if (url == null || url.isEmpty) return null;
    return Uri.tryParse(
      url.replaceFirst('ws://', 'http://').replaceFirst('wss://', 'https://'),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Read state from cubits. The dependencies are kept registered even when
    // the cached body is served below, so the list rebuilds once it is shown.
    final slState = context.watch<SessionListCubit>().state;
    final connectionState = widget.debugRecentSessions != null
        ? BridgeConnectionState.connected
        : context.watch<ConnectionCubit>().state;
    final sessions = context.watch<ActiveSessionsCubit>().state;
    final recentSessionsList = _factualRecentSessions(
      widget.debugRecentSessions ?? slState.sessions,
    );
    final workspaceProjects = context
        .watch<WorkspaceProjectsCubit>()
        .state
        .projects;

    final bridge = context.read<BridgeService>();
    final isBackgroundPaused =
        connectionState == BridgeConnectionState.disconnected &&
        bridge.isBackgroundConnectionPaused;
    final isConnected = connectionState == BridgeConnectionState.connected;
    final showConnectedUI =
        isConnected ||
        connectionState == BridgeConnectionState.reconnecting ||
        isBackgroundPaused;
    final displayConnectionState =
        isBackgroundPaused ||
            (connectionState == BridgeConnectionState.reconnecting &&
                !_showReconnectingIndicator)
        ? BridgeConnectionState.connected
        : connectionState;

    final l = AppLocalizations.of(context);

    // Try to get MachineManagerCubit if available
    final machineManagerCubit = context.watch<MachineManagerCubit?>();
    final machineState = machineManagerCubit?.state;
    final settingsState = context.watch<SettingsCubit>().state;
    final connectedBridgeLabel = _connectedBridgeLabel(
      settingsState: settingsState,
      machineState: machineState,
    );

    final canDisconnect =
        showConnectedUI ||
        _isAutoConnecting ||
        connectionState == BridgeConnectionState.connecting;
    final shell = WorkspaceShellScreen.maybeOf(context);
    _attachedShell = shell;
    if (shell != null) {
      shell.newSessionHandler = showConnectedUI ? _showNewSessionDialog : null;
      shell.revealHistoryHandler = () =>
          _homeContentKey.currentState?.revealHistory();
      shell.openSearchHandler = showConnectedUI
          ? () => _homeContentKey.currentState?.openSearch()
          : null;
      shell.refreshHandler = () => _handleWorkspaceReload(
        showConnectedUI: showConnectedUI,
        machineManagerCubit: machineManagerCubit,
      );
      shell.disconnectHandler = canDisconnect ? _disconnect : null;
      shell.selectSessionByIndexHandler = showConnectedUI
          ? (index) => _selectVisibleSessionByIndex(
              index,
              sessions: sessions,
              recentSessionsList: recentSessionsList,
              slState: slState,
            )
          : null;
    }

    return BlocProvider<UnseenSessionsCubit>.value(
      value: _unseenCubit,
      child: BlocBuilder<UnseenSessionsCubit, Set<String>>(
        builder: (context, unseenSessionIds) {
          shell?.updateUnseenSessionIds(unseenSessionIds);
          return BlocListener<ConnectionCubit, BridgeConnectionState>(
            listener: (context, nextState) {
              _syncReconnectingIndicator(nextState);
              // Clear auto-connecting spinner once we get any connection state update
              if (_isAutoConnecting) {
                setState(() => _isAutoConnecting = false);
              }
              if (nextState == BridgeConnectionState.connected) {
                _refresh();
                _markConnectedMachineOnline();
              }
            },
            child: _buildVisibleBody(
              () => Focus(
                autofocus: true,
                child: DismissKeyboardOnUserScroll(
                  child: _buildScaffoldBody(
                    context: context,
                    l: l,
                    showConnectedUI: showConnectedUI,
                    connectionState: connectionState,
                    displayConnectionState: displayConnectionState,
                    sessions: sessions,
                    recentSessionsList: recentSessionsList,
                    workspaceProjects: workspaceProjects,
                    slState: slState,
                    unseenSessionIds: unseenSessionIds,
                    machineState: machineState,
                    machineManagerCubit: machineManagerCubit,
                    connectedBridgeLabel: connectedBridgeLabel,
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  /// Returns the previously built list body while the list is obscured, so
  /// its subtree is not rebuilt on data changes. Builds (and caches) a fresh
  /// body whenever the list is visible.
  Widget _buildVisibleBody(Widget Function() build) {
    final cached = _lastVisibleBody;
    if (widget.obscured && cached != null) return cached;
    return _lastVisibleBody = build();
  }

  Widget _buildScaffoldBody({
    required BuildContext context,
    required AppLocalizations l,
    required bool showConnectedUI,
    required BridgeConnectionState connectionState,
    required BridgeConnectionState displayConnectionState,
    required List<SessionInfo> sessions,
    required List<RecentSession> recentSessionsList,
    required List<WorkspaceProject> workspaceProjects,
    required SessionListState slState,
    required Set<String> unseenSessionIds,
    required MachineManagerState? machineState,
    required MachineManagerCubit? machineManagerCubit,
    required String? connectedBridgeLabel,
  }) {
    final settings = context.watch<SettingsCubit>().state;
    final logoStyle = settings.logoStyle;
    final canDisconnect =
        showConnectedUI ||
        _isAutoConnecting ||
        connectionState == BridgeConnectionState.connecting;
    final chrome = resolveWorkspacePaneChrome(
      platform: Theme.of(context).platform,
      isAdaptiveWorkspace: false,
      isLeftPaneVisible: true,
      slot: WorkspacePaneSlot.center,
      isFullScreen: MacOSWindowChromeScope.isFullScreenOf(context),
    );
    List<Widget> headerSlivers(BuildContext context, bool innerBoxIsScrolled) =>
        widget.embedded
        ? []
        : [
            if (chrome.topInset > 0)
              SliverToBoxAdapter(child: SizedBox(height: chrome.topInset)),
            SessionListSliverAppBar(
              onOpenSettings: _openSettings,
              onTitleTap: _onTitleTap,
              onDisconnect: _disconnect,
              forceElevated: innerBoxIsScrolled,
              toolbarHeight: DuoStripScope.hasStrip(context)
                  ? DuoSlimHeader.height + 8
                  : chrome.toolbarHeight,
              bridgeLabel: connectedBridgeLabel,
              statusLabel: _connectionStatusLabel(
                AppLocalizations.of(context),
                displayConnectionState,
                machineState,
              ),
              reconnecting:
                  displayConnectionState == BridgeConnectionState.reconnecting,
              logoStyle: logoStyle,
              showActions: !DuoStripScope.hasStrip(context),
            ),
          ];

    final usageSummary = UsageStreamSummary(
      bridgeService: context.read<BridgeService>(),
      displayMode: settings.usageDisplayMode,
      hiddenUsageKeys: settings.hiddenUsageKeys,
      items: settings.usageSummaryItems,
      smart: settings.usageSummarySmart,
      providerOrder: usageProviderOrder(settings.enabledSessionTabs),
      onTap: _openUsage,
    );
    final content = _buildBodyContent(
      usageSummary: usageSummary,
      context: context,
      showConnectedUI: showConnectedUI,
      connectionState: connectionState,
      displayConnectionState: displayConnectionState,
      sessions: sessions,
      recentSessionsList: recentSessionsList,
      workspaceProjects: workspaceProjects,
      slState: slState,
      unseenSessionIds: unseenSessionIds,
      machineState: machineState,
      machineManagerCubit: machineManagerCubit,
      connectedBridgeLabel: connectedBridgeLabel,
    );

    final body = showConnectedUI
        ? NestedScrollView(headerSliverBuilder: headerSlivers, body: content)
        : content;
    final hasStrip = DuoStripScope.hasStrip(context);
    final shell = WorkspaceShellScreen.maybeOf(context);
    final bots = context.select<BotCubit?, (bool, bool, bool)>(
      (c) => (
        canDisconnect && (c?.state.showTabs(widget.embedded) ?? false),
        c?.state.botsSelected ?? false,
        c?.state.botsFirst ?? false,
      ),
    );
    final botsActive = bots.$1 && bots.$2;
    final showNewSession =
        !botsActive &&
        showConnectedUI &&
        MediaQuery.of(context).viewInsets.bottom == 0;
    final newSessionAction = showNewSession && !hasStrip
        ? _showNewSessionDialog
        : null;

    // With an iPhone Duo strip, a connected list puts search and New there;
    // settings and disconnect live in the bridge menu of the title.
    final compactConnectedStrip = showConnectedUI;
    return DuoStripActions(
      enabled: true,
      top: [
        if (compactConnectedStrip)
          ShortcutTooltip(
            message: l.search,
            shortcutId: 'quick_search',
            child: IconButton(
              key: const ValueKey('duo_search_button'),
              icon: const Icon(Icons.search),
              onPressed: () => _homeContentKey.currentState?.toggleSearch(),
            ),
          )
        else ...[
          ShortcutTooltip(
            message: l.settings,
            shortcutId: 'open_settings',
            child: IconButton(
              key: const ValueKey('settings_button'),
              icon: Badge(
                isLabelVisible: AppUpdateService.instance.cachedUpdate != null,
                smallSize: 8,
                child: const Icon(Icons.settings),
              ),
              onPressed: _openSettings,
            ),
          ),
          if (canDisconnect)
            IconButton(
              key: const ValueKey('disconnect_button'),
              icon: const Icon(Icons.link_off),
              onPressed: _disconnect,
              tooltip: l.disconnect,
            ),
        ],
      ],
      bottom: [
        if (showNewSession)
          DuoStripPrimaryButton(
            key: const ValueKey('new_session_fab'),
            onPressed: _showNewSessionDialog,
            // Same icon as the chats' new-session tool on the strip.
            icon: const Icon(Icons.edit_square),
            tooltip: l.newSession,
            shortcutId: 'new_session',
          ),
      ],
      child: Scaffold(
        extendBody: bots.$1,
        appBar: widget.embedded
            ? PreferredSize(
                preferredSize: Size.fromHeight(
                  resolveWorkspacePaneChrome(
                    platform: Theme.of(context).platform,
                    isAdaptiveWorkspace: true,
                    isLeftPaneVisible: true,
                    slot: WorkspacePaneSlot.left,
                  ).toolbarHeight,
                ),
                child: SafeArea(
                  bottom: false,
                  child: SessionListPaneHeader(
                    onTitleTap: _onTitleTap,
                    onOpenSettings: _openSettings,
                    onDisconnect: canDisconnect ? _disconnect : null,
                    onToggleSidebar: !hasStrip && shell != null
                        ? shell.toggleSidebar
                        : null,
                    bridgeLabel: connectedBridgeLabel,
                    statusLabel: showConnectedUI
                        ? _connectionStatusLabel(
                            l,
                            displayConnectionState,
                            machineState,
                          )
                        : null,
                    reconnecting:
                        displayConnectionState ==
                        BridgeConnectionState.reconnecting,
                    logoStyle: logoStyle,
                    showLogo: showConnectedUI,
                    showActions: !hasStrip,
                  ),
                ),
              )
            : showConnectedUI || hasStrip || botsActive
            ? null
            : chrome.wrapAppBar(
                AppBar(
                  toolbarHeight: chrome.toolbarHeight,
                  actions: [
                    ShortcutTooltip(
                      message: l.settings,
                      shortcutId: 'open_settings',
                      child: IconButton(
                        key: const ValueKey('settings_button'),
                        icon: Badge(
                          isLabelVisible:
                              AppUpdateService.instance.cachedUpdate != null,
                          smallSize: 8,
                          child: const Icon(Icons.settings),
                        ),
                        onPressed: _openSettings,
                      ),
                    ),
                    if (canDisconnect)
                      IconButton(
                        key: const ValueKey('disconnect_button'),
                        icon: const Icon(Icons.link_off),
                        onPressed: _disconnect,
                        tooltip: l.disconnect,
                      ),
                  ],
                ),
              ),
        body: bots.$1
            ? IndexedStack(
                index: botsActive ? 1 : 0,
                children: [
                  TickerMode(enabled: !botsActive, child: body),
                  TickerMode(
                    enabled: botsActive,
                    child: NestedScrollView(
                      headerSliverBuilder: headerSlivers,
                      body: BotTabContent(usageSummary: usageSummary),
                    ),
                  ),
                ],
              )
            : body,
        bottomNavigationBar: bots.$1
            ? BotTabs(
                botsFirst: bots.$3,
                selected: botsActive,
                onNewSession: newSessionAction,
              )
            : null,
        floatingActionButtonLocation: widget.embedded
            ? FloatingActionButtonLocation.startFloat
            : FloatingActionButtonLocation.endFloat,
        floatingActionButton: !bots.$1 && newSessionAction != null
            ? Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: FloatingActionButton.extended(
                  key: const ValueKey('new_session_fab'),
                  heroTag: null,
                  onPressed: newSessionAction,
                  icon: const Icon(Icons.add),
                  label: const Text('New'),
                ),
              )
            : null,
      ),
    );
  }

  Widget _buildBodyContent({
    required Widget usageSummary,
    required BuildContext context,
    required bool showConnectedUI,
    required BridgeConnectionState connectionState,
    required BridgeConnectionState displayConnectionState,
    required List<SessionInfo> sessions,
    required List<RecentSession> recentSessionsList,
    required List<WorkspaceProject> workspaceProjects,
    required SessionListState slState,
    required Set<String> unseenSessionIds,
    required MachineManagerState? machineState,
    required MachineManagerCubit? machineManagerCubit,
    required String? connectedBridgeLabel,
  }) {
    if (showConnectedUI) {
      final bridge = context.read<BridgeService>();
      final settingsState = context.watch<SettingsCubit>().state;
      final allowedProviderFilters = providerFiltersForEnabledTabs(
        settingsState.visibleSessionTabs(bridge.availableOptionalProviders),
      );
      final effectiveProviderFilter = coerceProviderFilter(
        slState.providerFilter,
        allowedProviderFilters,
      );
      // Only settings can invalidate a saved filter. A missing capability
      // may still arrive after connecting.
      final settingsAllowedFilters = providerFiltersForEnabledTabs(
        settingsState.enabledSessionTabs,
      );
      if (!settingsAllowedFilters.contains(slState.providerFilter)) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          context.read<SessionListCubit>().applyEnabledAgents(
            context.read<SettingsCubit>().state.enabledSessionTabs,
          );
        });
      }
      final content = StreamBuilder<List<OfflinePendingAction>>(
        stream: bridge.offlinePendingActionsStream,
        initialData: bridge.offlinePendingActions,
        builder: (context, snapshot) {
          final cachedHome = _lastVisibleHomeContent;
          if (widget.obscured && cachedHome != null) return cachedHome;
          final offlinePendingActions =
              snapshot.data ?? const <OfflinePendingAction>[];
          return _lastVisibleHomeContent = RefreshIndicator(
            onRefresh: () async => _refresh(),
            child: HomeContent(
              key: _homeContentKey,
              embedded: widget.embedded,
              connectionState: displayConnectionState,
              showReconnectBanner: !_headerShowsStatus(context),
              bridgeVersion: bridge.bridgeVersion,
              latestBridgeVersion: machineState?.latestBridgeVersion,
              sessions: sessions,
              offlinePendingActions: offlinePendingActions,
              recentSessions: recentSessionsList,
              workspaceProjects: workspaceProjects,
              accumulatedProjectPaths: slState.accumulatedProjectPaths,
              collapsedProjectPaths: slState.collapsedProjectPaths,
              loadingProjectPaths: slState.loadingProjectPaths,
              exhaustedProjectPaths: slState.exhaustedProjectPaths,
              projectSessionDisplayLimits: slState.projectSessionDisplayLimits,
              pinnedSessionKeys: slState.pinnedSessionKeys,
              prioritizePinnedRecentSessions:
                  slState.prioritizePinnedRecentSessions,
              pinnedProjectPaths: slState.pinnedProjectPaths,
              prioritizePinnedRunningSessions:
                  settingsState.prioritizePinnedRunningSessions,
              searchQuery: slState.searchQuery,
              isLoadingMore: slState.isLoadingMore,
              isInitialLoading:
                  widget.debugRecentSessions == null &&
                  slState.isInitialLoading,
              hasMoreSessions: slState.hasMore,
              archivingSessionIds: _archiveRequests.pendingSessionIds,
              unseenSessionIds: unseenSessionIds,
              currentProjectFilter: bridge.currentProjectFilter,
              onNewSession: _showNewSessionDialog,
              onTapRunning:
                  (
                    sessionId, {
                    String? projectPath,
                    SessionWorkspaceInfo? workspace,
                    String? gitBranch,
                    String? worktreePath,
                    String? provider,
                    String? permissionMode,
                    String? sandboxMode,
                    String? approvalPolicy,
                    String? approvalsReviewer,
                  }) => _navigateToChat(
                    sessionId,
                    projectPath: projectPath,
                    workspace: workspace,
                    gitBranch: gitBranch,
                    worktreePath: worktreePath,
                    provider: Provider.fromValue(provider),
                    permissionMode: permissionMode,
                    sandboxMode: sandboxMode,
                    approvalPolicy: approvalPolicy,
                    approvalsReviewer: approvalsReviewer,
                  ),
              onStopSession: _stopSession,
              onStopSessionImmediately: _stopSessionFromExplicitAction,
              onCancelOfflinePendingAction: (actionId) =>
                  unawaited(bridge.cancelOfflinePendingAction(actionId)),
              onApprovePermission:
                  (sessionId, toolUseId, {bool clearContext = false}) {
                    final bridge = context.read<BridgeService>();
                    bridge.markToolUseResponded(sessionId, toolUseId);
                    bridge.send(
                      ClientMessage.approve(
                        toolUseId,
                        sessionId: sessionId,
                        clearContext: clearContext,
                      ),
                    );
                    bridge.clearSessionPendingInput(sessionId);
                  },
              onApproveAlways: (sessionId, toolUseId) {
                final bridge = context.read<BridgeService>();
                bridge.markToolUseResponded(sessionId, toolUseId);
                bridge.send(
                  ClientMessage.approveAlways(toolUseId, sessionId: sessionId),
                );
                bridge.clearSessionPendingInput(sessionId);
              },
              onRejectPermission: (sessionId, toolUseId, {message}) {
                final bridge = context.read<BridgeService>();
                bridge.markToolUseResponded(sessionId, toolUseId);
                bridge.send(
                  ClientMessage.reject(
                    toolUseId,
                    message: message,
                    sessionId: sessionId,
                  ),
                );
                bridge.clearSessionPendingInput(sessionId);
              },
              onAnswerQuestion: (sessionId, toolUseId, result) {
                final bridge = context.read<BridgeService>();
                bridge.markToolUseResponded(sessionId, toolUseId);
                bridge.send(
                  ClientMessage.answer(toolUseId, result, sessionId: sessionId),
                );
                bridge.clearSessionPendingInput(sessionId);
              },
              onResumeSession: _resumeSession,
              onToggleRecentSessionPinned: (session) => context
                  .read<SessionListCubit>()
                  .toggleRecentSessionPinned(session),
              onRenameRecentSession: (session) =>
                  unawaited(_renameRecentSession(session)),
              onLongPressRecentSession: _showRecentSessionActions,
              onArchiveSession: _archiveSession,
              onLongPressRunningSession: _showRunningSessionActions,
              onToggleRunningSessionPinned: (session) => context
                  .read<SessionListCubit>()
                  .toggleRunningSessionPinned(session),
              onRenameRunningSession: (session) =>
                  unawaited(_renameRunningSession(session)),
              onSelectProject: (path) =>
                  context.read<SessionListCubit>().selectProject(path),
              onLoadMore: () => context.read<SessionListCubit>().loadMore(),
              onLoadMoreProject: (path) =>
                  context.read<SessionListCubit>().loadMoreProject(path),
              onToggleProjectCollapsed: (path) =>
                  context.read<SessionListCubit>().toggleProjectCollapsed(path),
              onToggleProjectPinned: (path) =>
                  context.read<SessionListCubit>().toggleProjectPinned(path),
              onOpenProjectGitHub: (session) =>
                  unawaited(_openProjectGitHub(session)),
              providerFilter: effectiveProviderFilter,
              namedOnly: slState.namedOnly,
              filters: slState.filters,
              supportsAdvancedFilters: bridge.supportsRecentSessionFilters,
              providerFilterOptions: allowedProviderFilters,
              onToggleProvider: () => context
                  .read<SessionListCubit>()
                  .toggleProviderFilter(allowedFilters: allowedProviderFilters),
              onToggleNamed: () =>
                  context.read<SessionListCubit>().toggleNamedOnly(),
              appUpdateInfo: _appUpdateInfo,
              onDismissAppUpdate: _dismissAppUpdate,
              showMacOSNativeAppBanner: _showMacOSNativeAppBanner,
              onDismissMacOSNativeAppBanner: _dismissMacOSNativeAppBanner,
              onOpenBridgeSettings: _openBridgeSettings,
              onOpenSupportSettings: _openSupportSettings,
              connectedBridgeLabel: connectedBridgeLabel,
              usageSummary: usageSummary,
            ),
          );
        },
      );

      return content;
    }

    if (_isAutoConnecting ||
        connectionState == BridgeConnectionState.connecting) {
      return SessionListLoadingView(embedded: widget.embedded);
    }

    return _ConnectFormWidget(
      logoStyle: context.select<SettingsCubit, LogoStyle>(
        (cubit) => cubit.state.logoStyle,
      ),
      onLogoTap: _onTitleTap,
      protocolCompatibility: context
          .read<BridgeService>()
          .protocolCompatibility,
      authRejection: context.watch<BridgeAuthRejectionCubit?>()?.state,
      machines: machineState?.machines ?? [],
      startingMachineId: machineState?.startingMachineId,
      updatingMachineId: machineState?.updatingMachineId,
      latestBridgeVersion: machineState?.latestBridgeVersion,
      onScanQrCode: _scanQrCode,
      onConnectFromClipboard: _connectFromClipboard,
      onViewSetupGuide: () {
        final shell = WorkspaceShellScreen.maybeOf(context);
        if (shell != null) {
          shell.openSetupGuideCenter();
          return;
        }
        context.router.push(SetupGuideRoute());
      },
      onConnectToMachine: _connectToMachine,
      onStartMachine: _startMachine,
      onEditMachine: _editMachine,
      onPairMachine: _pairRejectedBridge,
      onDeleteMachine: _deleteMachine,
      onToggleFavorite: _toggleFavorite,
      onUpdateMachine: _updateMachine,
      onStopMachine: _stopMachine,
      onAddMachine: _addMachine,
      onRefreshMachines: () => machineManagerCubit?.refreshAll(),
    );
  }

  // ---- Machine Management ----

  void _connectToMachine(MachineWithStatus m) async {
    await _connectToMachineConfig(m.machine);
  }

  Future<bool> _connectToMachineConfig(
    Machine machine, {
    bool Function()? shouldConnect,
  }) async {
    final cubit = context.read<MachineManagerCubit>();
    final bridge = context.read<BridgeService>();
    final tunnelService = context.read<SshBridgeTunnelService?>();
    unawaited(cubit.refreshLatestBridgeVersionIfStale());
    late final String wsUrl;
    // Asked once, also when the connection runs again after the user has
    // accepted an SSH host key.
    String? typedPassword;
    try {
      wsUrl = await runWithSshHostKeyApproval(
        context,
        trust: cubit.trustSshHostKey,
        action: () => cubit.buildWsUrl(
          machine.id,
          promptForPassword: () async =>
              typedPassword ??= await _promptForPassword(machine.displayName),
        ),
      );
    } on SshHostKeyProblem {
      // Already shown to the user.
      return false;
    } catch (e) {
      if (mounted) {
        AppToast.of(context).show(e.toString());
      }
      return false;
    }
    if (!_canContinueConnection(shouldConnect)) {
      await tunnelService?.closeAll();
      return false;
    }
    final apiKey = await cubit.getApiKey(machine.id);
    if (!_canContinueConnection(shouldConnect)) {
      await tunnelService?.closeAll();
      return false;
    }

    final resolvedMachine = cubit.getMachine(machine.id) ?? machine;
    final usesEncryptedTunnel =
        resolvedMachine.sshJumpHost?.trim().isNotEmpty == true;
    final actualUseSsl = wsUrl.startsWith('wss://');
    if (!usesEncryptedTunnel && actualUseSsl != resolvedMachine.useSsl) {
      await tunnelService?.closeAll();
      return await _connectToMachineConfig(
        resolvedMachine,
        shouldConnect: shouldConnect,
      );
    }
    if (shouldConfirmAutomaticWsWithApiKey(
      connectionMode: resolvedMachine.connectionMode,
      useSsl: actualUseSsl,
      usesEncryptedTunnel: usesEncryptedTunnel,
      apiKey: apiKey,
    )) {
      final shouldContinue = await _confirmAutomaticWsWithApiKey();
      if (shouldContinue != true || !_canContinueConnection(shouldConnect)) {
        await tunnelService?.closeAll();
        return false;
      }
    }

    final machineBeforeRecord = cubit.getMachine(machine.id) ?? machine;
    if (!_hasSameConnectionTarget(resolvedMachine, machineBeforeRecord)) {
      await tunnelService?.closeAll();
      return await _connectToMachineConfig(
        machineBeforeRecord,
        shouldConnect: shouldConnect,
      );
    }

    // Record connection without overwriting a transport that may have been
    // resolved while buildWsUrl was awaiting an SSH tunnel or health check.
    await cubit.recordConnection(
      host: machineBeforeRecord.host,
      port: machineBeforeRecord.port,
      apiKey: apiKey,
    );

    if (!_canContinueConnection(shouldConnect)) {
      await tunnelService?.closeAll();
      return false;
    }
    final machineBeforeConnect = cubit.getMachine(machine.id) ?? machine;
    if (!_hasSameConnectionTarget(machineBeforeRecord, machineBeforeConnect)) {
      await tunnelService?.closeAll();
      return await _connectToMachineConfig(
        machineBeforeConnect,
        shouldConnect: shouldConnect,
      );
    }
    if (!mounted) return false;
    await WorkspaceShellScreen.maybeOf(context)
        ?.prepareForBridgeConnection(wsUrl);
    if (!_canContinueConnection(shouldConnect)) return false;
    bridge.connect(wsUrl);
    bridge.savePreferences(machineBeforeConnect.wsUrl);
    if (tunnelService != null) {
      unawaited(tunnelService.closeAllExcept(machine.id));
    }
    return true;
  }

  bool _canContinueConnection(bool Function()? shouldConnect) =>
      mounted && (shouldConnect?.call() ?? true);

  bool _hasSameConnectionTarget(Machine before, Machine after) =>
      before.host == after.host &&
      before.port == after.port &&
      before.useSsl == after.useSsl &&
      before.connectionMode == after.connectionMode &&
      before.sshEnabled == after.sshEnabled &&
      before.sshUsername == after.sshUsername &&
      before.sshPort == after.sshPort &&
      before.sshAuthType == after.sshAuthType &&
      before.sshJumpHost == after.sshJumpHost &&
      before.sshJumpPort == after.sshJumpPort &&
      before.sshJumpUsername == after.sshJumpUsername &&
      before.sshJumpAuthType == after.sshJumpAuthType;

  void _toggleFavorite(MachineWithStatus m) {
    context.read<MachineManagerCubit>().toggleFavorite(m.machine.id);
  }

  void _updateMachine(MachineWithStatus m) async {
    final cubit = context.read<MachineManagerCubit>();
    final l = AppLocalizations.of(context);

    String? password;
    if (m.machine.sshAuthType == SshAuthType.password) {
      final savedPassword = await cubit.getSshPassword(m.machine.id);
      password = savedPassword;
      if (password == null || password.isEmpty) {
        password = await _promptForPassword(m.machine.displayName);
        if (password == null) return; // User cancelled
      }
    }

    if (!mounted) return;
    final success = await _runSshAction(
      () => cubit.updateBridge(m.machine.id, password: password),
    );
    if (success == null) return;

    if (success && mounted) {
      AppToast.of(context).show(l.bridgeServerUpdated);
    } else if (mounted) {
      final error = cubit.state.error;
      AppToast.of(context).show(error ?? l.failedToUpdateServer);
    }
  }

  void _startMachine(MachineWithStatus m) async {
    final cubit = context.read<MachineManagerCubit>();
    final l = AppLocalizations.of(context);

    String? password;
    if (m.machine.sshAuthType == SshAuthType.password) {
      final savedPassword = await cubit.getSshPassword(m.machine.id);
      password = savedPassword;
      if (password == null || password.isEmpty) {
        password = await _promptForPassword(m.machine.displayName);
        if (password == null) return; // User cancelled
      }
    }

    if (!mounted) return;
    final success = await _runSshAction(
      () => cubit.startBridge(m.machine.id, password: password),
    );
    if (success == null) return;

    if (success && mounted) {
      AppToast.of(context).show(l.bridgeServerStarted);
    } else if (mounted) {
      final error = cubit.state.error;
      AppToast.of(context).show(error ?? l.failedToStartServer);
    }
  }

  void _stopMachine(MachineWithStatus m) async {
    final cubit = context.read<MachineManagerCubit>();
    final l = AppLocalizations.of(context);

    String? password;
    if (m.machine.sshAuthType == SshAuthType.password) {
      final savedPassword = await cubit.getSshPassword(m.machine.id);
      password = savedPassword;
      if (password == null || password.isEmpty) {
        password = await _promptForPassword(m.machine.displayName);
        if (password == null) return; // User cancelled
      }
    }

    if (!mounted) return;
    final success = await _runSshAction(
      () => cubit.stopBridge(m.machine.id, password: password),
    );
    if (success == null) return;

    if (success && mounted) {
      AppToast.of(context).show(l.bridgeServerStopped);
    } else if (mounted) {
      final error = cubit.state.error;
      AppToast.of(context).show(error ?? l.failedToStopServer);
    }
  }

  /// Runs a Bridge start, stop or update over SSH, letting the user confirm
  /// an SSH host key that is seen for the first time. Null when a host key
  /// kept [action] from running; the user has been told why.
  Future<bool?> _runSshAction(Future<bool> Function() action) async {
    try {
      return await runWithSshHostKeyApproval(
        context,
        trust: context.read<MachineManagerCubit>().trustSshHostKey,
        action: action,
      );
    } on SshHostKeyProblem {
      return null;
    }
  }

  Future<String?> _promptForPassword(String machineName) async {
    final controller = TextEditingController();
    final l = AppLocalizations.of(context);
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l.sshPassword),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(l.sshPasswordPrompt(machineName)),
            const SizedBox(height: 16),
            TextField(
              controller: controller,
              obscureText: true,
              autofocus: true,
              decoration: InputDecoration(
                labelText: l.password,
                border: const OutlineInputBorder(),
              ),
              onSubmitted: (v) => Navigator.pop(ctx, v),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(l.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, controller.text),
            child: Text(l.connect),
          ),
        ],
      ),
    );
  }

  void _editMachine(MachineWithStatus m) async {
    final cubit = context.read<MachineManagerCubit>();
    final apiKey = await cubit.getApiKey(m.machine.id);
    final sshPassword = await cubit.getSshPassword(m.machine.id);
    final sshPrivateKey = await cubit.getSshPrivateKey(m.machine.id);
    final sshJumpPassword = await cubit.getSshJumpPassword(m.machine.id);
    final sshJumpPrivateKey = await cubit.getSshJumpPrivateKey(m.machine.id);

    if (!mounted) return;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      constraints: macOSModalBottomSheetConstraints(context),
      backgroundColor: Colors.transparent,
      builder: (ctx) => MachineEditSheet(
        machine: m.machine,
        existingApiKey: apiKey,
        existingSshPassword: sshPassword,
        existingSshPrivateKey: sshPrivateKey,
        existingSshJumpPassword: sshJumpPassword,
        existingSshJumpPrivateKey: sshJumpPrivateKey,
        onSave:
            ({
              required machine,
              apiKey,
              sshPassword,
              sshPrivateKey,
              sshJumpPassword,
              sshJumpPrivateKey,
            }) async {
              await cubit.updateMachine(
                machine,
                apiKey: apiKey,
                sshPassword: sshPassword,
                sshPrivateKey: sshPrivateKey,
                sshJumpPassword: sshJumpPassword,
                sshJumpPrivateKey: sshJumpPrivateKey,
                clearCredentials:
                    !machine.sshEnabled ||
                    machine.sshAuthType != m.machine.sshAuthType,
                clearJumpCredentials:
                    machine.sshJumpHost == null ||
                    machine.sshJumpAuthType != m.machine.sshJumpAuthType,
              );
              await cubit.checkHealth(machine.id);
            },
        onTestConnection: cubit.testConnectionWithCredentials,
        onTrustSshHostKey: cubit.trustSshHostKey,
        onRemoveSshHostKey: cubit.forgetSshHostKey,
      ),
    );
  }

  void _deleteMachine(MachineWithStatus m) async {
    final l = AppLocalizations.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l.deleteMachine),
        content: Text(l.deleteMachineConfirm(m.machine.displayName)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(l.cancel),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(l.delete),
          ),
        ],
      ),
    );

    if (confirmed == true && mounted) {
      context.read<MachineManagerCubit>().deleteMachine(m.machine.id);
    }
  }

  /// Desktop and web connect to other machines by hand, so adding one starts
  /// from a single field. Mobile pairs by QR code and keeps the full form.
  void _addMachine() {
    if (kIsWeb || isDesktopPlatform) {
      _showQuickConnectSheet();
    } else {
      _showAddMachineForm();
    }
  }

  void _showQuickConnectSheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      constraints: macOSModalBottomSheetConstraints(context),
      backgroundColor: Colors.transparent,
      builder: (ctx) => MachineQuickConnectSheet(
        readClipboard: widget.clipboardReader ?? defaultClipboardTextReader,
        onCheck: _checkQuickConnectTarget,
        // Added by hand, like the full form: keep it as a favorite. A
        // pasted address is asked about first, like a copied link.
        onConnect: (target, apiKey, {required pasted}) => pasted
            ? _connectFromParams(
                ConnectionParams(
                  serverUrl: target,
                  token: apiKey,
                  origin: ConnectionParamsOrigin.clipboard,
                ),
                addedByHand: true,
              )
            : _connectWithParams(target, apiKey, markFavorite: true),
        onOpenAdvanced: _showAddMachineForm,
      ),
    );
  }

  /// Asks the Bridge's public health endpoint whether it is there and whether
  /// it needs an API key. No credentials are sent.
  Future<QuickConnectCheck> _checkQuickConnectTarget(String target) async {
    Map<String, dynamic>? health;
    if (target.startsWith('ws://') || target.startsWith('wss://')) {
      health = await BridgeService.checkHealth(target);
    } else {
      final uri = Uri.tryParse('ws://$target');
      if (uri == null || uri.host.isEmpty) {
        return const QuickConnectCheck(reachable: false);
      }
      final probe = await BridgeEndpointProbe().probe(
        host: uri.host,
        port: uri.hasPort ? uri.port : 8765,
        mode: BridgeConnectionMode.automatic,
      );
      health = probe.health;
    }
    return QuickConnectCheck(
      reachable: health != null,
      authRequired: health?['auth'] == 'required',
    );
  }

  void _showAddMachineForm() {
    final cubit = context.read<MachineManagerCubit>();
    Machine? savedMachine;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      constraints: macOSModalBottomSheetConstraints(context),
      backgroundColor: Colors.transparent,
      builder: (ctx) => MachineEditSheet(
        onSave:
            ({
              required machine,
              apiKey,
              sshPassword,
              sshPrivateKey,
              sshJumpPassword,
              sshJumpPrivateKey,
            }) async {
              final newMachine = cubit.createNewMachine(
                name: machine.name,
                host: machine.host,
                port: machine.port,
                useSsl: machine.useSsl,
              );
              await cubit.addMachine(
                newMachine.copyWith(
                  useSsl: machine.useSsl,
                  connectionMode: machine.connectionMode,
                  sshEnabled: machine.sshEnabled,
                  sshUsername: machine.sshUsername,
                  sshPort: machine.sshPort,
                  sshAuthType: machine.sshAuthType,
                  sshJumpHost: machine.sshJumpHost,
                  sshJumpPort: machine.sshJumpPort,
                  sshJumpUsername: machine.sshJumpUsername,
                  sshJumpAuthType: machine.sshJumpAuthType,
                  isFavorite: true, // New manually added machines are favorites
                ),
                apiKey: apiKey,
                sshPassword: sshPassword,
                sshPrivateKey: sshPrivateKey,
                sshJumpPassword: sshJumpPassword,
                sshJumpPrivateKey: sshJumpPrivateKey,
              );
              savedMachine = cubit.findByHostPort(machine.host, machine.port);
            },
        onSaveAndConnect: (machine, apiKey) {
          final saved = savedMachine;
          if (saved?.sshJumpHost?.trim().isNotEmpty == true) {
            unawaited(_connectToMachineConfig(saved!));
          } else if (saved != null) {
            _connectWithParams(
              saved.wsUrl,
              apiKey,
              requestedConnectionMode: saved.connectionMode,
            );
          } else {
            _connectWithParams(machine.wsUrl, apiKey);
          }
        },
        onTestConnection: cubit.testConnectionWithCredentials,
        onTrustSshHostKey: cubit.trustSshHostKey,
        onRemoveSshHostKey: cubit.forgetSshHostKey,
      ),
    );
  }
}

class _SetupStep extends StatelessWidget {
  final String number;
  final String title;
  final String? detail;
  final String? command;

  const _SetupStep({
    required this.number,
    required this.title,
    this.detail,
    this.command,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CircleAvatar(
            radius: 10,
            backgroundColor: cs.primaryContainer,
            child: Text(
              number,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: cs.onPrimaryContainer,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (detail != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    detail!,
                    style: TextStyle(
                      fontSize: 12,
                      color: cs.onSurfaceVariant,
                      height: 1.4,
                    ),
                  ),
                ],
                if (command != null) ...[
                  const SizedBox(height: 4),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: cs.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: SelectableText(
                      command!,
                      style: TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 11,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ConnectFormWidget extends StatelessWidget {
  final ProtocolCompatibility? protocolCompatibility;
  final BridgeAuthRejection? authRejection;
  final List<MachineWithStatus> machines;
  final String? startingMachineId;
  final String? updatingMachineId;
  final String? latestBridgeVersion;
  final VoidCallback onScanQrCode;
  final VoidCallback onConnectFromClipboard;
  final VoidCallback onViewSetupGuide;
  final ValueChanged<MachineWithStatus> onConnectToMachine;
  final ValueChanged<MachineWithStatus> onStartMachine;
  final ValueChanged<MachineWithStatus> onEditMachine;
  final ValueChanged<MachineWithStatus> onPairMachine;
  final ValueChanged<MachineWithStatus> onDeleteMachine;
  final ValueChanged<MachineWithStatus> onToggleFavorite;
  final ValueChanged<MachineWithStatus> onUpdateMachine;
  final ValueChanged<MachineWithStatus> onStopMachine;
  final VoidCallback onAddMachine;
  final VoidCallback? onRefreshMachines;

  final LogoStyle logoStyle;
  final VoidCallback onLogoTap;

  const _ConnectFormWidget({
    required this.logoStyle,
    required this.onLogoTap,
    this.protocolCompatibility,
    this.authRejection,
    required this.machines,
    this.startingMachineId,
    this.updatingMachineId,
    this.latestBridgeVersion,
    required this.onScanQrCode,
    required this.onConnectFromClipboard,
    required this.onViewSetupGuide,
    required this.onConnectToMachine,
    required this.onStartMachine,
    required this.onEditMachine,
    required this.onPairMachine,
    required this.onDeleteMachine,
    required this.onToggleFavorite,
    required this.onUpdateMachine,
    required this.onStopMachine,
    required this.onAddMachine,
    this.onRefreshMachines,
  });

  @override
  Widget build(BuildContext context) {
    return ConnectForm(
      logoStyle: logoStyle,
      onLogoTap: onLogoTap,
      protocolCompatibility: protocolCompatibility,
      authRejection: authRejection,
      onScanQrCode: onScanQrCode,
      onConnectFromClipboard: onConnectFromClipboard,
      onViewSetupGuide: onViewSetupGuide,
      // Machine management
      machines: machines,
      startingMachineId: startingMachineId,
      updatingMachineId: updatingMachineId,
      latestBridgeVersion: latestBridgeVersion,
      onConnectToMachine: onConnectToMachine,
      onStartMachine: onStartMachine,
      onEditMachine: onEditMachine,
      onPairMachine: onPairMachine,
      onDeleteMachine: onDeleteMachine,
      onToggleFavorite: onToggleFavorite,
      onUpdateMachine: onUpdateMachine,
      onStopMachine: onStopMachine,
      onAddMachine: onAddMachine,
      onRefreshMachines: onRefreshMachines,
    );
  }
}
