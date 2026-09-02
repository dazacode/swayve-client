import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/models/music_library.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/search/search_matching.dart';
import 'package:music_sync/core/search/search_model.dart';
import 'package:music_sync/core/search/track_identity.dart';

/// One recording across five sources, and the five recordings that only look
/// like one.
///
/// The whole risk in collapsing duplicates runs one way. A song shown twice is
/// a visible, obvious, harmless piece of untidiness; a remix folded into the
/// original is a track somebody owns that the search no longer returns, with
/// nothing on screen to explain where it went. So half of these are about
/// merging and half are about refusing to, and the refusing half is the half
/// that matters.
void main() {
  final onPhone = SearchSource(
    id: MusicLibrary.thisDeviceId,
    name: 'This iPhone',
    availability: SourceAvailability.ready,
    contentTypes: const {SearchContentType.songs},
    canSearch: true,
    isThisDevice: true,
  );
  const onPc = SearchSource(
    id: 'sean-pc',
    name: "Sean's PC",
    availability: SourceAvailability.ready,
    contentTypes: {SearchContentType.songs},
    canSearch: true,
  );
  const onSoundCloud = SearchSource(
    id: 'plugin:soundcloud',
    name: 'SoundCloud',
    availability: SourceAvailability.ready,
    contentTypes: {SearchContentType.songs},
    canSearch: true,
    pluginId: 'soundcloud',
  );

  Track song(
    String id, {
    required String title,
    String artist = 'Ghost Radio',
    Duration duration = const Duration(minutes: 3, seconds: 50),
    String? origin,
    bool downloaded = false,
    bool explicit = false,
    bool isVideo = false,
    int fileSize = 4096,
  }) {
    return Track(
      id: id,
      hash: 'hash-$id',
      title: title,
      artist: artist,
      albumArtist: artist,
      album: 'Nightdrive',
      duration: duration,
      format: 'flac',
      fileSize: fileSize,
      dateAdded: DateTime(2026),
      lastModified: DateTime(2026),
      originDeviceId: origin,
      localPath: downloaded ? '/music/$id.flac' : null,
      syncState: downloaded ? SyncState.downloaded : SyncState.remote,
      explicit: explicit,
      isVideo: isVideo,
    );
  }

  SearchSource? sourceOf(Track track) => switch (track.originDeviceId) {
    'sean-pc' => onPc,
    'plugin:soundcloud' => onSoundCloud,
    _ => track.isPlayableOffline ? onPhone : null,
  };

  List<ResolvedTrack> collapse(List<Track> tracks) => collapseDuplicates([
    for (final track in tracks) (track: track, score: 1.0),
  ], sourceOf);

  group('one recording, wherever it is', () {
    test('the same song on three sources collapses to one row', () {
      final resolved = collapse([
        song('pc', title: 'Aurora', origin: 'sean-pc'),
        song('phone', title: 'Aurora', downloaded: true),
        song(
          'cloud',
          title: 'Aurora',
          origin: 'plugin:soundcloud',
          duration: const Duration(minutes: 3, seconds: 52),
        ),
      ]);

      expect(resolved, hasLength(1));
      expect(resolved.single.alternates, hasLength(2));
      expect(resolved.single.sources.map((s) => s.name), [
        "This iPhone",
        "Sean's PC",
        'SoundCloud',
      ]);
    });

    test('the copy already on this phone is the one it would play', () {
      final resolved = collapse([
        song('cloud', title: 'Aurora', origin: 'plugin:soundcloud'),
        song('pc', title: 'Aurora', origin: 'sean-pc'),
        song('phone', title: 'Aurora', downloaded: true),
      ]);

      expect(resolved.single.best.id, 'phone');
      // Then the house network, then the trip out to the internet — the order
      // somebody would choose if they were asked.
      expect(resolved.single.alternates.map((t) => t.id), ['pc', 'cloud']);
    });

    test('two seconds of disagreement is the same master', () {
      final resolved = collapse([
        song('a', title: 'Aurora', downloaded: true),
        song(
          'b',
          title: 'Aurora',
          origin: 'sean-pc',
          duration: const Duration(minutes: 3, seconds: 52),
        ),
      ]);

      expect(resolved, hasLength(1));
    });

    test('bytes are not identity: two encodes of one song still merge', () {
      final flac = song(
        'flac',
        title: 'Aurora',
        origin: 'sean-pc',
        fileSize: 40000000,
      );
      final aac = song(
        'aac',
        title: 'Aurora',
        downloaded: true,
        fileSize: 5000000,
      );
      expect(flac.hash, isNot(aac.hash));

      expect(collapse([flac, aac]), hasLength(1));
    });
  });

  group('what must never be folded together', () {
    test('a remix is a different recording', () {
      final resolved = collapse([
        song('original', title: 'Aurora', downloaded: true),
        song(
          'remix',
          title: 'Aurora (Nightdrive Remix)',
          origin: 'sean-pc',
          duration: const Duration(minutes: 3, seconds: 51),
        ),
      ]);

      expect(resolved, hasLength(2));
      expect(
        resolved.map((r) => r.best.id),
        containsAll(<String>['original', 'remix']),
      );
    });

    test('a live take is a different recording, even at the same length', () {
      final resolved = collapse([
        song('studio', title: 'Aurora', downloaded: true),
        song('live', title: 'Aurora (Live at Wembley)', origin: 'sean-pc'),
      ]);

      expect(resolved, hasLength(2));
    });

    test('an extended version is a different recording', () {
      final resolved = collapse([
        song('single', title: 'Aurora', downloaded: true),
        song(
          'extended',
          title: 'Aurora - Extended Mix',
          origin: 'sean-pc',
          duration: const Duration(minutes: 7, seconds: 10),
        ),
      ]);

      expect(resolved, hasLength(2));
    });

    test('a length nobody stated is a refusal to merge, not a licence to', () {
      final resolved = collapse([
        song('known', title: 'Aurora', downloaded: true),
        song(
          'silent',
          title: 'Aurora',
          origin: 'plugin:soundcloud',
          duration: Duration.zero,
        ),
      ]);

      expect(
        resolved,
        hasLength(2),
        reason: 'a single and its extended mix share everything but a length',
      );
    });

    test('the clean and explicit versions stay two things to choose from', () {
      final resolved = collapse([
        song('clean', title: 'Aurora', origin: 'plugin:soundcloud'),
        song(
          'rude',
          title: 'Aurora',
          origin: 'plugin:soundcloud',
          explicit: true,
        ),
      ]);

      expect(resolved, hasLength(2));
    });

    test('an upload is not the catalogue release it sounds like', () {
      final resolved = collapse([
        song('release', title: 'Aurora', downloaded: true),
        song(
          'upload',
          title: 'Aurora',
          origin: 'plugin:soundcloud',
          isVideo: true,
        ),
      ]);

      expect(resolved, hasLength(2));
    });

    test('a different artist with the same title is a different song', () {
      final resolved = collapse([
        song('one', title: 'Aurora', artist: 'Ghost Radio', downloaded: true),
        song('two', title: 'Aurora', artist: 'Someone Else', origin: 'sean-pc'),
      ]);

      expect(resolved, hasLength(2));
    });
  });

  group('what the merged row is worth', () {
    test('the best copy sets the score, not the average of them', () {
      final resolved = collapseDuplicates([
        (track: song('a', title: 'Aurora', downloaded: true), score: 0.9),
        (track: song('b', title: 'Aurora', origin: 'sean-pc'), score: 0.2),
      ], sourceOf);

      // 0.9 for the match, plus the bonus for holding it here. Being findable
      // in five places must never make a song look like a worse answer than
      // being findable in one.
      expect(resolved.single.score, greaterThan(0.9));
    });

    test('a row belonging to no source anybody can name still comes back', () {
      final resolved = collapse([
        song('orphan', title: 'Aurora', origin: 'a-computer-long-forgotten'),
      ]);

      expect(resolved, hasLength(1));
      expect(resolved.single.sources, isEmpty);
    });
  });

  group('the tolerance itself', () {
    test('is a few seconds, not a few minutes', () {
      expect(durationTolerance, lessThanOrEqualTo(const Duration(seconds: 5)));
      expect(
        durationTolerance,
        greaterThanOrEqualTo(const Duration(seconds: 2)),
      );
    });

    test('normalization keeps what tells two recordings apart', () {
      // The one thing a title normalization must not do. Strip the bracket and
      // every live take in the library merges into its studio version.
      expect(
        normalizeForMatching('Aurora (Live)'),
        isNot(normalizeForMatching('Aurora')),
      );
    });
  });
}
