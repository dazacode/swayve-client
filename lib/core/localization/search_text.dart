/// Making two spellings of the same song look the same.
///
/// Everything here exists because the string a person types is almost never the
/// string a tag holds. They type *blinding lights* and the file says
/// `Blinding Lights (Official Video)`. They type *bjork* and the file says
/// `Björk`. They type *Ｄ．Ａ．Ｎ．Ｃ．Ｅ* because their keyboard was in
/// full-width mode when they saved the playlist, and the file says `D.A.N.C.E.`.
/// They type *yoru ni kakeru* and the file says 夜に駆ける. Every one of those
/// is the same person looking for the same song, and a search that answers
/// "no results" to any of them is wrong in a way that is entirely this layer's
/// fault.
///
/// Three functions, and the split between them is deliberate.
/// [normalizeForSearch] flattens *one* string into the form a comparison should
/// happen in. [transliterations] answers a different question — what else could
/// this have been written as — and returns several answers because several are
/// correct. [searchableNames] is what an index actually wants: every string a
/// query could plausibly match against one song, already flattened.
///
/// ## Why the Unicode work is by hand
///
/// Dart's core libraries do not normalize Unicode. There is no `String.nfkc`
/// and no `unorm` in this project's dependency list, and adding one to fold
/// full-width Latin was not worth a new package in the tree — so the parts of
/// NFKC that matter to music tags are implemented below as tables: full-width
/// Latin, the ideographic space, half-width katakana and its floating voicing
/// marks. That is a subset and it is stated as one. What it is not is a guess:
/// each of those is a mechanical, lossless fold, and the compatibility
/// characters left unhandled — Roman numeral glyphs, circled letters, the CJK
/// square abbreviations — do not appear in the metadata this app reads.
library;

import '../models/track.dart';
import 'scripts.dart';

/// The flattened form of [raw] that a comparison should happen in.
///
/// Idempotent: normalizing an already-normalized string returns it unchanged,
/// which matters because both sides of every comparison go through here and one
/// of them has usually been through already.
///
/// The order of the passes is load-bearing and each one is explained where it
/// is defined. Broadly: fold compatibility characters so that half-width and
/// full-width stop being different letters, lower the case, unify the
/// punctuation somebody's word processor mangled, strip the diacritics,
/// discard the tag noise that describes a *release* rather than a *song*, and
/// finally collapse everything that is not a letter or a digit into single
/// spaces.
String normalizeForSearch(String raw) {
  if (raw.isEmpty) return '';
  var text = _foldCompatibility(raw);
  text = text.toLowerCase();
  text = _unifyPunctuation(text);
  text = _stripDiacritics(text);
  text = _stripTagNoise(text);
  return _collapse(text);
}

/// Every way [raw] could reasonably be spelled in Latin letters, or nothing.
///
/// Empty is the ordinary answer and it means one of three different things,
/// none of which is an error: the text was already Latin and needs no help; the
/// text is in a script this device has no table for; or the text is in a script
/// that *cannot* be romanized without a dictionary, which in practice means
/// Han characters. See [scriptRomanizers], where the argument for refusing
/// kanji rather than approximating it is made at length.
///
/// The third case is enforced here rather than there, by the rule that a
/// half-romanized result is thrown away. 夜に駆ける would otherwise come back
/// as `夜ni駆keru` — a string that is worse than no answer, because no answer
/// leaves the door open for the plugin or the translation service to supply a
/// real one, and a mangled answer looks to everything downstream like a real
/// one that has already arrived.
///
/// Multiple answers where a script genuinely has more than one accepted
/// romanization, most conventional first. Capped, because the candidates
/// multiply along the length of a title and nobody types the four-hundredth
/// spelling of anything.
List<String> transliterations(String raw) {
  // Folded and lowered first so that the tables only ever have to hold one case
  // of each letter — Cyrillic and Greek are cased and kana is not, and a table
  // carrying both cases of the two that need it would be twice the size and
  // twice the surface for a typo.
  final text = _foldCompatibility(raw).toLowerCase();
  if (text.isEmpty) return const <String>[];

  var candidates = const <String>[''];
  var romanizedSomething = false;

  var index = 0;
  while (index < text.length) {
    final unit = text.codeUnitAt(index);

    RomanizedRun? run;
    for (final script in scriptRomanizers) {
      if (!script.covers(unit)) continue;
      run = script.consume(text, index);
      if (run != null) break;
    }

    if (run == null) {
      // Nothing claimed this character. Either it is Latin, a digit or
      // punctuation — all of which pass through untouched, so that
      // `メタリカ 1995` keeps its year — or it is a letter in a script no table
      // here covers, which ends the whole attempt.
      final width = _charWidth(text, index);
      final character = text.substring(index, index + width);
      if (_isUnromanizableLetter(character.runes.first)) {
        return const <String>[];
      }
      candidates = <String>[
        for (final candidate in candidates) '$candidate$character',
      ];
      index += width;
      continue;
    }

    romanizedSomething = true;
    if (run.lengthensPreviousVowel) {
      candidates = <String>[
        for (final candidate in candidates)
          '$candidate${_trailingVowel(candidate)}',
      ];
    } else {
      candidates = crossJoin(candidates, run.candidates, cap: _maxCandidates);
    }
    index += run.consumed;
  }

  // A title that was already Latin has "nothing to do" — the caller asked what
  // else this could be written as and the honest answer is "as itself".
  if (!romanizedSomething) return const <String>[];

  final seen = <String>{};
  final answers = <String>[];
  for (final candidate in candidates) {
    final tidied = _collapseWhitespace(candidate);
    if (tidied.isEmpty) continue;
    if (seen.add(tidied)) answers.add(tidied);
  }
  return answers;
}

