import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/localization/title_display.dart';
import 'package:music_sync/core/models/alternate_names.dart';
import 'package:music_sync/core/models/track.dart';

Track _track({
  String title = 'Song',
  String artist = 'Artist',
  String album = 'Album',
  AlternateNames alternates = AlternateNames.empty,
}) {
  return Track(
    id: 't1',
    hash: 'hash-1',
    title: title,
    artist: artist,
    albumArtist: artist,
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
  final japanese = _track(
    title: '夜に駆ける',
    artist: 'YOASOBI',
    album: 'THE BOOK',
    alternates: const AlternateNames(
      romanizedTitle: 'Yoru ni Kakeru',
      translatedTitle: 'Racing into the Night',
    ),
  );

  group('choosing which name to show', () {
    test('original is the name the record carries', () {
      expect(displayTitle(japanese, TitleDisplay.original), '夜に駆ける');
    });

    test('translated is the translation when there is one', () {
      expect(
        displayTitle(japanese, TitleDisplay.translated),
        'Racing into the Night',
      );
    });

    test('both puts the original first, on two lines', () {
      expect(
        displayTitle(japanese, TitleDisplay.both),
        '夜に駆ける\nRacing into the Night',
      );
    });

    test('a romanization stands in when there is no translation', () {
      final romanizedOnly = _track(
        title: '夜に駆ける',
        alternates: const AlternateNames(romanizedTitle: 'Yoru ni Kakeru'),
      );
      expect(
        displayTitle(romanizedOnly, TitleDisplay.translated),
        'Yoru ni Kakeru',
      );
      expect(
        displayTitle(romanizedOnly, TitleDisplay.both),
        '夜に駆ける\nYoru ni Kakeru',
      );
    });
  });

  group('falling back', () {
    final english = _track(title: 'Blinding Lights', artist: 'The Weeknd');

    test(
      'every mode answers with the canonical name when there is no other',
      () {
        for (final mode in TitleDisplay.values) {
          expect(displayTitle(english, mode), 'Blinding Lights');
          expect(displayArtist(english, mode), 'The Weeknd');
          expect(displayAlbum(english, mode), 'Album');
        }
      },
    );

    test('never an empty string and never a placeholder', () {
      for (final mode in TitleDisplay.values) {
        expect(displayTitle(english, mode), isNotEmpty);
        expect(
          displayTitle(english, mode).toLowerCase(),
          isNot(contains('translation')),
        );
      }
    });

    test('both does not print the same name twice', () {
      // A source that publishes a "translation" identical to the original.
      final redundant = _track(
        title: 'Portishead',
        alternates: const AlternateNames(translatedTitle: 'Portishead'),
      );
      expect(displayTitle(redundant, TitleDisplay.both), 'Portishead');
    });

    test('a blank alternate is not an alternate', () {
      final blank = _track(
        title: 'Song',
        alternates: const AlternateNames(translatedTitle: '   '),
      );
      expect(displayTitle(blank, TitleDisplay.translated), 'Song');
      expect(displayTitle(blank, TitleDisplay.both), 'Song');
    });
  });

  group('the three fields are independent', () {
    test('a translated title does not translate the artist', () {
      // Only the title had an alternate; the artist keeps its own name.
      expect(displayArtist(japanese, TitleDisplay.translated), 'YOASOBI');
      expect(displayAlbum(japanese, TitleDisplay.both), 'THE BOOK');
    });

    test('each field reads its own pair', () {
      final all = _track(
        title: 'こんにちは',
        artist: 'サザン',
        album: 'アルバム',
        alternates: const AlternateNames(
          translatedTitle: 'Hello',
          romanizedArtist: 'Southern',
          translatedAlbum: 'Album',
        ),
      );
      expect(displayTitle(all, TitleDisplay.translated), 'Hello');
      expect(displayArtist(all, TitleDisplay.translated), 'Southern');
      expect(displayAlbum(all, TitleDisplay.translated), 'Album');
    });
  });
}
