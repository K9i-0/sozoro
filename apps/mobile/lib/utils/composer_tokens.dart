import 'dart:convert';

import 'package:collection/collection.dart';
import 'package:material_ui/material_ui.dart';

import '../models/messages.dart';
import '../theme/provider_style.dart';
import 'file_mention_matcher.dart';

enum ComposerTokenCategory {
  slashCommand,
  fileMention,
  sessionMention,
  skill,
  app,
  plugin,
}

@immutable
class ComposerToken {
  final int start;
  final int end;
  final String rawText;
  final ComposerTokenCategory category;
  final bool isValid;

  /// Agent of the mentioned session, when known.
  final Provider? sessionProvider;

  const ComposerToken({
    required this.start,
    required this.end,
    required this.rawText,
    required this.category,
    required this.isValid,
    this.sessionProvider,
  });
}

@immutable
class ComposerTokenConfig {
  final Provider provider;
  final Set<String> slashCommands;
  final Set<String> skillTokens;
  final Set<String> appTokens;
  final Set<String> pluginTokens;
  final Set<String> fileMentions;

  /// `@name` of every session that can be mentioned, with its agent (null
  /// when unknown).
  final Map<String, Provider?> sessionMentions;

  /// Whether `$` tokens are recognized. Defaults to Codex only; Claude enables
  /// it when the user lets skills be typed as `$name`.
  final bool? dollarTrigger;

  static final Expando<List<String>> _sortedSessionMentionsCache =
      Expando<List<String>>('sortedSessionMentionKeys');

  const ComposerTokenConfig({
    required this.provider,
    this.dollarTrigger,
    this.slashCommands = const {},
    this.skillTokens = const {},
    this.appTokens = const {},
    this.pluginTokens = const {},
    this.fileMentions = const {},
    this.sessionMentions = const {},
  });

  List<String> get sortedSessionMentionKeys {
    if (sessionMentions.isEmpty) return const [];
    return _sortedSessionMentionsCache[this] ??= List<String>.unmodifiable(
      _sortedSessionMentions(sessionMentions.keys),
    );
  }

  bool get allowsDollarTrigger => dollarTrigger ?? provider == Provider.codex;

  bool allowsTrigger(String trigger) {
    return switch (trigger) {
      '/' || '@' => true,
      r'$' => allowsDollarTrigger,
      _ => false,
    };
  }

  @override
  bool operator ==(Object other) {
    bool setEquals(Set<String> a, Set<String> b) =>
        identical(a, b) || const SetEquality<String>().equals(a, b);
    return identical(this, other) ||
        other is ComposerTokenConfig &&
            other.provider == provider &&
            other.allowsDollarTrigger == allowsDollarTrigger &&
            setEquals(other.slashCommands, slashCommands) &&
            setEquals(other.skillTokens, skillTokens) &&
            setEquals(other.appTokens, appTokens) &&
            setEquals(other.pluginTokens, pluginTokens) &&
            setEquals(other.fileMentions, fileMentions) &&
            (identical(other.sessionMentions, sessionMentions) ||
                const MapEquality<String, Provider?>().equals(
                  other.sessionMentions,
                  sessionMentions,
                ));
  }

  @override
  int get hashCode {
    const equality = SetEquality<String>();
    return Object.hash(
      provider,
      allowsDollarTrigger,
      equality.hash(slashCommands),
      equality.hash(skillTokens),
      equality.hash(appTokens),
      equality.hash(pluginTokens),
      equality.hash(fileMentions),
      const MapEquality<String, Provider?>().hash(sessionMentions),
    );
  }
}

@immutable
class ComposerTokenPalette {
  final Color slashForeground;
  final Color slashBackground;
  final Color fileForeground;
  final Color fileBackground;

  /// Session mentions, in the color of the session's agent. The null entry is
  /// for a session whose agent is unknown.
  final Map<Provider?, ({Color foreground, Color background})> sessions;
  final Color skillForeground;
  final Color skillBackground;
  final Color appForeground;
  final Color appBackground;

