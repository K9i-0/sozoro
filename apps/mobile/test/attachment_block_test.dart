import 'dart:convert';

import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/utils/attachment_block.dart';
import 'package:flutter_test/flutter_test.dart';

/// As `appendAttachmentBlock` in packages/bridge/src/attachment-store.ts
/// writes it.
const _id = 'mjtz0000-0123456789abcdef01234567';
const _note =
    '[sozoro attachments]\n'
    'The user attached the files below. They are outside the project and '
    'read-only; open them with your own tools.\n';
const _folder = '/home/me/.ccpocket/attachments/0123456789abcdef/$_id';
const _block =
    '$_note'
    '- $_folder/売上 (1).csv (12 bytes, kept until 2099-01-30T00:00:00.000Z)\n'
    '- $_folder/spec.pdf (3 bytes, kept until 2020-01-30T00:00:00.000Z)';

void main() {
  test('separates the text from the files', () {
    final message = splitAttachmentBlock('Sum\n\nit up\n\n$_block');
    expect(message.text, 'Sum\n\nit up');
    final [csv, pdf] = message.files;
    expect(csv.id, _id);
    expect(csv.name, '売上 (1).csv');
    expect(csv.size, 12);
    expect(csv.expiresAt, DateTime.utc(2099, 1, 30));
    expect(csv.isExpired, isFalse);
    expect(csv.isPdf || csv.isAudio || csv.isVideo, isFalse);
    expect(pdf.isPdf, isTrue);
    expect(pdf.isExpired, isTrue);
  });

  test('reads a message without text and a Windows path', () {
    expect(splitAttachmentBlock(_block).text, '');
    final message = splitAttachmentBlock(
      '$_note- C:\\Users\\me\\.ccpocket\\attachments\\f\\$_id\\a.zip '
      '(1 bytes, kept until 2099-01-30T00:00:00.000Z)',
    );
    expect(message.files.single.name, 'a.zip');
  });

  test('leaves other text alone', () {
    for (final text in [
      'Hi',
      '[sozoro attachments]',
      '$_block\n\nand more',
      '$_note- something else',
    ]) {
      final message = splitAttachmentBlock(text);
      expect(message.text, text);
      expect(message.files, isEmpty);
    }
  });

  test('live, restored, queued and retracted messages show the files', () {
    const text = 'Read\n\n$_block';
    final live = ServerMessage.fromJson({
      'type': 'user_input',
      'text': text,
    }) as UserInputMessage;
    final past = PastMessage.fromJson({
      'role': 'user',
      'content': [
        {'type': 'text', 'text': text},
      ],
    });
    final queued = QueuedInputItem.fromJson({'itemId': 'q', 'text': text});
    final retracted = ServerMessage.fromJson({
      'type': 'input_retracted',
      'text': text,
    }) as InputRetractedMessage;
    expect(live.text, 'Read');
    expect((past.content.single as TextContent).text, 'Read');
    expect(queued.text, 'Read');
    expect(retracted.text, 'Read');
    for (final files in [
      live.attachments,
      past.attachments,
      queued.attachments,
      retracted.files,
    ]) {
      expect(files.map((file) => file.name), ['売上 (1).csv', 'spec.pdf']);
    }

    final assistant = PastMessage.fromJson({
      'role': 'assistant',
      'content': [
        {'type': 'text', 'text': text},
      ],
    });
    expect((assistant.content.single as TextContent).text, text);
  });

  test('a message in the outbox keeps its files', () {
    final file = splitAttachmentBlock(_block).files.first;
    final sent = ClientMessage.input('Read', sessionId: 's', files: [file]);
    final stored = ClientMessage.raw(
      jsonDecode(sent.toJson()) as Map<String, dynamic>,
    );
    final edited = stored
        .editedInput('Read it')
        .retriedInput(sessionId: 's', clientMessageId: 'c2', baseSeq: null);
    final json = jsonDecode(edited.toJson()) as Map<String, dynamic>;
    expect((json['fileAttachments'] as List).single['id'], _id);
    final shown = edited.inputSummary('i').attachments.single;
    expect((shown.name, shown.expiresAt), (file.name, file.expiresAt));
  });
}
