import 'package:material_ui/material_ui.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:image_picker/image_picker.dart';

import '../../../models/messages.dart';
import '../../../utils/media_file_types.dart';
import '../../../l10n/app_localizations.dart';
import '../../../utils/platform_helper.dart';
import '../../../services/clipboard_image_service.dart';
import '../../../services/file_picker_service.dart';
import '../../../services/ios_clipboard_image_availability.dart';
import '../../file_upload/widgets/file_upload_dialog.dart';
import '../../sketch/sketch_screen.dart';
import 'image_attachment_sheet.dart';
import 'ios_image_paste_button.dart';
import '../../../widgets/app_toast.dart';
import '../../../widgets/attachment_labels.dart';

typedef ComposerImage = ({Uint8List bytes, String mimeType});
typedef ComposerMedia = ({Uint8List bytes, String mimeType, String name});

/// A file of any type. [info] has an id once the Bridge keeps the file, so
/// that sending again does not upload it twice. [source] is null for a file
/// that came back with a retracted message.
typedef ComposerFile = ({XFile? source, MediaAttachmentSummary info});

/// Share all attachment sources and editing operations across composers.
/// The caller owns the draft and decides where it is persisted.
class ComposerAttachments {
  ComposerAttachments({
    required this.context,
    required this.attachedImages,
    required this.attachedMediaFiles,
    required this.attachedSketchDocuments,
    required this.isSketchOpen,
    required this.hideAllCompletions,
    required this.saveAttachments,
    required this.isActive,
    required this.canAttachMedia,
    this.attachedFiles,
  });

  final BuildContext context;
  final ValueNotifier<List<ComposerImage>> attachedImages;
  final ValueNotifier<List<ComposerMedia>> attachedMediaFiles;
  final ValueNotifier<Map<int, String>> attachedSketchDocuments;
  final ObjectRef<bool> isSketchOpen;
  final VoidCallback hideAllCompletions;
  final VoidCallback saveAttachments;
  final bool Function() isActive;
  final bool canAttachMedia;

  /// Files the Bridge keeps for the chat. Null where that is not available.
  final ValueNotifier<List<ComposerFile>>? attachedFiles;

  void annotate(Uint8List bytes) {
    if (!context.mounted || !isActive()) return;
    final index = attachedImages.value.indexWhere(
      (image) => identical(image.bytes, bytes),
    );
    if (index >= 0) openSketch(imageIndex: index);
  }

  /// Add image bytes using the same limit and persistence for every source.
  void addImageBytes(
    Uint8List bytes,
    String mimeType, {
    String? sketchDocument,
  }) {
    if (!context.mounted || !isActive()) return;
    const maxImages = 5;
    if (attachedImages.value.length >= maxImages) return;
    final index = attachedImages.value.length;
    final updated = [
      ...attachedImages.value,
      (bytes: bytes, mimeType: mimeType),
    ];
    attachedImages.value = updated;
    if (sketchDocument != null) {
      attachedSketchDocuments.value = {
        ...attachedSketchDocuments.value,
        index: sketchDocument,
      };
    }
    saveAttachments();
  }

