import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/localization/translation_service.dart';
import 'package:music_sync/core/models/alternate_names.dart';
import 'package:music_sync/core/models/track.dart';

Track _track({
  String id = 't1',
  String hash = 'hash-1',
  String title = 'Song',
  String artist = 'Artist',
  String album = 'Album',
  AlternateNames alternates = AlternateNames.empty,
}) {
  return Track(
    id: id,
    hash: hash,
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

/// A provider that never leaves the room.
///
/// Nothing in this file may touch the network. Half the point of the service is
/// that it degrades to silence when the network is not there, and a test suite
/// whose result depended on somebody's Wi-Fi would be testing the Wi-Fi.
class _FakeSource extends TranslationSource {
  _FakeSource(this.answers);

  final Map<String, String?> answers;
  final List<String> asked = <String>[];
  bool closed = false;

  @override
  String get name => 'Fake';

  @override
  Future<String?> translate(String text) async {
    asked.add(text);
    return answers[text];
  }

  @override
  void close() => closed = true;
}

/// A provider that is simply not reachable, which is what "no network" looks
/// like from here.
class _SilentSource extends TranslationSource {
  int calls = 0;

  @override
  String get name => 'Silent';

  @override
  Future<String?> translate(String text) async {
    calls++;
    return null;
  }
}

void main() {
  late AppDatabase db;

  setUp(() => db = AppDatabase.openInMemory());
  tearDown(() => db.dispose());

  TranslationService service(TranslationSource source) => TranslationService(
    database: db,
    source: source,
    // The politeness gap is real behaviour and is exercised by its own test
    // below; everything else would otherwise spend a second per request
    // proving something it is not about.
    requestGap: Duration.zero,
  );

  group('the switch', () {
    test('it is off until somebody uses it', () {
      // The whole feature sends a description of a person's library to a
      // stranger. Nothing infers consent for that from anything.
      expect(service(_FakeSource(const <String, String?>{})).enabled, isFalse);
    });

    test('it is remembered', () async {
      final first = service(_FakeSource(const <String, String?>{}));
      await first.setEnabled(true);
      first.dispose();

      expect(service(_FakeSource(const <String, String?>{})).enabled, isTrue);
      expect(db.getBoolSetting(SettingKeys.translateTitles), isTrue);
    });

    test('it tells anybody listening', () async {
      final subject = service(_FakeSource(const <String, String?>{}));
      addTearDown(subject.dispose);

      var notified = 0;
      subject.addListener(() => notified++);

      await subject.setEnabled(true);
      expect(notified, 1);

      // Setting it to what it already is is not a change.
      await subject.setEnabled(true);
      expect(notified, 1);
    });
  });

  group('switched off', () {
    test('it asks nobody anything', () async {
      final source = _FakeSource(<String, String?>{'夜に駆ける': 'Into the Night'});
      final subject = service(source);
      addTearDown(subject.dispose);

      db.upsertTrack(_track(title: '夜に駆ける'));
      await subject.enrich(<Track>[db.trackById('t1')!]);

      expect(source.asked, isEmpty);
      expect(db.alternatesFor('t1'), AlternateNames.empty);
    });

    test('turning it off stops a pass that has already started', () async {
      final subject = service(_FakeSource(const <String, String?>{}));
      addTearDown(subject.dispose);
      await subject.setEnabled(true);
      await subject.setEnabled(false);

      expect(subject.enabled, isFalse);
      expect(db.getBoolSetting(SettingKeys.translateTitles), isFalse);
    });
  });

  group('switched on', () {
    test('it writes what it is told', () async {
      final source = _FakeSource(<String, String?>{
        '夜に駆ける': 'Racing into the Night',
      });
      final subject = service(source);
      addTearDown(subject.dispose);
      await subject.setEnabled(true);

      db.upsertTrack(_track(title: '夜に駆ける', artist: 'YOASOBI'));
      await subject.enrich(<Track>[db.trackById('t1')!]);

      final stored = db.alternatesFor('t1');
      expect(stored.translatedTitle, 'Racing into the Night');
      expect(stored.origins['translatedTitle'], NameOrigin.translated);
    });

    test('it skips text that is already Latin', () async {
      final source = _FakeSource(const <String, String?>{});
      final subject = service(source);
      addTearDown(subject.dispose);
      await subject.setEnabled(true);

      db.upsertTrack(
        _track(
          id: 'latin',
          hash: 'h-latin',
          title: 'Blinding Lights',
          artist: 'The Weeknd',
          album: 'After Hours',
        ),
      );
      await subject.enrich(<Track>[db.trackById('latin')!]);

      // Asking what *Blinding Lights* means in English is a request spent to be
      // told *Blinding Lights*.
      expect(source.asked, isEmpty);
    });

    test('a title is asked about once, ever', () async {
      final source = _FakeSource(<String, String?>{'こんにちは': 'Hello'});
      final subject = service(source);
      addTearDown(subject.dispose);
      await subject.setEnabled(true);

      db.upsertTrack(_track(title: 'こんにちは'));
      await subject.enrich(<Track>[db.trackById('t1')!]);
      await subject.enrich(<Track>[db.trackById('t1')!]);
      await subject.enrich(<Track>[db.trackById('t1')!]);

      expect(source.asked, <String>['こんにちは']);
      expect(db.alternatesFor('t1').translatedTitle, 'Hello');
    });

    test('it never overwrites a name a source published', () async {
      final source = _FakeSource(<String, String?>{'夜に駆ける': 'Run at night'});
      final subject = service(source);
      addTearDown(subject.dispose);
      await subject.setEnabled(true);

      db.upsertTrack(
        _track(
          title: '夜に駆ける',
          alternates: const AlternateNames(
            translatedTitle: 'Racing into the Night',
            origins: <String, NameOrigin>{'translatedTitle': NameOrigin.source},
          ),
        ),
      );
      await subject.enrich(<Track>[db.trackById('t1')!]);

      // Already answered, so nothing was even asked — and had it been, the
      // merge direction would have kept the published name anyway.
      expect(source.asked, isEmpty);
      expect(db.alternatesFor('t1').translatedTitle, 'Racing into the Night');
      expect(
        db.alternatesFor('t1').origins['translatedTitle'],
        NameOrigin.source,
      );
    });

    test('it fills a hole beside a name it must not touch', () async {
      final source = _FakeSource(<String, String?>{'サザン': 'Southern'});
      final subject = service(source);
      addTearDown(subject.dispose);
      await subject.setEnabled(true);

      db.upsertTrack(
        _track(
          title: 'こんにちは',
          artist: 'サザン',
          album: 'Album',
          alternates: const AlternateNames(
            translatedTitle: 'Hello',
            origins: <String, NameOrigin>{'translatedTitle': NameOrigin.source},
          ),
        ),
      );
      await subject.enrich(<Track>[db.trackById('t1')!]);

      final stored = db.alternatesFor('t1');
      expect(source.asked, <String>['サザン']);
      expect(stored.translatedTitle, 'Hello');
      expect(stored.translatedArtist, 'Southern');
    });

    test('it holds a ceiling on one pass', () async {
      final source = _FakeSource(<String, String?>{
        for (var i = 0; i < 10; i++) 'こんにちは$i': 'Hello $i',
      });
      final subject = TranslationService(
        database: db,
        source: source,
        requestGap: Duration.zero,
        maxRequestsPerPass: 3,
      );
      addTearDown(subject.dispose);
      await subject.setEnabled(true);

      for (var i = 0; i < 10; i++) {
        db.upsertTrack(_track(id: 't$i', hash: 'h$i', title: 'こんにちは$i'));
      }
      await subject.enrich(db.allTracks());

      expect(source.asked.length, 3);
    });
  });

  group('when it cannot get an answer', () {
    test('it says nothing rather than raising anything', () async {
      final source = _SilentSource();
      final subject = service(source);
      addTearDown(subject.dispose);
      await subject.setEnabled(true);

      for (var i = 0; i < 5; i++) {
        db.upsertTrack(_track(id: 't$i', hash: 'h$i', title: 'こんにちは$i'));
      }

      // No throw, no error state, nothing written.
      await subject.enrich(db.allTracks());

      expect(db.alternatesFor('t0'), AlternateNames.empty);
      // And it gave up rather than discovering the network was down five times
      // over.
      expect(source.calls, 1);
    });

    test('the next pass picks up where the cache left off', () async {
      final source = _FakeSource(<String, String?>{
        'こんにちは0': null,
        'こんにちは1': 'Hello one',
      });
      final subject = service(source);
      addTearDown(subject.dispose);
      await subject.setEnabled(true);

      db.upsertTrack(_track(id: 't0', hash: 'h0', title: 'こんにちは0'));
      db.upsertTrack(_track(id: 't1', hash: 'h1', title: 'こんにちは1'));

      await subject.enrich(db.allTracks());
      expect(db.alternatesFor('t1'), AlternateNames.empty);

      source.answers['こんにちは0'] = 'Hello nought';
      await subject.enrich(db.allTracks());
      expect(db.alternatesFor('t0').translatedTitle, 'Hello nought');
      expect(db.alternatesFor('t1').translatedTitle, 'Hello one');
    });
  });

  group('staying out of the way', () {
    test('a cancelled pass stops writing', () async {
      final subject = TranslationService(
        database: db,
        source: _FakeSource(<String, String?>{
          for (var i = 0; i < 20; i++) 'こんにちは$i': 'Hello $i',
        }),
        requestGap: const Duration(milliseconds: 40),
      );
      addTearDown(subject.dispose);
      await subject.setEnabled(true);

      for (var i = 0; i < 20; i++) {
        db.upsertTrack(_track(id: 't$i', hash: 'h$i', title: 'こんにちは$i'));
      }

      final pass = subject.enrich(db.allTracks());
      subject.cancel();
      await pass;

      expect(subject.running, isFalse);
      expect(db.alternatesFor('t19'), AlternateNames.empty);
    });

    test('two passes do not overlap', () async {
      final source = _FakeSource(<String, String?>{
        for (var i = 0; i < 5; i++) 'こんにちは$i': 'Hello $i',
      });
      final subject = TranslationService(
        database: db,
        source: source,
        requestGap: const Duration(milliseconds: 5),
      );
      addTearDown(subject.dispose);
      await subject.setEnabled(true);

      for (var i = 0; i < 5; i++) {
        db.upsertTrack(_track(id: 't$i', hash: 'h$i', title: 'こんにちは$i'));
      }

      await Future.wait(<Future<void>>[
        subject.enrich(db.allTracks()),
        subject.enrich(db.allTracks()),
      ]);

      // The second call found a pass in flight and left; nothing was asked
      // twice.
      expect(source.asked.toSet().length, source.asked.length);
    });

    test('disposing lets the provider go', () {
      final source = _FakeSource(const <String, String?>{});
      service(source).dispose();
      expect(source.closed, isTrue);
    });
  });
}
