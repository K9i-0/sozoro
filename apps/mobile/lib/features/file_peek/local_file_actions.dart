import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../models/messages.dart';
import '../../services/bridge_service.dart';
import '../../utils/uuid_v4.dart';
import '../../widgets/adaptive_context_menu.dart';
import '../../widgets/app_toast.dart';
import 'file_peek_sheet.dart';
import 'finder_local_proof.dart';
import 'state/local_bridge_locality_cubit.dart';

final _fileLineSuffixPattern = RegExp(r'(:\d+){1,2}$');

const _defaultExternalOpenExtensions = <String>{
  '.html',
  '.htm',
  '.pdf',
  '.csv',
  '.tsv',
  '.doc',
  '.docx',
  '.xls',
  '.xlsx',
  '.ppt',
  '.pptx',
  '.rtf',
  '.odt',
  '.ods',
  '.odp',
  '.pages',
  '.numbers',
  '.key',
  '.keyx',
  '.epub',
  '.psd',
  '.ai',
  '.sketch',
};

enum LocalFileOpenAction { preview, externalApp, revealInFinder }

enum _LocalFileContextMenuChoice {
  externalApp,
  revealInFinder,
  preview,
  copyPath,
}

bool hasFileLineSuffix(String filePath) =>
    _fileLineSuffixPattern.hasMatch(filePath);

String stripFileLineSuffix(String filePath) =>
    filePath.replaceFirst(_fileLineSuffixPattern, '');

bool isDefaultExternalOpenPath(String filePath) {
  if (hasFileLineSuffix(filePath)) return false;
  final slashIndex = filePath.lastIndexOf(RegExp(r'[/\\]'));
  final baseName = slashIndex >= 0
      ? filePath.substring(slashIndex + 1)
      : filePath;
  final dotIndex = baseName.lastIndexOf('.');
  if (dotIndex <= 0) return false;
  final extension = baseName.substring(dotIndex).toLowerCase();
  return _defaultExternalOpenExtensions.contains(extension);
}

Future<String?> openFileLocally({
  required BridgeService bridge,
  required String projectPath,
  required String filePath,
  Duration timeout = const Duration(seconds: 10),
  Completer<String?>? cancelCompleter,
}) => _runLocalFileProofRequest(
  bridge: bridge,
  timeout: timeout,
  actionName: 'open_file_local',
  failureCode: 'open_failed',
  cancelCompleter: cancelCompleter,
  buildMessage: (requestId, proof) => ClientMessage.openFileLocal(
    projectPath: projectPath,
    filePath: filePath,
    requestId: requestId,
    proofPort: proof.port,
    proofToken: proof.token,
  ),
  matchResult: (message, requestId) =>
      message is FileOpenResultMessage && message.requestId == requestId
      ? (matched: true, errorCode: message.errorCode)
      : (matched: false, errorCode: null),
);

Future<String?> revealFileLocally({
  required BridgeService bridge,
  required String projectPath,
  required String filePath,
  Duration timeout = const Duration(seconds: 10),
  Completer<String?>? cancelCompleter,
}) => _runLocalFileProofRequest(
  bridge: bridge,
  timeout: timeout,
  actionName: 'reveal_file_local',
  failureCode: 'reveal_failed',
  cancelCompleter: cancelCompleter,
  buildMessage: (requestId, proof) => ClientMessage.revealFileLocal(
    projectPath: projectPath,
    filePath: filePath,
    requestId: requestId,
    proofPort: proof.port,
    proofToken: proof.token,
  ),
  matchResult: (message, requestId) =>
      message is FileRevealResultMessage && message.requestId == requestId
      ? (matched: true, errorCode: message.errorCode)
      : (matched: false, errorCode: null),
);

Future<String?> _runLocalFileProofRequest({
  required BridgeService bridge,
  required Duration timeout,
  required String actionName,
  required String failureCode,
  required ClientMessage Function(String requestId, FinderLocalProof proof)
  buildMessage,
  required ({bool matched, String? errorCode}) Function(
    ServerMessage message,
    String requestId,
  )
  matchResult,
  Completer<String?>? cancelCompleter,
}) async {
  if (!bridge.isConnected) return failureCode;
  FinderLocalProof? proof;
  StreamSubscription<ServerMessage>? subscription;
  String? errorCode;
  try {
    proof = await FinderLocalProof.create();
    if (cancelCompleter != null && cancelCompleter.isCompleted) {
      return await cancelCompleter.future;
    }
    final requestId = generateUuidV4();
    final response = cancelCompleter ?? Completer<String?>();
    subscription = bridge.messages.listen((message) {
      if (response.isCompleted) return;
      final matched = matchResult(message, requestId);
      if (matched.matched) {
        response.complete(matched.errorCode);
      } else if (message is ErrorMessage &&
          message.errorCode == 'unsupported_message' &&
          message.message == actionName) {
        response.complete('bridge_update_required');
      }
    });
    bridge.send(buildMessage(requestId, proof));
    errorCode = await response.future.timeout(timeout);
  } catch (_) {
    errorCode = failureCode;
  } finally {
    await subscription?.cancel();
    try {
      await proof?.dispose();
    } catch (_) {
      errorCode ??= failureCode;
    }
  }
  return errorCode;
}

