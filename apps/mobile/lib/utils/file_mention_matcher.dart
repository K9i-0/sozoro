import 'dart:math' as math;
import 'dart:typed_data';

export 'file_mention_isolate.dart';

/// Score a file or directory path against an @-mention query.
///
/// Lower score = better match. Returns -1 if no match.
int scoreFileMentionPath(String path, String query) {
  final q = query.toLowerCase().trim();
  final lower = path.toLowerCase();
  final displayPath = lower.endsWith('/')
      ? lower.substring(0, lower.length - 1)
      : lower;
  final fileName = displayPath.split('/').last;
  final nameWithoutExt = fileName.split('.').first;

  if (q.isEmpty) return 1;
  if (nameWithoutExt == q) return 0;
  if (fileName.startsWith(q)) return 1;
  if (nameWithoutExt.startsWith(q)) return 1;
  if (fileName.contains(q)) return 2;
  if (displayPath.split('/').any((s) => s.startsWith(q))) return 3;
  if (displayPath.contains(q)) return 4;

  final compactQuery = _compactForFuzzyMatch(q);
  if (compactQuery.length < 2) return -1;

  final compactPath = _compactForFuzzyMatch(displayPath);
  final fuzzyScore = _subsequenceGapScore(compactPath, compactQuery);
  return fuzzyScore == null ? -1 : 5 + fuzzyScore;
}

String _compactForFuzzyMatch(String value) {
  return value.replaceAll(RegExp(r'[^a-z0-9]'), '');
}

int? _subsequenceGapScore(String candidate, String query) {
  var searchFrom = 0;
  var previous = -1;
  var first = -1;
  var gapScore = 0;

  for (final unit in query.codeUnits) {
    var found = -1;
    for (var i = searchFrom; i < candidate.length; i++) {
      if (candidate.codeUnitAt(i) == unit) {
        found = i;
        break;
      }
    }
    if (found == -1) return null;

    if (first == -1) {
      first = found;
    } else {
      gapScore += found - previous - 1;
    }
    previous = found;
    searchFrom = found + 1;
  }

  return first + gapScore;
}

/// Ranked fuzzy match result for an `@`-mention candidate.
class FileMentionMatch {
  const FileMentionMatch({
    required this.path,
    required this.rankScore,
    required this.matchIndices,
  });

  final String path;
  final double rankScore;

  /// Ascending UTF-16 indices in [path] that aligned with the query.
  final List<int> matchIndices;
}

/// Precomputed flat metadata for fast repeated fuzzy searches over large
/// file lists (36,000+ entries).
class FileMentionSearchIndex {
  FileMentionSearchIndex._({
    required this.paths,
    required this.lowerPaths,
    required this.fileNameStarts,
    required this.displayEnds,
    required this.stemEnds,
    required this.depths,
    required this.isDirs,
  });

  factory FileMentionSearchIndex.fromPaths(List<String> paths) {
    final count = paths.length;
    final lowerPaths = List<String>.filled(count, '', growable: false);
    final fileNameStarts = Int32List(count);
    final displayEnds = Int32List(count);
    final stemEnds = Int32List(count);
    final depths = Int32List(count);
    final isDirs = Uint8List(count);

    for (var i = 0; i < count; i++) {
      final path = paths[i];
      final lowerRaw = path.toLowerCase();
      final lower = lowerRaw.length == path.length
          ? lowerRaw
          : _foldSameLength(path);
      lowerPaths[i] = lower;

      final isDir = path.isNotEmpty && path.codeUnitAt(path.length - 1) == 47;
      isDirs[i] = isDir ? 1 : 0;
      final displayEnd = isDir ? path.length - 1 : path.length;
      displayEnds[i] = displayEnd;

      var lastSlash = -1;
      var lastDot = -1;
      var depth = 0;
      for (var j = 0; j < displayEnd; j++) {
        final unit = path.codeUnitAt(j);
        if (unit == 47) {
          lastSlash = j;
          depth++;
          lastDot = -1;
        } else if (unit == 46) {
          lastDot = j;
        }
      }
      final fileNameStart = lastSlash + 1;
      fileNameStarts[i] = fileNameStart;
      depths[i] = depth;
      stemEnds[i] = lastDot > fileNameStart ? lastDot : displayEnd;
    }

    return FileMentionSearchIndex._(
      paths: paths,
      lowerPaths: lowerPaths,
      fileNameStarts: fileNameStarts,
      displayEnds: displayEnds,
      stemEnds: stemEnds,
      depths: depths,
      isDirs: isDirs,
    );
  }

