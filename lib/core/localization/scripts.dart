/// Turning writing into letters somebody can type.
///
/// This file is one registry — [scriptRomanizers] — and a pile of tables. That
/// shape is the point of it. The brief this was written to is explicit that the
/// app must not be designed around a fixed set of languages, and the way to
/// honour that in code is to make supporting one more script a matter of adding
/// a `const` table to this file and a line to the list at the bottom. Nothing
/// downstream — not [transliterations], not search, not the translation service
/// — names a language, and none of them has to change when Thai or Devanagari
/// or Armenian turns up.
///
/// ## What this can and cannot do
///
/// A romanizer here is a *phonetic* transformation: it takes characters that
/// spell sounds and writes those sounds in Latin letters. Kana, Hangul,
/// Cyrillic and Greek all qualify — every one of them is an alphabet or a
/// syllabary, so the mapping is mechanical, deterministic, offline and correct
/// within its own script.
///
/// Kanji is not, and nothing here attempts it. A Han character spells a
/// *meaning*, and the sound it carries depends on the word it sits in, on
/// whether that word is native or borrowed, and often on a name's owner having
/// simply decided. 生 alone is read *sei*, *shou*, *nama*, *i*, *u*, *ha*, *ki*
/// or *o* and a table cannot choose between them. So a title like 夜に駆ける
/// gets nothing from this layer — see the rule in [transliterations] that
/// throws away a half-romanized result rather than offering "夜ni駆keru", which
/// is worse than silence because it looks like an answer. A romanization of
/// that title can only come from a dictionary this app does not carry, from the
/// plugin whose service already knows it, or from the translation service.
///
/// ## Why more than one candidate
///
/// Because more than one is correct. し is *shi* in Hepburn and *si* in
/// Kunrei-shiki, both are taught in Japanese schools, and somebody typing
/// either is looking for the same song. づ is *zu* to a listener and *du* to a
/// typist using an IME. Х is *kh* to a librarian and *h* to everybody else.
/// Search should match whichever a person happens to reach for, so a table
/// entry is a *list* and [transliterations] returns every combination it can
/// afford to build.
library;

/// A stretch of code points one script occupies.
class ScriptRange {
  const ScriptRange(this.first, this.last);

  final int first;
  final int last;

  bool contains(int rune) => rune >= first && rune <= last;
}

/// What one romanizer made of one position in a string.
///
/// [consumed] is counted in UTF-16 code units rather than in characters,
/// because that is what the caller is walking and every script handled here
/// lives in the Basic Multilingual Plane. A romanizer covering a script outside
/// it would return 2 for a single character, and the caller would still be
/// correct.
class RomanizedRun {
  const RomanizedRun(this.consumed, this.candidates)
    : lengthensPreviousVowel = false;

  /// A character that says nothing itself and stretches the sound before it —
  /// the katakana chōonpu, ー. Its romanization depends on what has already
  /// been written, which no romanizer can see, so it is handed back as an
  /// instruction rather than as text and [transliterations] carries it out.
  const RomanizedRun.lengthenPreviousVowel(this.consumed)
    : candidates = const <String>[],
      lengthensPreviousVowel = true;

  final int consumed;

  /// Every accepted romanization of what was consumed, most conventional
  /// first. Never empty for a plain run, though an entry may be the empty
  /// string — the Russian hard and soft signs spell no sound at all.
  final List<String> candidates;

  final bool lengthensPreviousVowel;
}

/// One script's worth of knowledge.
///
/// Two implementations follow, and the split is between scripts whose mapping
/// *is* a table ([TableRomanizer]) and scripts whose mapping is an arithmetic
/// rule over three small tables ([HangulSyllableRomanizer]). Both are data-led;
/// the second exists because Hangul composes 11,172 syllables out of 68 pieces
/// and writing all 11,172 down would be a table nobody could review and that
/// would still be wrong at the edges.
abstract class ScriptRomanizer {
  const ScriptRomanizer();

