import 'dart:async';

import 'package:ccpocket/features/bots/bot_chat.dart';
import 'package:ccpocket/features/bots/bot_editor.dart';
import 'package:ccpocket/features/bots/bot_models.dart';
import 'package:ccpocket/features/bots/bot_tts_player.dart';
import 'package:ccpocket/features/bots/state/bot_cubit.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/services/bridge_service.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeBridgeService extends BridgeService {
  @override
  String? get httpBaseUrl => 'http://127.0.0.1:8765';
}

class _FakeTtsBackend implements BotTtsAudioBackend {
  final _completed = StreamController<bool>.broadcast();
  final _errors = StreamController<String>.broadcast();
  final List<String> playedUrls = [];
  int stopCount = 0;

  @override
  Stream<bool> get completed => _completed.stream;

  @override
  Stream<String> get errors => _errors.stream;

  @override
  Future<void> playUrl(String url) async {
    playedUrls.add(url);
  }

  void finishTrack() => _completed.add(true);

  @override
  Future<void> stop() async {
    stopCount++;
  }

  @override
  Future<void> dispose() async {
    await _completed.close();
    await _errors.close();
  }
}

class _TestBotCubit extends BotCubit {
  _TestBotCubit(
    BridgeService bridge,
    SharedPreferences prefs,
    _FakeTtsBackend backend,
  ) : super(
        bridge,
        prefs,
        () => const {},
        ttsBackend: backend,
        bridgeIdentity: () => 'http://127.0.0.1:8765',
      );

  final List<BotJson> commands = [];
  BotJson voicesResponse = const {
    'models': ['irodori-tts-v5-pdd4'],
    'voices': ['sobaya', 'alloy'],
    'defaultModel': '',
    'defaultVoice': 'sobaya',
    'reachable': true,
  };

  void show(BotThread thread, {bool canSpeak = true}) {
    emit(
      state.copyWith(
        loaded: true,
        supported: true,
        canSpeak: canSpeak,
        canSetPersona: true,
        display: BotDisplay.stories,
        bots: [thread.bot],
        threads: {thread.bot.id: thread},
        projects: [
          BotProject({
            'id': 'project',
            'name': 'App',
            'roots': ['/root/app'],
          }),
        ],
      ),
    );
  }

  @override
  Future<void> load(String id) async {}

  @override
  Future<void> refresh() async {}

  @override
  Future<BotJson> send(String op, {String? id, BotJson args = const {}}) async {
    commands.add({'op': op, 'botId': ?id, ...args});
    return switch (op) {
      'ttsVoices' => voicesResponse,
      'speak' => {
        'url': '/api/media/0123456789abcdef0123456789abcdef0123456789abcdef',
        'mimeType': 'audio/mp4',
        'sizeBytes': 1234,
        'cached': false,
        'truncated': false,
      },
      'update' || 'create' => {
        'bot': {'id': id ?? 'bot'},
      },
      _ => const {},
    };
  }
}

BotThread _makeThread({List<BotJson> messages = const [], BotJson? tts}) {
  final botJson = <String, dynamic>{
    'id': 'bot-1',
    'version': 1,
    'name': 'Sobaya',
    'provider': 'codex',
    'projectIds': ['project'],
    'tts': ?tts,
  };
  return BotThread({
    'bot': botJson,
    'messages': messages,
    'targets': const <BotJson>[],
    'operations': const <BotJson>[],
    'watches': const <BotJson>[],
    'schedules': const <BotJson>[],
  });
}

Widget _wrap(BotCubit cubit, BridgeService bridge, Widget child) {
  return MultiRepositoryProvider(
    providers: [RepositoryProvider<BridgeService>.value(value: bridge)],
    child: BlocProvider<BotCubit>.value(
      value: cubit,
      child: MaterialApp(
        theme: AppTheme.lightTheme,
        locale: const Locale('ja'),
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: child,
      ),
    ),
  );
}