  const ComposerTokenPalette({
    required this.slashForeground,
    required this.slashBackground,
    required this.fileForeground,
    required this.fileBackground,
    required this.sessions,
    required this.skillForeground,
    required this.skillBackground,
    required this.appForeground,
    required this.appBackground,
  });

  factory ComposerTokenPalette.fromTheme(ThemeData theme) {
    final cs = theme.colorScheme;
    const fileTint = Color(0xFF4C9BFF);
    const purpleTint = Color(0xFFA06BFF);
    return ComposerTokenPalette(
      slashForeground: Color.alphaBlend(
        purpleTint.withValues(alpha: 0.42),
        cs.onSurfaceVariant,
      ),
      slashBackground: purpleTint.withValues(alpha: 0.14),
      fileForeground: Color.alphaBlend(
        fileTint.withValues(alpha: 0.42),
        cs.onSurfaceVariant,
      ),
      fileBackground: fileTint.withValues(alpha: 0.14),
      sessions: {
        null: (
          foreground: cs.onSurfaceVariant,
          background: cs.onSurfaceVariant.withValues(alpha: 0.14),
        ),
        for (final provider in Provider.values)
          provider: (
            foreground: providerStyleOf(cs, provider).foreground,
            background: providerStyleOf(cs, provider).background,
          ),
      },
      skillForeground: Color.alphaBlend(
        purpleTint.withValues(alpha: 0.42),
        cs.onSurfaceVariant,
      ),
      skillBackground: purpleTint.withValues(alpha: 0.14),
      appForeground: Color.alphaBlend(
        purpleTint.withValues(alpha: 0.42),
        cs.onSurfaceVariant,
      ),
      appBackground: purpleTint.withValues(alpha: 0.14),
    );
  }

