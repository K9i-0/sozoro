import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Gzip-compresses a list of NUL-delimited UTF-8 file paths for SQLite BLOB
/// storage (matching `git ls-files -z` so filenames containing `\n` stay
/// intact).
Uint8List encodeFileIndexPaths(List<String> files) {
  if (files.isEmpty) return Uint8List(0);
  final raw = utf8.encode(files.join('\x00'));
  return Uint8List.fromList(gzip.encode(raw));
}

/// Decompresses a gzip-encoded NUL-delimited UTF-8 file list back into
/// individual paths.
List<String> decodeFileIndexPaths(Uint8List bytes) {
  if (bytes.isEmpty) return const [];
  final decoded = utf8.decode(gzip.decode(bytes));
  if (decoded.isEmpty) return const [];
  return [
    for (final entry in decoded.split('\x00'))
      if (entry.isNotEmpty) entry,
  ];
}