void main() {
  group('BotTtsPlayer', () {
    test(
      'plays single posts, queues auto-read FIFO, and stops cleanly',
      () async {
        final backend = _FakeTtsBackend();
        final requested = <String>[];
        final player = BotTtsPlayer(
          speakPost: (botId, postId) async {
            requested.add('$botId:$postId');
            return BotTtsSpeech(
              url: '/api/media/${postId.padRight(48, '0')}',
              mimeType: 'audio/mp4',
              sizeBytes: 100,
              cached: false,
              truncated: false,
            );
          },
          speakPreview: (text, {botId, tts}) async {
            requested.add('preview:$text');
            return const BotTtsSpeech(
              url:
                  '/api/media/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
              mimeType: 'audio/mp4',
              sizeBytes: 100,
              cached: false,
              truncated: false,
            );
          },
          httpBaseUrl: () => 'http://127.0.0.1:8765',
          backend: backend,
        );

        // Enqueue two posts for auto-read.
        player.enqueueAutoRead('bot', 'p1');
        player.enqueueAutoRead('bot', 'p2');
        await Future<void>.delayed(Duration.zero);

        expect(player.state.isPlayingFor('bot', 'p1'), isTrue);
        expect(requested, ['bot:p1']);
        expect(backend.playedUrls.length, 1);

        // Completing p1 automatically advances to p2.
        backend.finishTrack();
        await Future<void>.delayed(Duration.zero);
        expect(player.state.isPlayingFor('bot', 'p2'), isTrue);
        expect(requested, ['bot:p1', 'bot:p2']);

        // Tapping p2 again stops playback.
        await player.togglePost('bot', 'p2');
        expect(player.state.status, BotTtsStatus.idle);

        // Preview sets active instance and stopActive() stops it.
        await player.playPreview('テスト');
        expect(player.state.isPreviewActive, isTrue);
        await BotTtsPlayer.stopActive();
        expect(player.state.status, BotTtsStatus.idle);

        await player.dispose();
      },
    );
  });

  group('Bot TTS UI', () {
    late BridgeService bridge;
    late SharedPreferences prefs;
    late _FakeTtsBackend backend;
    late _TestBotCubit cubit;

    setUp(() async {
      SharedPreferences.setMockInitialValues({'bot_display_v1': 'stories'});
      prefs = await SharedPreferences.getInstance();
      bridge = _FakeBridgeService();
      backend = _FakeTtsBackend();
      cubit = _TestBotCubit(bridge, prefs, backend);
    });

    tearDown(() async {
      await cubit.close();
      bridge.dispose();
    });

    testWidgets('hides TTS controls completely when bot_tts_v1 is absent', (
      tester,
    ) async {
      final thread = _makeThread(
        messages: const [
          {'id': 'm1', 'at': 1000, 'role': 'assistant', 'text': 'こんにちは'},
        ],
      );
      cubit.show(thread, canSpeak: false);

      await tester.pumpWidget(_wrap(cubit, bridge, BotEditor(bot: thread.bot)));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('bot_tts_voice_field')), findsNothing);

      await tester.pumpWidget(
        _wrap(cubit, bridge, BotChatScreen(id: thread.bot.id, onBack: () {})),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('bot_auto_speak_toggle')), findsNothing);
      expect(find.byKey(const ValueKey('bot_speak_m1')), findsNothing);
    });

    testWidgets(
      'edits voice settings, selects discovered voice chip, tests preview, and saves tts',
      (tester) async {
        final thread = _makeThread();
        cubit.show(thread, canSpeak: true);

        await tester.pumpWidget(
          _wrap(cubit, bridge, BotEditor(bot: thread.bot)),
        );
        await tester.pumpAndSettle();

        // Voice discovery chip should appear and populate the voice field.
        final sobayaChip = find.byKey(
          const ValueKey('bot_tts_voice_chip_sobaya'),
        );
        await tester.ensureVisible(sobayaChip);
        await tester.tap(sobayaChip);
        await tester.pumpAndSettle();

        // Tap test preview button.
        final testButton = find.byKey(const ValueKey('bot_tts_test_button'));
        await tester.ensureVisible(testButton);
        await tester.tap(testButton);
        await tester.pumpAndSettle();

        expect(
          cubit.commands.any((c) => c['op'] == 'speak' && c['text'] != null),
          isTrue,
        );
        expect(backend.playedUrls.length, 1);

        // Save bot and verify tts config is sent.
        await tester.tap(find.byKey(const ValueKey('bot_save')));
        await tester.pumpAndSettle();

        final update = cubit.commands.lastWhere((c) => c['op'] == 'update');
        final config = update['config'] as BotJson;
        expect((config['tts'] as BotJson)['voice'], 'sobaya');
      },
    );

    testWidgets(
      'plays bot post on tap and auto-reads newly arrived replies when toggled on',
      (tester) async {
        final initial = _makeThread(
          messages: const [
            {'id': 'u1', 'at': 1000, 'role': 'user', 'text': '状況教えて'},
            {'id': 'a1', 'at': 2000, 'role': 'assistant', 'text': '準備完了です！'},
            {'id': 'f1', 'at': 2500, 'role': 'failure', 'text': 'timeout'},
          ],
        );
        cubit.show(initial, canSpeak: true);

        await tester.pumpWidget(
          _wrap(
            cubit,
            bridge,
            BotChatScreen(id: initial.bot.id, onBack: () {}),
          ),
        );
        await tester.pumpAndSettle();

        // Speak button appears only for speakable bot posts, not user or failure posts.
        expect(find.byKey(const ValueKey('bot_speak_a1')), findsOneWidget);
        expect(find.byKey(const ValueKey('bot_speak_u1')), findsNothing);
        expect(find.byKey(const ValueKey('bot_speak_f1')), findsNothing);

        // Manual tap starts playback, second tap stops.
        await tester.tap(find.byKey(const ValueKey('bot_speak_a1')));
        await tester.pumpAndSettle();
        expect(
          cubit.commands.any((c) => c['op'] == 'speak' && c['postId'] == 'a1'),
          isTrue,
        );
        expect(cubit.ttsPlayer.state.isPlayingFor('bot-1', 'a1'), isTrue);

        await tester.tap(find.byKey(const ValueKey('bot_speak_a1')));
        await tester.pumpAndSettle();
        expect(cubit.ttsPlayer.state.status, BotTtsStatus.idle);

        // Enable auto-read on this device and push a newly arrived assistant reply.
        await tester.tap(find.byKey(const ValueKey('bot_auto_speak_toggle')));
        await tester.pumpAndSettle();
        expect(cubit.autoSpeakEnabled('bot-1'), isTrue);

        final updated = _makeThread(
          messages: const [
            {'id': 'u1', 'at': 1000, 'role': 'user', 'text': '状況教えて'},
            {'id': 'a1', 'at': 2000, 'role': 'assistant', 'text': '準備完了です！'},
            {'id': 'f1', 'at': 2500, 'role': 'failure', 'text': 'timeout'},
            {'id': 'a2', 'at': 3000, 'role': 'assistant', 'text': '新しい報告です！'},
          ],
        );
        cubit.show(updated, canSpeak: true);
        await tester.pumpAndSettle();

        expect(
          cubit.commands.any((c) => c['op'] == 'speak' && c['postId'] == 'a2'),
          isTrue,
        );
        expect(cubit.ttsPlayer.state.isPlayingFor('bot-1', 'a2'), isTrue);
      },
    );
  });
}