  /// A name for this script, used in nothing but diagnostics. Deliberately not
  /// a language: Cyrillic is not Russian and kana is not Japanese, and a layer
  /// that confused the two would be the layer that decides Serbian cannot be
  /// romanized because it "is not Russian".
  String get id;

  /// Whether [rune] is this script's to speak for.
  bool covers(int rune);

  /// Reads as much as it can from [start], or null when nothing there is this
  /// script's — including when a rune this script [covers] has no entry, which
  /// is how an unhandled corner degrades to "not romanizable" rather than to a
  /// wrong answer.
  RomanizedRun? consume(String text, int start);
}

/// A script whose romanization is a lookup, longest match first.
///
/// Longest-match rather than character-at-a-time because nearly every script
/// worth adding has digraphs that are not the sum of their parts: きゃ is *kya*
/// and not *kiya*, μπ is *b* and not *mp*, and a per-character table would get
/// both wrong in a way no amount of post-processing recovers.
class TableRomanizer extends ScriptRomanizer {
  const TableRomanizer({
    required this.id,
    required this.ranges,
    required this.table,
    this.maxKeyLength = 2,
    this.geminators = const <String>{},
    this.vowelLengtheners = const <String>{},
  });

  @override
  final String id;

  final List<ScriptRange> ranges;

  /// The script itself. Keys are what is written, values are what may be typed.
  final Map<String, List<String>> table;

  /// The longest key in [table], in code units. Stated rather than computed
  /// because this is a `const` object and the loop below runs once per
  /// character of every title in a library.
  final int maxKeyLength;

  /// Characters meaning "double the consonant that follows" — the Japanese
  /// sokuon, っ and ッ. Empty for every script that has no such device, which
  /// is most of them, and that is the whole configuration cost of a script that
  /// does not need it.
  final Set<String> geminators;

  /// Characters meaning "hold the vowel before this one for longer" — the
  /// chōonpu, ー.
  final Set<String> vowelLengtheners;

  @override
  bool covers(int rune) {
    for (final range in ranges) {
      if (range.contains(rune)) return true;
    }
    return false;
  }

  @override
  RomanizedRun? consume(String text, int start) {
    final here = text[start];

    if (vowelLengtheners.contains(here)) {
      return RomanizedRun.lengthenPreviousVowel(1);
    }

    if (geminators.contains(here)) {
      // A sokuon is a statement about the *next* sound, so the next sound is
      // read first and then doubled. Recursion rather than a lookahead table
      // because っ can precede any of a hundred-odd kana and the alternative is
      // a hundred-odd more rows saying the same thing.
      final next = start + 1 < text.length ? consume(text, start + 1) : null;
      if (next == null || next.candidates.isEmpty) {
        // A sokuon with nothing after it, which happens at the end of a title
        // used for emphasis — あっ. It doubles nothing, so it says nothing.
        return const RomanizedRun(1, <String>['']);
      }
      return RomanizedRun(1 + next.consumed, <String>[
        for (final candidate in next.candidates) _geminate(candidate),
      ]);
    }

    for (var length = maxKeyLength; length >= 1; length--) {
      if (start + length > text.length) continue;
      final hit = table[text.substring(start, start + length)];
      if (hit != null) return RomanizedRun(length, hit);
    }
    return null;
  }

  /// Doubles the leading consonant of [romanized].
  ///
  /// Two exceptions worth spelling out. A syllable that opens on a vowel cannot
  /// be doubled at all and is returned untouched, and *chi* becomes *tchi*
  /// rather than *cchi* because that is what Hepburn writes and what anybody
  /// romanizing 抹茶 has seen.
  static String _geminate(String romanized) {
    if (romanized.isEmpty) return romanized;
    if ('aeiou'.contains(romanized[0])) return romanized;
    if (romanized.startsWith('ch')) return 't$romanized';
    return '${romanized[0]}$romanized';
  }
}