  static final FileMentionSearchIndex empty = FileMentionSearchIndex.fromPaths(
    const [],
  );

  final List<String> paths;
  final List<String> lowerPaths;
  final Int32List fileNameStarts;
  final Int32List displayEnds;
  final Int32List stemEnds;
  final Int32List depths;
  final Uint8List isDirs;

  int get length => paths.length;
}

String _foldSameLength(String value) {
  final buffer = StringBuffer();
  for (var i = 0; i < value.length; i++) {
    final ch = value[i];
    final lower = ch.toLowerCase();
    buffer.write(lower.length == 1 ? lower : ch);
  }
  return buffer.toString();
}

const double _negInf = -1e9;
const double _baseMatchScore = 16.0;
const double _consecutiveBonus = 12.0;
const double _basenameStartBonus = 24.0;
const double _pathStartBonus = 22.0;
const double _afterSlashBonus = 20.0;
const double _afterSeparatorBonus = 14.0;
const double _camelCaseBonus = 14.0;
const double _inBasenameBonus = 8.0;
const double _smartCaseBonus = 6.0;
const double _gapStartPenalty = 3.0;
const double _gapExtPenalty = 1.0;

final _whitespaceRegex = RegExp(r'\s');
final _asciiPunctBoundary = RegExp(r'[\(\[\{:,;]');
final _jaPunctBoundary = RegExp(r'[、。（「『【：・]');

/// Returns whether an `@` at [atIndex] in [text] sits at a valid file-mention
/// start boundary (rejecting ASCII email-local-part characters while allowing
/// Japanese punctuation and CJK/Kana characters immediately before `@`).
bool isFileMentionAtBoundary(String text, int atIndex) {
  if (atIndex <= 0) return true;
  final prevUnit = text.codeUnitAt(atIndex - 1);
  if (_isAsciiEmailLocalChar(prevUnit)) return false;

  // Handle UTF-16 surrogate pairs for supplementary CJK code points.
  final int rune;
  final String prevChar;
  if (_isLowSurrogate(prevUnit) &&
      atIndex >= 2 &&
      _isHighSurrogate(text.codeUnitAt(atIndex - 2))) {
    prevChar = text.substring(atIndex - 2, atIndex);
    rune = prevChar.runes.first;
  } else {
    prevChar = text[atIndex - 1];
    rune = prevUnit;
  }

  if (_whitespaceRegex.hasMatch(prevChar)) return true;
  if (_asciiPunctBoundary.hasMatch(prevChar)) return true;
  if (_jaPunctBoundary.hasMatch(prevChar)) return true;
  return _isCjkOrKanaRune(rune);
}

bool _isAsciiEmailLocalChar(int unit) {
  return (unit >= 0x41 && unit <= 0x5A) || // A-Z
      (unit >= 0x61 && unit <= 0x7A) || // a-z
      (unit >= 0x30 && unit <= 0x39) || // 0-9
      unit == 0x2E || // .
      unit == 0x5F || // _
      unit == 0x2B || // +
      unit == 0x2D; // -
}

bool _isHighSurrogate(int unit) => unit >= 0xD800 && unit <= 0xDBFF;
bool _isLowSurrogate(int unit) => unit >= 0xDC00 && unit <= 0xDFFF;

