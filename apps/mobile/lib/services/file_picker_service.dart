import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Lets the user pick files, of any type unless [types] is given
/// ([androidTypes] as MIME types). Empty when
/// the user cancels.
///
/// On Android, file_selector reads whole files into memory and changes the
/// extension of types it does not know, so the app has its own picker there
/// (`FilePicker.kt`). It leaves out files over [maxBytes] and says so with
/// `tooLarge`. On other platforms the caller checks the sizes.
Future<({List<XFile> files, bool tooLarge})> pickFiles({
  required int maxBytes,
  XTypeGroup? types,
  List<String>? androidTypes,
}) async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
    return (
      files: await openFiles(acceptedTypeGroups: [?types]),
      tooLarge: false,
    );
  }
  const channel = MethodChannel('ccpocket/file_picker');
  final paths =
      await channel.invokeListMethod<String?>('pick', {
        'maxBytes': maxBytes,
        'mimeTypes': ?androidTypes,
      }) ??
      const [];
  return (
    files: [for (final path in paths.nonNulls) XFile(path)],
    tooLarge: paths.contains(null),
  );
}
