import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/alternate_names.dart';
import 'package:music_sync/core/models/music_library.dart';
import 'package:music_sync/core/models/sync_status.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/search/plugin_search_gateway.dart';
import 'package:music_sync/core/search/search_coordinator.dart';
import 'package:music_sync/core/search/search_matching.dart';
import 'package:music_sync/core/search/search_model.dart';
import 'package:music_sync/core/services/library_store.dart';

/// One search across everything a person can reach.
///
/// The federated search is several moving parts pretending to be one act —
/// sources composed from libraries, a query fanned out, answers arriving at
/// wildly different speeds, duplicates collapsed and the remainder ranked —
/// and each of those has a way of failing that is invisible on screen until
/// somebody notices their music has gone. These are about the ways.
void main() {
  const soundCloud = 'app.example.soundcloud';
  const soundCloudSourceId = 'plugin:$soundCloud';

  late AppDatabase db;
  late LibraryStore library;
  late _FakeGateway gateway;
  late SearchCoordinator coordinator;

  Track song(
    String id, {
    required String title,
    String artist = 'Ghost Radio',
    String album = 'Nightdrive',
    Duration duration = const Duration(minutes: 3, seconds: 50),
    String? origin,
    bool downloaded = false,
    bool explicit = false,
    bool isVideo = false,
    String? mediaId,
    AlternateNames alternates = AlternateNames.empty,
  }) {
    return Track(
      id: id,
      hash: 'hash-$id',
      title: title,
      artist: artist,
      albumArtist: artist,
      album: album,
      duration: duration,
      format: 'flac',
      fileSize: downloaded ? 8192 : 4096,
      dateAdded: DateTime(2026),
      lastModified: DateTime(2026),
      originDeviceId: origin,
      localPath: downloaded ? '/music/$id.flac' : null,
      syncState: downloaded ? SyncState.downloaded : SyncState.remote,
      explicit: explicit,
      isVideo: isVideo,
      mediaId: mediaId,
      alternates: alternates,
    );
  }

  void give(List<Track> tracks) {
    db.upsertTracks(tracks);
    library.reload();
  }

  final thisPhone = MusicLibrary.onThisDevice(
    name: 'This iPhone',
    trackCount: 0,
  );
  final seansPc = MusicLibrary(
    id: 'sean-pc',
    name: "Sean's PC",
    kind: LibraryKind.myComputer,
    trackCount: 0,
    link: LinkState.connected,
  );
  final sleepingPc = MusicLibrary(
    id: 'attic',
    name: 'Attic Server',
    kind: LibraryKind.myComputer,
    trackCount: 0,
    link: LinkState.offline,
  );
  final soundCloudLibrary = MusicLibrary.forPlugin(
    pluginId: soundCloud,
    name: 'SoundCloud',
    trackCount: 0,
    grant: LibraryGrant.full,
  );

  setUp(() {
    db = AppDatabase.openInMemory();
    library = LibraryStore(db)..reload();
    gateway = _FakeGateway([
      const PluginSearchAbility(
        pluginId: soundCloud,
        name: 'SoundCloud',
        canSearch: true,
        contentTypes: {SearchContentType.songs, SearchContentType.videos},
        availability: SourceAvailability.ready,
        iconName: 'cloud',
      ),
    ]);
    coordinator = SearchCoordinator(library: library, plugins: gateway)
      ..updateSources([thisPhone, seansPc, sleepingPc, soundCloudLibrary]);
  });

  tearDown(() {
    coordinator.dispose();
    db.dispose();
    resetSearchText();
  });

  group('the sources a query can go to', () {
    test('every library becomes one, this phone first', () {
      expect(coordinator.sources.map((s) => s.name), [
        'This iPhone',
        "Sean's PC",
        'Attic Server',
        'SoundCloud',
      ]);
      expect(coordinator.sources.first.isThisDevice, isTrue);
    });

    test('a plugin brings its declared icon and content types with it', () {
      final source = coordinator.sources.last;

      expect(source.isPlugin, isTrue);
      expect(source.pluginId, soundCloud);
      expect(source.iconName, 'cloud');
      expect(source.contentTypes, contains(SearchContentType.videos));
    });

    test('a computer that is asleep says so rather than reading as broken', () {
      final attic = coordinator.sources[2];

      expect(attic.availability, SourceAvailability.asleep);
      expect(attic.answers(SearchContentType.songs), isFalse);
    });

    test('a plugin the host knows nothing about still appears', () {
      // No ability for this one — an installed plugin that is not running, or
      // a manifest predating every key the ability reads.
      coordinator.updateSources([
        thisPhone,
        MusicLibrary.forPlugin(
          pluginId: 'app.example.mystery',
          name: 'Mystery',
          trackCount: 0,
          grant: LibraryGrant.full,
        ),
      ]);

      final mystery = coordinator.sources.last;
      expect(mystery.name, 'Mystery');
      expect(mystery.iconName, isNull);
      expect(mystery.contentTypes, isNotEmpty);
    });
  });

  group('which sources get asked', () {
    setUp(() {
      give([
        song('local', title: 'Aurora', downloaded: true),
        song('remote', title: 'Aurora Rising', origin: 'sean-pc'),
        song(
          'streamed',
          title: 'Aurora Nights',
          origin: soundCloudSourceId,
          mediaId: 'swayve://$soundCloud/aurora-nights',
        ),
      ]);
    });

    test('null means every source', () async {
      await coordinator.run('aurora', SearchFilters.none);

      expect(gateway.asked, contains(soundCloud));
      expect(
        coordinator.results.songs.map((r) => r.best.id),
        containsAll(<String>['local', 'remote', 'streamed']),
      );
    });

    // The one bug this design is most likely to grow, and the reason
    // `SearchFilters.sourceIds` is nullable rather than a set that starts full.
    test('the empty set means no source at all, not every source', () async {
      await coordinator.run(
        'aurora',
        const SearchFilters(sourceIds: <String>{}),
      );

      expect(coordinator.results.isEmpty, isTrue);
      expect(coordinator.results.songs, isEmpty);
      expect(gateway.asked, isEmpty, reason: 'nothing was selected to ask');
      expect(coordinator.results.isSettled, isTrue);
    });

    test('a chosen set narrows the results and the round trips', () async {
      await coordinator.run(
        'aurora',
        const SearchFilters(sourceIds: {MusicLibrary.thisDeviceId}),
      );

      expect(coordinator.results.songs.map((r) => r.best.id), ['local']);
      expect(gateway.asked, isEmpty);
    });

    test(
      'a source that cannot answer this kind is never dispatched to',
      () async {
        gateway.abilities = [
          const PluginSearchAbility(
            pluginId: soundCloud,
            name: 'SoundCloud',
            canSearch: true,
            contentTypes: {SearchContentType.videos},
            availability: SourceAvailability.ready,
          ),
        ];
        coordinator.updateSources([thisPhone, soundCloudLibrary]);

        await coordinator.run(
          'aurora',
          const SearchFilters(contentTypes: {SearchContentType.songs}),
        );

        expect(gateway.asked, isEmpty);
      },
    );

    test('a plugin that publishes but cannot search is never asked', () async {
      gateway.abilities = [
        const PluginSearchAbility(
          pluginId: soundCloud,
          name: 'SoundCloud',
          canSearch: false,
          contentTypes: {SearchContentType.songs},
          availability: SourceAvailability.ready,
        ),
      ];
      coordinator.updateSources([thisPhone, soundCloudLibrary]);

      await coordinator.run('aurora', SearchFilters.none);

      expect(gateway.asked, isEmpty);
    });
  });

  group('answers arriving at different speeds', () {
    setUp(() {
      give([song('local', title: 'Aurora', downloaded: true)]);
    });

    test(
      'the local results are published before the service answers',
      () async {
        gateway.autoAnswer = false;
        final notifications = <UnifiedSearchResults>[];
        coordinator.addListener(() => notifications.add(coordinator.results));

        final running = coordinator.run('aurora', SearchFilters.none);

        // Published already, without a single await having happened.
        expect(coordinator.results.songs.map((r) => r.best.id), ['local']);
        expect(coordinator.results.isSettled, isFalse);
        expect(coordinator.results.stillAnswering.map((s) => s.name), [
          'SoundCloud',
        ]);

        gateway.answer(soundCloud);
        await running;

        expect(coordinator.results.isSettled, isTrue);
        expect(coordinator.results.stillAnswering, isEmpty);
        expect(notifications, hasLength(2));
      },
    );

    test("a service's results join the list when it answers", () async {
      gateway.autoAnswer = false;
      final running = coordinator.run('aurora', SearchFilters.none);
      expect(coordinator.results.songs, hasLength(1));

      // What the real catalogue does: file the rows, then complete.
      give([
        song(
          'streamed',
          title: 'Aurora Nights',
          origin: soundCloudSourceId,
          mediaId: 'swayve://$soundCloud/aurora-nights',
        ),
      ]);
      gateway.answer(soundCloud);
      await running;

      expect(
        coordinator.results.songs.map((r) => r.best.id),
        containsAll(<String>['local', 'streamed']),
      );
    });

    test('a source that failed is recorded, not dropped', () async {
      gateway.autoAnswer = false;
      final running = coordinator.run('aurora', SearchFilters.none);
      gateway.answer(soundCloud, failure: 'SoundCloud could not be reached.');
      await running;

      expect(coordinator.results.isSettled, isTrue);
      expect(coordinator.results.failures, {
        soundCloudSourceId: 'SoundCloud could not be reached.',
      });
      // The local half is still there. A failing service must not empty a
      // result list that was already correct.
      expect(coordinator.results.songs, hasLength(1));
    });

    test(
      'an answer to a superseded query cannot publish over a newer one',
      () async {
        gateway.autoAnswer = false;
        final stale = coordinator.run('aurora', SearchFilters.none);
        give([song('other', title: 'Beacon', downloaded: true)]);
        final current = coordinator.run('beacon', SearchFilters.none);

        // The first search's service answers late, and with a failure — the
        // loudest thing it could possibly publish.
        gateway.answer(soundCloud, failure: 'too late', generation: 0);
        gateway.answer(soundCloud, generation: 1);
        await Future.wait([stale, current]);

        expect(coordinator.results.songs.map((r) => r.best.id), ['other']);
        expect(coordinator.results.failures, isEmpty);
      },
    );

    test('clearing drops what is still in flight', () async {
      gateway.autoAnswer = false;
      final running = coordinator.run('aurora', SearchFilters.none);
      coordinator.clear();
      gateway.answer(soundCloud, failure: 'SoundCloud could not be reached.');
      await running;

      expect(coordinator.results.isEmpty, isTrue);
      expect(coordinator.results.failures, isEmpty);
      expect(coordinator.query, isEmpty);
    });
  });

  group('ranking', () {
    test(
      'a copy on this phone beats an equally good one on a service',
      () async {
        give([
          song(
            'streamed',
            title: 'Aurora',
            artist: 'Two',
            origin: soundCloudSourceId,
          ),
          song('local', title: 'Aurora', artist: 'One', downloaded: true),
        ]);

        await coordinator.run('aurora', SearchFilters.none);

        expect(coordinator.results.songs.first.best.id, 'local');
      },
    );

    test(
      'but a significantly better match beats being close at hand',
      () async {
        give([
          song('local', title: 'Midnight Aurora Sessions', downloaded: true),
          song('streamed', title: 'Aurora', origin: soundCloudSourceId),
        ]);

        await coordinator.run('aurora', SearchFilters.none);

        expect(coordinator.results.songs.first.best.id, 'streamed');
      },
    );

    test('a leading match outranks one buried mid-word', () async {
      give([
        song('buried', title: 'Slideshow', artist: 'Nobody'),
        song('leading', title: 'Ideal Weather', artist: 'Somebody'),
      ]);

      await coordinator.run('ide', SearchFilters.none);

      expect(coordinator.results.songs.map((r) => r.best.id), [
        'leading',
        'buried',
      ]);
    });

    test('a top result has to stand clear of the rest', () async {
      give([song('only', title: 'Aurora', downloaded: true)]);
      await coordinator.run('aurora', SearchFilters.none);
      expect(coordinator.results.topResult?.best.id, 'only');

      give([
        song(
          'rival',
          title: 'Aurora',
          artist: 'Someone Else',
          downloaded: true,
        ),
      ]);
      await coordinator.run('aurora', SearchFilters.none);
      expect(
        coordinator.results.topResult,
        isNull,
        reason: 'two equally good answers is not one clear answer',
      );
    });

    test('a vague query gets no top result at all', () async {
      give([song('one', title: 'Aurora Borealis Sessions Volume Three')]);

      await coordinator.run('ses', SearchFilters.none);

      expect(coordinator.results.songs, hasLength(1));
      expect(coordinator.results.topResult, isNull);
    });
  });

  group('the words themselves', () {
    test('every word has to appear somewhere, across every field', () async {
      give([
        song(
          'yes',
          title: 'Graduation Day',
          artist: 'Kanye West',
          album: 'Late',
        ),
        song('no', title: 'Graduation Day', artist: 'Someone', album: 'Late'),
      ]);

      await coordinator.run('kanye graduation', SearchFilters.none);

      expect(coordinator.results.songs.map((r) => r.best.id), ['yes']);
    });

    test('a romanized name finds the song its title is written in', () async {
      const canonical = 'おやすみがこわい';
      give([song('jp', title: canonical, artist: 'ヨルシカ')]);
      installSearchText(
        names: (track) => [
          track.title,
          track.artist,
          track.album,
          if (track.title == canonical) ...[
            'Oyasumi ga Kowai',
            "I'm Afraid to Sleep",
          ],
        ],
      );

      await coordinator.run('oyasumi ga kowai', SearchFilters.none);
      expect(coordinator.results.songs.map((r) => r.best.id), ['jp']);
    });

    test('so does a translated one', () async {
      const canonical = 'おやすみがこわい';
      give([song('jp', title: canonical, artist: 'ヨルシカ')]);
      installSearchText(
        names: (track) => [
          track.title,
          track.artist,
          track.album,
          if (track.title == canonical) ...[
            'Oyasumi ga Kowai',
            "I'm Afraid to Sleep",
          ],
        ],
      );

      await coordinator.run('afraid to sleep', SearchFilters.none);
      expect(coordinator.results.songs.map((r) => r.best.id), ['jp']);

      // And the canonical title still finds it, which is the half that must
      // never be traded away for the other.
      await coordinator.run(canonical, SearchFilters.none);
      expect(coordinator.results.songs.map((r) => r.best.id), ['jp']);
    });

    test(
      'the names stored against a song are searched without any wiring',
      () async {
        // No [installSearchText] here, and that is the point: the alternate
        // names on the row are what the real `searchableNames` reads, so a build
        // that calls nothing at startup still finds this song.
        give([
          song(
            'jp',
            title: 'おやすみがこわい',
            artist: 'ヨルシカ',
            alternates: const AlternateNames(
              romanizedTitle: 'Oyasumi ga Kowai',
              translatedTitle: "I'm Afraid to Sleep",
            ),
          ),
        ]);

        await coordinator.run('oyasumi ga kowai', SearchFilters.none);
        expect(coordinator.results.songs.map((r) => r.best.id), ['jp']);

        await coordinator.run('afraid to sleep', SearchFilters.none);
        expect(coordinator.results.songs.map((r) => r.best.id), ['jp']);

        await coordinator.run('おやすみ', SearchFilters.none);
        expect(coordinator.results.songs.map((r) => r.best.id), ['jp']);
      },
    );

    test('an accent is not something somebody has to type', () async {
      give([song('b', title: 'Halo', artist: 'Beyoncé')]);

      await coordinator.run('beyonce', SearchFilters.none);

      expect(coordinator.results.songs, hasLength(1));
    });
  });

  group('the rest of the filters', () {
    setUp(() {
      give([
        song('here', title: 'Aurora One', downloaded: true),
        song('away', title: 'Aurora Two', origin: 'attic'),
        song('rude', title: 'Aurora Three', origin: 'sean-pc', explicit: true),
        song(
          'clip',
          title: 'Aurora Four',
          origin: soundCloudSourceId,
          isVideo: true,
        ),
      ]);
    });

    test('playable now excludes what nothing awake is holding', () async {
      await coordinator.run(
        'aurora',
        const SearchFilters(availability: AvailabilityFilter.playableNow),
      );

      expect(
        coordinator.results.songs.map((r) => r.best.id),
        isNot(contains('away')),
      );
      expect(coordinator.results.songs.map((r) => r.best.id), contains('here'));
    });

    test('remote is the other way round, on purpose', () async {
      await coordinator.run(
        'aurora',
        const SearchFilters(availability: AvailabilityFilter.remote),
      );

      expect(
        coordinator.results.songs.map((r) => r.best.id),
        isNot(contains('here')),
      );
    });

    test('explicit can be left out', () async {
      await coordinator.run(
        'aurora',
        const SearchFilters(includeExplicit: false),
      );

      expect(
        coordinator.results.songs.map((r) => r.best.id),
        isNot(contains('rude')),
      );
    });

    test('uploads are kept apart from songs', () async {
      await coordinator.run('aurora', SearchFilters.none);

      expect(coordinator.results.videos.map((r) => r.best.id), ['clip']);
      expect(
        coordinator.results.songs.map((r) => r.best.id),
        isNot(contains('clip')),
      );
    });

    test('results group under the source holding them', () async {
      await coordinator.run('aurora', SearchFilters.none);

      expect(coordinator.results.bySource.map((s) => s.source.name), [
        'This iPhone',
        "Sean's PC",
        'Attic Server',
        'SoundCloud',
      ]);
    });
  });
}