  Future<void> openSketch({int? imageIndex}) async {
    if (isSketchOpen.value || !isActive()) return;
    if (imageIndex != null &&
        (imageIndex < 0 || imageIndex >= attachedImages.value.length)) {
      return;
    }
    const maxImages = 5;
    void showImageLimit() =>
        AppToast.of(context)
            .show(AppLocalizations.of(context).imageLimitReached(maxImages));
    if (imageIndex == null && attachedImages.value.length >= maxImages) {
      showImageLimit();
      return;
    }
    final original = imageIndex == null
        ? null
        : attachedImages.value[imageIndex];
    final document = attachedSketchDocuments.value[imageIndex];
    isSketchOpen.value = true;
    hideAllCompletions();
    FocusManager.instance.primaryFocus?.unfocus();
    try {
      final result = await Navigator.of(context).push<SketchResult>(
        MaterialPageRoute(
          fullscreenDialog: true,
          builder: (_) => SketchScreen(
            initialDocumentJson: document,
            backgroundImageBytes: document == null ? original?.bytes : null,
          ),
        ),
      );
      if (result == null || !context.mounted || !isActive()) {
        return;
      }
      if (original == null) {
        if (attachedImages.value.length >= maxImages) {
          showImageLimit();
          return;
        }
        addImageBytes(
          result.bytes,
          'image/png',
          sketchDocument: result.documentJson,
        );
      } else {
        // A pending paste/removal may have shifted the attachment's index.
        final index = attachedImages.value.indexWhere(
          (image) => identical(image.bytes, original.bytes),
        );
        if (index < 0) return;
        final updated = [...attachedImages.value];
        updated[index] = (bytes: result.bytes, mimeType: 'image/png');
        attachedImages.value = updated;
        attachedSketchDocuments.value = {
          ...attachedSketchDocuments.value,
          index: result.documentJson,
        };
        saveAttachments();
      }
    } finally {
      isSketchOpen.value = false;
    }
  }

  /// Handle images dropped via OS drag-and-drop (desktop).
  void handleDroppedImages(List<ClipboardImageData> images) {
    for (final image in images) {
      addImageBytes(image.bytes, image.mimeType);
    }
  }

  Future<void> pickImageFromGallery() async {
    const maxImages = 5;
    final currentCount = attachedImages.value.length;
    final remaining = maxImages - currentCount;

    if (remaining <= 0) {
      if (context.mounted) {
        AppToast.of(context)
            .show(AppLocalizations.of(context).imageLimitReached(maxImages));
      }
      return;
    }

    final picker = ImagePicker();
    final List<XFile> picked = await picker.pickMultiImage(
      maxWidth: 2048,
      maxHeight: 2048,
      imageQuality: 85,
    );

    if (picked.isEmpty || !context.mounted || !isActive()) return;

    // Truncate to remaining slots
    final truncated = picked.length > remaining;
    final filesToAdd = picked.take(remaining).toList();

    final newImages = <({Uint8List bytes, String mimeType})>[];
    for (final file in filesToAdd) {
      final bytes = await file.readAsBytes();
      if (!context.mounted || !isActive()) return;
      final mimeType = _detectMimeType(bytes, file.path);
      newImages.add((bytes: bytes, mimeType: mimeType));
    }

    final updated = [
      ...attachedImages.value,
      ...newImages,
    ].take(maxImages).toList();
    attachedImages.value = updated;

    // Persist image draft
    if (context.mounted) {
      saveAttachments();

      if (truncated) {
        AppToast.of(context).show(
          AppLocalizations.of(
            context,
          ).imageLimitTruncated(maxImages, picked.length - filesToAdd.length),
        );
      }
    }
  }

  void addNativePastedImage(Uint8List bytes, String mimeType) {
    if (!context.mounted || !isActive()) return;
    if (attachedImages.value.length >= 5) {
      AppToast.of(context)
          .show(AppLocalizations.of(context).imageLimitReached(5));
      return;
    }
    addImageBytes(bytes, mimeType);
  }

  Future<void> pasteFromClipboard({bool useLegacyIOS = false}) async {
    const maxImages = 5;
    if (attachedImages.value.length >= maxImages) {
      if (context.mounted) {
        AppToast.of(context)
            .show(AppLocalizations.of(context).imageLimitReached(maxImages));
      }
      return;
    }

    if (isIOSPlatform && !useLegacyIOS) {
      await showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        builder: (sheetContext) => IOSImagePasteSheet(
          onImage: (bytes, mimeType) {
            Navigator.pop(sheetContext);
            addNativePastedImage(bytes, mimeType);
          },
          onLegacyPaste: () {
            Navigator.pop(sheetContext);
            pasteFromClipboard(useLegacyIOS: true);
          },
        ),
      );
      return;
    }