/// Every [prefixes] entry extended by every [options] entry, up to [cap].
///
/// The cap is the whole reason this is a function rather than two nested loops
/// written wherever it is needed. Candidates multiply: a five-syllable Korean
/// title where three syllables offer two spellings each is eight strings, and a
/// twelve-kana Japanese one where half the kana are contested is sixty-four.
/// Search would happily hold them and nobody would ever type more than the
/// first two, so past the cap only the leading — most conventional —
/// alternative continues to branch. Every candidate that survives is still a
/// real romanization; the ones dropped are the least likely spellings of the
/// least likely spellings.
List<String> crossJoin(
  List<String> prefixes,
  List<String> options, {
  required int cap,
}) {
  if (options.isEmpty) return prefixes;
  final branching = prefixes.length * options.length <= cap
      ? options.length
      : 1;
  return <String>[
    for (final prefix in prefixes)
      for (var i = 0; i < branching; i++) '$prefix${options[i]}',
  ];
}

// --------------------------------------------------------------- Japanese

/// Hiragana, including the small kana that form digraphs and the sokuon.
///
/// The digraph rows are listed first only as a courtesy to whoever reads this;
/// [TableRomanizer] matches longest-first regardless of map order.
const Map<String, List<String>> hiraganaTable = <String, List<String>>{
  'きゃ': <String>['kya'], 'きゅ': <String>['kyu'], 'きょ': <String>['kyo'],
  'ぎゃ': <String>['gya'], 'ぎゅ': <String>['gyu'], 'ぎょ': <String>['gyo'],
  'しゃ': <String>['sha', 'sya'],
  'しゅ': <String>['shu', 'syu'],
  'しょ': <String>['sho', 'syo'],
  'じゃ': <String>['ja', 'zya'],
  'じゅ': <String>['ju', 'zyu'],
  'じょ': <String>['jo', 'zyo'],
  'ちゃ': <String>['cha', 'tya'],
  'ちゅ': <String>['chu', 'tyu'],
  'ちょ': <String>['cho', 'tyo'],
  'ぢゃ': <String>['ja'], 'ぢゅ': <String>['ju'], 'ぢょ': <String>['jo'],
  'にゃ': <String>['nya'], 'にゅ': <String>['nyu'], 'にょ': <String>['nyo'],
  'ひゃ': <String>['hya'], 'ひゅ': <String>['hyu'], 'ひょ': <String>['hyo'],
  'びゃ': <String>['bya'], 'びゅ': <String>['byu'], 'びょ': <String>['byo'],
  'ぴゃ': <String>['pya'], 'ぴゅ': <String>['pyu'], 'ぴょ': <String>['pyo'],
  'みゃ': <String>['mya'], 'みゅ': <String>['myu'], 'みょ': <String>['myo'],
  'りゃ': <String>['rya'], 'りゅ': <String>['ryu'], 'りょ': <String>['ryo'],
  // Sounds Japanese borrowed rather than inherited. Written in kana that only
  // combine this way, which is why they need rows of their own.
  'しぇ': <String>['she'], 'じぇ': <String>['je'], 'ちぇ': <String>['che'],
  'ふぁ': <String>['fa'], 'ふぃ': <String>['fi'],
  'ふぇ': <String>['fe'], 'ふぉ': <String>['fo'],
  'うぃ': <String>['wi'], 'うぇ': <String>['we'], 'うぉ': <String>['wo'],
  'てぃ': <String>['ti'], 'でぃ': <String>['di'],
  'とぅ': <String>['tu'], 'どぅ': <String>['du'],
  'ゔぁ': <String>['va'], 'ゔぃ': <String>['vi'],
  'ゔぇ': <String>['ve'], 'ゔぉ': <String>['vo'],

  'あ': <String>['a'], 'い': <String>['i'], 'う': <String>['u'],
  'え': <String>['e'], 'お': <String>['o'],
  'か': <String>['ka'], 'き': <String>['ki'], 'く': <String>['ku'],
  'け': <String>['ke'], 'こ': <String>['ko'],
  'が': <String>['ga'], 'ぎ': <String>['gi'], 'ぐ': <String>['gu'],
  'げ': <String>['ge'], 'ご': <String>['go'],
  // Hepburn first, Kunrei-shiki second. Both are taught, both are typed.
  'さ': <String>['sa'], 'し': <String>['shi', 'si'], 'す': <String>['su'],
  'せ': <String>['se'], 'そ': <String>['so'],
  'ざ': <String>['za'], 'じ': <String>['ji', 'zi'], 'ず': <String>['zu'],
  'ぜ': <String>['ze'], 'ぞ': <String>['zo'],
  'た': <String>['ta'], 'ち': <String>['chi', 'ti'],
  'つ': <String>['tsu', 'tu'], 'て': <String>['te'], 'と': <String>['to'],
  'だ': <String>['da'], 'ぢ': <String>['ji', 'di'],
  // づ is *zu* to anybody hearing it and *du* to anybody who typed it into an
  // IME, and the two spellings of it are the reason this column is a list.
  'づ': <String>['zu', 'du'], 'で': <String>['de'], 'ど': <String>['do'],
  'な': <String>['na'], 'に': <String>['ni'], 'ぬ': <String>['nu'],
  'ね': <String>['ne'], 'の': <String>['no'],
  'は': <String>['ha'], 'ひ': <String>['hi'], 'ふ': <String>['fu', 'hu'],
  'へ': <String>['he'], 'ほ': <String>['ho'],
  'ば': <String>['ba'], 'び': <String>['bi'], 'ぶ': <String>['bu'],
  'べ': <String>['be'], 'ぼ': <String>['bo'],
  'ぱ': <String>['pa'], 'ぴ': <String>['pi'], 'ぷ': <String>['pu'],
  'ぺ': <String>['pe'], 'ぽ': <String>['po'],
  'ま': <String>['ma'], 'み': <String>['mi'], 'む': <String>['mu'],
  'め': <String>['me'], 'も': <String>['mo'],
  'や': <String>['ya'], 'ゆ': <String>['yu'], 'よ': <String>['yo'],
  'ら': <String>['ra'], 'り': <String>['ri'], 'る': <String>['ru'],
  'れ': <String>['re'], 'ろ': <String>['ro'],
  'わ': <String>['wa'], 'ゐ': <String>['wi'], 'ゑ': <String>['we'],
  'を': <String>['wo', 'o'],
  'ん': <String>['n'],
  'ゔ': <String>['vu'],
  // Small kana standing on their own, which happens in stylised titles. Read
  // as their full-size selves, since there is nothing else they could be.
  'ぁ': <String>['a'], 'ぃ': <String>['i'], 'ぅ': <String>['u'],
  'ぇ': <String>['e'], 'ぉ': <String>['o'],
  'ゃ': <String>['ya'], 'ゅ': <String>['yu'], 'ょ': <String>['yo'],
  'ゎ': <String>['wa'],
};

