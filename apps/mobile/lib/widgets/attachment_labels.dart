import 'package:material_ui/material_ui.dart';

import '../models/messages.dart';

IconData attachmentIcon(MediaAttachmentSummary file) => file.isPdf
    ? Icons.picture_as_pdf_outlined
    : file.isAudio
    ? Icons.audiotrack_outlined
    : file.isVideo
    ? Icons.videocam_outlined
    : Icons.insert_drive_file_outlined;

String? formatAttachmentSize(int? bytes) {
  if (bytes == null || bytes <= 0) return null;
  if (bytes < 1024) return '${bytes}B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)}KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)}MB';
}