    final clipboard = ClipboardImageService.instance;
    if (!clipboard.isAvailable) {
      if (context.mounted) {
        AppToast.of(context)
            .show(AppLocalizations.of(context).clipboardNotAvailable);
      }
      return;
    }

    try {
      final image = await clipboard.readImage();
      if (image != null) {
        if (context.mounted) {
          addImageBytes(image.bytes, image.mimeType);
        }
        return;
      }

      // No image found in clipboard
      if (context.mounted) {
        AppToast.of(context)
            .show(AppLocalizations.of(context).noImageInClipboard);
      }
    } on PlatformException catch (e) {
      if (context.mounted) {
        final message = e.code == 'image_load_failed'
            ? AppLocalizations.of(context).failedToLoadImage
            : AppLocalizations.of(context).failedToReadClipboard;
        AppToast.of(context).show(message);
      }
    } catch (_) {
      if (context.mounted) {
        AppToast.of(context)
            .show(AppLocalizations.of(context).failedToReadClipboard);
      }
    }
  }

  /// Try to paste an image from clipboard. Returns true if an image was
  /// found, false if only text (or nothing) is in the clipboard.
  /// Used by Cmd+V handler to decide whether to fall back to text paste.
  Future<bool> tryPasteImage() async {
    const maxImages = 5;
    if (attachedImages.value.length >= maxImages) return false;
    final clipboard = ClipboardImageService.instance;
    if (!clipboard.isAvailable) return false;
    try {
      final image = await clipboard.readImage();
      if (!context.mounted) return false;
      if (image != null) {
        addImageBytes(image.bytes, image.mimeType);
        return true;
      }
      return false;
    } catch (e) {
      // Fall back to a text paste: apps such as spreadsheets put text next
      // to an image form that may be too large or unreadable.
      debugPrint('[paste] Failed to read clipboard: $e');
      return false;
    }
  }

  Future<bool> hasClipboardImage() {
    return ClipboardImageService.instance.hasImage();
  }

  Future<bool> hasContextMenuClipboardImage() {
    if (isIOSPlatform) {
      return IOSClipboardImageAvailability.hasSupportedImage();
    }
    return hasClipboardImage();
  }

  Future<void> pickMediaFiles() async {
    if (attachedMediaFiles.value.length >= _maxMediaFiles) {
      AppToast.of(context).show(
        AppLocalizations.of(context)
            .mediaAttachmentLimitReached(_maxMediaFiles),
      );
      return;
    }

    const allowedExtensions = <String>[
      'pdf',
      'wav',
      'mp3',
      'm4a',
      'aac',
      'flac',
      'ogg',
      'opus',
      'aif',
      'aiff',
      'aifc',
      'mp4',
      'mov',
      'm4v',
      'webm',
      'mkv',
      'avi',
      'mpg',
      'mpeg',
    ];
    try {
      final (files: picked, :tooLarge) = await pickFiles(
        maxBytes: _maxMediaFileBytes,
        types: const XTypeGroup(
          label: 'PDF, Audio, Video',
          extensions: allowedExtensions,
        ),
        androidTypes: const ['application/pdf', 'audio/*', 'video/*'],
      );
      if (!context.mounted || !isActive()) return;
      await _addMediaFiles(picked, tooLarge: tooLarge);
    } catch (_) {
      if (!context.mounted) return;
      AppToast.of(context)
          .show(AppLocalizations.of(context).fileUploadSelectionFailed);
    }
  }

  static const _maxMediaFiles = 5;
  static const _maxMediaFileBytes = 20 * 1024 * 1024;

  /// PDF, audio and video that go to the agent inside the message.
  Future<void> _addMediaFiles(
    List<XFile> picked, {
    bool tooLarge = false,
  }) async {
    const maxFiles = _maxMediaFiles;
    const maxTotalBytes = 25 * 1024 * 1024;
    final l = AppLocalizations.of(context);
    final remaining = maxFiles - attachedMediaFiles.value.length;

    var currentTotal = attachedMediaFiles.value.fold<int>(
      0,
      (sum, item) => sum + item.bytes.length,
    );
    final added = <({Uint8List bytes, String mimeType, String name})>[];
    var sawUnsupported = false;
    var sawTooLarge = tooLarge;

    for (final file in picked.take(remaining)) {
      final name = _fileName(file);
      final ext = mediaFileExtensionForPath(name);
      final String? mimeType = ext == 'pdf'
          ? 'application/pdf'
          : (ext == null ? null : mediaFileTypesByExtension[ext]?.mimeType);
      if (mimeType == null) {
        sawUnsupported = true;
        continue;
      }
      final size = await file.length();
      if (!context.mounted || !isActive()) return;
      if (size > _maxMediaFileBytes) {
        sawTooLarge = true;
        continue;
      }
      final bytes = await file.readAsBytes();
      if (!context.mounted || !isActive()) return;
      if (bytes.isEmpty ||
          bytes.length > _maxMediaFileBytes ||
          currentTotal + bytes.length > maxTotalBytes) {
        sawTooLarge = true;
        continue;
      }
      currentTotal += bytes.length;
      added.add((bytes: bytes, mimeType: mimeType, name: name));
    }

    if (added.isNotEmpty) {
      attachedMediaFiles.value = [...attachedMediaFiles.value, ...added];
    }
    if (sawTooLarge) {
      AppToast.of(context).show(l.mediaAttachmentTooLarge(20));
    } else if (sawUnsupported) {
      AppToast.of(context).show(l.mediaAttachmentUnsupported);
    } else if (picked.length > remaining) {
      AppToast.of(context).show(l.mediaAttachmentLimitReached(maxFiles));
    }
  }

  static String _fileName(XFile file) => file.name.isNotEmpty
      ? file.name
      : file.path.replaceAll('\\', '/').split('/').last;

  /// Pick files of any type. An agent that takes PDF, audio and video in the
  /// message still gets those directly; the rest is uploaded when sending.
  Future<void> attachFiles() async {
    const maxFiles = 10;
    final files = attachedFiles;
    if (files == null) return;
    final l = AppLocalizations.of(context);
    try {
      final (files: picked, :tooLarge) = await pickFiles(
        maxBytes: maxUploadFileBytes,
      );
      if (!context.mounted || !isActive()) return;
      bool isDirect(XFile file) =>
          canAttachMedia &&
          mimeTypeForFileName(_fileName(file)) != 'application/octet-stream';
      final direct = picked.where(isDirect).toList();
      final added = <ComposerFile>[];
      for (final file in picked) {
        if (isDirect(file)) continue;
        final name = _fileName(file);
        added.add((
          source: file,
          info: MediaAttachmentSummary(
            name: name,
            mimeType: mimeTypeForFileName(name),
            size: await file.length(),
          ),
        ));
      }
      if (!context.mounted || !isActive()) return;
      final all = [
        ...files.value,
        for (final file in added)
          if (file.info.size! <= maxUploadFileBytes) file,
      ];
      files.value = all.take(maxFiles).toList();
      if (all.length > maxFiles) {
        AppToast.of(context).show(l.fileAttachmentLimitReached(maxFiles));
      } else if (tooLarge ||
          added.any((file) => file.info.size! > maxUploadFileBytes)) {
        AppToast.of(context).show(l.fileUploadFileTooLarge);
      }
      if (direct.isNotEmpty) await _addMediaFiles(direct);
    } catch (_) {
      if (context.mounted) {
        AppToast.of(context).show(l.fileUploadSelectionFailed);
      }
    }
  }

  Future<void> showAttachOptions() async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => ImageAttachmentSheet(
        clipboardHasImage: hasContextMenuClipboardImage(),
        onNativeImage: isIOSPlatform
            ? (bytes, mimeType) {
                Navigator.pop(sheetContext);
                addNativePastedImage(bytes, mimeType);
              }
            : null,
        onGallery: () {
          Navigator.pop(sheetContext);
          pickImageFromGallery();
        },
        onClipboard: () {
          Navigator.pop(sheetContext);
          pasteFromClipboard();
        },
        onSketch: () {
          Navigator.pop(sheetContext);
          openSketch();
        },
        onPickFile: attachedFiles == null
            ? null
            : () {
                Navigator.pop(sheetContext);
                attachFiles();
              },
        onPickMediaFile: canAttachMedia
            ? () {
                Navigator.pop(sheetContext);
                pickMediaFiles();
              }
            : null,
      ),
    );
  }

  void clearAttachment([int? index]) {
    if (index != null && index >= 0 && index < attachedImages.value.length) {
      attachedImages.value = [...attachedImages.value]..removeAt(index);
      attachedSketchDocuments.value = {
        for (final entry in attachedSketchDocuments.value.entries)
          if (entry.key != index)
            (entry.key > index ? entry.key - 1 : entry.key): entry.value,
      };
    } else {
      attachedImages.value = [];
      attachedSketchDocuments.value = {};
    }
    saveAttachments();
  }
}

