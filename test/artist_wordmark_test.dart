@Timeout(Duration(minutes: 2))
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/metadata/musicbrainz.dart';
import 'package:music_sync/core/models/artist_logo.dart';
import 'package:music_sync/core/services/app_paths.dart';
import 'package:music_sync/core/wordmarks/artist_logo_source.dart';
import 'package:music_sync/core/wordmarks/artist_wordmarks.dart';
import 'package:music_sync/core/wordmarks/audiodb_logo_source.dart';
import 'package:music_sync/core/wordmarks/wordmark_match.dart';
import 'package:path/path.dart' as p;

/// Artist wordmarks: the name-matching guard, the two clients that feed it,
/// and the cache that stops either of them being asked twice.
///
/// The guard is the part worth the most attention. SimpMusic, which is where
/// this feature comes from, takes MusicBrainz's top-scoring artist and draws
/// whatever logo comes back — and for an act named after a common word that
/// is somebody else's brand mark at poster size, presented as the title of the
/// page. The tests below say in three lines what the guard is for: a name has
/// to match, a score has to be high, and neither one alone is enough.
void main() {
  group('deciding whether a MusicBrainz result is the right artist', () {
    ArtistMatch match(String name, int score, {String id = 'mbid-1'}) =>
        ArtistMatch(id: id, name: name, score: score);

    test('an exact match is accepted', () {
      expect(pickArtistMbid('Radiohead', [match('Radiohead', 100)]), 'mbid-1');
    });

    test('case and diacritics are not a difference', () {
      expect(pickArtistMbid('bjork', [match('Björk', 100)]), 'mbid-1');
      expect(pickArtistMbid('SIGUR RÓS', [match('Sigur Ros', 97)]), 'mbid-1');
      // Punctuation and the two spellings of "and" fold together, which is
      // what `normalizeArtistForMatching` is for.
      expect(
        pickArtistMbid('Tyler, The Creator', [match('Tyler the Creator', 95)]),
        'mbid-1',
      );
      expect(
        pickArtistMbid('Sultan + Shepard', [match('Sultan & Shepard', 100)]),
        'mbid-1',
      );
    });

    test('a differently named result is refused however confident', () {
      // The failure this guard exists for. The index is certain, because this
      // really is the best match in the database for the string "Alaska" —
      // it is simply not the artist whose songs are in this library.
      expect(
        pickArtistMbid('Alaska', [match('Alaska y Dinarama', 100)]),
        isNull,
      );
    });

    test('a low-scoring result is refused however well named', () {
      expect(pickArtistMbid('Radiohead', [match('Radiohead', 62)]), isNull);
    });

    test('the first candidate clearing both bars wins', () {
      expect(
        pickArtistMbid('Bloom', [
          match('Bloom Twins', 100, id: 'wrong-name'),
          match('bloom', 55, id: 'low-score'),
          match('Bloom', 96, id: 'right'),
        ]),
        'right',
      );
    });

    test('nothing to match against is nothing, not a crash', () {
      expect(pickArtistMbid('Radiohead', const []), isNull);
      expect(pickArtistMbid('', [match('Radiohead', 100)]), isNull);
      expect(pickArtistMbid('   ', [match('Radiohead', 100)]), isNull);
      // A result with no id cannot be a join key, whatever it is called.
      expect(
        pickArtistMbid('Radiohead', [match('Radiohead', 100, id: '')]),
        isNull,
      );
    });
  });

  group('reading what the two services send back', () {
    late HttpServer fake;
    late List<Uri> asked;

    setUp(() async {
      asked = [];
      fake = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      fake.listen((request) async {
        asked.add(request.uri);
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          request.uri.path.contains('artist-mb') ? _audioDbJson : _artistJson,
        );
        await request.response.close();
      });
    });

    tearDown(() async => fake.close(force: true));

    test('a MusicBrainz artist search becomes candidates', () async {
      final client = MusicBrainzClient(
        base: Uri.parse('http://127.0.0.1:${fake.port}/ws/2/'),
      );
      addTearDown(client.close);

      final matches = await client.searchArtists(name: 'Sigur Rós');

      expect(matches, hasLength(2));
      expect(matches.first.id, 'f4a31f0a-51dd-4fa7-986d-3095c40c5ed9');
      expect(matches.first.name, 'Sigur Rós');
      expect(matches.first.score, 100);
      expect(asked.single.queryParameters['query'], contains('Sigur'));
    });

    test('a placeholder name is never sent to MusicBrainz at all', () async {
      final client = MusicBrainzClient(
        base: Uri.parse('http://127.0.0.1:${fake.port}/ws/2/'),
      );
      addTearDown(client.close);

      expect(await client.searchArtists(name: 'Unknown artist'), isEmpty);
      expect(await client.searchArtists(name: '  '), isEmpty);
      expect(asked, isEmpty);
    });

    test('TheAudioDB answers with the wordmark it holds', () async {
      final source = AudioDbLogoSource(
        base: Uri.parse('http://127.0.0.1:${fake.port}/api/v1/json/'),
      );
      addTearDown(source.close);

      final logo = await source.logoFor(mbid: 'f4a31f0a');

      expect(logo, Uri.parse('https://example.test/logo.png'));
      expect(asked.single.queryParameters['i'], 'f4a31f0a');
    });

    test('no artist and no logo are both a plain null', () async {
      final quiet = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      var body = '{"artists":null}';
      quiet.listen((request) async {
        request.response.headers.contentType = ContentType.json;
        request.response.write(body);
        await request.response.close();
      });
      addTearDown(() => quiet.close(force: true));

      final source = AudioDbLogoSource(
        base: Uri.parse('http://127.0.0.1:${quiet.port}/api/v1/json/'),
      );
      addTearDown(source.close);

      expect(await source.logoFor(mbid: 'nobody'), isNull);

      // An artist who exists but has no wordmark — the ordinary case, and
      // the one the negative cache is built for.
      body = '{"artists":[{"strArtist":"Someone","strArtistLogo":null}]}';
      expect(await source.logoFor(mbid: 'someone'), isNull);

      // Something that is not a URL is not a wordmark either.
      body = '{"artists":[{"strArtistLogo":"javascript:alert(1)"}]}';
      expect(await source.logoFor(mbid: 'hostile'), isNull);
    });
  });

  group('what gets cached, and what stops being asked', () {
    late Directory sandbox;
    late AppPaths paths;
    late AppDatabase db;
    late HttpServer musicBrainz;
    late HttpServer images;
    late int musicBrainzCalls;
    late int imageCalls;
    late String artistJson;

    /// Stands in for a wordmark: a PNG magic number and some noise, so the
    /// bytes that landed can be told apart from bytes that did not.
    final wordmark = <int>[
      0x89,
      0x50,
      0x4E,
      0x47,
      0x0D,
      0x0A,
      0x1A,
      0x0A,
      ...List<int>.generate(512, (i) => (i * 7) & 0xff),
    ];

    setUp(() async {
      sandbox = Directory.systemTemp.createTempSync('musicsync_wordmark_');
      paths = await AppPaths.forRoot(Directory(p.join(sandbox.path, 'device')));
      db = AppDatabase.open(paths.databaseFile);

      musicBrainzCalls = 0;
      artistJson = _artistJson;
      musicBrainz = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      musicBrainz.listen((request) async {
        musicBrainzCalls++;
        request.response.headers.contentType = ContentType.json;
        request.response.write(artistJson);
        await request.response.close();
      });

      imageCalls = 0;
      images = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      images.listen((request) async {
        imageCalls++;
        request.response.headers.contentType = ContentType('image', 'png');
        request.response.add(wordmark);
        await request.response.close();
      });

      // Every test in this group is about what a *permitted* lookup does.
      // The switch is off by default — see `SettingKeys.artistWordmarks` —
      // and the group below this one is the one that says what off means.
      db.setBoolSetting(SettingKeys.artistWordmarks, true);
    });

    tearDown(() async {
      db.dispose();
      await musicBrainz.close(force: true);
      await images.close(force: true);
      sandbox.deleteSync(recursive: true);
    });

    ArtistWordmarks build(
      ArtistLogoSource source, {
      List<NamedArtistLogoSource> named = const <NamedArtistLogoSource>[],
    }) => ArtistWordmarks(
      database: db,
      paths: paths,
      musicBrainz: MusicBrainzClient(
        base: Uri.parse('http://127.0.0.1:${musicBrainz.port}/ws/2/'),
      ),
      source: source,
      // Empty unless a test says otherwise. The default is a live Apple
      // Music source, and a test suite that reached the network would be
      // testing Apple's uptime rather than this class.
      namedSources: named,
    );

    test('a name-keyed source answers without asking MusicBrainz', () async {
      // The whole reason the named sources are tried first: a hit here costs
      // no MusicBrainz search at all, so the artist's name never reaches a
      // donated server.
      final named = _FakeNamedLogoSource(
        ArtistLogoAsset(
          url: Uri.parse('http://127.0.0.1:${images.port}/logo.png'),
          backgroundColor: '99331a',
        ),
      );
      final fallback = _FakeLogoSource(
        Uri.parse('http://127.0.0.1:${images.port}/logo.png'),
      );
      final wordmarks = build(fallback, named: [named]);
      addTearDown(wordmarks.close);

      final path = await wordmarks.wordmarkFor(
        artistKey: 'sigur rós',
        name: 'Sigur Rós',
      );

      expect(path, isNotNull);
      expect(File(path!).readAsBytesSync(), wordmark);
      expect(named.asked, ['Sigur Rós']);
      // The MBID-keyed source was never reached, which is the point.
      expect(fallback.asked, isEmpty);

      final row = db.artistLogo('sigur rós')!;
      expect(row.hasLogo, isTrue);
      expect(row.source, 'fake_named');
      expect(row.backgroundColor, '99331a');
      // Nothing resolved an MBID, so none is recorded — a row that claimed
      // one would be inventing a fact nobody looked up.
      expect(row.mbid, isNull);
      expect(wordmarks.cachedBackgroundColorFor('sigur rós'), '99331a');
    });

    test('a name-keyed miss falls through to the MBID path', () async {
      final named = _FakeNamedLogoSource(null);
      final fallback = _FakeLogoSource(
        Uri.parse('http://127.0.0.1:${images.port}/logo.png'),
      );
      final wordmarks = build(fallback, named: [named]);
      addTearDown(wordmarks.close);

      final path = await wordmarks.wordmarkFor(
        artistKey: 'sigur rós',
        name: 'Sigur Rós',
      );

      expect(path, isNotNull);
      expect(named.asked, ['Sigur Rós']);
      expect(fallback.asked, ['f4a31f0a-51dd-4fa7-986d-3095c40c5ed9']);

      final row = db.artistLogo('sigur rós')!;
      expect(row.source, 'fake');
      // TheAudioDB says nothing about a background colour, and a made-up one
      // would be worse than none.
      expect(row.backgroundColor, isNull);
    });

    test('a negative row records that every source was asked', () async {
      final named = _FakeNamedLogoSource(null);
      final wordmarks = build(_FakeLogoSource(null), named: [named]);
      addTearDown(wordmarks.close);

      expect(
        await wordmarks.wordmarkFor(artistKey: 'sigur rós', name: 'Sigur Rós'),
        isNull,
      );

      final row = db.artistLogo('sigur rós')!;
      expect(row.hasLogo, isFalse);
      // Not either source's own id: the row records that the whole configured
      // set came up empty, and naming only the last would read as though the
      // others had not run.
      expect(row.source, 'asked');
      expect(wordmarks.cachedBackgroundColorFor('sigur rós'), isNull);
    });

    test('a resolved wordmark lands on disk and in the row', () async {
      final source = _FakeLogoSource(
        Uri.parse('http://127.0.0.1:${images.port}/logo.png'),
      );
      final wordmarks = build(source);
      addTearDown(wordmarks.close);

      final path = await wordmarks.wordmarkFor(
        artistKey: 'sigur rós',
        name: 'Sigur Rós',
      );

      expect(path, isNotNull);
      expect(File(path!).readAsBytesSync(), wordmark);

      // The MBID was the only thing taken from MusicBrainz, and it is what
      // reached the logo source.
      expect(source.asked, ['f4a31f0a-51dd-4fa7-986d-3095c40c5ed9']);

      final row = db.artistLogo('sigur rós')!;
      expect(row.hasLogo, isTrue);
      expect(row.mbid, 'f4a31f0a-51dd-4fa7-986d-3095c40c5ed9');
      expect(row.logoPath, path);
    });

    test(
      'a second visit answers from the row without asking anybody',
      () async {
        final source = _FakeLogoSource(
          Uri.parse('http://127.0.0.1:${images.port}/logo.png'),
        );
        final wordmarks = build(source);
        addTearDown(wordmarks.close);

        final first = await wordmarks.wordmarkFor(
          artistKey: 'sigur rós',
          name: 'Sigur Rós',
        );
        final second = await wordmarks.wordmarkFor(
          artistKey: 'sigur rós',
          name: 'Sigur Rós',
        );

        expect(second, first);
        expect(musicBrainzCalls, 1);
        expect(source.asked, hasLength(1));
        // And it is available synchronously, so the header paints the mark on
        // its first frame rather than the name and then the mark.
        expect(wordmarks.cachedWordmarkFor('sigur rós'), first);
      },
    );

    test('an artist with no wordmark is asked about exactly once', () async {
      final source = _FakeLogoSource(null);
      final wordmarks = build(source);
      addTearDown(wordmarks.close);

      expect(
        await wordmarks.wordmarkFor(artistKey: 'sigur rós', name: 'Sigur Rós'),
        isNull,
      );
      expect(
        await wordmarks.wordmarkFor(artistKey: 'sigur rós', name: 'Sigur Rós'),
        isNull,
      );

      // The negative marker: a row that exists and says there is no logo.
      // Without it this is two round trips per page open, forever.
      final row = db.artistLogo('sigur rós');
      expect(row, isA<ArtistLogo>());
      expect(row!.hasLogo, isFalse);
      expect(row.mbid, 'f4a31f0a-51dd-4fa7-986d-3095c40c5ed9');
      expect(musicBrainzCalls, 1);
      expect(source.asked, hasLength(1));
    });

    test('a name that does not match is remembered as a miss too', () async {
      // The guard refuses this — the index is confident and the name is
      // somebody else's — and the refusal is cached like any other miss, so
      // the wrong logo is never fetched and the right question is never
      // asked twice.
      artistJson = _mismatchedArtistJson;
      final source = _FakeLogoSource(
        Uri.parse('http://127.0.0.1:${images.port}/logo.png'),
      );
      final wordmarks = build(source);
      addTearDown(wordmarks.close);

      expect(
        await wordmarks.wordmarkFor(artistKey: 'alaska', name: 'Alaska'),
        isNull,
      );
      expect(
        await wordmarks.wordmarkFor(artistKey: 'alaska', name: 'Alaska'),
        isNull,
      );

      expect(source.asked, isEmpty);
      expect(musicBrainzCalls, 1);
      expect(db.artistLogo('alaska')!.mbid, isNull);
    });

    test('two callers at once share one lookup', () async {
      final source = _FakeLogoSource(
        Uri.parse('http://127.0.0.1:${images.port}/logo.png'),
      );
      final wordmarks = build(source);
      addTearDown(wordmarks.close);

      final results = await Future.wait([
        wordmarks.wordmarkFor(artistKey: 'sigur rós', name: 'Sigur Rós'),
        wordmarks.wordmarkFor(artistKey: 'sigur rós', name: 'Sigur Rós'),
      ]);

      expect(results.first, results.last);
      expect(musicBrainzCalls, 1);
      expect(source.asked, hasLength(1));
    });

    test(
      'a lost file is re-fetched without re-running either lookup',
      () async {
        final source = _FakeLogoSource(
          Uri.parse('http://127.0.0.1:${images.port}/logo.png'),
        );
        final wordmarks = build(source);
        addTearDown(wordmarks.close);

        final path = await wordmarks.wordmarkFor(
          artistKey: 'sigur rós',
          name: 'Sigur Rós',
        );
        File(path!).deleteSync();

        final again = await wordmarks.wordmarkFor(
          artistKey: 'sigur rós',
          name: 'Sigur Rós',
        );

        expect(again, path);
        expect(File(again!).existsSync(), isTrue);
        expect(musicBrainzCalls, 1);
        expect(source.asked, hasLength(1));
      },
    );

    group('and what consent gates', () {
      test('with the switch off nothing is asked of anybody', () async {
        db.setBoolSetting(SettingKeys.artistWordmarks, false);

        final source = _FakeLogoSource(
          Uri.parse('http://127.0.0.1:${images.port}/logo.png'),
        );
        final wordmarks = build(source);
        addTearDown(wordmarks.close);

        expect(
          await wordmarks.wordmarkFor(
            artistKey: 'sigur rós',
            name: 'Sigur Rós',
          ),
          isNull,
        );

        // The assertion that matters, and the reason it is counted at the
        // server rather than read off the return value: a gate that only
        // suppressed the answer would look identical from here while the
        // name had already left the device.
        expect(musicBrainzCalls, 0);
        expect(imageCalls, 0);
        expect(source.asked, isEmpty);

        // And nothing was written down either — a refusal is not a cached
        // "this artist has no wordmark", or turning the switch back on would
        // find a negative answer nobody ever looked for.
        expect(db.artistLogo('sigur rós'), isNull);
      });

      test('a wordmark already on this disk still draws with it off', () async {
        final source = _FakeLogoSource(
          Uri.parse('http://127.0.0.1:${images.port}/logo.png'),
        );
        final wordmarks = build(source);
        addTearDown(wordmarks.close);

        final path = await wordmarks.wordmarkFor(
          artistKey: 'sigur rós',
          name: 'Sigur Rós',
        );
        expect(path, isNotNull);

        // Withdrawing permission to go and get something is not asking for
        // what was already got to be destroyed. Both the synchronous seed the
        // header paints its first frame from and the awaited path keep
        // answering.
        db.setBoolSetting(SettingKeys.artistWordmarks, false);
        final before = musicBrainzCalls + imageCalls;

        expect(wordmarks.cachedWordmarkFor('sigur rós'), path);
        expect(
          await wordmarks.wordmarkFor(
            artistKey: 'sigur rós',
            name: 'Sigur Rós',
          ),
          path,
        );
        expect(musicBrainzCalls + imageCalls, before);
      });

      test('a lost file is not re-fetched with the switch off', () async {
        final source = _FakeLogoSource(
          Uri.parse('http://127.0.0.1:${images.port}/logo.png'),
        );
        final wordmarks = build(source);
        addTearDown(wordmarks.close);

        final path = await wordmarks.wordmarkFor(
          artistKey: 'sigur rós',
          name: 'Sigur Rós',
        );
        File(path!).deleteSync();
        db.setBoolSetting(SettingKeys.artistWordmarks, false);
        final before = imageCalls;

        // Knowing the address already is not permission to go to it.
        expect(
          await wordmarks.wordmarkFor(
            artistKey: 'sigur rós',
            name: 'Sigur Rós',
          ),
          isNull,
        );
        expect(imageCalls, before);
      });
    });
  });
}

