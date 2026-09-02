import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/localization/search_text.dart';
import 'package:music_sync/core/models/alternate_names.dart';
import 'package:music_sync/core/models/track.dart';

Track _track({
  String title = 'Song',
  String artist = 'Artist',
  String albumArtist = 'Artist',
  String album = 'Album',
  AlternateNames alternates = AlternateNames.empty,
}) {
  return Track(
    id: 't1',
    hash: 'hash-1',
    title: title,
    artist: artist,
    albumArtist: albumArtist,
    album: album,
    duration: const Duration(minutes: 3),
    format: 'mp3',
    fileSize: 4096,
    dateAdded: DateTime.fromMillisecondsSinceEpoch(1000),
    lastModified: DateTime.fromMillisecondsSinceEpoch(2000),
    alternates: alternates,
  );
}

void main() {
  group('normalizing a name for comparison', () {
    test('two spellings of the same word come out identical', () {
      // Each pair is one thing a person types and one thing a tag holds.
      const pairs = <List<String>>[
        <String>['Björk', 'Bjork'],
        <String>['BLINDING LIGHTS', 'blinding lights'],
        <String>["Don't Stop", 'Dont Stop'],
        <String>['Don’t Stop', "Don't Stop"],
        <String>['Ｄ．Ａ．Ｎ．Ｃ．Ｅ．', 'D.A.N.C.E.'],
        <String>['Simon & Garfunkel', 'Simon and Garfunkel'],
        <String>['Song – Live', 'Song - Live'],
        <String>['Café', 'Cafe'],
        <String>['Straße', 'Strasse'],
        <String>['  spaced   out  ', 'spaced out'],
      ];
      for (final pair in pairs) {
        expect(
          normalizeForSearch(pair[0]),
          normalizeForSearch(pair[1]),
          reason: '${pair[0]} should normalize the same as ${pair[1]}',
        );
      }
    });

    test('the ideographic space is a space', () {
      expect(normalizeForSearch('宇多田　ヒカル'), normalizeForSearch('宇多田 ヒカル'));
    });

    test('half-width katakana folds onto the full-width kana', () {
      // ｶﾞ is two characters half-width and one full-width, and both are the
      // same syllable.
      expect(normalizeForSearch('ｶﾞｯｷｰ'), normalizeForSearch('ガッキー'));
    });

    test('it drops the noise that describes a release', () {
      expect(
        normalizeForSearch('Bohemian Rhapsody (Remastered 2011)'),
        'bohemian rhapsody',
      );
      expect(
        normalizeForSearch('Blinding Lights (Official Music Video)'),
        'blinding lights',
      );
      expect(
        normalizeForSearch('Come Together - 2019 Remaster'),
        'come together',
      );
    });

    test('it keeps the words that describe a different recording', () {
      // A remix is not the studio take and somebody who typed "remix" meant it.
      expect(normalizeForSearch('Levels (Radio Remix)'), 'levels radio remix');
      expect(normalizeForSearch('Layla (Acoustic)'), 'layla acoustic');
      expect(normalizeForSearch('Freebird (Live)'), 'freebird live');
    });

    test('the guest survives, only the marker goes', () {
      expect(
        normalizeForSearch('Stay (feat. Justin Bieber)'),
        normalizeForSearch('Stay ft Justin Bieber'),
      );
      expect(
        normalizeForSearch('Stay (feat. Justin Bieber)'),
        contains('justin bieber'),
      );
    });

    test('it is idempotent', () {
      const messy = 'Björk – Jóga (Official Video) feat. Nobody’s Friend';
      final once = normalizeForSearch(messy);
      expect(normalizeForSearch(once), once);
    });

    test('an empty string stays empty rather than becoming a space', () {
      expect(normalizeForSearch(''), '');
      expect(normalizeForSearch('   '), '');
      expect(normalizeForSearch('!!!'), '');
    });
  });

  group('transliterating', () {
    test('Latin text has nothing to do', () {
      expect(transliterations('Blinding Lights'), isEmpty);
      expect(transliterations('Björk'), isEmpty);
      expect(transliterations(''), isEmpty);
    });

    test('hiragana', () {
      expect(transliterations('こんにちは'), contains('konnichiha'));
      expect(transliterations('さくら'), contains('sakura'));
    });

    test('katakana reads the same syllabary', () {
      expect(transliterations('サクラ'), transliterations('さくら'));
    });

    test('small kana form digraphs rather than two syllables', () {
      // きゃ is *kya*, not *kiya*.
      expect(transliterations('きゃく'), contains('kyaku'));
      expect(transliterations('きゃく'), isNot(contains('kiyaku')));
    });

    test('the sokuon doubles the consonant after it', () {
      expect(transliterations('がっき'), contains('gakki'));
      // And *chi* doubles to *tchi*, the way Hepburn writes it.
      expect(transliterations('まっちゃ'), contains('matcha'));
    });

    test('the long vowel mark stretches the vowel before it', () {
      expect(transliterations('ラーメン'), contains('raamen'));
      expect(transliterations('コーヒー'), contains('koohii'));
    });

    test('a script with two accepted romanizations offers both', () {
      // し is *shi* in Hepburn and *si* in Kunrei-shiki; both are taught.
      final shi = transliterations('し');
      expect(shi, containsAll(<String>['shi', 'si']));

      // づ is *zu* to a listener and *du* to somebody typing on an IME.
      final zu = transliterations('づ');
      expect(zu, containsAll(<String>['zu', 'du']));
    });

    test('the most conventional spelling comes first', () {
      expect(transliterations('し').first, 'shi');
      expect(transliterations('つ').first, 'tsu');
    });

    test('Hangul, taken apart rather than looked up', () {
      // 한 = ㅎ + ㅏ + ㄴ, 글 = ㄱ + ㅡ + ㄹ.
      expect(transliterations('한글'), contains('hangeul'));
      expect(transliterations('안녕'), contains('annyeong'));
      // A syllable with no closing consonant.
      expect(transliterations('가'), contains('ga'));
      // The last syllable of the block, so the arithmetic is exercised at both
      // ends rather than only near U+AC00.
      expect(transliterations('힣'), contains('hit'));
    });

    test('Hangul offers both readings of the one ambiguous letter', () {
      expect(transliterations('라'), containsAll(<String>['ra', 'la']));
    });

    test('Cyrillic', () {
      expect(transliterations('Король'), contains('korol'));
      expect(transliterations('Спасибо'), contains('spasibo'));
      // Х is *kh* to a standard and *h* to everybody else.
      expect(
        transliterations('хорошо'),
        containsAll(<String>['khorosho', 'horosho']),
      );
    });

    test('Greek', () {
      expect(transliterations('Ελλάδα'), contains('ellada'));
      // μπ opens a word as *b* and sits inside one as *mp*; both are offered.
      expect(transliterations('μπαμ'), containsAll(<String>['bam', 'mpam']));
    });

    test('digits and Latin inside a title pass through', () {
      expect(transliterations('メタル 2000'), contains('metaru 2000'));
    });

    test('kanji yields nothing at all', () {
      // The rule this whole layer is built around: a Han character spells a
      // meaning rather than a sound, so there is no table that can read it, and
      // a half-romanized `夜ni駆keru` would be worse than silence.
      expect(transliterations('夜に駆ける'), isEmpty);
      expect(transliterations('宇多田ヒカル'), isEmpty);
      expect(transliterations('音楽'), isEmpty);
    });

    test('an unhandled script yields nothing rather than a guess', () {
      // No table for Arabic or Thai today. Adding one is adding a table; until
      // then the honest answer is nothing.
      expect(transliterations('موسيقى'), isEmpty);
      expect(transliterations('เพลง'), isEmpty);
    });

    test('the candidate list is capped', () {
      // Six contested kana in a row would be 64 spellings uncapped.
      expect(transliterations('しじちつづふ').length, lessThanOrEqualTo(8));
    });
  });

  group('what a query can match', () {
    test('it holds every canonical field', () {
      final names = searchableNames(
        _track(
          title: 'Blinding Lights',
          artist: 'The Weeknd',
          albumArtist: 'The Weeknd',
          album: 'After Hours',
        ),
      );
      expect(
        names,
        containsAll(<String>['blinding lights', 'the weeknd', 'after hours']),
      );
    });

    test('it holds the romanization of a name that has one', () {
      final names = searchableNames(_track(title: 'さくら'));
      expect(names, containsAll(<String>['さくら', 'sakura']));
    });

    test('it holds the alternate names without asking a preference', () {
      // A translation is findable whether or not anybody has chosen to see it.
      final names = searchableNames(
        _track(
          title: '夜に駆ける',
          alternates: const AlternateNames(
            romanizedTitle: 'Yoru ni Kakeru',
            translatedTitle: 'Racing into the Night',
          ),
        ),
      );
      expect(
        names,
        containsAll(<String>[
          '夜に駆ける',
          'yoru ni kakeru',
          'racing into the night',
        ]),
      );
    });

    test('a name that reduces to nothing is left out', () {
      expect(searchableNames(_track(title: '???')), isNot(contains('')));
    });
  });

  group('deciding whether to ask a translator at all', () {
    test('Latin text needs nobody', () {
      expect(isLatinScript('Blinding Lights'), isTrue);
      expect(isLatinScript('Björk — Jóga (2 of 3)'), isTrue);
      // Full-width Latin is Latin once folded, which is the point of folding it.
      expect(isLatinScript('ＤＡＮＣＥ'), isTrue);
    });

    test('anything else does', () {
      expect(isLatinScript('夜に駆ける'), isFalse);
      expect(isLatinScript('한글'), isFalse);
      expect(isLatinScript('Король'), isFalse);
      expect(isLatinScript('Ελλάδα'), isFalse);
    });
  });
}
