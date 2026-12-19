import 'dart:convert';
import 'dart:typed_data';

/// Encodes a list of newline-delimited UTF-8 file paths on platforms without
/// `dart:io` gzip support.
Uint8List encodeFileIndexPaths(List<String> files) {
  if (files.isEmpty) return Uint8List(0);
  return Uint8List.fromList(utf8.encode(files.join('\n')));
}

/// Decodes a UTF-8 file list back into individual paths on platforms without
/// `dart:io` gzip support.
List<String> decodeFileIndexPaths(Uint8List bytes) {
  if (bytes.isEmpty) return const [];
  final decoded = utf8.decode(bytes);
  if (decoded.isEmpty) return const [];
  return [
    for (final line in decoded.split('\n'))
      if (line.isNotEmpty) line,
  ];
}
