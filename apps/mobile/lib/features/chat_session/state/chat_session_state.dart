import 'package:freezed_annotation/freezed_annotation.dart';

import '../../../models/messages.dart';
import '../../../widgets/slash_command_sheet.dart' show SlashCommand;

import 'older_history.dart';

part 'chat_session_state.freezed.dart';

/// Core state for a single chat session, managed by [ChatSessionNotifier].
@freezed
abstract class ChatSessionState with _$ChatSessionState {
  const ChatSessionState._();

  AntigravitySettings? get antigravitySettings => acpSettings;

  /// Everything the chat has in memory: [olderHistory], then [entries].
  List<ChatEntry> get loadedEntries =>
      olderHistory.isEmpty ? entries : [...olderHistory.entries, ...entries];

  const factory ChatSessionState({
    // Process status
    @Default(ProcessStatus.starting) ProcessStatus status,
    @Default(false) bool waitingForBackground,

    // Messages
    @Default([]) List<ChatEntry> entries,

    // Messages older than [loadedEntries] exist; the Bridge has all of them.
    @Default(false) bool olderHistoryAvailable,

    // The ones among them the user has scrolled up to.
    @Default(OlderHistory()) OlderHistory olderHistory,

    // Approval / AskUserQuestion
    @Default(ApprovalState.none()) ApprovalState approval,

    // Session metadata
    String? claudeSessionId,
    String? projectPath,
    String? worktreePath,
    String? gitBranch,
    @Default('') String explorerCurrentPath,
    @Default([]) List<String> recentPeekedFiles,

    // Flags
    @Default(false) bool pastHistoryLoaded,
    @Default(false) bool bulkLoading,
    @Default(false) bool inPlanMode,
    @Default(false) bool collapseToolResults,
    @Default(false) bool sessionUnavailable,
    @Default(false) bool sessionContextLoaded,

    // Legacy permission mode kept for compatibility with older bridge/app flows.
    @Default(PermissionMode.defaultMode) PermissionMode permissionMode,

    // Canonical session modes
    @Default(ExecutionMode.defaultMode) ExecutionMode executionMode,
    @Default(CodexApprovalPolicy.onRequest)
    CodexApprovalPolicy codexApprovalPolicy,
    @Default('user') String codexApprovalsReviewer,
    @Default(CodexPermissionsMode.defaultPermissions)
    CodexPermissionsMode codexPermissionsMode,
    String? codexModel,
    ReasoningEffort? codexModelReasoningEffort,
    @Default(CodexSpeed.standard) CodexSpeed codexSpeed,

    // Claude model settings selected for this session (claude_settings).
    String? claudeModel,
    ClaudeEffort? claudeEffort,
    @Default(false) bool claudeFastMode,
    @Default(false) bool claudeUltracode,

    // Model and permission modes from ACP system events and session summaries.
    AcpSettings? acpSettings,
    @Default(false) bool planMode,

    // Sandbox mode - Freezed default is .on but Cubit constructor overrides
    // based on provider (Claude=off, Codex=on).
    @Default(SandboxMode.on) SandboxMode sandboxMode,

    // Tool use IDs hidden by tool_use_summary (subagent compression)
    @Default({}) Set<String> hiddenToolUseIds,

    // Rewind preview (dry-run result)
    RewindPreviewMessage? rewindPreview,

    // Cost tracking
    @Default(0.0) double totalCost,
    Duration? totalDuration,

    // Context window and cost of the whole conversation, from the Bridge.
    SessionUsageMessage? sessionUsage,

    // Slash commands available in this session
    @Default([]) List<SlashCommand> slashCommands,

    // Codex conversation queue (Bridge is the source of truth).
    QueuedInputItem? queuedInput,

    // Live Claude background tasks (shells, monitors, subagents). The turn can
    // be idle while these keep running.
    @Default([]) List<BackgroundTaskInfo> backgroundTasks,

    // Persisted Codex thread goal (Bridge/app-server is the source of truth).
    CodexGoal? goal,
    CodexRecoveryInfo? recovery,
  }) = _ChatSessionState;
}

extension ChatSessionStateBackground on ChatSessionState {
  /// Only for activity indicators. Input and interruption still use [status].
  ProcessStatus get activityStatus =>
      status == ProcessStatus.running && waitingForBackground
      ? ProcessStatus.idle
      : status;

  /// Claude starts a follow-up turn when a background agent reports back, so
  /// a result is not final while one is live. Shells and monitors may run
  /// indefinitely and do not count.
  bool get hasBackgroundAgents => backgroundTasks.any((task) => task.isAgent);
}

/// Represents the current approval/question state.
///
/// Uses sealed union so the UI can pattern-match exhaustively.
@freezed
abstract class ApprovalState with _$ApprovalState {
  /// No pending approval.
  const factory ApprovalState.none() = ApprovalNone;

  /// A tool is requesting permission to execute.
  const factory ApprovalState.permission({
    required String toolUseId,
    required PermissionRequestMessage request,
  }) = ApprovalPermission;

  /// Claude is asking the user a question (AskUserQuestion tool).
  const factory ApprovalState.askUser({
    required String toolUseId,
    required Map<String, dynamic> input,
  }) = ApprovalAskUser;
}

/// A non-blocking Codex RPC stays actionable in its original chat entry.
/// Keep the overlay as a fallback when that entry is outside the history window.
extension CodexQuestionPresentation on ChatSessionState {
  String? get inlineQuestionId {
    if (approval case ApprovalAskUser(:final input, :final toolUseId)
        when input['isBlocking'] == false) {
      for (final entry in entries.reversed) {
        if (entry
            case ServerChatEntry(
              message: PermissionRequestMessage(
                toolName: 'AskUserQuestion',
                toolUseId: final id,
              ),
            )
            when id == toolUseId) {
          return id;
        }
      }
    }
    return null;
  }
}
