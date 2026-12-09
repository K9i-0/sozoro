import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:ccpocket/features/chat_session/state/chat_session_cubit.dart';
import 'package:ccpocket/features/chat_session/state/streaming_state_cubit.dart';
import 'package:ccpocket/features/chat_session/widgets/image_attachment_sheet.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/services/bridge_service.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:ccpocket/widgets/bubbles/user_bubble.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _MediaTestBridge extends BridgeService {
  _MediaTestBridge({this.antigravityMediaSupported = true});

  bool antigravityMediaSupported;
  final queuedInputs = <ClientMessage>[];

  final _messageController = StreamController<ServerMessage>.broadcast();
  final _taggedController =
      StreamController<(ServerMessage, String?)>.broadcast();
  final _connectionController =
      StreamController<BridgeConnectionState>.broadcast();
  final _sessionListController =
      StreamController<List<SessionInfo>>.broadcast();

  @override
  bool get supportsAntigravity => true;

  @override
  bool get supportsAntigravityMedia => antigravityMediaSupported;

  @override
  bool get isConnected => true;

  @override
  Stream<ServerMessage> get messages => _messageController.stream;

  @override
  Stream<ServerMessage> messagesForSession(String sessionId) =>
      _taggedController.stream
          .where((pair) => pair.$2 == null || pair.$2 == sessionId)
          .map((pair) => pair.$1);

  @override
  Stream<BridgeConnectionState> get connectionStatus =>
      _connectionController.stream;

  @override
  Stream<List<SessionInfo>> get sessionList => _sessionListController.stream;

  @override
  Future<void> queueInput(ClientMessage msg) async {
    queuedInputs.add(msg);
  }

  @override
  void send(ClientMessage msg) {}

  @override
  void dispose() {
    _messageController.close();
    _taggedController.close();
    _connectionController.close();
    _sessionListController.close();
  }
}