/// Every string a query could match against [track], already normalized.
///
/// The canonical four — title, artist, album artist, album — plus every
/// alternate name stored against the song, plus a romanization of each of those
/// that has one. All of it, without asking anybody's display preference,
/// because somebody typing the English of a Japanese title is still looking for
/// that song and somebody typing the Japanese of it is too. The preference in
/// `title_display.dart` decides what is *shown*; nothing decides what is
/// findable.
///
/// De-duplicated, and order is insertion order rather than anything meaningful:
/// an English-titled track normalizes its title and its romanization to the
/// same string and should appear in an index once.
List<String> searchableNames(Track track) {
  final names = <String>{};

  void add(String? value) {
    if (value == null) return;
    final normalized = normalizeForSearch(value);
    if (normalized.isNotEmpty) names.add(normalized);
    for (final romanized in transliterations(value)) {
      final normalizedRomanization = normalizeForSearch(romanized);
      if (normalizedRomanization.isNotEmpty) {
        names.add(normalizedRomanization);
      }
    }
  }

  add(track.title);
  add(track.artist);
  add(track.albumArtist);
  add(track.album);
  for (final alternate in track.alternates.allNames) {
    add(alternate);
  }

  return names.toList(growable: false);
}

/// Whether [raw] is written entirely in letters somebody with a Latin keyboard
/// already has.
///
/// The question the translation service asks before spending a request: sending
/// *Blinding Lights* to a translator to be told it means *Blinding Lights* is a
/// wasted round trip and a wasted line of somebody's daily quota.
///
/// Digits, punctuation, emoji and symbols count as Latin here, because none of
/// them is a reason to translate anything. Only a *letter* outside the Latin
/// range answers no.
bool isLatinScript(String raw) {
  for (final rune in _foldCompatibility(raw).runes) {
    if (_isUnromanizableLetter(rune)) return false;
    for (final script in scriptRomanizers) {
      if (script.covers(rune)) return false;
    }
  }
  return true;
}

// -------------------------------------------------------------- internals

/// How many candidate romanizations one string may produce.
///
/// Eight, which is enough to hold both readings of two or three genuinely
/// contested characters and small enough that a search index over a large
/// library does not quietly triple in size. See [crossJoin] for what happens
/// past it.
const int _maxCandidates = 8;

/// The last vowel written so far, for a character that lengthens it.
///
/// Empty when there is no vowel to lengthen — a chōonpu opening a string, which
/// is not meaningful but is a thing a stylised title does.
String _trailingVowel(String written) {
  for (var i = written.length - 1; i >= 0; i--) {
    if ('aeiou'.contains(written[i])) return written[i];
  }
  return '';
}