const TableRomanizer hiraganaRomanizer = TableRomanizer(
  id: 'hiragana',
  ranges: <ScriptRange>[ScriptRange(0x3041, 0x3096)],
  table: hiraganaTable,
  geminators: <String>{'っ'},
);

/// Katakana, read by folding it onto [hiraganaTable].
///
/// The two syllabaries are the same syllabary written twice: U+30A1–U+30F6 sit
/// exactly 0x60 above their hiragana twins, with no gaps and no exceptions.
/// Duplicating a two-hundred-row table to say so would double the reviewing
/// cost of every future correction and guarantee the two halves drift — a fix
/// to しゃ that nobody remembered to make to シャ is a bug that only shows up
/// in loanwords, which is to say in most of the katakana anybody actually
/// types. So the offset is applied and the one table is consulted.
///
/// What katakana genuinely has of its own is ー, the chōonpu, which hiragana
/// almost never uses. It is handled here.
class KatakanaRomanizer extends ScriptRomanizer {
  const KatakanaRomanizer();

  @override
  String get id => 'katakana';

  static const int _first = 0x30A1;
  static const int _last = 0x30F6;
  static const int _toHiragana = 0x60;
  static const int _chouonpu = 0x30FC;

  @override
  bool covers(int rune) =>
      rune == _chouonpu || (rune >= _first && rune <= _last);

