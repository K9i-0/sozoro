import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../../providers/bridge_cubits.dart';
import '../../../providers/stream_cubit.dart';
import '../../../services/bridge_service.dart';
import '../state/chat_session_cubit.dart';

/// Metadata describing whether the active project's file index is truncated.
@immutable
class FileListMeta {
  const FileListMeta({this.truncated = false, this.totalFiles});

  final bool truncated;
  final int? totalFiles;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FileListMeta &&
          other.truncated == truncated &&
          other.totalFiles == totalFiles;

  @override
  int get hashCode => Object.hash(truncated, totalFiles);
}

/// Streams [FileListMeta] for the active session's project.
class FileListMetaCubit extends StreamCubit<FileListMeta> {
  FileListMetaCubit(super.initial, super.stream);
}

/// Keeps file completion and peek data scoped to the canonical project for
/// the active session without rebuilding the session screen when that project
/// becomes available after navigation.
class SessionFileListScope extends StatefulWidget {
  const SessionFileListScope({
    super.key,
    required this.bridge,
    required this.child,
    this.fallbackProjectPath,
  });

  final BridgeService bridge;
  final String? fallbackProjectPath;
  final Widget child;

  @override
  State<SessionFileListScope> createState() => _SessionFileListScopeState();
}

class _SessionFileListScopeState extends State<SessionFileListScope> {
  FileListCubit? _fileListCubit;
  FileListMetaCubit? _fileListMetaCubit;
  String? _activeProjectPath;

  @override
  Widget build(BuildContext context) {
    final contextProjectPath = context.select(
      (ChatSessionCubit cubit) => cubit.state.projectPath,
    );
    final projectPath = _firstNonEmpty(
      contextProjectPath,
      widget.fallbackProjectPath,
    );
    if (_fileListCubit == null || projectPath != _activeProjectPath) {
      _replaceCubits(projectPath);
    }

    return MultiBlocProvider(
      providers: [
        BlocProvider<FileListCubit>.value(value: _fileListCubit!),
        BlocProvider<FileListMetaCubit>.value(value: _fileListMetaCubit!),
      ],
      child: widget.child,
    );
  }

  void _replaceCubits(String? projectPath) {
    final previousFiles = _fileListCubit;
    final previousMeta = _fileListMetaCubit;
    _activeProjectPath = projectPath;
    if (projectPath == null) {
      _fileListCubit = FileListCubit(const [], widget.bridge.fileList);
      _fileListMetaCubit = FileListMetaCubit(
        const FileListMeta(),
        const Stream.empty(),
      );
    } else {
      final initialMessage = widget.bridge.fileListMessageForProject(
        projectPath,
      );
      _fileListCubit = FileListCubit(
        widget.bridge.fileListForProject(projectPath),
        widget.bridge
            .fileListMessagesForProject(projectPath)
            .map((message) => message.files),
      );
      _fileListMetaCubit = FileListMetaCubit(
        FileListMeta(
          truncated: initialMessage?.truncated ?? false,
          totalFiles: initialMessage?.totalFiles,
        ),
        widget.bridge
            .fileListMessagesForProject(projectPath)
            .map(
              (message) => FileListMeta(
                truncated: message.truncated,
                totalFiles: message.totalFiles,
              ),
            )
            .distinct(),
      );
      unawaited(widget.bridge.warmFileListCache(projectPath));
    }
    if (previousFiles != null || previousMeta != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (previousFiles != null) unawaited(previousFiles.close());
        if (previousMeta != null) unawaited(previousMeta.close());
      });
    }
  }

  @override
  void dispose() {
    unawaited(_fileListCubit?.close());
    unawaited(_fileListMetaCubit?.close());
    super.dispose();
  }
}

String? _firstNonEmpty(String? primary, String? fallback) {
  final normalizedPrimary = primary?.trim();
  if (normalizedPrimary?.isNotEmpty == true) return normalizedPrimary;
  final normalizedFallback = fallback?.trim();
  return normalizedFallback?.isNotEmpty == true ? normalizedFallback : null;
}