/// One code unit, or two when they are a surrogate pair.
int _charWidth(String text, int index) {
  final unit = text.codeUnitAt(index);
  final isHighSurrogate = unit >= 0xD800 && unit <= 0xDBFF;
  return isHighSurrogate && index + 1 < text.length ? 2 : 1;
}

final RegExp _letterOrDigit = RegExp(r'[\p{L}\p{N}]', unicode: true);

/// Whether [rune] is a letter this device cannot turn into Latin.
///
/// Everything at or below U+036F is Latin, its extensions, the IPA block and
/// the combining marks — all of which either are already Latin letters or
/// attach to one. Above that, anything Unicode calls a letter or a digit and
/// that no romanizer claimed is, for our purposes, Han: unreadable without a
/// dictionary, and the reason [transliterations] gives up rather than guesses.
bool _isUnromanizableLetter(int rune) {
  if (rune <= 0x036F) return false;
  for (final script in scriptRomanizers) {
    if (script.covers(rune)) return false;
  }
  return _letterOrDigit.hasMatch(String.fromCharCode(rune));
}

// ---------------------------------------------------- compatibility folding

/// The half-width forms from U+FF61 to U+FF9F, in order, as their full-width
/// selves.
///
/// A string rather than a map because the block is contiguous and indexing into
/// it is both smaller to read and faster than sixty-three map lookups. The last
/// two entries are the floating voicing marks, which [_foldCompatibility] then
/// folds into the kana before them.
const String _halfWidthKatakana =
    '。「」、・ヲァィゥェォャュョッー'
    'アイウエオカキクケコサシスセソタチツテトナニヌネノ'
    'ハヒフヘホマミムメモヤユヨラリルレロワン゛゜';

/// Katakana that take a dakuten, and can therefore absorb a floating one.
const String _voiceable = 'ウカキクケコサシスセソタチツテトハヒフヘホ';

/// Katakana that take a handakuten.
const String _semiVoiceable = 'ハヒフヘホ';

/// The parts of NFKC that music metadata actually contains.
///
/// Three folds, and each earns its place from a real tag rather than from the
/// standard's table of contents:
///
/// Full-width Latin, U+FF01 to U+FF5E, sits exactly 0xFEE0 above ASCII. It
/// turns up constantly in tags written on a Japanese input method, where the
/// keyboard was left in full-width mode — `Ｄ．Ａ．Ｎ．Ｃ．Ｅ．` and
/// `D.A.N.C.E.` are the same title and no search should treat them as two.
///
/// The ideographic space, U+3000, is the space character that same keyboard
/// produces, and a title separated by them would otherwise collapse into one
/// unbroken word.
///
/// Half-width katakana is what a great many older tag writers emitted, because
/// it fitted in one byte of Shift-JIS. Folding it up rather than leaving it
/// means one katakana table serves both, and the floating voicing marks — which
/// exist only in the half-width form, where ガ is two characters — are absorbed
/// back into the kana they belong to.
String _foldCompatibility(String raw) {
  var needsWork = false;
  for (final unit in raw.codeUnits) {
    if (unit >= 0x3000) {
      needsWork = true;
      break;
    }
  }
  // Overwhelmingly the common case: an ASCII or Latin-1 title, which none of
  // this touches. Checked first so a library of them costs one scan rather than
  // a rebuild of every string.
  if (!needsWork) return raw;

  final out = StringBuffer();
  final units = raw.codeUnits;
  for (var i = 0; i < units.length; i++) {
    final unit = units[i];

    if (unit == 0x3000) {
      out.write(' ');
      continue;
    }
    if (unit >= 0xFF01 && unit <= 0xFF5E) {
      out.writeCharCode(unit - 0xFEE0);
      continue;
    }
    if (unit >= 0xFF61 && unit <= 0xFF9F) {
      var folded = _halfWidthKatakana[unit - 0xFF61];
      final next = i + 1 < units.length ? units[i + 1] : 0;
      if (next == 0xFF9E && _voiceable.contains(folded)) {
        folded = String.fromCharCode(folded.codeUnitAt(0) + 1);
        i++;
      } else if (next == 0xFF9F && _semiVoiceable.contains(folded)) {
        folded = String.fromCharCode(folded.codeUnitAt(0) + 2);
        i++;
      }
      out.write(folded);
      continue;
    }
    out.writeCharCode(unit);
  }
  return out.toString();
}

