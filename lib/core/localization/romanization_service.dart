/// On-demand pronunciation for lyric lines.
///
/// Romanization belongs to the host presentation layer: a lyrics provider
/// supplies the original words, and this service may add a pronunciation line
/// without changing the provider response or the stored lyric document. The
/// service deliberately has no plugin or source knowledge.
library;

import 'package:pinyin/pinyin.dart';

import 'search_text.dart';

/// Something that can write a lyric line in Latin letters.
///
/// The boundary keeps the widget and cache testable without loading a large
/// dictionary. Implementations must return null when they cannot produce a
/// complete, trustworthy pronunciation; a partial line is worse than no line.
abstract interface class RomanizationEngine {
  const RomanizationEngine();

  Future<String?> romanize(String text);
}

/// The host's default pronunciation implementation.
///
/// Existing script tables remain the source of truth for kana, Hangul,
/// Cyrillic and Greek. Pinyin is used only for Han text that does not contain
/// Japanese kana; this avoids presenting Chinese readings as Japanese. Pure
/// Han Japanese still needs a dictionary-backed Japanese engine, so it
/// intentionally degrades to the original line for now.
class DefaultRomanizationEngine extends RomanizationEngine {
  const DefaultRomanizationEngine();

  @override
  Future<String?> romanize(String text) async {
    // Give the first frame back to the lyrics view. This is a presentation
    // enhancement requested after the original line is already available,
    // never work that should delay lyrics themselves.
    await Future<void>.delayed(Duration.zero);

    final existing = transliterations(text);
    if (existing.isNotEmpty) return existing.first;

    if (!_containsHan(text) || _containsJapaneseKana(text)) return null;

    try {
      final pinyin = PinyinHelper.getPinyinE(
        text,
        separator: ' ',
        defPinyin: '',
        format: PinyinFormat.WITHOUT_TONE,
      );
      final cleaned = _cleanPinyin(pinyin);
      if (cleaned.isEmpty || _containsHan(cleaned)) return null;
      return cleaned;
    } on Object {
      // A dictionary miss must not turn a readable lyric screen into an error
      // state. The original line remains the complete answer.
      return null;
    }
  }

  static bool _containsHan(String text) => text.runes.any(
    (rune) =>
        (rune >= 0x3400 && rune <= 0x4DBF) ||
        (rune >= 0x4E00 && rune <= 0x9FFF) ||
        (rune >= 0xF900 && rune <= 0xFAFF),
  );

  static bool _containsJapaneseKana(String text) => text.runes.any(
    (rune) =>
        (rune >= 0x3040 && rune <= 0x30FF) ||
        (rune >= 0x31F0 && rune <= 0x31FF),
  );

  static String _cleanPinyin(String text) => text
      .replaceAll(RegExp(r'\s+'), ' ')
      .replaceAll(RegExp(r'\s+([,.!?;:，。！？；：、])'), r'\1')
      .replaceAll(RegExp(r'([\(\[\{])\s+'), r'\1')
      .trim();
}

/// Caches on-demand pronunciation for the lifetime of the lyrics view host.
///
/// Nothing is computed in the constructor, and no request is made until a
/// lyrics widget asks for a line. Hits and misses are both cached, while the
/// in-flight map prevents two recycled rows from doing the same work at once.
class RomanizationService {
  RomanizationService({RomanizationEngine? engine})
    : _engine = engine ?? const DefaultRomanizationEngine();

  final RomanizationEngine _engine;
  final Map<String, String?> _cache = <String, String?>{};
  final Map<String, Future<String?>> _inFlight = <String, Future<String?>>{};

  /// Returns a pronunciation for [text], or null when none is available.
  ///
  /// Latin-only lines are rejected before the engine is called. The operation
  /// is intentionally on-demand: toggling pronunciation on for a lyrics view
  /// asks only for the rows that are actually built, and turning it off causes
  /// no further work.
  Future<String?> romanizeOnce(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty || isLatinScript(trimmed)) {
      return Future<String?>.value();
    }

    if (_cache.containsKey(trimmed)) {
      return Future<String?>.value(_cache[trimmed]);
    }

    final pending = _inFlight[trimmed];
    if (pending != null) {
      return pending;
    }

    final future = _run(trimmed);
    _inFlight[trimmed] = future;
    return future;
  }

  Future<String?> _run(String text) async {
    try {
      final result = (await _engine.romanize(text))?.trim();
      final answer = result == null || result.isEmpty ? null : result;
      _cache[text] = answer;
      return answer;
    } finally {
      _inFlight.remove(text);
    }
  }
}