String localFileOpenErrorMessage(AppLocalizations l10n, String errorCode) =>
    switch (errorCode) {
      'not_local_mac' => l10n.localFileOpenLocalOnly,
      'bridge_update_required' => l10n.localFileOpenUpdateBridge,
      'path_not_allowed' => l10n.localFileOpenNotAllowed,
      'unsafe_file_type' => l10n.localFileOpenUnsafeFileType,
      _ => l10n.localFileOpenFailed,
    };

String finderRevealErrorMessage(AppLocalizations l10n, String errorCode) =>
    switch (errorCode) {
      'not_local_mac' => l10n.finderRevealLocalOnly,
      'bridge_update_required' => l10n.finderRevealUpdateBridge,
      'path_not_allowed' => l10n.finderRevealNotAllowed,
      _ => l10n.finderRevealFailed,
    };

Future<void> showLocalFileContextMenu({
  required BuildContext context,
  required BridgeService bridge,
  required String projectPath,
  required String filePath,
  required List<String> projectFiles,
  required Offset? position,
  ValueChanged<String>? onResolvedFilePath,
  bool? isLocalMac,
}) async {
  final l10n = AppLocalizations.of(context);
  final showLocalActions =
      isLocalMac ??
      (context.read<LocalBridgeLocalityCubit?>()?.isLocalMac ?? false);
  final choice = await showAdaptiveActionMenu<_LocalFileContextMenuChoice>(
    context: context,
    position: position,
    items: [
      if (showLocalActions) ...[
        AdaptiveActionMenuItem(
          key: const ValueKey('file_context_open_external_button'),
          value: _LocalFileContextMenuChoice.externalApp,
          icon: Icons.open_in_new_rounded,
          label: l10n.openInExternalApp,
        ),
        AdaptiveActionMenuItem(
          key: const ValueKey('file_context_reveal_finder_button'),
          value: _LocalFileContextMenuChoice.revealInFinder,
          icon: Icons.folder_open_outlined,
          label: l10n.finderReveal,
        ),
      ],
      AdaptiveActionMenuItem(
        key: const ValueKey('file_context_preview_button'),
        value: _LocalFileContextMenuChoice.preview,
        icon: Icons.visibility_outlined,
        label: l10n.localFileOpenPreviewInApp,
      ),
      AdaptiveActionMenuItem(
        key: const ValueKey('file_context_copy_path_button'),
        value: _LocalFileContextMenuChoice.copyPath,
        icon: Icons.content_copy_rounded,
        label: l10n.browserCopyPath,
      ),
    ],
  );
  if (choice == null || !context.mounted) return;
  switch (choice) {
    case _LocalFileContextMenuChoice.externalApp:
      await openFilePeek(
        context,
        bridge: bridge,
        projectPath: projectPath,
        filePath: filePath,
        projectFiles: projectFiles,
        onResolvedFilePath: onResolvedFilePath,
        forcedAction: LocalFileOpenAction.externalApp,
      );
    case _LocalFileContextMenuChoice.revealInFinder:
      await openFilePeek(
        context,
        bridge: bridge,
        projectPath: projectPath,
        filePath: filePath,
        projectFiles: projectFiles,
        onResolvedFilePath: onResolvedFilePath,
        forcedAction: LocalFileOpenAction.revealInFinder,
      );
    case _LocalFileContextMenuChoice.preview:
      await openFilePeek(
        context,
        bridge: bridge,
        projectPath: projectPath,
        filePath: filePath,
        projectFiles: projectFiles,
        onResolvedFilePath: onResolvedFilePath,
        forcedAction: LocalFileOpenAction.preview,
      );
    case _LocalFileContextMenuChoice.copyPath:
      await Clipboard.setData(ClipboardData(text: '@$filePath'));
      HapticFeedback.lightImpact();
      if (!context.mounted) return;
      AppToast.of(context).show(
        AppLocalizations.of(context).copied,
        duration: const Duration(seconds: 1),
      );
  }
}