// ------------------------------------------------------------- punctuation

/// Quotes, apostrophes and dashes, reduced to one of each.
///
/// Word processors and tag editors substitute these without being asked, so the
/// same title arrives as `Don't Stop`, `Don’t Stop` and `Don´t Stop` from three
/// different sources. Unified before the noise pass rather than after, because
/// that pass matches on ` - ` and would miss a title where the hyphen is an em
/// dash.
String _unifyPunctuation(String text) {
  final out = StringBuffer();
  for (final rune in text.runes) {
    switch (rune) {
      case 0x2018 || 0x2019 || 0x201A || 0x201B || 0x2032 || 0x00B4 || 0x0060:
        out.write("'");
      case 0x201C || 0x201D || 0x201E || 0x201F || 0x2033 || 0x00AB || 0x00BB:
        out.write('"');
      case 0x2010 ||
          0x2011 ||
          0x2012 ||
          0x2013 ||
          0x2014 ||
          0x2015 ||
          0x2212 ||
          0xFE58 ||
          0xFE63:
        out.write('-');
      case 0x2026:
        out.write('...');
      default:
        out.writeCharCode(rune);
    }
  }
  return out.toString();
}

// --------------------------------------------------------------- diacritics

/// Precomposed lowercase Latin letters, and what each of them is underneath.
///
/// Parallel strings rather than a map with eighty-eight entries: the two lines
/// have to stay the same length, which is a property a reviewer can check at a
/// glance and a map of pairs is not.
///
/// Lowercase only, because [normalizeForSearch] lowers the case before it gets
/// here. Halving the table halves the chance of one half drifting from the
/// other.
const String _accented =
    'àáâãäåāăą'
    'çćĉċč'
    'ďđð'
    'èéêëēĕėęě'
    'ĝğġģ'
    'ĥħ'
    'ìíîïĩīĭįı'
    'ĵ'
    'ķ'
    'ĺļľŀł'
    'ñńņň'
    'òóôõöøōŏő'
    'ŕŗř'
    'śŝşš'
    'ţťŧ'
    'ùúûüũūŭůűų'
    'ŵ'
    'ýÿŷ'
    'źżž';

const String _unaccented =
    'aaaaaaaaa'
    'ccccc'
    'ddd'
    'eeeeeeeee'
    'gggg'
    'hh'
    'iiiiiiiii'
    'j'
    'k'
    'lllll'
    'nnnn'
    'ooooooooo'
    'rrr'
    'ssss'
    'ttt'
    'uuuuuuuuuu'
    'w'
    'yyy'
    'zzz';

/// Letters that are not one letter with a mark on it, and so cannot be folded
/// one-for-one.
///
/// These are real letters in their own alphabets rather than decorated Latin
/// ones, and the expansions here are the spellings the languages themselves use
/// when they have to write in ASCII — a German typing `strasse` for `straße`,
/// a Dane typing `aelling`. Kept apart from the table above because a
/// one-to-many fold changes the string's length and the parallel-string trick
/// cannot express it.
const Map<String, String> _expandedLetters = <String, String>{
  'æ': 'ae',
  'œ': 'oe',
  'ß': 'ss',
  'þ': 'th',
  'ŋ': 'ng',
};

final RegExp _combiningMarks = RegExp(r'[̀-ͯ]');

/// Björk and Bjork, made into the same word.
///
/// Two passes because the same accent reaches this function two ways. A tag
/// written on a Mac usually holds the precomposed letter (`ö`, one character)
/// and one written elsewhere often holds the decomposed pair (`o` plus a
/// combining diaeresis, two characters). The table handles the first, the
/// regular expression the second, and a string carrying both — which happens —
/// comes out the same either way.
String _stripDiacritics(String text) {
  final out = StringBuffer();
  for (final rune in text.runes) {
    final character = String.fromCharCode(rune);
    final expanded = _expandedLetters[character];
    if (expanded != null) {
      out.write(expanded);
      continue;
    }
    final index = _accented.indexOf(character);
    out.write(index < 0 ? character : _unaccented[index]);
  }
  return out.toString().replaceAll(_combiningMarks, '');
}

// ---------------------------------------------------------------- tag noise

