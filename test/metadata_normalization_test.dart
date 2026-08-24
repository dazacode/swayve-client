import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/metadata/resolver/normalization.dart';

/// Splitting a title into what names the song and what names the version —
/// the piece that keeps "Bloom" and "Bloom (Extended Intro Mix)" related
/// without letting them collapse into the same result (spec §6, §10).
void main() {
  group('extractVersion', () {
    test('a plain title has no version', () {
      final result = extractVersion('Bloom');
      expect(result.core, 'bloom');
      expect(result.version, isNull);
    });

    test('recognises an extended mix in brackets', () {
      final result = extractVersion('Bloom (Extended Intro Mix)');
      expect(result.core, 'bloom');
      expect(result.version, 'extended mix');
    });

    test('recognises a radio edit as a trailing dash suffix', () {
      final result = extractVersion('Bloom - Radio Edit');
      expect(result.core, 'bloom');
      expect(result.version, 'radio edit');
    });

    test('leaves an unrecognised bracket in the core title', () {
      final result = extractVersion('Bloom (feat. Nobody)');
      expect(result.version, isNull);
      expect(result.core, contains('nobody'));
    });

    test('two spellings of extended mix canonicalise the same way', () {
      final a = extractVersion('Bloom (Extended Mix)');
      final b = extractVersion('Bloom (Extended Intro Mix)');
      expect(a.version, b.version);
    });
  });

  group('normalizeArtistForMatching', () {
    test('"+" and "&" and "and" all fold to the same string', () {
      final plus = normalizeArtistForMatching('Sultan + Shepard');
      final amp = normalizeArtistForMatching('Sultan & Shepard');
      final and = normalizeArtistForMatching('Sultan and Shepard');
      expect(plus, and);
      expect(amp, and);
    });
  });
}