/// Detect MIME type from image bytes using magic bytes.
///
/// On Android, [image_picker] with `imageQuality` re-encodes to JPEG but may
/// keep the original file extension (e.g. `.png`). Relying on the extension
/// causes a mismatch between `media_type` and the actual image content,
/// which the Claude API rejects. Inspecting magic bytes is reliable.
String _detectMimeType(Uint8List bytes, String fallbackPath) {
  if (bytes.length >= 8) {
    // PNG: 89 50 4E 47 0D 0A 1A 0A
    if (bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47) {
      return 'image/png';
    }
    // JPEG: FF D8 FF
    if (bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF) {
      return 'image/jpeg';
    }
    // GIF: 47 49 46 38
    if (bytes[0] == 0x47 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x38) {
      return 'image/gif';
    }
    // WebP: RIFF....WEBP
    if (bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes.length >= 12 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return 'image/webp';
    }
  }
  // Fallback: guess from extension
  final ext = fallbackPath.split('.').last.toLowerCase();
  return switch (ext) {
    'png' => 'image/png',
    'gif' => 'image/gif',
    'webp' => 'image/webp',
    _ => 'image/jpeg',
  };
}

class AttachedMediaPreviewBar extends StatelessWidget {
  final List<MediaAttachmentSummary> files;