bool _isCjkOrKanaRune(int rune) {
  return (rune >= 0x3040 && rune <= 0x30FF) || // Hiragana & Katakana
      (rune >= 0x31F0 && rune <= 0x31FF) || // Katakana Phonetic Extensions
      (rune >= 0x3400 && rune <= 0x4DBF) || // CJK Unified Extension A
      (rune >= 0x4E00 && rune <= 0x9FFF) || // CJK Unified Ideographs
      (rune >= 0xAC00 && rune <= 0xD7AF) || // Hangul Syllables
      (rune >= 0xF900 && rune <= 0xFAFF) || // CJK Compatibility Ideographs
      (rune >= 0xFF00 && rune <= 0xFFEF) || // Halfwidth & Fullwidth Forms
      (rune >= 0x20000 && rune <= 0x2A6DF); // CJK Unified Extension B
}

/// Extracts the active `@`-mention query immediately before [cursorPos].
///
/// Rejects email addresses such as `user@example.com`, while allowing Japanese
/// prose boundaries such as `この@sobaya` and `「@sobaya`.
String? extractFileMentionQuery(String text, int cursorPos) {
  if (cursorPos < 0 || cursorPos > text.length) return null;
  final beforeCursor = text.substring(0, cursorPos);
  final triggerIndex = beforeCursor.lastIndexOf('@');
  if (triggerIndex < 0) return null;
  if (!isFileMentionAtBoundary(beforeCursor, triggerIndex)) return null;
  final query = beforeCursor.substring(triggerIndex + 1);
  if (_whitespaceRegex.hasMatch(query)) return null;
  return query;
}

/// Ranks file-mention candidates using a 2-stage prefilter + optimal-alignment
/// DP (fzf v2 / VS Code style) with frecency boosting and depth tie-breaking.
List<FileMentionMatch> rankFileMentions(
  FileMentionSearchIndex index,
  String query, {
  Map<String, double> frecencyScores = const {},
  int limit = 15,
}) {
  if (limit <= 0 || index.length == 0) return const [];
  final qRaw = query.trim();
  if (qRaw.isEmpty) {
    return _rankEmptyQuery(index, frecencyScores, limit);
  }

  final qLower = qRaw.toLowerCase();
  final q = qLower.length == qRaw.length ? qLower : _foldSameLength(qRaw);
  final qLen = q.length;
  final hasUpper = qRaw != q;
  final qHasDot = q.contains('.');
  final qEndsWithSlash = q.endsWith('/');
  final isSingleChar = qLen == 1;
  final qUnit0 = q.codeUnitAt(0);

  final paths = index.paths;
  final lowerPaths = index.lowerPaths;
  final fileNameStarts = index.fileNameStarts;
  final displayEnds = index.displayEnds;
  final stemEnds = index.stemEnds;
  final depths = index.depths;
  final isDirs = index.isDirs;
  final hasFrecency = frecencyScores.isNotEmpty;

  final scratch = _DpScratch();
  final topIndices = <int>[];
  final topScores = <double>[];

  for (var idx = 0; idx < paths.length; idx++) {
    final lower = lowerPaths[idx];
    final displayEnd = displayEnds[idx];
    final isDir = isDirs[idx] != 0;
    final matchEnd = (qEndsWithSlash && isDir) ? lower.length : displayEnd;
    if (matchEnd < qLen) continue;

    final fileNameStart = fileNameStarts[idx];
    if (isSingleChar) {
      if (!_matchesSingleChar(
        lower,
        qUnit0,
        fileNameStart,
        displayEnd,
        matchEnd,
      )) {
        continue;
      }
      scratch.firstPos[0] = 0;
      scratch.lastPos[0] = matchEnd - 1;
    } else {
      if (!_computeBounds(lower, q, matchEnd, scratch)) continue;
    }

    final orig = paths[idx];
    final tierBonus = _computeTierBonus(
      lower: lower,
      q: q,
      fileNameStart: fileNameStart,
      displayEnd: displayEnd,
      stemEnd: stemEnds[idx],
    );
    final dpScore = _scoreDp(
      orig: orig,
      lower: lower,
      qRaw: qRaw,
      q: q,
      hasUpper: hasUpper,
      fileNameStart: fileNameStart,
      displayEnd: displayEnd,
      matchEnd: matchEnd,
      scratch: scratch,
    );
    if (dpScore <= _negInf / 2) continue;

    var score = tierBonus + dpScore;
    score -= depths[idx] * 10.0;
    score -= orig.length * 0.15;
    if (hasFrecency) {
      final frecency = frecencyScores[orig];
      if (frecency != null && frecency > 0) {
        score += math.min(60.0, frecency * 18.0);
      }
    }
    if (qHasDot) {
      score += isDir ? -8.0 : 8.0;
    }
    if (qEndsWithSlash) {
      score += isDir ? 20.0 : -8.0;
    }

    if (topIndices.length == limit) {
      final worstScore = topScores[limit - 1];
      if (score < worstScore) continue;
      if (score == worstScore &&
          _compareEmptyOrTie(paths[topIndices[limit - 1]], idx, index) <= 0) {
        continue;
      }
    }
    _insertTopCandidate(
      topIndices: topIndices,
      topScores: topScores,
      idx: idx,
      score: score,
      limit: limit,
      index: index,
    );
  }

  if (topIndices.isEmpty) return const [];

  final results = List<FileMentionMatch>.generate(topIndices.length, (i) {
    final idx = topIndices[i];
    final orig = paths[idx];
    final lower = lowerPaths[idx];
    final displayEnd = displayEnds[idx];
    final isDir = isDirs[idx] != 0;
    final matchEnd = (qEndsWithSlash && isDir) ? lower.length : displayEnd;
    final indices = _backtrackIndices(
      orig: orig,
      lower: lower,
      qRaw: qRaw,
      q: q,
      hasUpper: hasUpper,
      fileNameStart: fileNameStarts[idx],
      displayEnd: displayEnd,
      matchEnd: matchEnd,
      scratch: scratch,
    );
    return FileMentionMatch(
      path: orig,
      rankScore: topScores[i],
      matchIndices: indices,
    );
  }, growable: false);
  return results;
}