  @override
  RomanizedRun? consume(String text, int start) {
    if (text.codeUnitAt(start) == _chouonpu) {
      return RomanizedRun.lengthenPreviousVowel(1);
    }
    // Only as far as the longest key hiragana has, since that is all the table
    // beneath can use — folding the whole rest of the title would be work
    // thrown away once per character.
    final window = start + hiraganaRomanizer.maxKeyLength > text.length
        ? text.length - start
        : hiraganaRomanizer.maxKeyLength;
    final folded = String.fromCharCodes(<int>[
      for (var i = 0; i < window; i++)
        if (covers(text.codeUnitAt(start + i)) &&
            text.codeUnitAt(start + i) != _chouonpu)
          text.codeUnitAt(start + i) - _toHiragana
        else
          text.codeUnitAt(start + i),
    ]);
    return hiraganaRomanizer.consume(folded, 0);
  }
}

const KatakanaRomanizer katakanaRomanizer = KatakanaRomanizer();

// ------------------------------------------------------------------ Korean

/// The nineteen possible openings of a Hangul syllable, in Unicode's order.
///
/// Revised Romanization spellings. ㄹ carries two entries because RR spells it
/// *r* at the front of a syllable and *l* at the back, and somebody romanizing
/// a band name by ear reaches for either — 라 is *ra* to one person and *la* to
/// the next, and both are typed. The twelfth entry is the silent ㅇ, a
/// placeholder for a syllable that opens on its vowel and spells nothing at
/// all.
///
/// The rest are single on purpose. ㄱ is also written *k* in older systems, but
/// offering both here would double the candidate count of every Korean title in
/// a library to catch a spelling almost nobody types, and the cap in
/// [HangulSyllableRomanizer.consume] would then start throwing away the
/// spellings that matter.
const List<List<String>> hangulLeads = <List<String>>[
  <String>['g'],
  <String>['kk'],
  <String>['n'],
  <String>['d'],
  <String>['tt'],
  <String>['r', 'l'],
  <String>['m'],
  <String>['b'],
  <String>['pp'],
  <String>['s'],
  <String>['ss'],
  <String>[''],
  <String>['j'],
  <String>['jj'],
  <String>['ch'],
  <String>['k'],
  <String>['t'],
  <String>['p'],
  <String>['h'],
];

/// The twenty-one vowels, in Unicode's order.
const List<List<String>> hangulVowels = <List<String>>[
  <String>['a'],
  <String>['ae'],
  <String>['ya'],
  <String>['yae'],
  <String>['eo'],
  <String>['e'],
  <String>['yeo'],
  <String>['ye'],
  <String>['o'],
  <String>['wa'],
  <String>['wae'],
  <String>['oe'],
  <String>['yo'],
  <String>['u'],
  <String>['wo'],
  <String>['we'],
  <String>['wi'],
  <String>['yu'],
  <String>['eu'],
  <String>['ui'],
  <String>['i'],
];

/// The twenty-eight possible closings, in Unicode's order. The first entry is
/// "no closing at all", which is why the list is 28 rather than 27.
///
/// RR neutralises most finals — ㅅ, ㅆ, ㅈ, ㅊ, ㅌ and ㅎ all close as *t* —
/// and those are written as the sound rather than as the letter, because a
/// romanization exists to be pronounced and typed rather than to be reversed.
/// ㄹ again carries both, mirroring [hangulLeads].
const List<List<String>> hangulTails = <List<String>>[
  <String>[''],
  <String>['k'],
  <String>['kk'],
  <String>['ks'],
  <String>['n'],
  <String>['nj'],
  <String>['nh'],
  <String>['t'],
  <String>['l', 'r'],
  <String>['lg'],
  <String>['lm'],
  <String>['lb'],
  <String>['ls'],
  <String>['lt'],
  <String>['lp'],
  <String>['lh'],
  <String>['m'],
  <String>['p'],
  <String>['ps'],
  <String>['t'],
  <String>['t'],
  <String>['ng'],
  <String>['t'],
  <String>['t'],
  <String>['k'],
  <String>['t'],
  <String>['p'],
  <String>['t'],
];