/// A logo provider that answers from memory, and remembers what it was asked.
///
/// The second implementation of [ArtistLogoSource] in the tree, which is the
/// cheapest proof that the seam fanart.tv would slot into actually holds.
class _FakeLogoSource implements ArtistLogoSource {
  _FakeLogoSource(this.answer);

  final Uri? answer;
  final List<String> asked = [];

  @override
  String get sourceId => 'fake';

  @override
  Future<Uri?> logoFor({required String mbid}) async {
    asked.add(mbid);
    return answer;
  }

  @override
  void close() {}
}

/// A name-keyed provider that answers from memory.
///
/// The counterpart to [_FakeLogoSource] for the seam Apple Music slots into,
/// and the cheapest proof that a name-keyed source really does short-circuit
/// the MusicBrainz hop.
class _FakeNamedLogoSource implements NamedArtistLogoSource {
  _FakeNamedLogoSource(this.answer);

  final ArtistLogoAsset? answer;
  final List<String> asked = [];

  @override
  String get sourceId => 'fake_named';

  @override
  Future<ArtistLogoAsset?> logoFor({required String name}) async {
    asked.add(name);
    return answer;
  }

  @override
  void close() {}
}

const _artistJson = '''
{
  "artists": [
    {
      "id": "f4a31f0a-51dd-4fa7-986d-3095c40c5ed9",
      "score": 100,
      "name": "Sigur Rós",
      "sort-name": "Sigur Rós",
      "country": "IS"
    },
    {
      "id": "0383dadf-2a4e-4d10-a46a-e9e041da8eb3",
      "score": 71,
      "name": "Sigur Rós Tribute",
      "sort-name": "Sigur Rós Tribute"
    }
  ]
}
''';

/// A confident result for a name that is not the name that was asked for —
/// the SimpMusic failure, written down.
const _mismatchedArtistJson = '''
{
  "artists": [
    {
      "id": "aaaaaaaa-51dd-4fa7-986d-3095c40c5ed9",
      "score": 100,
      "name": "Alaska y Dinarama",
      "sort-name": "Alaska y Dinarama"
    }
  ]
}
''';

const _audioDbJson = '''
{
  "artists": [
    {
      "idArtist": "111239",
      "strArtist": "Sigur Rós",
      "strArtistLogo": "https://example.test/logo.png"
    }
  ]
}
''';
