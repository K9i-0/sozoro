import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ccpocket/features/chat_session/state/chat_session_cubit.dart';
import 'package:ccpocket/features/chat_session/state/streaming_state_cubit.dart';
import 'package:ccpocket/features/chat_session/widgets/chat_input_with_overlays.dart';
import 'package:ccpocket/features/settings/state/settings_cubit.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/providers/bridge_cubits.dart';
import 'package:ccpocket/services/bridge_service.dart';
import 'package:ccpocket/services/database_service.dart';
import 'package:ccpocket/services/draft_service.dart';
import 'package:ccpocket/services/prompt_history_service.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:ccpocket/widgets/bubbles/user_bubble.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'chat_screen/helpers/chat_test_helpers.dart' show MockBridgeService;

const _picker = MethodChannel('ccpocket/file_picker');
const _paste = MethodChannel('ccpocket/native_paste_bridge');

const _pixel =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==';

String _attachmentId(int n) => 'mjtz0000-${'$n'.padLeft(24, '0')}';

class _Bridge extends MockBridgeService {
  bool filesSupported = true;
  bool mediaSupported = false;
  bool connected = true;
  bool withoutText = false;
  String? refuseWith;

  @override
  bool get supportsInputWithoutText => withoutText;

  @override
  bool get supportsFileAttachments => filesSupported;

  @override
  bool get supportsAntigravityMedia => mediaSupported;

  @override
  bool get isConnected => connected;

  List<Map<String, dynamic>> sent(String type) => [
    for (final message in sentMessages)
      if (message.type == type)
        jsonDecode(message.toJson()) as Map<String, dynamic>,
  ];

  @override
  void send(ClientMessage message) {
    super.send(message);
    final json = jsonDecode(message.toJson()) as Map<String, dynamic>;
    if (json['type'] == 'prepare_file_upload') {
      final number = sent('prepare_file_upload').length;
      final token = '$number'.padLeft(48, 'a');
      if (refuseWith case final code?) {
        emitMessage(
          ServerMessage.fromJson({
            'type': 'error',
            'message': 'no',
            'errorCode': code,
            'requestId': json['requestId'],
          }),
        );
        return;
      }
      emitMessage(
        ServerMessage.fromJson({
          'type': 'file_upload_ready',
          'requestId': json['requestId'],
          'fileName': json['fileName'],
          'sizeBytes': json['sizeBytes'],
          'uploadUrl': '/api/uploads/$token',
          'uploadToken': token,
          'attachmentId': _attachmentId(number),
          'expiresAt': '2099-01-30T00:00:00.000Z',
        }),
      );
    } else if (json['type'] == 'finalize_file_upload') {
      final request = sent('prepare_file_upload')
          .firstWhere((item) => item['requestId'] == json['requestId']);
      emitMessage(
        ServerMessage.fromJson({
          'type': 'file_upload_complete',
          'requestId': json['requestId'],
          'filePath': request['fileName'],
          'fileName': request['fileName'],
          'sizeBytes': request['sizeBytes'],
          'sha256': json['sha256'],
        }),
      );
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  late _Bridge bridge;
  late ChatSessionCubit chat;
  late TextEditingController input;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('attachments');
    bridge = _Bridge();
    input = TextEditingController();
  });
  tearDown(() => temp.deleteSync(recursive: true));