/// Hangul syllable blocks, taken apart with the arithmetic Unicode was built
/// around rather than looked up.
///
/// The block from U+AC00 to U+D7A3 is not an arbitrary list. It is exactly
/// `lead * 21 * 28 + vowel * 28 + tail` laid out in order, which means all
/// 11,172 syllables are three small lookups and two divisions. Tabling them
/// individually was the alternative and it is the wrong one twice over: 11,172
/// rows is a file nobody can proofread, and it would encode as data something
/// that is a closed-form rule and therefore cannot be wrong.
class HangulSyllableRomanizer extends ScriptRomanizer {
  const HangulSyllableRomanizer();

  @override
  String get id => 'hangul';

  static const int _base = 0xAC00;
  static const int _last = 0xD7A3;
  static const int _vowelCount = 21;
  static const int _tailCount = 28;

  @override
  bool covers(int rune) => rune >= _base && rune <= _last;

  @override
  RomanizedRun? consume(String text, int start) {
    final rune = text.codeUnitAt(start);
    if (!covers(rune)) return null;

    final index = rune - _base;
    final lead = hangulLeads[index ~/ (_vowelCount * _tailCount)];
    final vowel = hangulVowels[(index ~/ _tailCount) % _vowelCount];
    final tail = hangulTails[index % _tailCount];

    // Three lists crossed, one syllable at a time, and capped — the caps
    // compound down the length of a title, and [transliterations] holds a
    // second one over the whole string for the same reason.
    var candidates = const <String>[''];
    for (final part in <List<String>>[lead, vowel, tail]) {
      candidates = crossJoin(candidates, part, cap: 4);
    }
    return RomanizedRun(1, candidates);
  }
}

const HangulSyllableRomanizer hangulRomanizer = HangulSyllableRomanizer();

// ---------------------------------------------------------------- Cyrillic

/// Cyrillic, deliberately wider than Russian.
///
/// The letters below the Russian block are the ones Ukrainian, Belarusian,
/// Serbian and Macedonian add. They cost five lines and they are the difference
/// between "this app romanizes Cyrillic" and "this app romanizes Russian and
/// silently gives up on a Ukrainian band's name", which is the exact failure
/// the script-agnostic rule exists to prevent.
///
/// Х gets both *kh* and *h*: the first is what a transliteration standard says
/// and the second is what everybody types. Щ gets *shch* and *sch* for the same
/// reason. The hard and soft signs map to the empty string, which is honest —
/// they modify the consonant beside them and spell no sound of their own.
const Map<String, List<String>> cyrillicTable = <String, List<String>>{
  'а': <String>['a'],
  'б': <String>['b'],
  'в': <String>['v'],
  'г': <String>['g'],
  'д': <String>['d'],
  'е': <String>['e'],
  'ё': <String>['yo', 'e'],
  'ж': <String>['zh'],
  'з': <String>['z'],
  'и': <String>['i'],
  'й': <String>['y', 'i'],
  'к': <String>['k'],
  'л': <String>['l'],
  'м': <String>['m'],
  'н': <String>['n'],
  'о': <String>['o'],
  'п': <String>['p'],
  'р': <String>['r'],
  'с': <String>['s'],
  'т': <String>['t'],
  'у': <String>['u'],
  'ф': <String>['f'],
  'х': <String>['kh', 'h'],
  'ц': <String>['ts'],
  'ч': <String>['ch'],
  'ш': <String>['sh'],
  'щ': <String>['shch', 'sch'],
  'ъ': <String>[''],
  'ы': <String>['y'],
  'ь': <String>[''],
  'э': <String>['e'],
  'ю': <String>['yu'],
  'я': <String>['ya'],
  'і': <String>['i'],
  'ї': <String>['yi'],
  'є': <String>['ye'],
  'ґ': <String>['g'],
  'ў': <String>['w', 'u'],
  'ђ': <String>['dj'],
  'ј': <String>['j'],
  'љ': <String>['lj'],
  'њ': <String>['nj'],
  'ћ': <String>['c'],
  'џ': <String>['dz'],
};