/// Words that describe a *release* rather than a song.
///
/// The distinction is the whole of this pass, and it is drawn narrowly on
/// purpose. `(Remastered 2011)` and `(Official Music Video)` say something
/// about a file; nobody has ever gone looking for the remastered edition
/// specifically, and a query for the song should find it. `(Live)`, `(Acoustic)`
/// and `(Remix)` are conspicuously absent from this list, because those are
/// *different recordings* — somebody who typed "remix" meant the remix, and
/// throwing the word away would answer them with the studio take and no way to
/// say otherwise.
final RegExp _noiseOnly = RegExp(
  r'^(?:'
  r'(?:official\s+)?(?:music\s+|lyric[s]?\s+)?(?:video|audio|visuali[sz]er)'
  r'|lyrics?'
  r'|(?:\d{4}\s+)?remaster(?:ed)?(?:\s+(?:version|\d{4}))?'
  r'|digital\s+remaster(?:ed)?'
  r'|deluxe(?:\s+(?:edition|version))?'
  r'|(?:album|single|standard|original)\s+version'
  r'|radio\s+edit'
  r'|explicit(?:\s+version)?'
  r'|clean(?:\s+version)?'
  r'|bonus\s+track'
  r'|full\s+album'
  r'|free\s+download'
  r'|mono|stereo|hd|hq|4k|mv|pv'
  r')$',
);

/// A parenthesised, bracketed or braced group with nothing nested inside it.
final RegExp _bracketedGroup = RegExp(r'[\(\[\{]([^\(\)\[\]\{\}]*)[\)\]\}]');

/// A trailing ` - Remastered 2011`, which is how one large service writes what
/// everybody else puts in brackets.
final RegExp _trailingDashSuffix = RegExp(r'\s-\s+([^-]*)$');

/// The words that introduce a guest, and nothing else.
///
/// The marker goes and *the name stays*. Dropping the whole credit was the
/// obvious reading of "strip feat.", and it is wrong: the guest is frequently
/// the one person somebody is searching for, and a library that could not find
/// a song by the artist printed on its own cover would be a worse library than
/// one that occasionally matches a title twice. Normalising the marker to
/// nothing means `feat.`, `ft`, `featuring` and `Feat` all stop being four
/// different strings, which is all this ever needed to do.
final RegExp _guestMarkers = RegExp(
  r'\b(?:feat|ft|featuring|prod)\b\.?',
  caseSensitive: false,
);

String _stripTagNoise(String text) {
  var out = text.replaceAllMapped(
    _bracketedGroup,
    (match) => _noiseOnly.hasMatch(match.group(1)!.trim())
        ? ' '
        : ' ${match.group(1)} ',
  );
  final trailing = _trailingDashSuffix.firstMatch(out);
  if (trailing != null && _noiseOnly.hasMatch(trailing.group(1)!.trim())) {
    out = out.substring(0, trailing.start);
  }
  return out.replaceAll(_guestMarkers, ' ');
}

// ---------------------------------------------------------------- collapsing

final RegExp _apostrophes = RegExp("'");
final RegExp _notWordLike = RegExp(r'[^\p{L}\p{N}]+', unicode: true);
final RegExp _runsOfSpace = RegExp(r'\s+');

/// The last pass: one flat, space-separated string of letters and digits.
///
/// Apostrophes are *deleted* rather than turned into a space, so that `don't`
/// becomes `dont` and matches somebody who could not be bothered reaching for
/// the key. Every other character that is not a letter or a digit becomes a
/// space, which is what puts `D.A.N.C.E.` and `D A N C E` into the same shape.
/// Deliberately not the same shape as `DANCE`: closing the gaps instead of
/// opening them would make a query for `she` match `S.H.E.` and a good deal of
/// the library besides.
///
/// The ampersand becomes the word, because `Simon & Garfunkel` and
/// `Simon and Garfunkel` are one duo filed two ways on nearly every service
/// there has ever been.
String _collapse(String text) {
  final expanded = text.replaceAll('&', ' and ');
  final withoutApostrophes = expanded.replaceAll(_apostrophes, '');
  return withoutApostrophes.replaceAll(_notWordLike, ' ').trim();
}

String _collapseWhitespace(String text) =>
    text.replaceAll(_runsOfSpace, ' ').trim();
