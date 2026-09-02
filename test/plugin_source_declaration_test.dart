import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/models/alternate_names.dart';
import 'package:music_sync/core/plugins/plugin_bundle.dart';
import 'package:music_sync/core/plugins/plugin_track_mapper.dart';
import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart';

import 'support/plugin_bundle_builder.dart';

/// The manifest format is documented as only ever widening — a new optional
/// capability, a new optional field — and the `source` block is the first real
/// test of that promise. So the first thing proved here is the negative one:
/// a manifest written before any of this existed parses exactly as it did,
/// down to the field, and gains nothing invented on its behalf.
void main() {
  /// The manifest a plugin packaged before the `source` block existed carries.
  Map<String, Object?> manifestWithoutSource() =>
      testManifest(capabilities: const ['search', 'catalog']);

  Map<String, Object?> manifestWithSource(Map<String, Object?> source) =>
      manifestWithoutSource()..['source'] = source;

  PluginManifest parse(Map<String, Object?> json) {
    final result = parsePluginManifest(json);
    expect(result.error, isNull, reason: result.error);
    return result.manifest!;
  }

  group('a manifest from before any of this existed', () {
    test('parses unchanged, field for field', () {
      final manifest = parse(manifestWithoutSource());

      expect(manifest.id, 'dev.test.swayve.fixture');
      expect(manifest.name, 'Fixture Plugin');
      expect(manifest.version, '0.1.0');
      expect(manifest.description, 'A manifest built for tests.');
      expect(manifest.swayvePluginApi, 1);
      expect(manifest.minimumSwayveVersion, '0.0.1');
      expect(manifest.entrypoint, 'fixture');
      expect(manifest.capabilities, const ['search', 'catalog']);
      expect(manifest.permissions, isEmpty);
      expect(manifest.capabilitySet, {
        SwayveCapability.search,
        SwayveCapability.catalog,
      });
      expect(manifest.raw, manifestWithoutSource());
    });

    test('declares no source, and none is invented for it', () {
      // The tempting alternative is to synthesise one from the capability
      // list, since this plugin does declare `search`. That would be the app
      // making a claim about somebody else's service — what it is called, what
      // it can be asked for — that nobody made, and then rendering it as
      // though they had.
      expect(parse(manifestWithoutSource()).source, isNull);
    });

    test('still verifies as a whole bundle', () {
      final result = readPluginBundleBytes(
        buildTestPluginBundle(manifest: manifestWithoutSource()),
      );

      expect(result.isSuccess, isTrue, reason: result.error);
      expect(result.manifest!.source, isNull);
    });
  });

  group('a manifest that declares a source', () {
    test('parses every field of it', () {
      final manifest = parse(
        manifestWithSource(const {
          'sourceId': 'fixture_service',
          'displayName': 'Fixture Service',
          'iconName': 'fixture_service',
          'contentTypes': ['songs', 'albums', 'videos'],
        }),
      );

      final source = manifest.source;
      expect(source, isNotNull);
      expect(source!.sourceId, 'fixture_service');
      expect(source.displayName, 'Fixture Service');
      expect(source.iconName, 'fixture_service');
      expect(source.contentTypes, {
        SwayveContentType.songs,
        SwayveContentType.albums,
        SwayveContentType.videos,
      });
    });

    test('reads searchability from the capability list, not the block', () {
      // There is deliberately no `canSearch` in the block. One question, one
      // place it is answered — a second place is a second place for it to be
      // wrong, and the two would eventually disagree about the same plugin.
      final searchable = parse(
        manifestWithSource(const {'sourceId': 'fixture_service'}),
      ).source!;
      expect(searchable.canSearch, isTrue);
      expect(searchable.capabilities, contains(SwayveCapability.search));

      final json = testManifest(capabilities: const ['catalog'])
        ..['source'] = const {'sourceId': 'fixture_service'};
      expect(parse(json).source!.canSearch, isFalse);
    });

    test('carries no icon when the plugin ships none', () {
      // A plugin shipping no glyph must still appear. Inventing one would be
      // the app deciding what somebody else's service looks like.
      final source = parse(
        manifestWithSource(const {'sourceId': 'fixture_service'}),
      ).source!;
      expect(source.iconName, isNull);
      expect(source.displayName, 'fixture_service');
    });

    test('reads its availability, but only as a declared default', () {
      expect(
        parse(
          manifestWithSource(const {
            'sourceId': 'fixture_service',
            'availability': 'signed_out',
          }),
        ).source!.availability,
        SwayveSourceAvailability.signedOut,
      );
      expect(
        parse(
          manifestWithSource(const {'sourceId': 'fixture_service'}),
        ).source!.availability,
        SwayveSourceAvailability.ready,
      );
    });

    test('survives the whole bundle round trip', () {
      final result = readPluginBundleBytes(
        buildTestPluginBundle(
          manifest: manifestWithSource(const {
            'sourceId': 'fixture_service',
            'displayName': 'Fixture Service',
            'contentTypes': ['songs'],
          }),
        ),
      );

      expect(result.isSuccess, isTrue, reason: result.error);
      expect(result.manifest!.source!.displayName, 'Fixture Service');
    });
  });

  group('a source block this build cannot fully read', () {
    test('an unknown content type is ignored, not thrown over', () {
      // A plugin built against a later SDK naming a fifth kind of content is
      // describing reach this build could not offer anyway. Losing the whole
      // source over one word would cost the kinds it does understand — and a
      // manifest is an untrusted document, so nothing here may throw at all.
      final source = parse(
        manifestWithSource(const {
          'sourceId': 'fixture_service',
          'contentTypes': ['songs', 'podcasts', 'livestreams', 'albums'],
        }),
      ).source!;

      expect(source.contentTypes, {
        SwayveContentType.songs,
        SwayveContentType.albums,
      });
    });

    test('an unknown availability reads as ready rather than failing', () {
      expect(
        parse(
          manifestWithSource(const {
            'sourceId': 'fixture_service',
            'availability': 'melting',
          }),
        ).source!.availability,
        SwayveSourceAvailability.ready,
      );
    });

    test('a malformed block is no source at all, and no error', () {
      for (final Object? block in <Object?>[
        'fixture_service',
        <Object?>['fixture_service'],
        const <String, Object?>{},
        const <String, Object?>{'displayName': 'Fixture Service'},
        const <String, Object?>{'sourceId': 42},
        const <String, Object?>{'sourceId': '  '},
      ]) {
        final json = manifestWithoutSource()..['source'] = block;
        final result = parsePluginManifest(json);
        expect(result.error, isNull, reason: 'block $block was rejected');
        expect(result.manifest!.source, isNull, reason: 'block $block');
      }
    });

    test('a non-list contentTypes leaves the source with none', () {
      final source = parse(
        manifestWithSource(const {
          'sourceId': 'fixture_service',
          'contentTypes': 'songs',
        }),
      ).source!;
      expect(source.contentTypes, isEmpty);
      expect(source.answers(SwayveContentType.songs), isFalse);
    });
  });

  group('a plugin track carries its other names into the library', () {
    SwayveTrack track({
      SwayveAlternateNames names = SwayveAlternateNames.none,
      String title = 'おやすみがこわい',
      String artist = 'ヨルシカ',
      String? album = '負け犬にアンコールはいらない',
    }) => SwayveTrack(
      id: const SwayveMediaId('dev.test.swayve.fixture', 'abc123'),
      title: title,
      artists: [SwayveArtistRef(name: artist)],
      album: album == null ? null : SwayveAlbumRef(title: album),
      alternateNames: names,
    );

    test('every published name arrives, stamped as the source said it', () {
      final mapped = pluginAlternateNames(
        track(
          names: const SwayveAlternateNames(
            romanizedTitle: 'Oyasumi ga Kowai',
            translatedTitle: "I'm Afraid to Sleep",
            romanizedArtist: 'Yorushika',
            translatedArtist: 'Yorushika',
            romanizedAlbum: 'Makeinu ni Encore wa Iranai',
            translatedAlbum: 'The Underdog Needs No Encore',
          ),
        ),
      );

      expect(mapped.romanizedTitle, 'Oyasumi ga Kowai');
      expect(mapped.translatedTitle, "I'm Afraid to Sleep");
      expect(mapped.romanizedArtist, 'Yorushika');
      expect(mapped.translatedArtist, 'Yorushika');
      expect(mapped.romanizedAlbum, 'Makeinu ni Encore wa Iranai');
      expect(mapped.translatedAlbum, 'The Underdog Needs No Encore');

      expect(mapped.origins, {
        'romanizedTitle': NameOrigin.source,
        'translatedTitle': NameOrigin.source,
        'romanizedArtist': NameOrigin.source,
        'translatedArtist': NameOrigin.source,
        'romanizedAlbum': NameOrigin.source,
        'translatedAlbum': NameOrigin.source,
      });
    });

    test('the stamp is what makes a published name beat a computed one', () {
      // `AlternateNames.mergedWith` keeps the receiver's fields, so the caller
      // holding the trustworthy set calls it. This proves the arrangement end
      // to end rather than restating the enum: a transliterator's guess fills
      // the hole the service left and cannot touch the field it filled.
      final fromSource = pluginAlternateNames(
        track(
          names: const SwayveAlternateNames(romanizedTitle: 'Oyasumi ga Kowai'),
        ),
      );
      const guessed = AlternateNames(
        romanizedTitle: 'oyasumigakowai',
        romanizedArtist: 'yorushika',
        origins: {
          'romanizedTitle': NameOrigin.transliterated,
          'romanizedArtist': NameOrigin.transliterated,
        },
      );

      final merged = fromSource.mergedWith(guessed);

      expect(merged.romanizedTitle, 'Oyasumi ga Kowai');
      expect(merged.origins['romanizedTitle'], NameOrigin.source);
      expect(merged.romanizedArtist, 'yorushika');
      expect(merged.origins['romanizedArtist'], NameOrigin.transliterated);
    });

    test('a published original name becomes an alias, never the title', () {
      final source = track(
        names: const SwayveAlternateNames(
          originalTitle: '夜に駆ける',
          originalArtist: 'YOASOBI',
          originalAlbum: 'THE BOOK',
        ),
        title: 'Racing into the Night',
        artist: 'Yoasobi',
        album: 'The Book',
      );

      final mapped = pluginAlternateNames(source);

      expect(mapped.aliases, ['夜に駆ける', 'YOASOBI', 'THE BOOK']);
      // Nothing about the row's own naming moved. A mapping that rewrote
      // titles would turn one provider's habit of answering in the local
      // script into a library that renames itself depending on what was
      // searched.
      expect(source.title, 'Racing into the Night');
      expect(mapped.romanizedTitle, isNull);
    });

    test('an original identical to the row is not stored twice', () {
      final mapped = pluginAlternateNames(
        track(
          names: const SwayveAlternateNames(
            originalTitle: 'おやすみがこわい',
            originalArtist: 'ヨルシカ',
            originalAlbum: '負け犬にアンコールはいらない',
          ),
        ),
      );
      expect(mapped.aliases, isEmpty);
      expect(mapped.isEmpty, isTrue);
    });

    test('free-form aliases come through, de-duplicated', () {
      final mapped = pluginAlternateNames(
        track(
          names: const SwayveAlternateNames(
            originalTitle: '夜に駆ける',
            aliases: ['夜に駆ける', 'Yoru ni Kakeru', '  '],
          ),
          title: 'Racing into the Night',
        ),
      );
      expect(mapped.aliases, ['夜に駆ける', 'Yoru ni Kakeru']);
    });

    test('a provider that published nothing produces nothing', () {
      // Not an empty-ish object with six nulls in it — the shared `empty`
      // singleton, so a library of English-titled files stores no blob at all.
      expect(pluginAlternateNames(track()), same(AlternateNames.empty));
    });

    test('blank strings are absences, not names', () {
      final mapped = pluginAlternateNames(
        track(
          names: const SwayveAlternateNames(
            romanizedTitle: '   ',
            translatedTitle: '',
            romanizedArtist: 'Yorushika',
          ),
        ),
      );
      expect(mapped.romanizedTitle, isNull);
      expect(mapped.translatedTitle, isNull);
      expect(mapped.romanizedArtist, 'Yorushika');
      expect(mapped.origins.keys, ['romanizedArtist']);
    });

    test('the whole set survives being stored and read back', () {
      final mapped = pluginAlternateNames(
        track(
          names: const SwayveAlternateNames(
            originalTitle: '夜に駆ける',
            romanizedTitle: 'Yoru ni Kakeru',
          ),
          title: 'Racing into the Night',
        ),
      );

      final restored = AlternateNames.decode(mapped.encode());

      expect(restored.romanizedTitle, 'Yoru ni Kakeru');
      expect(restored.aliases, ['夜に駆ける']);
      expect(restored.origins['romanizedTitle'], NameOrigin.source);
    });
  });
}