List<FileMentionMatch> _rankEmptyQuery(
  FileMentionSearchIndex index,
  Map<String, double> frecencyScores,
  int limit,
) {
  final paths = index.paths;
  final depths = index.depths;
  final hasFrecency = frecencyScores.isNotEmpty;
  final topIndices = <int>[];
  final topFrecency = <double>[];

  for (var idx = 0; idx < paths.length; idx++) {
    final path = paths[idx];
    final frecency = hasFrecency ? (frecencyScores[path] ?? 0.0) : 0.0;
    var insertAt = topIndices.length;
    for (var i = 0; i < topIndices.length; i++) {
      final otherFrecency = topFrecency[i];
      if (frecency > otherFrecency) {
        insertAt = i;
        break;
      }
      if (frecency == otherFrecency) {
        final otherIdx = topIndices[i];
        final byDepth = depths[idx].compareTo(depths[otherIdx]);
        if (byDepth < 0) {
          insertAt = i;
          break;
        }
        if (byDepth == 0) {
          final byLen = path.length.compareTo(paths[otherIdx].length);
          if (byLen < 0 ||
              (byLen == 0 && path.compareTo(paths[otherIdx]) < 0)) {
            insertAt = i;
            break;
          }
        }
      }
    }
    if (insertAt >= limit) continue;
    topIndices.insert(insertAt, idx);
    topFrecency.insert(insertAt, frecency);
    if (topIndices.length > limit) {
      topIndices.removeLast();
      topFrecency.removeLast();
    }
  }

  return [
    for (var i = 0; i < topIndices.length; i++)
      FileMentionMatch(
        path: paths[topIndices[i]],
        rankScore: topFrecency[i],
        matchIndices: const [],
      ),
  ];
}

int _compareEmptyOrTie(
  String currentWorstPath,
  int candidateIdx,
  FileMentionSearchIndex index,
) {
  final candidatePath = index.paths[candidateIdx];
  final byLen = currentWorstPath.length.compareTo(candidatePath.length);
  if (byLen != 0) return byLen;
  return currentWorstPath.compareTo(candidatePath);
}

