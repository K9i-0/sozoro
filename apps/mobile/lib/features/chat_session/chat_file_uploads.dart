import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';

import '../../l10n/app_localizations.dart';
import '../../models/messages.dart';
import '../../services/bridge_service.dart';
import '../file_upload/file_upload_transport.dart';
import '../file_upload/state/file_upload_cubit.dart';
import '../file_upload/state/file_upload_state.dart';
import 'widgets/composer_attachments.dart';

export '../file_upload/file_upload_transport.dart' show FileUploadException;

/// Uploads the files attached to a message right before it is sent.
///
/// An uploaded file keeps its id in [files], so a message that could not be
/// sent does not upload it again.
class ChatFileUploads {
  ChatFileUploads(this._bridge, this.files, {this.transport});

  final BridgeService _bridge;
  final ValueNotifier<List<ComposerFile>> files;
  final FileUploadTransport? transport;

  /// Progress from 0 to 1 of the files that are being uploaded.
  final progress = ValueNotifier<Map<XFile, double>>(const {});

  FileUploadCubit? _active;
  bool _disposed = false;

  /// The attached files as the Bridge knows them. Throws a
  /// [FileUploadException] when one of them could not be uploaded.
  Future<List<MediaAttachmentSummary>> upload(String sessionId) async {
    final attached = files.value;
    final pending = [
      for (final file in attached)
        if (file.info.id == null && file.source != null) file,
    ];
    if (pending.isEmpty) return [for (final file in attached) file.info];
    // Sent while offline, the request would wait in the outbox.
    if (!_bridge.isConnected) {
      throw const FileUploadException('not_connected', 'Not connected.');
    }
    final cubit = _active = FileUploadCubit(
      bridge: _bridge,
      projectPath: '',
      attachToSession: sessionId,
      files: [for (final file in pending) file.source!],
      fileSizes: [for (final file in pending) file.info.size ?? 0],
      transport: transport,
    );
    final updates = cubit.stream.listen((state) => _show(pending, state));
    _show(pending, cubit.state);
    try {
      await cubit.start();
      final state = cubit.state;
      final uploaded = {
        for (final (index, item) in state.items.indexed)
          if (item.attachmentId case final id?)
            pending[index].source!: MediaAttachmentSummary(
              id: id,
              name: item.fileName,
              mimeType: pending[index].info.mimeType,
              size: item.sizeBytes,
              expiresAt: DateTime.tryParse(item.expiresAt ?? ''),
            ),
      };
      MediaAttachmentSummary infoOf(ComposerFile file) =>
          uploaded[file.source] ?? file.info;
      if (!_disposed) {
        files.value = [
          for (final file in files.value)
            (source: file.source, info: infoOf(file)),
        ];
      }
      if (state.isCancelled || _disposed) {
        throw const FileUploadException('cancelled', 'Cancelled.');
      }
      if (!state.isComplete) {
        throw FileUploadException(
          state.items.map((item) => item.errorCode).nonNulls.firstOrNull ??
              'upload_failed',
          state.errorMessage ?? '',
        );
      }
      return [for (final file in attached) infoOf(file)];
    } finally {
      _active = null;
      if (!_disposed) progress.value = const {};
      await updates.cancel();
      await cubit.close();
    }
  }

  void _show(List<ComposerFile> pending, FileUploadState state) {
    if (_disposed) return;
    progress.value = {
      for (final (index, item) in state.items.indexed)
        if (item.status != FileUploadItemStatus.complete)
          pending[index].source!: item.sizeBytes == 0
              ? 0
              : item.sentBytes / item.sizeBytes,
    };
  }

  void cancel() => _active?.cancel();

  void dispose() {
    _disposed = true;
    cancel();
    progress.dispose();
  }
}

String chatFileUploadError(AppLocalizations l, String code) => switch (code) {
  'not_connected' => l.fileAttachmentNeedsConnection,
  'file_upload_capacity_exceeded' => l.fileAttachmentStorageFull,
  'file_upload_too_large' => l.fileUploadErrorTooLarge,
  'file_upload_unavailable' => l.fileUploadErrorUnavailable,
  'bridge_update_required' => l.fileUploadErrorBridgeUpdate,
  _ => l.fileUploadErrorFailed,
};
