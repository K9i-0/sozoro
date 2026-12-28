import 'dart:collection';

import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/theme/provider_style.dart';
import 'package:ccpocket/utils/composer_tokens.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

class _CountingSet<T> extends SetBase<T> {
  _CountingSet(this._inner);

  final Set<T> _inner;
  int iteratorCalls = 0;

  @override
  bool add(T value) => _inner.add(value);

  @override
  bool contains(Object? element) => _inner.contains(element);

  @override
  Iterator<T> get iterator {
    iteratorCalls++;
    return _inner.iterator;
  }

  @override
  int get length => _inner.length;

  @override
  T? lookup(Object? element) => _inner.lookup(element);

  @override
  bool remove(Object? value) => _inner.remove(value);

  @override
  Set<T> toSet() => _inner.toSet();
}

void main() {
  group('composer tokens', () {
    test('parses valid Claude slash and file tokens', () {
      final tokens = parseComposerTokens(
        '/review @apps/mobile/lib/main.dart plain-text',
        const ComposerTokenConfig(
          provider: Provider.claude,
          slashCommands: {'/review'},
          fileMentions: {'apps/mobile/lib/main.dart'},
        ),
      );

      expect(tokens, hasLength(2));
      expect(tokens[0].rawText, '/review');
      expect(tokens[0].category, ComposerTokenCategory.slashCommand);
      expect(tokens[0].isValid, isTrue);
      expect(tokens[1].rawText, '@apps/mobile/lib/main.dart');
      expect(tokens[1].category, ComposerTokenCategory.fileMention);
      expect(tokens[1].isValid, isTrue);
    });

    test('parses valid Codex skill, app, and plugin tokens', () {
      final tokens = parseComposerTokens(
        r'$flutter-ui-design ask $demo-app and @sample for context',
        const ComposerTokenConfig(
          provider: Provider.codex,
          skillTokens: {r'$flutter-ui-design'},
          appTokens: {r'$demo-app'},
          pluginTokens: {'@sample'},
        ),
      );

      expect(tokens, hasLength(3));
      expect(tokens[0].category, ComposerTokenCategory.skill);
      expect(tokens[1].category, ComposerTokenCategory.app);
      expect(tokens[2].category, ComposerTokenCategory.plugin);
      expect(tokens.every((token) => token.isValid), isTrue);
    });

    test('parses session mentions including spaces and disambiguated ids', () {
      final tokens = parseComposerTokens(
        '@App Release Process と @Worker (aa11)、@render. 確認して',
        const ComposerTokenConfig(
          provider: Provider.claude,
          sessionMentions: {
            '@App': Provider.claude,
            '@App Release Process': Provider.codex,
            '@Worker (aa11)': Provider.antigravity,
            '@Render': null,
          },
        ),
      );

      expect(tokens, hasLength(3));
      expect(tokens[0].rawText, '@App Release Process');
      expect(tokens[0].category, ComposerTokenCategory.sessionMention);
      expect(tokens[0].isValid, isTrue);
      expect(tokens.map((token) => token.sessionProvider), [
        Provider.codex,
        Provider.antigravity,
        null,
      ]);
      expect(tokens[1].rawText, '@Worker (aa11)');
      expect(tokens[1].category, ComposerTokenCategory.sessionMention);
      expect(tokens[1].isValid, isTrue);
      expect(tokens[2].rawText, '@render');
      expect(tokens[2].category, ComposerTokenCategory.sessionMention);
      expect(tokens[2].isValid, isTrue);
    });

    test(
      'does not match partial words or override longer valid file mentions',
      () {
        final tokens = parseComposerTokens(
          '@Apple @App.md @App/main.dart foo@App (@App)',
          const ComposerTokenConfig(
            provider: Provider.claude,
            fileMentions: {'App.md', 'App/main.dart'},
            sessionMentions: {'@App': Provider.codex},
          ),
        );

        final validTokens = tokens.where((token) => token.isValid).toList();
        expect(validTokens, hasLength(3));
        expect(validTokens[0].rawText, '@App.md');
        expect(validTokens[0].category, ComposerTokenCategory.fileMention);
        expect(validTokens[1].rawText, '@App/main.dart');
        expect(validTokens[1].category, ComposerTokenCategory.fileMention);
        expect(validTokens[2].rawText, '@App');
        expect(validTokens[2].category, ComposerTokenCategory.sessionMention);
      },
    );

    testWidgets('controller highlights session mentions in buildTextSpan', (
      tester,
    ) async {
      final controller = ComposerTextEditingController()
        ..text = '@App Release Process @README.md';
      addTearDown(controller.dispose);

      TextSpan? span;
      ComposerTokenPalette? palette;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              palette = ComposerTokenPalette.fromTheme(Theme.of(context));
              controller.updateTokenState(
                config: const ComposerTokenConfig(
                  provider: Provider.claude,
                  fileMentions: {'README.md'},
                  sessionMentions: {
                    '@App Release Process': Provider.antigravity,
                  },
                ),
                palette: palette!,
              );
              span = controller.buildTextSpan(
                context: context,
                style: const TextStyle(fontSize: 14),
                withComposing: false,
              );
              return const SizedBox.shrink();
            },
          ),
        ),
      );

      final children = span!.children!.whereType<TextSpan>().toList();
      final sessionSpan = children.singleWhere(
        (child) => child.text == '@App Release Process',
      );
      final fileSpan = children.singleWhere(
        (child) => child.text == '@README.md',
      );
      // The color of the mentioned session, not of this chat's agent.
      final style = providerStyleOf(
        ThemeData().colorScheme,
        Provider.antigravity,
      );
      expect(sessionSpan.style?.backgroundColor, style.background);
      expect(sessionSpan.style?.color, style.foreground);
      expect(fileSpan.style?.backgroundColor, palette!.fileBackground);
      expect(
        sessionSpan.style?.backgroundColor,
        isNot(fileSpan.style?.backgroundColor),
      );
    });

    testWidgets('controller highlights valid tokens in buildTextSpan', (
      tester,
    ) async {
      final controller = ComposerTextEditingController()
        ..text = '/review @apps/mobile/lib/main.dart';
      addTearDown(controller.dispose);

      TextSpan? span;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              controller.updateTokenState(
                config: const ComposerTokenConfig(
                  provider: Provider.claude,
                  slashCommands: {'/review'},
                  fileMentions: {'apps/mobile/lib/main.dart'},
                ),
                palette: ComposerTokenPalette.fromTheme(Theme.of(context)),
              );
              span = controller.buildTextSpan(
                context: context,
                style: const TextStyle(fontSize: 14),
                withComposing: false,
              );
              return const SizedBox.shrink();
            },
          ),
        ),
      );

      expect(span?.children, isNotNull);
      final children = span!.children!;
      expect(
        children.whereType<TextSpan>().any(
          (child) =>
              child.text == '/review' && child.style?.backgroundColor != null,
        ),
        isTrue,
      );
      expect(
        children.whereType<TextSpan>().any(
          (child) =>
              child.text == '@apps/mobile/lib/main.dart' &&
              child.style?.backgroundColor != null,
        ),
        isTrue,
      );
    });

    testWidgets('controller keeps token highlight during IME composing', (
      tester,
    ) async {
      final controller = ComposerTextEditingController()
        ..value = const TextEditingValue(
          text: r'$flutter-upgrade @.mcp.json',
          selection: TextSelection.collapsed(offset: 15),
          composing: TextRange(start: 0, end: 16),
        );
      addTearDown(controller.dispose);

      TextSpan? span;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              controller.updateTokenState(
                config: const ComposerTokenConfig(
                  provider: Provider.codex,
                  skillTokens: {r'$flutter-upgrade'},
                  fileMentions: {'.mcp.json'},
                ),
                palette: ComposerTokenPalette.fromTheme(Theme.of(context)),
              );
              span = controller.buildTextSpan(
                context: context,
                style: const TextStyle(fontSize: 14),
                withComposing: true,
              );
              return const SizedBox.shrink();
            },
          ),
        ),
      );

      expect(span?.children, isNotNull);
      final children = span!.children!.whereType<TextSpan>().toList();
      expect(
        children.any(
          (child) =>
              child.text == r'$flutter-upgrade' &&
              child.style?.backgroundColor != null &&
              child.style?.decoration == TextDecoration.underline,
        ),
        isTrue,
      );
      expect(
        children.any(
          (child) =>
              child.text == '@.mcp.json' &&
              child.style?.backgroundColor != null &&
              child.style?.decoration != TextDecoration.underline,
        ),
        isTrue,
      );
    });

    test(
      'highlights Japanese-bounded @ file mentions while rejecting emails',
      () {
        final tokens = parseComposerTokens(
          'この@characters/Sobaya.jpg と 「@README.md 」と user@example.com',
          const ComposerTokenConfig(
            provider: Provider.claude,
            fileMentions: {'characters/Sobaya.jpg', 'README.md', 'example.com'},
          ),
        );

        final valid = tokens.where((t) => t.isValid).toList();
        expect(valid.map((t) => t.rawText).toList(), [
          '@characters/Sobaya.jpg',
          '@README.md',
        ]);
      },
    );

    test('ComposerTokenConfig equality short-circuits identical sets', () {
      final files = Set<String>.from(
        List.generate(1000, (i) => 'dir/file_$i.dart'),
      );
      final a = ComposerTokenConfig(
        provider: Provider.claude,
        fileMentions: files,
      );
      final b = ComposerTokenConfig(
        provider: Provider.claude,
        fileMentions: files,
      );
      expect(a, equals(b));
      expect(a.hashCode, equals(b.hashCode));
    });

    testWidgets(
      'updateTokenState avoids iterating fileMentions after insertFileReference',
      (tester) async {
        final counting = _CountingSet<String>({'existing.dart'});
        final controller = ComposerTextEditingController();
        addTearDown(controller.dispose);
        final config = ComposerTokenConfig(
          provider: Provider.claude,
          fileMentions: counting,
        );

        TextSpan? span;
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) {
                final palette = ComposerTokenPalette.fromTheme(
                  Theme.of(context),
                );
                controller.updateTokenState(config: config, palette: palette);
                controller.insertFileReference('browser.dart');
                controller.text = '@existing.dart @browser.dart';
                counting.iteratorCalls = 0;
                controller.updateTokenState(config: config, palette: palette);
                controller.updateTokenState(config: config, palette: palette);
                span = controller.buildTextSpan(
                  context: context,
                  style: const TextStyle(fontSize: 14),
                  withComposing: false,
                );
                return const SizedBox.shrink();
              },
            ),
          ),
        );

        expect(counting.iteratorCalls, 0);
        final spans = span!.children!.whereType<TextSpan>().toList();
        expect(
          spans.any(
            (s) =>
                s.text == '@existing.dart' && s.style?.backgroundColor != null,
          ),
          isTrue,
        );
        expect(
          spans.any(
            (s) =>
                s.text == '@browser.dart' && s.style?.backgroundColor != null,
          ),
          isTrue,
        );
      },
    );

    testWidgets(
      'buildTextSpan fast-paths trigger-free Japanese IME text without scanning sets',
      (tester) async {
        final counting = _CountingSet<String>({'scene.blend'});
        final controller = ComposerTextEditingController()
          ..value = const TextEditingValue(
            text: 'Blenderのレンダリング設定をへんかんちゅう',
            selection: TextSelection.collapsed(offset: 24),
            composing: TextRange(start: 17, end: 24),
          );
        addTearDown(controller.dispose);

        TextSpan? span;
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) {
                controller.updateTokenState(
                  config: ComposerTokenConfig(
                    provider: Provider.claude,
                    fileMentions: counting,
                  ),
                  palette: ComposerTokenPalette.fromTheme(Theme.of(context)),
                );
                counting.iteratorCalls = 0;
                span = controller.buildTextSpan(
                  context: context,
                  style: const TextStyle(fontSize: 14),
                  withComposing: true,
                );
                return const SizedBox.shrink();
              },
            ),
          ),
        );

        expect(counting.iteratorCalls, 0);
        final children = span!.children!.whereType<TextSpan>().toList();
        expect(
          children.any(
            (child) =>
                child.text == 'へんかんちゅう' &&
                child.style?.decoration == TextDecoration.underline,
          ),
          isTrue,
        );
      },
    );
  });
}