void _insertTopCandidate({
  required List<int> topIndices,
  required List<double> topScores,
  required int idx,
  required double score,
  required int limit,
  required FileMentionSearchIndex index,
}) {
  final path = index.paths[idx];
  var insertAt = topIndices.length;
  for (var i = 0; i < topIndices.length; i++) {
    final otherScore = topScores[i];
    if (score > otherScore) {
      insertAt = i;
      break;
    }
    if (score == otherScore) {
      final otherPath = index.paths[topIndices[i]];
      final byLen = path.length.compareTo(otherPath.length);
      if (byLen < 0 || (byLen == 0 && path.compareTo(otherPath) < 0)) {
        insertAt = i;
        break;
      }
    }
  }
  if (insertAt >= limit) return;
  topIndices.insert(insertAt, idx);
  topScores.insert(insertAt, score);
  if (topIndices.length > limit) {
    topIndices.removeLast();
    topScores.removeLast();
  }
}

bool _matchesSingleChar(
  String lower,
  int qUnit0,
  int fileNameStart,
  int displayEnd,
  int matchEnd,
) {
  if (matchEnd > displayEnd && qUnit0 == 47) return true;
  for (var j = fileNameStart; j < displayEnd; j++) {
    if (lower.codeUnitAt(j) == qUnit0) return true;
  }
  if (lower.codeUnitAt(0) == qUnit0) return true;
  for (var j = 1; j < fileNameStart; j++) {
    if (lower.codeUnitAt(j - 1) == 47 && lower.codeUnitAt(j) == qUnit0) {
      return true;
    }
  }
  return false;
}

bool _computeBounds(String lower, String q, int matchEnd, _DpScratch scratch) {
  final qLen = q.length;
  scratch.ensureQueryCapacity(qLen);
  final firstPos = scratch.firstPos;
  final lastPos = scratch.lastPos;

  var searchFrom = 0;
  for (var i = 0; i < qLen; i++) {
    final unit = q.codeUnitAt(i);
    var found = -1;
    final maxStart = matchEnd - (qLen - i);
    for (var j = searchFrom; j <= maxStart; j++) {
      if (lower.codeUnitAt(j) == unit) {
        found = j;
        break;
      }
    }
    if (found < 0) return false;
    firstPos[i] = found;
    searchFrom = found + 1;
  }

  var searchEnd = matchEnd - 1;
  for (var i = qLen - 1; i >= 0; i--) {
    final unit = q.codeUnitAt(i);
    final minPos = firstPos[i];
    var found = minPos;
    for (var j = searchEnd; j >= minPos; j--) {
      if (lower.codeUnitAt(j) == unit) {
        found = j;
        break;
      }
    }
    lastPos[i] = found;
    searchEnd = found - 1;
  }
  return true;
}

double _computeTierBonus({
  required String lower,
  required String q,
  required int fileNameStart,
  required int displayEnd,
  required int stemEnd,
}) {
  final qLen = q.length;
  final fileNameLen = displayEnd - fileNameStart;
  final stemLen = stemEnd - fileNameStart;

  if (fileNameLen == qLen && _matchesRange(lower, fileNameStart, q)) {
    return 200.0;
  }
  if (stemLen == qLen && _matchesRange(lower, fileNameStart, q)) {
    return 160.0;
  }
  if (fileNameLen > qLen && _matchesRange(lower, fileNameStart, q)) {
    return 90.0;
  }
  final inFileIdx = lower.indexOf(q, fileNameStart);
  if (inFileIdx >= 0 && inFileIdx + qLen <= displayEnd) {
    return 50.0;
  }
  if (_hasSegmentPrefix(lower, fileNameStart, q)) {
    return 35.0;
  }
  final inPathIdx = lower.indexOf(q);
  if (inPathIdx >= 0 && inPathIdx + qLen <= displayEnd) {
    return 20.0;
  }
  return 0.0;
}

bool _matchesRange(String source, int start, String target) {
  for (var i = 0; i < target.length; i++) {
    if (source.codeUnitAt(start + i) != target.codeUnitAt(i)) return false;
  }
  return true;
}

bool _hasSegmentPrefix(String lower, int fileNameStart, String q) {
  final qLen = q.length;
  if (qLen <= fileNameStart && _matchesRange(lower, 0, q)) return true;
  for (var i = 1; i < fileNameStart; i++) {
    if (lower.codeUnitAt(i - 1) == 47 &&
        i + qLen <= lower.length &&
        _matchesRange(lower, i, q)) {
      return true;
    }
  }
  return false;
}