const TableRomanizer cyrillicRomanizer = TableRomanizer(
  id: 'cyrillic',
  ranges: <ScriptRange>[ScriptRange(0x0400, 0x04FF)],
  table: cyrillicTable,
  maxKeyLength: 1,
);

// ------------------------------------------------------------------- Greek

/// Greek, monotonic, with the accented vowels written out.
///
/// The accented forms are rows rather than something stripped beforehand
/// because this romanizer is handed raw text and has no business assuming
/// somebody else folded it first — and because they are five lines, which is
/// cheaper than a dependency between two files.
///
/// The digraphs at the top are where Greek stops being a letter-for-letter
/// alphabet: μπ opens a word as *b* and sits inside one as *mp*, ευ is *ev*
/// before a voiced sound and *ef* before an unvoiced one, and no table can tell
/// which without knowing the word. Both are offered rather than one guessed.
const Map<String, List<String>> greekTable = <String, List<String>>{
  'αι': <String>['ai', 'e'],
  'ει': <String>['ei', 'i'],
  'οι': <String>['oi', 'i'],
  'ου': <String>['ou', 'u'],
  'αυ': <String>['av', 'af'],
  'ευ': <String>['ev', 'ef'],
  'ηυ': <String>['iv', 'if'],
  'γγ': <String>['ng'],
  'γκ': <String>['gk', 'g'],
  'γξ': <String>['nx'],
  'γχ': <String>['nch'],
  'μπ': <String>['b', 'mp'],
  'ντ': <String>['d', 'nt'],
  'τσ': <String>['ts'],
  'τζ': <String>['tz'],

  'α': <String>['a'],
  'β': <String>['v', 'b'],
  'γ': <String>['g'],
  'δ': <String>['d'],
  'ε': <String>['e'],
  'ζ': <String>['z'],
  'η': <String>['i', 'e'],
  'θ': <String>['th'],
  'ι': <String>['i'],
  'κ': <String>['k'],
  'λ': <String>['l'],
  'μ': <String>['m'],
  'ν': <String>['n'],
  'ξ': <String>['x'],
  'ο': <String>['o'],
  'π': <String>['p'],
  'ρ': <String>['r'],
  'σ': <String>['s'],
  'ς': <String>['s'],
  'τ': <String>['t'],
  'υ': <String>['y', 'u'],
  'φ': <String>['f', 'ph'],
  'χ': <String>['ch', 'kh'],
  'ψ': <String>['ps'],
  'ω': <String>['o'],

  'ά': <String>['a'],
  'έ': <String>['e'],
  'ή': <String>['i'],
  'ί': <String>['i'],
  'ό': <String>['o'],
  'ύ': <String>['y'],
  'ώ': <String>['o'],
  'ϊ': <String>['i'],
  'ϋ': <String>['y'],
  'ΐ': <String>['i'],
  'ΰ': <String>['y'],
};

const TableRomanizer greekRomanizer = TableRomanizer(
  id: 'greek',
  ranges: <ScriptRange>[ScriptRange(0x0370, 0x03FF)],
  table: greekTable,
);

// ---------------------------------------------------------------- registry

/// Every script this device can romanize without asking anybody.
///
/// Order matters only where two romanizers claim the same code point, which
/// none of these do. Adding a script is adding its table above and its name
/// here; nothing else in the app has to be told.
const List<ScriptRomanizer> scriptRomanizers = <ScriptRomanizer>[
  hiraganaRomanizer,
  katakanaRomanizer,
  hangulRomanizer,
  cyrillicRomanizer,
  greekRomanizer,
];
