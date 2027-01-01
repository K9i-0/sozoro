import 'package:markdown_kit/markdown_kit.dart';
import 'package:material_ui/material_ui.dart';

import '../../features/file_peek/file_path_syntax.dart';

/// Local file path for a markdown image destination, or null for remote
/// images (http, https, data, ...), which are never fetched without a tap.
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
/// Remote images are also a label first. The markdown comes from agent
/// output, repository files and GitHub bodies, so fetching the address while
/// rendering would tell its server that (and when) the message was shown and
/// could carry data in the URL. An `http(s)` image loads when the user taps
/// its label; any other remote source stays a label.
MarkdownImageBuilder chatMarkdownImageBuilder({
  required FilePathTapCallback? onFileTap,
}) {
  return (context, image, theme) {
    final uri = Uri.tryParse(image.source);
    final path = uri != null ? markdownLocalImagePath(uri) : null;
    if (path == null) {
      return _RemoteMarkdownImage(image: image, uri: uri);
    }
    final alt = image.alt.trim();
    return _MarkdownImageChip(
      label: alt.isNotEmpty ? alt : path.split(RegExp(r'[/\\]')).last,
      onTap: onFileTap == null ? null : () => onFileTap(path),
    );
  };
}

/// A remote markdown image that is fetched only after the user taps it.
class _RemoteMarkdownImage extends StatefulWidget {
  final ImageInline image;
  final Uri? uri;

  const _RemoteMarkdownImage({required this.image, required this.uri});

  @override
  State<_RemoteMarkdownImage> createState() => _RemoteMarkdownImageState();
}

class _RemoteMarkdownImageState extends State<_RemoteMarkdownImage> {
  bool _load = false;

  @override
  void didUpdateWidget(covariant _RemoteMarkdownImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Approval is for one address; a different one needs its own tap.
    if (oldWidget.image.source != widget.image.source) _load = false;
  }

  @override
  Widget build(BuildContext context) {
    final image = widget.image;
    final uri = widget.uri;
    final alt = image.alt.trim();
    // Only a web address can be fetched; anything else stays a label.
    final host = uri != null && (uri.scheme == 'https' || uri.scheme == 'http')
        ? uri.host
        : '';
    final loadable = host.isNotEmpty;
    if (loadable && _load) {
      return Image.network(
        image.source,
        semanticLabel: alt.isNotEmpty ? alt : null,
        errorBuilder: (context, error, stackTrace) =>
            _MarkdownImageChip(label: alt.isNotEmpty ? alt : image.source),
      );
    }
    var label = image.source;
    if (alt.isNotEmpty) {
      // Name the server the image would be fetched from.
      label = loadable ? '$alt ($host)' : alt;
    }
    return KeyedSubtree(
      key: const ValueKey('markdown_remote_image_chip'),
      child: _MarkdownImageChip(
        label: label,
        onTap: loadable ? () => setState(() => _load = true) : null,
      ),
    );
  }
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