  void pickNext(List<(String, String)> files, {bool tooLarge = false}) {
    final paths = <String?>[
      for (final (name, content) in files)
        (File('${temp.path}/$name')..writeAsStringSync(content)).path,
      if (tooLarge) null,
    ];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_picker, (_) async => paths);
  }

  Future<void> pumpComposer(
    WidgetTester tester, {
    Provider provider = Provider.claude,
    bool withImage = false,
  }) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final drafts = DraftService(prefs);
    if (withImage) {
      drafts.saveImageDraft('me', [
        (bytes: base64Decode(_pixel), mimeType: 'image/png'),
      ]);
    }
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_paste, (_) async => null);
    final streaming = StreamingStateCubit();
    chat = ChatSessionCubit(
      sessionId: 'me',
      bridge: bridge,
      provider: provider,
      streamingCubit: streaming,
    );
    addTearDown(() async {
      messenger.setMockMethodCallHandler(_paste, null);
      messenger.setMockMethodCallHandler(_picker, null);
      await chat.close();
      await streaming.close();
      bridge.dispose();
      input.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: MultiRepositoryProvider(
          providers: [
            RepositoryProvider<BridgeService>.value(value: bridge),
            RepositoryProvider<DraftService>.value(value: drafts),
            RepositoryProvider<PromptHistoryService>.value(
              value: PromptHistoryService(DatabaseService()),
            ),
          ],
          child: MultiBlocProvider(
            providers: [
              BlocProvider<SettingsCubit>(create: (_) => SettingsCubit(prefs)),
              BlocProvider<FileListCubit>(
                create: (_) => FileListCubit(const [], bridge.fileList),
              ),
              BlocProvider<ActiveSessionsCubit>(
                create: (_) =>
                    ActiveSessionsCubit(const [], bridge.sessionList),
              ),
              BlocProvider<ChatSessionCubit>.value(value: chat),
            ],
            child: Scaffold(
              body: Align(
                alignment: Alignment.bottomCenter,
                child: ChatInputWithOverlays(
                  sessionId: 'me',
                  status: ProcessStatus.idle,
                  onGoToLatest: () {},
                  inputController: input,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> attach(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('attach_image_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('attach_file')));
    await settle(tester);
  }

  /// Sends and answers the uploads as the Bridge does.
  Future<List<String>> send(WidgetTester tester) async {
    final uploaded = <String>[];
    await http.runWithClient(
      () async {
        await tester.tap(find.byKey(const ValueKey('send_button')));
        await settle(tester);
      },
      () => MockClient.streaming((request, body) async {
        final bytes = await body.toBytes();
        uploaded.add(utf8.decode(bytes));
        return http.StreamedResponse(
          const Stream.empty(),
          201,
          headers: {
            'x-received-bytes': '${bytes.length}',
            'x-file-sha256': sha256.convert(bytes).toString(),
          },
        );
      }),
    );
    return uploaded;
  }

  testWidgets('uploads the picked files and sends their ids', (tester) async {
    await pumpComposer(tester);
    pickNext([('data.csv', 'a,b'), ('notes', 'hello')]);
    await attach(tester);
    expect(find.text('data.csv'), findsOneWidget);
    expect(find.text('notes'), findsOneWidget);
    expect(bridge.sent('prepare_file_upload'), isEmpty);

    await tester.enterText(
      find.byKey(const ValueKey('message_input')),
      'Sum it up',
    );
    await tester.pump();
    expect(await send(tester), ['a,b', 'hello']);

    final prepare = bridge.sent('prepare_file_upload').first;
    expect(prepare, containsPair('purpose', 'attachment'));
    expect(prepare, containsPair('sessionId', 'me'));
    final message = bridge.sent('input').single;
    expect(message['text'], 'Sum it up');
    expect(
      [for (final file in message['fileAttachments'] as List) file['id']],
      [_attachmentId(1), _attachmentId(2)],
    );
    expect(find.byKey(const ValueKey('attached_media_chips')), findsNothing);
    expect(input.text, isEmpty);
    final entry = chat.state.entries.whereType<UserChatEntry>().single;
    expect(entry.attachments.map((file) => file.name), ['data.csv', 'notes']);
  });

  for (final (withoutText, image, file) in [
    (true, '', ''),
    // An older Bridge needs a text.
    (false, 'What is in this image?', 'Please check the attached file.'),
  ]) {
    testWidgets('adds no text of its own (Bridge can: $withoutText)', (
      tester,
    ) async {
      bridge.withoutText = withoutText;
      await pumpComposer(tester, withImage: true);
      await send(tester);
      final message = bridge.sent('input').single;
      expect(message['text'], image);
      expect(message['images'], hasLength(1));

      pickNext([('data.csv', 'a,b')]);
      await attach(tester);
      await send(tester);
      expect(bridge.sent('input').last['text'], file);
      expect(bridge.sent('input').last['fileAttachments'], hasLength(1));
    });
  }

  testWidgets('keeps the message when an upload fails', (tester) async {
    await pumpComposer(tester);
    pickNext([('a.txt', 'a')]);
    await attach(tester);
    await tester.enterText(find.byKey(const ValueKey('message_input')), 'Hi');
    await tester.pump();

    bridge.connected = false;
    await send(tester);
    expect(bridge.sent('prepare_file_upload'), isEmpty);
    expect(
      find.text('Connect to the Bridge to send attached files'),
      findsOneWidget,
    );

    bridge
      ..connected = true
      ..refuseWith = 'file_upload_capacity_exceeded';
    await send(tester);
    expect(find.textContaining('no room left'), findsOneWidget);
    expect(bridge.sent('input'), isEmpty);
    expect(input.text, 'Hi');
    expect(find.text('a.txt'), findsOneWidget);

    // Uploaded, but the message is not accepted: it is not uploaded again.
    bridge
      ..refuseWith = null
      ..inputQueueError = StateError('outbox');
    expect(await send(tester), ['a']);
    expect(find.text('a.txt'), findsOneWidget);
    bridge.inputQueueError = null;
    expect(await send(tester), isEmpty);
    expect(bridge.sent('input'), hasLength(1));
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('Antigravity gets a PDF directly and the rest as files', (
    tester,
  ) async {
    bridge.mediaSupported = true;
    await pumpComposer(tester, provider: Provider.antigravity);
    pickNext([('spec.pdf', '%PDF'), ('data.csv', 'a,b')]);
    await attach(tester);
    await tester.enterText(find.byKey(const ValueKey('message_input')), 'Hi');
    await tester.pump();
    expect(await send(tester), ['a,b']);
    final message = bridge.sent('input').single;
    expect((message['attachments'] as List).single['name'], 'spec.pdf');
    expect((message['fileAttachments'] as List).single['name'], 'data.csv');
  });

  testWidgets('keeps the picked files that are not too large', (tester) async {
    bridge.mediaSupported = true;
    pickNext([
      ('server.log', 'log'),
      ('long.pdf', ''.padRight(21 * 1024 * 1024)),
    ], tooLarge: true);
    await pumpComposer(tester, provider: Provider.antigravity);
    await attach(tester);
    expect(find.text('server.log'), findsOneWidget);
    expect(find.text('long.pdf'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an older Bridge offers no files', (tester) async {
    bridge.filesSupported = false;
    await pumpComposer(tester);
    await tester.tap(find.byKey(const ValueKey('attach_image_button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('attach_from_gallery')), findsOneWidget);
    expect(find.byKey(const ValueKey('attach_file')), findsNothing);
    expect(find.byKey(const ValueKey('attach_media_file')), findsNothing);
  });

  final kept = MediaAttachmentSummary(
    id: _attachmentId(1),
    name: 'data.csv',
    mimeType: 'application/octet-stream',
    size: 2048,
    expiresAt: DateTime.utc(2099),
  );

  testWidgets('a retracted message comes back with its files', (tester) async {
    await pumpComposer(tester);
    bridge.emitMessage(
      InputRetractedMessage(text: 'Hi', files: [kept]),
      sessionId: 'me',
    );
    await settle(tester);
    expect(input.text, 'Hi');
    expect(find.text('data.csv'), findsOneWidget);
    expect(await send(tester), isEmpty);
    final message = bridge.sent('input').single;
    expect((message['fileAttachments'] as List).single['id'], kept.id);
  });

  testWidgets('an edited message keeps showing the files the Bridge keeps', (
    tester,
  ) async {
    await pumpComposer(tester);
    const direct = MediaAttachmentSummary(
      name: 'a.pdf',
      mimeType: 'application/pdf',
    );
    bridge.emitMessage(
      HistoryMessage(
        messages: [
          UserInputMessage(
            text: 'one',
            userMessageUuid: 'u1',
            attachments: [kept, direct],
          ),
        ],
      ),
      sessionId: 'me',
    );
    await settle(tester);
    chat.editMessage(chat.state.entries.single as UserChatEntry, 'two');
    final edited = chat.state.entries.single as UserChatEntry;
    expect(edited.text, 'two');
    expect(edited.attachments, [kept]);
  });

  testWidgets('the bubble shows size and expiry, also for a command', (
    tester,
  ) async {
    final expired = MediaAttachmentSummary(
      id: _attachmentId(2),
      name: 'old.csv',
      mimeType: 'application/octet-stream',
      size: 4096,
      expiresAt: DateTime.utc(2020),
    );
    for (final text in ['Hi', '/review now']) {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: Scaffold(
            body: UserBubble(text: text, attachments: [kept, expired]),
          ),
        ),
      );
      expect(find.text('data.csv'), findsOneWidget);
      expect(find.text('2KB'), findsOneWidget);
      expect(find.text('old.csv'), findsOneWidget);
      expect(find.text('Expired'), findsOneWidget);
      expect(find.byIcon(Icons.insert_drive_file_outlined), findsNWidgets(2));
    }
  });
}
