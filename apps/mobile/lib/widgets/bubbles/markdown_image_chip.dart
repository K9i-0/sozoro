import 'dart:typed_data';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:markdown_kit/markdown_kit.dart';
import 'package:material_ui/material_ui.dart';

import '../../features/file_peek/file_path_syntax.dart';
import '../../features/settings/state/markdown_image_cubit.dart';
import '../../l10n/app_localizations.dart';
import '../../services/markdown_image_loader.dart';

/// Local file path for a markdown image destination, or null for remote
/// images (http, https, data, ...), which require permission.
String? markdownLocalImagePath(Uri uri) {
  if (uri.scheme == 'file') {
    try {
      return uri.toFilePath();
    } catch (_) {
      return null;
    }
  }
  // A single-letter scheme is a Windows drive letter (C:/...), not a URL.
  if (uri.hasScheme && uri.scheme.length > 1) return null;
  if (uri.hasAuthority) return null;
  final raw = uri.toString();
  if (raw.isEmpty) return null;
  try {
    return Uri.decodeFull(raw);
  } catch (_) {
    return raw;
  }
}

/// Builds markdown images for every markdown surface.
///
/// A phone cannot load a path on the Bridge host directly, so local images
/// become a compact tappable label here; the Bridge attaches the actual
/// pictures to the message and they are shown as a gallery below the text.
///
/// Remote images require one-time or saved user consent.
MarkdownImageBuilder chatMarkdownImageBuilder({
  required FilePathTapCallback? onFileTap,
}) {
  return (context, image, theme) {
    final uri = Uri.tryParse(image.source);
    final path = uri != null ? markdownLocalImagePath(uri) : null;
    if (path == null) {
      return Builder(
        builder: (context) {
          final mode = context.watch<MarkdownImageCubit?>()?.state.mode;
          return _RemoteMarkdownImage(
            key: ValueKey((image.source, mode)),
            image: image,
            uri: uri,
          );
        },
      );
    }
    final alt = image.alt.trim();
    return _MarkdownImageChip(
      label: alt.isNotEmpty ? alt : path.split(RegExp(r'[/\\]')).last,
      onTap: onFileTap == null ? null : () => onFileTap(path),
    );
  };
}

class _MarkdownImageChip extends StatelessWidget {
  final String label;
  final VoidCallback? onTap;

  const _MarkdownImageChip({required this.label, this.onTap});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return GestureDetector(
      key: const ValueKey('markdown_image_chip'),
      onTap: onTap,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.image_outlined,
            size: 14,
            color: cs.primary.withValues(alpha: 0.8),
          ),
          const SizedBox(width: 3),
          Flexible(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: cs.primary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _RemoteMarkdownImage extends StatefulWidget {
  final ImageInline image;
  final Uri? uri;

  const _RemoteMarkdownImage({
    super.key,
    required this.image,
    required this.uri,
  });

  @override
  State<_RemoteMarkdownImage> createState() => _RemoteMarkdownImageState();
}

class _RemoteMarkdownImageState extends State<_RemoteMarkdownImage> {
  Uri? _once;

  Future<void> _confirm(Uri uri, MarkdownImageCubit? cubit) async {
    final l = AppLocalizations.of(context);
    final always = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(uri.origin, textDirection: TextDirection.ltr),
        content: Text('${l.markdownImagesPrivacy}\n\n$uri'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(l.cancel),
          ),
          if (uri.scheme == 'https' && cubit != null)
            TextButton(
              key: const ValueKey('markdown_image_always_button'),
              onPressed: () => Navigator.pop(context, true),
              child: Text(l.markdownImagesAlways),
            ),
          FilledButton(
            key: const ValueKey('markdown_image_once_button'),
            onPressed: () => Navigator.pop(context, false),
            child: Text(l.markdownImagesOnce),
          ),
        ],
      ),
    );
    if (!mounted ||
        always == null ||
        widget.uri != uri ||
        cubit?.state.mode == ImageMode.disabled) {
      return;
    }
    if (always) {
      await cubit!.trust(uri);
    } else {
      setState(() => _once = uri);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cubit = context.watch<MarkdownImageCubit?>();
    final policy = cubit?.state;
    final uri = widget.uri;
    final alt = widget.image.alt.trim();
    final valid = uri != null && isMarkdownImageUrl(uri);
    final enabled = policy?.mode != ImageMode.disabled;
    if (valid &&
        enabled &&
        (_once == uri ||
            (uri.scheme == 'https' &&
                policy?.mode == ImageMode.trusted &&
                policy!.origins.contains(uri.origin)))) {
      return _LoadedImage(key: ValueKey(uri), uri: uri, alt: alt);
    }
    return KeyedSubtree(
      key: const ValueKey('markdown_remote_image_chip'),
      child: _MarkdownImageChip(
        label: alt.isEmpty
            ? widget.image.source
            : valid
            ? '$alt (${uri.authority})'
            : alt,
        onTap: valid && enabled ? () => _confirm(uri, cubit) : null,
      ),
    );
  }
}

class _LoadedImage extends StatefulWidget {
  const _LoadedImage({super.key, required this.uri, required this.alt});
  final Uri uri;
  final String alt;
  @override
  State<_LoadedImage> createState() => _LoadedImageState();
}

class _LoadedImageState extends State<_LoadedImage> {
  late final Future<Uint8List> _bytes = loadMarkdownImage(widget.uri);

  @override
  Widget build(BuildContext context) {
    final error = _MarkdownImageChip(
      label: AppLocalizations.of(context).markdownImagesError,
    );
    return FutureBuilder<Uint8List>(
      future: _bytes,
      builder: (context, snapshot) {
        if (snapshot.hasError) return error;
        if (!snapshot.hasData) {
          return const SizedBox.square(
            dimension: 16,
            child: CircularProgressIndicator(strokeWidth: 2),
          );
        }
        return Image.memory(
          snapshot.requireData,
          semanticLabel: widget.alt,
          errorBuilder: (_, _, _) => error,
        );
      },
    );
  }
}
