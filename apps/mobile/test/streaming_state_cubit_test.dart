import 'package:bloc_test/bloc_test.dart';
import 'package:ccpocket/features/chat_session/state/streaming_state.dart';
import 'package:ccpocket/features/chat_session/state/streaming_state_cubit.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('StreamingStateCubit', () {
    late DateTime currentTime;
    late StreamingStateCubit cubit;

    setUp(() {
      currentTime = DateTime(2026, 12, 8, 21, 35);
      cubit = StreamingStateCubit(now: () => currentTime);
    });

    tearDown(() {
      cubit.close();
    });

    test('initial state has empty text, thinking, and isStreaming false', () {
      expect(cubit.state, const StreamingState());
      expect(cubit.state.text, isEmpty);
      expect(cubit.state.thinking, isEmpty);
      expect(cubit.state.isStreaming, false);
      expect(cubit.state.lastDeltaAt, isNull);
    });

    group('appendText', () {
      blocTest<StreamingStateCubit, StreamingState>(
        'emits accumulated text with isStreaming true and updated lastDeltaAt',
        build: () {
          var t = DateTime(2026, 12, 8, 21, 35);
          return StreamingStateCubit(
            now: () {
              final value = t;
              t = t.add(const Duration(minutes: 1));
              return value;
            },
          );
        },
        act: (cubit) {
          cubit.appendText('Hello ');
          cubit.appendText('world');
        },
        expect: () => [
          StreamingState(
            text: 'Hello ',
            isStreaming: true,
            lastDeltaAt: DateTime(2026, 12, 8, 21, 35),
          ),
          StreamingState(
            text: 'Hello world',
            isStreaming: true,
            lastDeltaAt: DateTime(2026, 12, 8, 21, 36),
          ),
        ],
      );

      test('appends empty string without changing text content', () {
        cubit.appendText('');

        expect(cubit.state.text, isEmpty);
        expect(cubit.state.isStreaming, true);
        expect(cubit.state.lastDeltaAt, currentTime);
      });

      test('handles special characters', () {
        cubit.appendText('日本語');
        cubit.appendText(' & <html>');

        expect(cubit.state.text, '日本語 & <html>');
        expect(cubit.state.isStreaming, true);
      });

      test('handles multiline text', () {
        cubit.appendText('line1\n');
        cubit.appendText('line2\n');

        expect(cubit.state.text, 'line1\nline2\n');
      });
    });

    group('appendThinking', () {
      blocTest<StreamingStateCubit, StreamingState>(
        'emits accumulated thinking text with isStreaming true and updated lastDeltaAt',
        build: () {
          var t = DateTime(2026, 12, 8, 21, 35);
          return StreamingStateCubit(
            now: () {
              final value = t;
              t = t.add(const Duration(minutes: 1));
              return value;
            },
          );
        },
        act: (cubit) {
          cubit.appendThinking('Thinking...');
          cubit.appendThinking(' more');
        },
        expect: () => [
          StreamingState(
            thinking: 'Thinking...',
            isStreaming: true,
            lastDeltaAt: DateTime(2026, 12, 8, 21, 35),
          ),
          StreamingState(
            thinking: 'Thinking... more',
            isStreaming: true,
            lastDeltaAt: DateTime(2026, 12, 8, 21, 36),
          ),
        ],
      );

      test('sets isStreaming true and reset clears it', () {
        cubit.appendThinking('thought');

        expect(cubit.state.thinking, 'thought');
        expect(cubit.state.isStreaming, true);
        expect(cubit.state.lastDeltaAt, currentTime);

        cubit.reset();
        expect(cubit.state, const StreamingState());
      });

      test('appends empty string without error', () {
        cubit.appendThinking('');

        expect(cubit.state.thinking, isEmpty);
        expect(cubit.state.isStreaming, true);
      });
    });

    group('setActivity and clearStream', () {
      test('setActivity does not overwrite lastDeltaAt', () {
        cubit.appendText('streaming');
        final deltaTime = currentTime;

        currentTime = DateTime(2026, 12, 8, 22, 20);
        cubit.setActivity(const AgentActivityInfo(summary: 'Running command'));

        expect(cubit.state.lastDeltaAt, deltaTime);
      });

      test(
        'clearStream resets lastDeltaAt while retaining summary activity',
        () {
          cubit.appendText('streaming');
          cubit.setActivity(
            const AgentActivityInfo(summary: 'Running command'),
          );

          cubit.clearStream();

          expect(cubit.state.text, isEmpty);
          expect(cubit.state.isStreaming, false);
          expect(cubit.state.lastDeltaAt, isNull);
          expect(cubit.state.activity?.summary, 'Running command');
        },
      );
    });

    group('mixed appendText and appendThinking', () {
      test('tracks text and thinking independently', () {
        cubit.appendText('response ');
        cubit.appendThinking('thought ');
        cubit.appendText('continues');
        cubit.appendThinking('deeper');

        expect(cubit.state.text, 'response continues');
        expect(cubit.state.thinking, 'thought deeper');
        expect(cubit.state.isStreaming, true);
      });
    });

    group('reset', () {
      blocTest<StreamingStateCubit, StreamingState>(
        'clears all state back to initial',
        build: () =>
            StreamingStateCubit(now: () => DateTime(2026, 12, 8, 21, 35)),
        act: (cubit) {
          cubit.appendText('text');
          cubit.appendThinking('thought');
          cubit.reset();
        },
        expect: () => [
          StreamingState(
            text: 'text',
            isStreaming: true,
            lastDeltaAt: DateTime(2026, 12, 8, 21, 35),
          ),
          StreamingState(
            text: 'text',
            thinking: 'thought',
            isStreaming: true,
            lastDeltaAt: DateTime(2026, 12, 8, 21, 35),
          ),
          const StreamingState(),
        ],
      );

      test('reset on already-empty state emits default state', () {
        cubit.reset();

        expect(cubit.state, const StreamingState());
      });

      test('can append after reset', () {
        cubit.appendText('first');
        cubit.reset();
        currentTime = DateTime(2026, 12, 8, 21, 40);
        cubit.appendText('second');

        expect(cubit.state.text, 'second');
        expect(cubit.state.isStreaming, true);
        expect(cubit.state.lastDeltaAt, DateTime(2026, 12, 8, 21, 40));
      });
    });
  });
}