double _positionBonus({
  required String orig,
  required int j,
  required int fileNameStart,
  required int displayEnd,
  required int qRawUnit,
  required bool hasUpper,
}) {
  var bonus = 0.0;
  if (j == fileNameStart) {
    bonus = _basenameStartBonus;
  } else if (j == 0) {
    bonus = _pathStartBonus;
  } else {
    final prev = orig.codeUnitAt(j - 1);
    if (prev == 47) {
      bonus = _afterSlashBonus;
    } else if (prev == 95 || prev == 45 || prev == 46 || prev == 32) {
      bonus = _afterSeparatorBonus;
    } else {
      final curr = orig.codeUnitAt(j);
      if (_isAsciiUpper(curr) && (_isAsciiLower(prev) || _isAsciiDigit(prev))) {
        bonus = _camelCaseBonus;
      }
    }
  }
  if (j >= fileNameStart && j < displayEnd) {
    bonus += _inBasenameBonus;
  }
  if (hasUpper && orig.codeUnitAt(j) == qRawUnit) {
    bonus += _smartCaseBonus;
  }
  return bonus;
}

bool _isAsciiUpper(int unit) => unit >= 0x41 && unit <= 0x5A;
bool _isAsciiLower(int unit) => unit >= 0x61 && unit <= 0x7A;
bool _isAsciiDigit(int unit) => unit >= 0x30 && unit <= 0x39;

double _scoreDp({
  required String orig,
  required String lower,
  required String qRaw,
  required String q,
  required bool hasUpper,
  required int fileNameStart,
  required int displayEnd,
  required int matchEnd,
  required _DpScratch scratch,
}) {
  final qLen = q.length;
  if (qLen == 1) {
    final qUnit0 = q.codeUnitAt(0);
    final qRawUnit0 = qRaw.codeUnitAt(0);
    var best = _negInf;
    for (var j = 0; j < matchEnd; j++) {
      if (lower.codeUnitAt(j) != qUnit0) continue;
      final score =
          _baseMatchScore +
          _positionBonus(
            orig: orig,
            j: j,
            fileNameStart: fileNameStart,
            displayEnd: displayEnd,
            qRawUnit: qRawUnit0,
            hasUpper: hasUpper,
          );
      if (score > best) best = score;
    }
    return best;
  }

  scratch.ensurePathCapacity(matchEnd);
  var prevM = scratch.prevM;
  var prevD = scratch.prevD;
  var currM = scratch.currM;
  var currD = scratch.currD;
  final firstPos = scratch.firstPos;
  final lastPos = scratch.lastPos;

  final qUnit0 = q.codeUnitAt(0);
  final qRawUnit0 = qRaw.codeUnitAt(0);
  var lo0 = firstPos[0];
  var hi0 = lastPos[0];
  for (var j = lo0; j <= hi0; j++) {
    if (lower.codeUnitAt(j) == qUnit0) {
      prevM[j] =
          _baseMatchScore +
          _positionBonus(
            orig: orig,
            j: j,
            fileNameStart: fileNameStart,
            displayEnd: displayEnd,
            qRawUnit: qRawUnit0,
            hasUpper: hasUpper,
          );
    } else {
      prevM[j] = _negInf;
    }
    prevD[j] = _negInf;
  }

  for (var i = 1; i < qLen; i++) {
    final qUnit = q.codeUnitAt(i);
    final qRawUnit = qRaw.codeUnitAt(i);
    final lo = firstPos[i];
    final hi = lastPos[i];
    final prevLo = firstPos[i - 1];
    final prevHi = lastPos[i - 1];

    var prevBestM = _negInf;
    var prevBestD = _negInf;
    for (var j = prevLo; j <= hi; j++) {
      if (j < lo) {
        if (j <= prevHi) {
          final open = prevM[j] > _negInf / 2
              ? prevM[j] - _gapStartPenalty
              : _negInf;
          final ext = prevBestD > _negInf / 2
              ? prevBestD - _gapExtPenalty
              : _negInf;
          prevBestD = open >= ext ? open : ext;
          prevD[j] = prevBestD;
          prevBestM = prevM[j];
        } else {
          prevBestD = prevBestD > _negInf / 2
              ? prevBestD - _gapExtPenalty
              : _negInf;
          prevD[j] = prevBestD;
          prevBestM = _negInf;
        }
        continue;
      }

      if (lower.codeUnitAt(j) == qUnit) {
        final base =
            _baseMatchScore +
            _positionBonus(
              orig: orig,
              j: j,
              fileNameStart: fileNameStart,
              displayEnd: displayEnd,
              qRawUnit: qRawUnit,
              hasUpper: hasUpper,
            );
        final fromMatch = prevBestM > _negInf / 2
            ? prevBestM + base + _consecutiveBonus
            : _negInf;
        final fromGap = prevBestD > _negInf / 2 ? prevBestD + base : _negInf;
        currM[j] = fromMatch >= fromGap ? fromMatch : fromGap;
      } else {
        currM[j] = _negInf;
      }

      if (j <= prevHi) {
        final open = prevM[j] > _negInf / 2
            ? prevM[j] - _gapStartPenalty
            : _negInf;
        final ext = prevBestD > _negInf / 2
            ? prevBestD - _gapExtPenalty
            : _negInf;
        prevBestD = open >= ext ? open : ext;
        prevBestM = prevM[j];
      } else {
        prevBestD = prevBestD > _negInf / 2
            ? prevBestD - _gapExtPenalty
            : _negInf;
        prevBestM = _negInf;
      }
      currD[j] = prevBestD;
    }

    final tmpM = prevM;
    prevM = currM;
    currM = tmpM;
    final tmpD = prevD;
    prevD = currD;
    currD = tmpD;
  }

  final lastLo = firstPos[qLen - 1];
  final lastHi = lastPos[qLen - 1];
  var best = _negInf;
  for (var j = lastLo; j <= lastHi; j++) {
    if (prevM[j] > best) best = prevM[j];
  }
  return best;
}