void main() {
  group('Antigravity ACP 1.5.27 multimodal attachments', () {
    test('parses AntigravitySettings.supportsMediaAttachments', () {
      final supported = AntigravitySettings.fromJsonOrNull({
        'supportsMediaAttachments': true,
        'authMode': 'login',
      });
      expect(supported?.supportsMediaAttachments, isTrue);

      final unsupported = AntigravitySettings.fromJsonOrNull({
        'supportsMediaAttachments': false,
        'authMode': 'login',
      });
      expect(unsupported?.supportsMediaAttachments, isFalse);

      final legacy = AntigravitySettings.fromJsonOrNull({'authMode': 'login'});
      expect(legacy?.supportsMediaAttachments, isNull);
    });

    test(
      'parses UserInputMessage.attachments and serializes ClientMessage.input',
      () {
        final parsed = ServerMessage.fromJson({
          'type': 'user_input',
          'text': 'Check these',
          'attachments': [
            {'name': 'spec.pdf', 'mimeType': 'application/pdf', 'size': 4096},
            {'name': 'memo.wav', 'mimeType': 'audio/wav', 'size': 1024},
          ],
        }) as UserInputMessage;

        expect(parsed.attachments, hasLength(2));
        expect(parsed.attachments[0].name, 'spec.pdf');
        expect(parsed.attachments[0].isPdf, isTrue);
        expect(parsed.attachments[0].size, 4096);
        expect(parsed.attachments[1].isAudio, isTrue);

        final withAtt = jsonDecode(
          ClientMessage.input(
            'hello',
            sessionId: 's1',
            attachments: [
              {
                'base64': 'JVBERi0=',
                'mimeType': 'application/pdf',
                'name': 'spec.pdf',
              },
            ],
          ).toJson(),
        ) as Map<String, dynamic>;
        expect(withAtt['attachments'], [
          {
            'base64': 'JVBERi0=',
            'mimeType': 'application/pdf',
            'name': 'spec.pdf',
          },
        ]);

        final withoutAtt = jsonDecode(
          ClientMessage.input('hello', sessionId: 's1').toJson(),
        ) as Map<String, dynamic>;
        expect(withoutAtt.containsKey('attachments'), isFalse);
      },
    );

    test(
      'ChatSessionCubit gates supportsMediaAttachments and sends attachments',
      () async {
        final bridge = _MediaTestBridge(antigravityMediaSupported: true);
        final streaming = StreamingStateCubit();
        final cubit = ChatSessionCubit(
          sessionId: 'agy-1',
          bridge: bridge,
          streamingCubit: streaming,
          provider: Provider.antigravity,
          initialAntigravitySettings: const AntigravitySettings(
            supportsMediaAttachments: true,
          ),
        );

        expect(cubit.supportsMediaAttachments, isTrue);

        final pdfBytes = Uint8List.fromList(utf8.encode('%PDF-1.4'));
        final sent = await cubit.sendMessage(
          'Summarize',
          attachments: [
            (bytes: pdfBytes, mimeType: 'application/pdf', name: 'doc.pdf'),
          ],
        );
        expect(sent, isTrue);
        expect(bridge.queuedInputs, hasLength(1));
        final wire = jsonDecode(
          bridge.queuedInputs.single.toJson(),
        ) as Map<String, dynamic>;
        expect(wire['attachments'], [
          {
            'base64': base64Encode(pdfBytes),
            'mimeType': 'application/pdf',
            'name': 'doc.pdf',
          },
        ]);

        final userEntry = cubit.state.entries.whereType<UserChatEntry>().single;
        expect(userEntry.attachments, hasLength(1));
        expect(userEntry.attachments.single.name, 'doc.pdf');
        expect(userEntry.attachments.single.size, pdfBytes.length);

        bridge.antigravityMediaSupported = false;
        expect(cubit.supportsMediaAttachments, isFalse);

        await cubit.close();
        await streaming.close();
        bridge.dispose();
      },
    );

    test('ChatSessionCubit disables supportsMediaAttachments on Claude and old agy', () async {
      final bridge = _MediaTestBridge(antigravityMediaSupported: true);
      final streaming = StreamingStateCubit();

      final claudeCubit = ChatSessionCubit(
        sessionId: 'claude-1',
        bridge: bridge,
        streamingCubit: streaming,
        provider: Provider.claude,
      );
      expect(claudeCubit.supportsMediaAttachments, isFalse);

      final oldAgyCubit = ChatSessionCubit(
        sessionId: 'agy-old',
        bridge: bridge,
        streamingCubit: streaming,
        provider: Provider.antigravity,
        initialAntigravitySettings: const AntigravitySettings(
          supportsMediaAttachments: false,
        ),
      );
      expect(oldAgyCubit.supportsMediaAttachments, isFalse);

      await claudeCubit.close();
      await oldAgyCubit.close();
      await streaming.close();
      bridge.dispose();
    });

    testWidgets(
      'ImageAttachmentSheet shows media file action only when enabled',
      (tester) async {
        var tapped = false;
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.darkTheme,
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            locale: const Locale('ja'),
            home: Scaffold(
              body: ImageAttachmentSheet(
                clipboardHasImage: Future.value(false),
                onGallery: () {},
                onClipboard: () {},
                onSketch: () {},
                onPickMediaFile: () => tapped = true,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('attach_media_file')), findsOneWidget);
        expect(find.text('PDF・音声・動画を添付'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('attach_media_file')));
        expect(tapped, isTrue);

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.darkTheme,
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            locale: const Locale('ja'),
            home: Scaffold(
              body: ImageAttachmentSheet(
                clipboardHasImage: Future.value(false),
                onGallery: () {},
                onClipboard: () {},
                onSketch: () {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('attach_media_file')), findsNothing);
      },
    );

    testWidgets('UserBubble renders media attachment chips', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme,
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const Scaffold(
            body: UserBubble(
              text: 'Please review',
              attachments: [
                MediaAttachmentSummary(
                  name: 'design.pdf',
                  mimeType: 'application/pdf',
                  size: 2048,
                ),
                MediaAttachmentSummary(
                  name: 'meeting.mp3',
                  mimeType: 'audio/mpeg',
                  size: 1572864,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('design.pdf'), findsOneWidget);
      expect(find.text('2KB'), findsOneWidget);
      expect(find.text('meeting.mp3'), findsOneWidget);
      expect(find.text('1.5MB'), findsOneWidget);
    });
  });
}