  TextStyle styleFor(
    TextStyle baseStyle,
    ComposerTokenCategory category, {
    Provider? sessionProvider,
    bool includeBackground = true,
  }) {
    final session = sessions[sessionProvider] ?? sessions[null]!;
    final (foreground, background) = switch (category) {
      ComposerTokenCategory.slashCommand => (slashForeground, slashBackground),
      ComposerTokenCategory.fileMention => (fileForeground, fileBackground),
      ComposerTokenCategory.sessionMention => (
        session.foreground,
        session.background,
      ),
      ComposerTokenCategory.skill => (skillForeground, skillBackground),
      ComposerTokenCategory.app => (appForeground, appBackground),
      ComposerTokenCategory.plugin => (appForeground, appBackground),
    };
    return baseStyle.copyWith(
      color: foreground,
      backgroundColor: includeBackground ? background : null,
      fontWeight: FontWeight.w600,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is ComposerTokenPalette &&
            other.slashForeground == slashForeground &&
            other.slashBackground == slashBackground &&
            other.fileForeground == fileForeground &&
            other.fileBackground == fileBackground &&
            const MapEquality<Object?, Object?>().equals(
              other.sessions,
              sessions,
            ) &&
            other.skillForeground == skillForeground &&
            other.skillBackground == skillBackground &&
            other.appForeground == appForeground &&
            other.appBackground == appBackground;
  }

  @override
  int get hashCode => Object.hash(
    slashForeground,
    slashBackground,
    fileForeground,
    fileBackground,
    const MapEquality<Object?, Object?>().hash(sessions),
    skillForeground,
    skillBackground,
    appForeground,
    appBackground,
  );
}

final _whitespacePattern = RegExp(r'\s');
final _quoteOrSpaceOrBackslashPattern = RegExp(r'[\s"\\]');
final _sessionTokenEndPunctuationPattern = RegExp(r'[\)\]\}:;,!?、。」』）】]');
final _tokenBoundaryPrefixPattern = RegExp(r'[\(\[\{:,;、。（「『【：]');

bool _containsAnyTrigger(String text, ComposerTokenConfig config) =>
    text.contains('/') ||
    text.contains('@') ||
    (config.allowsDollarTrigger && text.contains(r'$'));

List<ComposerToken> parseComposerTokens(
  String text,
  ComposerTokenConfig config, {
  Set<String> extraFileMentions = const {},
}) {
  if (text.isEmpty || !_containsAnyTrigger(text, config)) return const [];

  final sortedSessionMentions = config.sortedSessionMentionKeys;
  final tokens = <ComposerToken>[];
  var index = 0;
  while (index < text.length) {
    final char = text[index];
    if (!config.allowsTrigger(char) || !_isTokenBoundary(text, index)) {
      index++;
      continue;
    }

    if (char == '@' && sortedSessionMentions.isNotEmpty) {
      final session = _matchSessionMention(text, index, sortedSessionMentions);
      if (session != null) {
        final sessionEnd = session.end;
        final wordEnd = _findTokenEnd(text, index);
        final preferWordToken =
            wordEnd > sessionEnd &&
            _isValidWordAtToken(
              text.substring(index, wordEnd),
              config,
              extraFileMentions: extraFileMentions,
            );
        if (!preferWordToken) {
          tokens.add(
            ComposerToken(
              start: index,
              end: sessionEnd,
              rawText: text.substring(index, sessionEnd),
              category: ComposerTokenCategory.sessionMention,
              isValid: true,
              sessionProvider: config.sessionMentions[session.mention],
            ),
          );
          index = sessionEnd;
          continue;
        }
      }
    }

    final end = _findTokenEnd(text, index);
    if (end <= index + 1) {
      index++;
      continue;
    }

    final rawText = text.substring(index, end);
    final category = _resolveCategory(rawText, config);
    if (category == null) {
      index++;
      continue;
    }

    tokens.add(
      ComposerToken(
        start: index,
        end: end,
        rawText: rawText,
        category: category,
        isValid: _isTokenValid(
          rawText,
          category,
          config,
          extraFileMentions: extraFileMentions,
        ),
      ),
    );
    index = end;
  }
  return tokens;
}

class ComposerTextEditingController extends TextEditingController {
  ComposerTokenConfig _config = const ComposerTokenConfig(
    provider: Provider.claude,
  );
  ComposerTokenConfig? _lastSourceConfig;
  int _lastBrowserRefCount = 0;
  ComposerTokenPalette? _palette;
  final Set<String> _browserReferences = {};

  /// Insert an explicit reference while preserving the draft and selection.
  void insertFileReference(String path) {
    final token =
        '@${_quoteOrSpaceOrBackslashPattern.hasMatch(path) ? jsonEncode(path) : path}';
    _browserReferences.add(token.substring(1));
    final start = selection.isValid ? selection.start : text.length;
    final end = selection.isValid ? selection.end : text.length;
    final prefix = start > 0 && !_whitespacePattern.hasMatch(text[start - 1])
        ? ' '
        : '';
    final inserted = '$prefix$token ';
    value = TextEditingValue(
      text: text.replaceRange(start, end, inserted),
      selection: TextSelection.collapsed(offset: start + inserted.length),
    );
  }

  void updateTokenState({
    required ComposerTokenConfig config,
    required ComposerTokenPalette palette,
  }) {
    if (_lastSourceConfig == config &&
        _palette == palette &&
        _lastBrowserRefCount == _browserReferences.length) {
      return;
    }
    _lastSourceConfig = config;
    _lastBrowserRefCount = _browserReferences.length;
    _config = config;
    _palette = palette;
  }

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final baseStyle = style ?? DefaultTextStyle.of(context).style;
    if (_palette == null) {
      return super.buildTextSpan(
        context: context,
        style: style,
        withComposing: withComposing,
      );
    }