/// A plugin layer whose answers arrive exactly when the test says so.
///
/// The point of the [PluginSearchGateway] seam: a real `PluginCatalog` answers
/// as fast as its fakes can, which makes "published before the service
/// answered" impossible to observe. Here the futures are held open.
class _FakeGateway implements PluginSearchGateway {
  _FakeGateway(this.abilities);

  @override
  List<PluginSearchAbility> abilities;

  /// Every plugin id this has been asked about, in order.
  final List<String> asked = [];

  /// One list of open futures per round of asking, so a test can answer a
  /// query that has already been superseded.
  final List<Map<String, Completer<String?>>> rounds = [];

  /// Whether every source answers, successfully and at once, as soon as it is
  /// asked. The ordinary case for a test that is about something else; set
  /// false by the ones that are about *when* an answer lands.
  bool autoAnswer = true;

  @override
  PluginSearchAbility? abilityFor(String pluginId) {
    for (final ability in abilities) {
      if (ability.pluginId == pluginId) return ability;
    }
    return null;
  }

  @override
  Map<String, Future<String?>> ask(String text, Set<String> pluginIds) {
    asked.addAll(pluginIds);
    final round = {for (final id in pluginIds) id: Completer<String?>()};
    rounds.add(round);
    if (autoAnswer) {
      for (final completer in round.values) {
        completer.complete(null);
      }
    }
    return {for (final entry in round.entries) entry.key: entry.value.future};
  }

  /// Lets [pluginId] finish, with [failure] or without one.
  void answer(String pluginId, {String? failure, int? generation}) {
    final round = rounds[generation ?? rounds.length - 1];
    round[pluginId]!.complete(failure);
  }
}
