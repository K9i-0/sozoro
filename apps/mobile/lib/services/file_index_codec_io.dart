import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Gzip-compresses a list of newline-delimited UTF-8 file paths for SQLite
/// BLOB storage.
Uint8List encodeFileIndexPaths(List<String> files) {
  if (files.isEmpty) return Uint8List(0);
  final raw = utf8.encode(files.join('\n'));
  return Uint8List.fromList(gzip.encode(raw));
}

/// Decompresses a gzip-encoded UTF-8 file list back into individual paths.
List<String> decodeFileIndexPaths(Uint8List bytes) {
  if (bytes.isEmpty) return const [];
  final decoded = utf8.decode(gzip.decode(bytes));
  if (decoded.isEmpty) return const [];
  return [
    for (final line in decoded.split('\n'))
      if (line.isNotEmpty) line,
  ];
}
