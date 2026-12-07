import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ccpocket/theme/app_theme.dart';
import 'package:ccpocket/theme/markdown_style.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AppTheme.resolveTypographyLocale', () {
    test('uses explicit CJK app locale over platform locales', () {
      expect(
        AppTheme.resolveTypographyLocale(
          appLocale: const Locale('ja'),
          platformLocales: const [Locale('zh', 'CN')],
        ),
        const Locale('ja'),
      );
      expect(
        AppTheme.resolveTypographyLocale(
          appLocale: const Locale('ko'),
          platformLocales: const [Locale('ja', 'JP')],
        ),
        const Locale('ko'),
      );
      expect(
        AppTheme.resolveTypographyLocale(
          appLocale: const Locale('zh'),
          platformLocales: const [Locale('ja', 'JP')],
        ),
        const Locale('zh'),
      );
    });

    test(
      'picks first CJK platform locale when app locale is English or system',
      () {
        expect(
          AppTheme.resolveTypographyLocale(
            appLocale: const Locale('en'),
            platformLocales: const [Locale('ja', 'JP')],
          ),
          const Locale('ja', 'JP'),
        );
        expect(
          AppTheme.resolveTypographyLocale(
            appLocale: const Locale('en'),
            platformLocales: const [Locale('en', 'US'), Locale('ja', 'JP')],
          ),
          const Locale('ja', 'JP'),
        );
        expect(
          AppTheme.resolveTypographyLocale(
            appLocale: const Locale('en'),
            platformLocales: const [Locale('en', 'US'), Locale('ko', 'KR')],
          ),
          const Locale('ko', 'KR'),
        );
        expect(
          AppTheme.resolveTypographyLocale(
            appLocale: const Locale('en'),
            platformLocales: const [Locale('en', 'US'), Locale('zh', 'TW')],
          ),
          const Locale('zh', 'TW'),
        );
        expect(
          AppTheme.resolveTypographyLocale(
            appLocale: null,
            platformLocales: const [Locale('en', 'US'), Locale('ja', 'JP')],
          ),
          const Locale('ja', 'JP'),
        );
      },
    );

    test('falls back to app or primary platform locale when no CJK locale', () {
      expect(
        AppTheme.resolveTypographyLocale(
          appLocale: const Locale('en'),
          platformLocales: const [Locale('en', 'US'), Locale('fr', 'FR')],
        ),
        const Locale('en'),
      );
      expect(
        AppTheme.resolveTypographyLocale(
          appLocale: null,
          platformLocales: const [Locale('en', 'US')],
        ),
        const Locale('en', 'US'),
      );
      expect(
        AppTheme.resolveTypographyLocale(
          appLocale: null,
          platformLocales: const [],
        ),
        isNull,
      );
    });
  });

  group('AppTheme font fallback', () {
    test('applies Chinese system font fallback only for zh locale', () {
      final zhTheme = AppTheme.lightThemeForLocale(const Locale('zh'));
      final zhBody = zhTheme.textTheme.bodyMedium;

      _expectChineseFallback(zhBody?.fontFamilyFallback);
      expect(
        zhBody?.locale,
        const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans'),
      );

      for (final locale in [
        null,
        const Locale('en'),
        const Locale('ja'),
        const Locale('ko'),
      ]) {
        final fallback = AppTheme.lightThemeForLocale(locale)
            .textTheme
            .bodyMedium
            ?.fontFamilyFallback;
        _expectNoChineseFallback(fallback, reason: 'locale=$locale');
      }
    });

    test('applies Japanese locale and fallback for ja locales', () {
      final jaTheme = AppTheme.lightThemeForLocale(const Locale('ja', 'JP'));
      final body = jaTheme.textTheme.bodyMedium;
      final title = jaTheme.textTheme.titleMedium;
      final appBarTitle = jaTheme.appBarTheme.titleTextStyle;

      expect(body?.locale, const Locale('ja', 'JP'));
      expect(title?.locale, const Locale('ja', 'JP'));
      expect(appBarTitle?.locale, const Locale('ja', 'JP'));
      expect(
        body?.fontFamilyFallback,
        containsAll(['Yu Gothic UI', 'Hiragino Sans', 'Noto Sans CJK JP']),
      );
      _expectNoChineseFallback(body?.fontFamilyFallback, reason: 'ja-JP');
    });

    test('applies Korean locale and fallback for ko locales', () {
      final koTheme = AppTheme.darkThemeForLocale(const Locale('ko', 'KR'));
      final body = koTheme.textTheme.bodyMedium;

      expect(body?.locale, const Locale('ko', 'KR'));
      expect(
        body?.fontFamilyFallback,
        containsAll([
          'Malgun Gothic',
          'Apple SD Gothic Neo',
          'Noto Sans CJK KR',
        ]),
      );
      _expectNoChineseFallback(body?.fontFamilyFallback, reason: 'ko-KR');
    });

    test('distinguishes Traditional and Simplified Chinese locales', () {
      for (final tcLocale in [
        const Locale('zh', 'TW'),
        const Locale('zh', 'HK'),
        const Locale('zh', 'MO'),
        const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
      ]) {
        final body = AppTheme.lightThemeForLocale(tcLocale)
            .textTheme
            .bodyMedium;
        expect(body?.locale?.scriptCode, 'Hant', reason: 'locale=$tcLocale');
        expect(
          body?.fontFamilyFallback,
          containsAll([
            'Microsoft JhengHei',
            'PingFang TC',
            'Noto Sans CJK TC',
          ]),
          reason: 'locale=$tcLocale',
        );
        _expectNoChineseFallback(
          body?.fontFamilyFallback,
          reason: 'locale=$tcLocale',
        );
      }

      final explicitHansTw = const Locale.fromSubtags(
        languageCode: 'zh',
        scriptCode: 'Hans',
        countryCode: 'TW',
      );
      final hansBody = AppTheme.lightThemeForLocale(explicitHansTw)
          .textTheme
          .bodyMedium;
      expect(hansBody?.locale?.scriptCode, 'Hans');
      _expectChineseFallback(hansBody?.fontFamilyFallback);
    });

    test('leaves locale and fallback null for non-CJK locales', () {
      for (final locale in [
        null,
        const Locale('en'),
        const Locale('en', 'US'),
      ]) {
        final body = AppTheme.lightThemeForLocale(locale).textTheme.bodyMedium;
        expect(body?.locale, isNull, reason: 'locale=$locale');
        expect(body?.fontFamilyFallback, isNull, reason: 'locale=$locale');
      }
    });

    testWidgets(
      'propagates CJK text locale into DefaultTextStyle and Markdown under English UI',
      (tester) async {
        TextStyle? defaultStyle;
        TextStyle? markdownBodyStyle;
        TextStyle? markdownCodeStyle;

        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('en'),
            theme: AppTheme.lightThemeForLocale(const Locale('ja', 'JP')),
            home: Scaffold(
              body: Builder(
                builder: (context) {
                  defaultStyle = DefaultTextStyle.of(context).style;
                  final mdTheme = buildMarkdownTheme(context);
                  markdownBodyStyle = mdTheme.bodyStyle;
                  markdownCodeStyle = mdTheme.codeBlockStyle.textStyle;
                  return const Text('Pubパッケージのアーカイブ化に関する記事');
                },
              ),
            ),
          ),
        );

        expect(defaultStyle?.locale, const Locale('ja', 'JP'));
        expect(markdownBodyStyle?.locale, const Locale('ja', 'JP'));
        expect(markdownCodeStyle?.locale, const Locale('ja', 'JP'));
        expect(
          markdownCodeStyle?.fontFamilyFallback,
          containsAll(['monospace', 'Noto Sans CJK JP']),
        );
      },
    );

    test('memoizes ThemeData instances by normalized typography locale', () {
      expect(
        identical(AppTheme.lightTheme, AppTheme.lightThemeForLocale(null)),
        isTrue,
      );
      expect(
        identical(
          AppTheme.lightThemeForLocale(const Locale('en')),
          AppTheme.lightThemeForLocale(const Locale('en', 'US')),
        ),
        isTrue,
      );
      expect(
        identical(
          AppTheme.lightThemeForLocale(const Locale('ja', 'JP')),
          AppTheme.lightThemeForLocale(const Locale('ja', 'JP')),
        ),
        isTrue,
      );
      expect(
        identical(
          AppTheme.darkThemeForLocale(const Locale('ja', 'JP')),
          AppTheme.darkThemeForLocale(const Locale('ja', 'JP')),
        ),
        isTrue,
      );
      expect(
        identical(
          AppTheme.lightThemeForLocale(const Locale('ja', 'JP')),
          AppTheme.lightThemeForLocale(const Locale('ko', 'KR')),
        ),
        isFalse,
      );
    });

    test('keys memoized ThemeData by defaultTargetPlatform so platform overrides stay accurate', () {
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final androidLight = AppTheme.lightThemeForLocale(const Locale('ja'));
      final androidDark = AppTheme.darkThemeForLocale(const Locale('ja'));
      expect(androidLight.platform, TargetPlatform.android);
      expect(androidDark.platform, TargetPlatform.android);

      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final macLight = AppTheme.lightThemeForLocale(const Locale('ja'));
      final macDark = AppTheme.darkThemeForLocale(const Locale('ja'));
      expect(macLight.platform, TargetPlatform.macOS);
      expect(macDark.platform, TargetPlatform.macOS);
      expect(identical(androidLight, macLight), isFalse);
      expect(identical(androidDark, macDark), isFalse);

      // Switching back hits the cached Android instances.
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      expect(
        identical(
          androidLight,
          AppTheme.lightThemeForLocale(const Locale('ja')),
        ),
        isTrue,
      );
      expect(
        identical(androidDark, AppTheme.darkThemeForLocale(const Locale('ja'))),
        isTrue,
      );
    });
  });

  group('AppTheme surfaces and contrast', () {
    test('dark mode uses softened hairline border tokens', () {
      final dark = AppTheme.darkTheme;
      final darkColors = dark.extension<AppColors>()!;
      expect(dark.colorScheme.outlineVariant, const Color(0xFF27272A));
      expect(darkColors.codeBorder, const Color(0xFF27272A));
      expect(darkColors.toolBubbleBorder, const Color(0xFF27272A));
    });

    test('light mode neutral surfaces align with Zinc palette', () {
      final light = AppTheme.lightTheme;
      final lightColors = light.extension<AppColors>()!;
      expect(lightColors.codeBackground, light.colorScheme.surfaceContainerLow);
      expect(
        lightColors.toolResultBackground,
        light.colorScheme.surfaceContainerLow,
      );
      expect(lightColors.codeBorder, light.colorScheme.outlineVariant);
      expect(lightColors.toolBubbleBorder, light.colorScheme.outlineVariant);
    });

    test('subtle and tool result text meet WCAG AA contrast', () {
      for (final theme in [AppTheme.lightTheme, AppTheme.darkTheme]) {
        final colors = theme.extension<AppColors>()!;
        final surface = theme.colorScheme.surface;
        final card = theme.colorScheme.surfaceContainerHigh;
        expect(
          _contrastRatio(colors.subtleText, surface),
          greaterThanOrEqualTo(4.5),
          reason: '${theme.brightness.name} subtleText on surface',
        );
        expect(
          _contrastRatio(colors.subtleText, card),
          greaterThanOrEqualTo(4.5),
          reason: '${theme.brightness.name} subtleText on card',
        );
        expect(
          _contrastRatio(colors.toolResultText, colors.toolResultBackground),
          greaterThanOrEqualTo(4.5),
          reason: '${theme.brightness.name} toolResultText',
        );
        expect(
          _contrastRatio(
            colors.toolResultTextExpanded,
            colors.toolResultBackground,
          ),
          greaterThanOrEqualTo(4.5),
          reason: '${theme.brightness.name} toolResultTextExpanded',
        );
      }
    });
  });
}

double _contrastRatio(Color a, Color b) {
  final l1 = a.computeLuminance();
  final l2 = b.computeLuminance();
  final lighter = l1 > l2 ? l1 : l2;
  final darker = l1 > l2 ? l2 : l1;
  return (lighter + 0.05) / (darker + 0.05);
}

void _expectChineseFallback(List<String>? fallback) {
  expect(
    fallback,
    containsAll(['Microsoft YaHei', 'PingFang SC', 'Noto Sans CJK SC']),
  );
}

void _expectNoChineseFallback(
  List<String>? fallback, {
  required String reason,
}) {
  for (final family in ['Microsoft YaHei', 'PingFang SC', 'Noto Sans CJK SC']) {
    expect(
      fallback ?? const <String>[],
      isNot(contains(family)),
      reason: reason,
    );
  }
}