List<int> _backtrackIndices({
  required String orig,
  required String lower,
  required String qRaw,
  required String q,
  required bool hasUpper,
  required int fileNameStart,
  required int displayEnd,
  required int matchEnd,
  required _DpScratch scratch,
}) {
  final qLen = q.length;
  if (qLen == 1) {
    final qUnit0 = q.codeUnitAt(0);
    final qRawUnit0 = qRaw.codeUnitAt(0);
    var best = _negInf;
    var bestJ = 0;
    for (var j = 0; j < matchEnd; j++) {
      if (lower.codeUnitAt(j) != qUnit0) continue;
      final score =
          _baseMatchScore +
          _positionBonus(
            orig: orig,
            j: j,
            fileNameStart: fileNameStart,
            displayEnd: displayEnd,
            qRawUnit: qRawUnit0,
            hasUpper: hasUpper,
          );
      if (score > best) {
        best = score;
        bestJ = j;
      }
    }
    return [bestJ];
  }

  _computeBounds(lower, q, matchEnd, scratch);
  final firstPos = scratch.firstPos;
  final lastPos = scratch.lastPos;
  final mTable = List<Float64List>.generate(
    qLen,
    (_) => Float64List(matchEnd)..fillRange(0, matchEnd, _negInf),
    growable: false,
  );
  final dTable = List<Float64List>.generate(
    qLen,
    (_) => Float64List(matchEnd)..fillRange(0, matchEnd, _negInf),
    growable: false,
  );
  final mFromMatch = List<Uint8List>.generate(
    qLen,
    (_) => Uint8List(matchEnd),
    growable: false,
  );
  final dFromPrevD = List<Uint8List>.generate(
    qLen,
    (_) => Uint8List(matchEnd),
    growable: false,
  );

  final qUnit0 = q.codeUnitAt(0);
  final qRawUnit0 = qRaw.codeUnitAt(0);
  for (var j = firstPos[0]; j <= lastPos[0]; j++) {
    if (lower.codeUnitAt(j) == qUnit0) {
      mTable[0][j] =
          _baseMatchScore +
          _positionBonus(
            orig: orig,
            j: j,
            fileNameStart: fileNameStart,
            displayEnd: displayEnd,
            qRawUnit: qRawUnit0,
            hasUpper: hasUpper,
          );
    }
  }

  for (var i = 1; i < qLen; i++) {
    final qUnit = q.codeUnitAt(i);
    final qRawUnit = qRaw.codeUnitAt(i);
    final lo = firstPos[i];
    final hi = lastPos[i];
    final prevLo = firstPos[i - 1];
    final prevHi = lastPos[i - 1];
    final prevM = mTable[i - 1];
    final currM = mTable[i];
    final currD = dTable[i];
    final currMChoice = mFromMatch[i];
    final currDChoice = dFromPrevD[i];

    var prevBestM = _negInf;
    var prevBestD = _negInf;
    for (var j = prevLo; j <= hi; j++) {
      if (j >= lo && lower.codeUnitAt(j) == qUnit) {
        final base =
            _baseMatchScore +
            _positionBonus(
              orig: orig,
              j: j,
              fileNameStart: fileNameStart,
              displayEnd: displayEnd,
              qRawUnit: qRawUnit,
              hasUpper: hasUpper,
            );
        final fromMatch = prevBestM > _negInf / 2
            ? prevBestM + base + _consecutiveBonus
            : _negInf;
        final fromGap = prevBestD > _negInf / 2 ? prevBestD + base : _negInf;
        if (fromMatch >= fromGap) {
          currM[j] = fromMatch;
          currMChoice[j] = 1;
        } else {
          currM[j] = fromGap;
          currMChoice[j] = 0;
        }
      }

      if (j <= prevHi) {
        final open = prevM[j] > _negInf / 2
            ? prevM[j] - _gapStartPenalty
            : _negInf;
        final ext = prevBestD > _negInf / 2
            ? prevBestD - _gapExtPenalty
            : _negInf;
        if (ext >= open) {
          prevBestD = ext;
          currDChoice[j] = 1;
        } else {
          prevBestD = open;
          currDChoice[j] = 0;
        }
        prevBestM = prevM[j];
      } else {
        prevBestD = prevBestD > _negInf / 2
            ? prevBestD - _gapExtPenalty
            : _negInf;
        currDChoice[j] = 1;
        prevBestM = _negInf;
      }
      currD[j] = prevBestD;
    }
  }

  var best = _negInf;
  var bestJ = firstPos[qLen - 1];
  final lastRow = mTable[qLen - 1];
  for (var j = firstPos[qLen - 1]; j <= lastPos[qLen - 1]; j++) {
    if (lastRow[j] > best) {
      best = lastRow[j];
      bestJ = j;
    }
  }

  final indices = List<int>.filled(qLen, 0, growable: false);
  var i = qLen - 1;
  var j = bestJ;
  var inMatch = true;
  while (i >= 0) {
    if (inMatch) {
      indices[i] = j;
      if (i == 0) break;
      final tookMatch = mFromMatch[i][j] == 1;
      j--;
      if (tookMatch) {
        i--;
      } else {
        inMatch = false;
      }
    } else {
      final stayedGap = dFromPrevD[i][j] == 1;
      if (stayedGap) {
        j--;
      } else {
        i--;
        inMatch = true;
      }
    }
  }
  return indices;
}

class _DpScratch {
  Int32List firstPos = Int32List(64);
  Int32List lastPos = Int32List(64);
  Float64List prevM = Float64List(256);
  Float64List prevD = Float64List(256);
  Float64List currM = Float64List(256);
  Float64List currD = Float64List(256);

  void ensureQueryCapacity(int length) {
    if (firstPos.length >= length) return;
    final next = math.max(length, firstPos.length * 2);
    firstPos = Int32List(next);
    lastPos = Int32List(next);
  }

  void ensurePathCapacity(int length) {
    if (prevM.length >= length) return;
    final next = math.max(length, prevM.length * 2);
    prevM = Float64List(next);
    prevD = Float64List(next);
    currM = Float64List(next);
    currD = Float64List(next);
  }
}