    final tokens = parseComposerTokens(
      text,
      _config,
      extraFileMentions: _browserReferences,
    ).where((token) => token.isValid).toList();
    if (tokens.isEmpty) {
      return super.buildTextSpan(
        context: context,
        style: style,
        withComposing: withComposing,
      );
    }

    final composingRange =
        withComposing && value.composing.isValid && !value.composing.isCollapsed
        ? TextRange(
            start: value.composing.start.clamp(0, text.length),
            end: value.composing.end.clamp(0, text.length),
          )
        : null;
    final selectionRange =
        value.selection.isValid && !value.selection.isCollapsed
        ? TextRange(
            start: value.selection.start.clamp(0, text.length),
            end: value.selection.end.clamp(0, text.length),
          )
        : null;

    final children = <InlineSpan>[];
    var cursor = 0;
    for (final token in tokens) {
      if (cursor < token.start) {
        children.addAll(
          _buildSegmentSpans(
            text: text,
            start: cursor,
            end: token.start,
            style: baseStyle,
            composingRange: composingRange,
            selectionRange: selectionRange,
          ),
        );
      }
      children.addAll(
        _buildSegmentSpans(
          text: text,
          start: token.start,
          end: token.end,
          style: _palette!.styleFor(
            baseStyle,
            token.category,
            sessionProvider: token.sessionProvider,
          ),
          selectedStyle: _palette!.styleFor(
            baseStyle,
            token.category,
            sessionProvider: token.sessionProvider,
            includeBackground: false,
          ),
          composingRange: composingRange,
          selectionRange: selectionRange,
        ),
      );
      cursor = token.end;
    }
    if (cursor < text.length) {
      children.addAll(
        _buildSegmentSpans(
          text: text,
          start: cursor,
          end: text.length,
          style: baseStyle,
          composingRange: composingRange,
          selectionRange: selectionRange,
        ),
      );
    }
    return TextSpan(style: baseStyle, children: children);
  }
}

List<TextSpan> _buildSegmentSpans({
  required String text,
  required int start,
  required int end,
  required TextStyle style,
  TextStyle? selectedStyle,
  required TextRange? composingRange,
  required TextRange? selectionRange,
}) {
  if (start >= end) return const [];

  final boundaries = <int>{start, end};
  if (composingRange != null && !composingRange.isCollapsed) {
    if (composingRange.start > start && composingRange.start < end) {
      boundaries.add(composingRange.start);
    }
    if (composingRange.end > start && composingRange.end < end) {
      boundaries.add(composingRange.end);
    }
  }
  if (selectedStyle != null &&
      selectionRange != null &&
      !selectionRange.isCollapsed) {
    if (selectionRange.start > start && selectionRange.start < end) {
      boundaries.add(selectionRange.start);
    }
    if (selectionRange.end > start && selectionRange.end < end) {
      boundaries.add(selectionRange.end);
    }
  }

  final points = boundaries.toList()..sort();
  final spans = <TextSpan>[];
  for (var i = 0; i < points.length - 1; i++) {
    final segStart = points[i];
    final segEnd = points[i + 1];
    if (segStart >= segEnd) continue;

    final isSelected =
        selectedStyle != null &&
        selectionRange != null &&
        !selectionRange.isCollapsed &&
        segStart >= selectionRange.start &&
        segEnd <= selectionRange.end;
    final isComposing =
        composingRange != null &&
        !composingRange.isCollapsed &&
        segStart >= composingRange.start &&
        segEnd <= composingRange.end;

    var segStyle = isSelected ? selectedStyle : style;
    if (isComposing) {
      segStyle = segStyle.merge(
        const TextStyle(decoration: TextDecoration.underline),
      );
    }
    spans.add(
      TextSpan(text: text.substring(segStart, segEnd), style: segStyle),
    );
  }

  return spans;
}

