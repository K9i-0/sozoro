import '../models/messages.dart';
import 'media_file_types.dart';

/// The files the Bridge keeps for a chat, as it names them to the agent.
///
/// The Bridge adds them to the end of the user's message, and that text is all
/// a reloaded history keeps, so they are read back from the format here. The
/// format is produced by `appendAttachmentBlock` in
/// `packages/bridge/src/attachment-store.ts`; change both together.
/// See docs/chat-file-attachments.md.
typedef MessageWithFiles = ({String text, List<MediaAttachmentSummary> files});

final _block = RegExp(
  r'(?:^|\n\n)\[sozoro attachments\]\nThe user attached the files below\.'
  r'[^\n]*\n((?:- [^\n]+(?:\n|$))+)\s*$',
);

final _file = RegExp(
  r'^- .*?[\\/]([0-9a-z]+-[0-9a-f]{24})[\\/](.+) '
  r'\((\d+) bytes, kept until (\S+)\)$',
);

/// Separates what the user wrote in [text] from the attached files.
MessageWithFiles splitAttachmentBlock(String text) {
  final block = _block.firstMatch(text);
  if (block == null) return (text: text, files: const []);
  final files = <MediaAttachmentSummary>[];
  for (final line in block.group(1)!.trimRight().split('\n')) {
    final file = _file.firstMatch(line);
    if (file == null) return (text: text, files: const []);
    final name = file.group(2)!;
    files.add(
      MediaAttachmentSummary(
        id: file.group(1),
        name: name,
        mimeType: mimeTypeForFileName(name),
        size: int.tryParse(file.group(3)!),
        expiresAt: DateTime.tryParse(file.group(4)!),
      ),
    );
  }
  return (text: text.substring(0, block.start), files: files);
}
