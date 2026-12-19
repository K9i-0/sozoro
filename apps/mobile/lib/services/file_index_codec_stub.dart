import 'dart:convert';
import 'dart:typed_data';

/// Encodes a list of NUL-delimited UTF-8 file paths on platforms without
/// `dart:io` gzip support.
Uint8List encodeFileIndexPaths(List<String> files) {
  if (files.isEmpty) return Uint8List(0);
  return Uint8List.fromList(utf8.encode(files.join('\x00')));
}

/// Decodes a NUL-delimited UTF-8 file list back into individual paths on
/// platforms without `dart:io` gzip support.
List<String> decodeFileIndexPaths(Uint8List bytes) {
  if (bytes.isEmpty) return const [];
  final decoded = utf8.decode(bytes);
  if (decoded.isEmpty) return const [];
  return [
    for (final entry in decoded.split('\x00'))
      if (entry.isNotEmpty) entry,
  ];
}