  /// Upload progress by index, from 0 to 1.
  final Map<int, double> progress;
  final ValueChanged<int> onRemove;

  const AttachedMediaPreviewBar({
    super.key,
    required this.files,
    this.progress = const {},
    required this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
      child: SizedBox(
        key: const ValueKey('attached_media_chips'),
        height: 36,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          itemCount: files.length,
          separatorBuilder: (_, _) => const SizedBox(width: 6),
          itemBuilder: (context, index) {
            final item = files[index];
            final sizeLabel = formatAttachmentSize(item.size);
            return Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: cs.surfaceContainerHigh,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: cs.outlineVariant),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (progress[index] case final value?)
                    SizedBox.square(
                      dimension: 15,
                      child: CircularProgressIndicator(
                        key: ValueKey('attachment_progress_$index'),
                        value: value > 0 && value < 1 ? value : null,
                        strokeWidth: 2,
                      ),
                    )
                  else
                    Icon(attachmentIcon(item), size: 15, color: cs.primary),
                  const SizedBox(width: 6),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 160),
                    child: Text(
                      item.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelMedium,
                    ),
                  ),
                  if (sizeLabel != null) ...[
                    const SizedBox(width: 5),
                    Text(
                      sizeLabel,
                      style: Theme.of(context).textTheme.labelSmall
                          ?.copyWith(color: cs.onSurfaceVariant),
                    ),
                  ],
                  const SizedBox(width: 4),
                  InkWell(
                    key: ValueKey('remove_media_attachment_$index'),
                    onTap: () => onRemove(index),
                    borderRadius: BorderRadius.circular(10),
                    child: Icon(
                      Icons.close,
                      size: 15,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}
