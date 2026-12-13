import 'package:flutter_bloc/flutter_bloc.dart';

import '../../settings/models/settings_catalog.dart';
import 'workspace_destination.dart';
import 'workspace_navigation_state.dart';

/// Resolves user intentions once; pane Navigators project the same state in
/// compact and expanded layouts. Widgets own their transient editing state.
class WorkspaceNavigationCubit extends Cubit<WorkspaceNavigationState> {
  WorkspaceNavigationCubit() : super(const WorkspaceNavigationState());

  void selectSession(
    WorkspaceSessionSelection selection, {
    WorkspaceToolPaneData? restoredTool,
    bool fromBot = false,
  }) {
    final keepBot = fromBot && state.overlay == WorkspaceCenterOverlay.bots;
    if (state.liveSessionId == selection.sessionId &&
        (state.selection?.provider?.value ?? 'claude') ==
            (selection.provider?.value ?? 'claude')) {
      revealSession(fromBot: keepBot);
      return;
    }
    emit(
      state.copyWith(
        selection: selection,
        sessionFromBot: keepBot,
        liveSessionId: selection.sessionId,
        sessionEntry: state.sessionEntry + 1,
        tool: restoredTool,
        toolEntry: state.toolEntry + 1,
        overlay: WorkspaceCenterOverlay.none,
        centerInFront: true,
        terminalInFront: false,
      ),
    );
  }

  void updateLiveSession(String originalId, String liveId) {
    if (state.selection?.sessionId != originalId) return;
    emit(state.copyWith(liveSessionId: liveId));
  }

  void revealSession({bool fromBot = false}) => emit(
    state.copyWith(
      sessionFromBot: fromBot,
      overlay: WorkspaceCenterOverlay.none,
      centerInFront: true,
      terminalInFront: false,
    ),
  );

  void activateCenter() {
    if (state.selection == null &&
        state.overlay == WorkspaceCenterOverlay.none) {
      return;
    }
    emit(state.copyWith(centerInFront: true, terminalInFront: false));
  }

  void activateTool() {
    if (state.tool == null) return;
    emit(state.copyWith(centerInFront: false, terminalInFront: false));
  }

  void openTool(WorkspaceToolPaneData tool) => emit(
    state.copyWith(
      tool: tool,
      toolEntry: state.toolEntry + 1,
      centerInFront: false,
      terminalInFront: false,
    ),
  );

  void updateTool(WorkspaceToolPaneData tool) {
    if (state.tool?.id != tool.id) return;
    emit(state.copyWith(tool: tool));
  }

  void closeTool({int? entry}) {
    if (entry != null && entry != state.toolEntry) return;
    emit(state.copyWith(tool: null));
  }

  void openTerminalPane({String? projectPath, String? sessionId}) {
    final next = WorkspaceTerminalPaneData(
      projectPath: projectPath,
      sessionId: sessionId,
    );
    if (state.terminal != null) {
      emit(state.copyWith(terminal: next, terminalInFront: true));
      return;
    }
    emit(
      state.copyWith(
        terminal: next,
        terminalEntry: state.terminalEntry + 1,
        terminalInFront: true,
      ),
    );
  }

  void closeTerminalPane({int? entry}) {
    if (entry != null && entry != state.terminalEntry) return;
    if (state.terminal == null && !state.terminalInFront) return;
    emit(state.copyWith(terminal: null, terminalInFront: false));
  }

  void toggleTerminalPane({String? projectPath, String? sessionId}) {
    if (state.terminal != null) {
      closeTerminalPane();
    } else {
      openTerminalPane(projectPath: projectPath, sessionId: sessionId);
    }
  }

  void bringTerminalToFront() {
    if (state.terminal == null || state.terminalInFront) return;
    emit(state.copyWith(terminalInFront: true));
  }

  void openOverlay(
    WorkspaceCenterOverlay overlay, {
    String? botId,
    String? botOperationId,
    SettingsCategory? settingsInitialCategory,
    bool focusSupport = false,
    bool focusConnection = false,
    bool focusUsage = false,
    bool focusAppUpdate = false,
  }) {
    final retainBot =
        state.sessionFromBot && overlay != WorkspaceCenterOverlay.bots;
    emit(
      state.copyWith(
        overlay: overlay,
        sessionFromBot: retainBot,
        botEntry: retainBot ? state.botEntry : state.overlayEntry + 1,
        botId: retainBot ? state.botId : botId,
        botOperationId: retainBot ? state.botOperationId : botOperationId,
        overlayEntry: state.overlayEntry + 1,
        settingsInitialCategory: settingsInitialCategory,
        settingsFocusSupport: focusSupport,
        settingsFocusConnection: focusConnection,
        settingsFocusUsage: focusUsage,
        settingsFocusAppUpdate: focusAppUpdate,
        centerInFront: true,
        terminalInFront: false,
      ),
    );
  }

  void closeOverlay({int? entry}) {
    if (entry != null && entry != state.overlayEntry) return;
    emit(
      state.copyWith(
        overlay: WorkspaceCenterOverlay.none,
        settingsInitialCategory: null,
      ),
    );
  }

  void setSidebarCollapsed(bool collapsed) {
    if (state.isSidebarCollapsed == collapsed) return;
    emit(state.copyWith(isSidebarCollapsed: collapsed));
  }

  void toggleSidebarCollapsed() =>
      setSidebarCollapsed(!state.isSidebarCollapsed);

  void closeSession({int? entry}) {
    if (entry != null && entry != state.sessionEntry) return;
    // A worker can stop behind its Bot chat. Keep the overlay page (and
    // its draft/scroll state) while removing the underlying session.
    if (state.overlay == WorkspaceCenterOverlay.bots || state.sessionFromBot) {
      emit(
        state.copyWith(
          overlay: WorkspaceCenterOverlay.bots,
          sessionFromBot: false,
          selection: null,
          liveSessionId: null,
          tool: null,
          terminal: null,
          terminalInFront: false,
          centerInFront: true,
        ),
      );
      return;
    }
    reset();
  }

  void reset() => emit(
    WorkspaceNavigationState(
      // Never reuse a removed page's identity while its transition is finishing.
      sessionEntry: state.sessionEntry,
      toolEntry: state.toolEntry,
      terminalEntry: state.terminalEntry,
      overlayEntry: state.overlayEntry,
      isSidebarCollapsed: state.isSidebarCollapsed,
    ),
  );
}
