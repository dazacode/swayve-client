import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/metadata/resolver/metadata_candidate.dart';
import 'package:music_sync/core/metadata/resolver/metadata_query.dart';
import 'package:music_sync/core/metadata/resolver/metadata_resolver.dart';
import 'package:music_sync/core/metadata/resolver/metadata_resolver_source.dart';
import 'package:music_sync/core/metadata/resolver/resolved_metadata.dart';

/// The regression test for the beta complaint that motivated this whole
/// feature: "Bloom (Extended Intro Mix)" by Sultan + Shepard has nothing in
/// MusicBrainz, but is trivially findable through a plugin source. §4, §21,
/// and the spec's own closing "Expected Beta-Test Case".
class _FakeSource implements MetadataResolverSource {
  _FakeSource(this.sourceId, this.displayName, this._results);
  _FakeSource.failing(this.sourceId, this.displayName, this._error)
    : _results = const [];

  @override
  final String sourceId;
  @override
  final String displayName;
  final List<MetadataCandidate> _results;
  Object? _error;

  @override
  Future<List<MetadataCandidate>> search(MetadataQuery query) async {
    if (_error != null) throw _error!;
    return _results;
  }
}

void main() {
  final query = MetadataQuery(
    title: 'Bloom (Extended Intro Mix)',
    artists: const ['Sultan + Shepard'],
    duration: const Duration(minutes: 7, seconds: 3),
  );

  test('a plugin source finds what MusicBrainz has nothing for', () async {
    final musicBrainz = _FakeSource('musicbrainz', 'MusicBrainz', const []);
    final youtube = _FakeSource('youtube_music', 'YouTube Music', [
      const MetadataCandidate(
        sourceId: 'youtube_music',
        providerItemId: 'yt123',
        title: 'Bloom (Extended Intro Mix)',
        artists: ['Sultan + Shepard'],
        duration: Duration(minutes: 7, seconds: 3),
      ),
    ]);

    final resolver = MetadataResolver([musicBrainz, youtube]);
    final resolved = await resolver.resolve(query);

    expect(resolved.sourceOutcomes['musicbrainz'], isA<SourceOutcome>());
    expect(resolved.best, isNotNull);
    expect(resolved.best!.candidate.sourceId, 'youtube_music');
    expect(resolved.best!.confidence, greaterThanOrEqualTo(90));
  });

  test('an empty query never touches a source at all', () async {
    final source = _FakeSource('local', 'Local', const []);
    final resolver = MetadataResolver([source]);

    final resolved = await resolver.resolve(const MetadataQuery());

    expect(resolved.isEmpty, isTrue);
    // No source outcome recorded at all means no source was ever asked —
    // the query was rejected before the fan-out, per §5's "minimum useful
    // query" rule.
    expect(resolved.sourceOutcomes, isEmpty);
  });

  test(
    'one failing source does not stop the others from answering (§21)',
    () async {
      final broken = _FakeSource.failing(
        'musicbrainz',
        'MusicBrainz',
        Exception('offline'),
      );
      final working = _FakeSource('local', 'Local library', [
        const MetadataCandidate(
          sourceId: 'local',
          title: 'Bloom (Extended Intro Mix)',
          artists: ['Sultan + Shepard'],
          duration: Duration(minutes: 7, seconds: 3),
        ),
      ]);

      final resolver = MetadataResolver([broken, working]);
      final resolved = await resolver.resolve(query);

      expect(resolved.sourceOutcomes['musicbrainz'], isA<SourceOutcome>());
      expect(resolved.candidates, isNotEmpty);
    },
  );
}