ComposerTokenCategory? _resolveCategory(
  String rawText,
  ComposerTokenConfig config,
) {
  return switch (rawText[0]) {
    '/' => ComposerTokenCategory.slashCommand,
    '@' =>
      config.pluginTokens.contains(rawText)
          ? ComposerTokenCategory.plugin
          : ComposerTokenCategory.fileMention,
    r'$' =>
      config.allowsDollarTrigger
          ? resolveDollarTokenCategory(rawText, config)
          : null,
    _ => null,
  };
}

bool _isTokenValid(
  String rawText,
  ComposerTokenCategory category,
  ComposerTokenConfig config, {
  Set<String> extraFileMentions = const {},
}) {
  return switch (category) {
    ComposerTokenCategory.slashCommand => config.slashCommands.contains(
      rawText,
    ),
    ComposerTokenCategory.fileMention =>
      config.fileMentions.contains(rawText.substring(1)) ||
          extraFileMentions.contains(rawText.substring(1)),
    ComposerTokenCategory.sessionMention => config.sessionMentions.keys.any(
      (mention) => mention.toLowerCase() == rawText.toLowerCase(),
    ),
    ComposerTokenCategory.skill => config.skillTokens.contains(rawText),
    ComposerTokenCategory.app => config.appTokens.contains(rawText),
    ComposerTokenCategory.plugin => config.pluginTokens.contains(rawText),
  };
}

List<String> _sortedSessionMentions(Iterable<String> mentions) {
  if (mentions.isEmpty) return const [];
  return [
    for (final mention in mentions)
      if (mention.startsWith('@') && mention.length > 1) mention,
  ]..sort((a, b) => b.length.compareTo(a.length));
}

({String mention, int end})? _matchSessionMention(
  String text,
  int start,
  List<String> sortedCandidates,
) {
  final remaining = text.length - start;
  for (final candidate in sortedCandidates) {
    if (candidate.length > remaining) continue;
    final end = start + candidate.length;
    if (text.substring(start, end).toLowerCase() != candidate.toLowerCase()) {
      continue;
    }
    if (!_isSessionTokenEndBoundary(text, end)) continue;
    return (mention: candidate, end: end);
  }
  return null;
}

bool _isSessionTokenEndBoundary(String text, int end) {
  if (end >= text.length) return true;
  final next = text[end];
  if (_isWhitespace(next)) return true;
  if (next == '.') {
    return end + 1 >= text.length || _isWhitespace(text[end + 1]);
  }
  return _sessionTokenEndPunctuationPattern.hasMatch(next);
}

bool _isValidWordAtToken(
  String rawText,
  ComposerTokenConfig config, {
  Set<String> extraFileMentions = const {},
}) {
  final category = _resolveCategory(rawText, config);
  return category != null &&
      _isTokenValid(
        rawText,
        category,
        config,
        extraFileMentions: extraFileMentions,
      );
}

int _findTokenEnd(String text, int start) {
  var cursor = start + 1;
  if (text[start] == '@' && cursor < text.length && text[cursor] == '"') {
    cursor++;
    while (cursor < text.length) {
      if (text[cursor] == '\\') {
        cursor += 2;
        continue;
      }
      if (text[cursor] == '"') return cursor + 1;
      cursor++;
    }
    return text.length;
  }
  while (cursor < text.length && !_isWhitespace(text[cursor])) {
    cursor++;
  }
  return cursor;
}

bool _isTokenBoundary(String text, int index) {
  if (index == 0) return true;
  if (text[index] == '@') {
    return isFileMentionAtBoundary(text, index);
  }
  final previous = text[index - 1];
  return _isWhitespace(previous) ||
      _tokenBoundaryPrefixPattern.hasMatch(previous);
}

bool _isWhitespace(String value) => _whitespacePattern.hasMatch(value);

ComposerTokenCategory? resolveDollarTokenCategory(
  String rawText,
  ComposerTokenConfig config,
) {
  if (config.skillTokens.contains(rawText)) return ComposerTokenCategory.skill;
  if (config.appTokens.contains(rawText)) return ComposerTokenCategory.app;
  return null;
}
