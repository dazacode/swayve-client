import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/services/artwork_palette.dart';
import 'package:music_sync/core/services/player_controller.dart';
import 'package:music_sync/design/theme/poster_palette.dart';

/// Writes a solid-colour PNG so the extractor has a real image to read.
Future<String> _solidPng(Directory dir, String name, Color color) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(const Rect.fromLTWH(0, 0, 64, 64), Paint()..color = color);
  final image = await recorder.endRecording().toImage(64, 64);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();

  final file = File('${dir.path}/$name.png');
  await file.writeAsBytes(data!.buffer.asUint8List());
  return file.path;
}

/// Writes a greyscale PNG with one small saturated patch on it — a sleeve with
/// a logo, a sticker or a coloured barcode, which is most black-and-white
/// records ever printed.
///
/// [share] is the fraction of the 64×64 image the patch covers.
Future<String> _greyWithPatch(
  Directory dir,
  String name,
  Color patch, {
  required double share,
}) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(
    const Rect.fromLTWH(0, 0, 64, 64),
    Paint()..color = const Color(0xFF8A8A8A),
  );
  // Square of the right area, drawn in the corner.
  final side = 64 * math.sqrt(share);
  canvas.drawRect(Rect.fromLTWH(0, 0, side, side), Paint()..color = patch);
  final image = await recorder.endRecording().toImage(64, 64);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();

  final file = File('${dir.path}/$name.png');
  await file.writeAsBytes(data!.buffer.asUint8List());
  return file.path;
}

/// Shortest distance between two hues on the colour wheel.
double _hueDistance(double a, double b) {
  final delta = (a - b).abs() % 360;
  return delta > 180 ? 360 - delta : delta;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory temp;

  setUp(() => temp = Directory.systemTemp.createTempSync('palette_test'));
  tearDown(() => temp.deleteSync(recursive: true));

  group('ArtworkPalette', () {
    test('takes its hue from the cover, not from the album name', () async {
      const crimson = Color(0xFFD22B4A);
      final path = await _solidPng(temp, 'crimson', crimson);

      final tint = await ArtworkPalette.resolve(path, seed: 'unrelated album');
      final hsl = HSLColor.fromColor(tint);

      expect(
        _hueDistance(hsl.hue, HSLColor.fromColor(crimson).hue),
        lessThan(12),
        reason: 'the extracted hue should match the image',
      );
      expect(tint, isNot(ArtworkPalette.seedColor('unrelated album')));
    });

    test(
      'a logo on a greyscale sleeve does not colour the whole interface',
      () async {
        // The regression. The monochrome test used to be "is there *any*
        // chromatic weight at all", which nearly every real cover answers yes to
        // — one red sticker in the corner and the page, the accent, the mini
        // player and the sidebar all went red. It is a proportion now: below an
        // eighth of the tonal weight, the colour is an incident on the sleeve
        // rather than the sleeve's colour.
        final path = await _greyWithPatch(
          temp,
          'sticker',
          const Color(0xFFE01B24),
          share: 0.02,
        );

        final tint = await ArtworkPalette.resolve(path);
        final hsl = HSLColor.fromColor(tint);

        expect(
          hsl.saturation,
          lessThan(0.12),
          reason: 'a 2% sticker must not become the record colour',
        );
        expect(PosterPalette.fromTint(tint), PosterPalette.neutral);
      },
    );

    test('a sleeve that really is coloured still is', () async {
      // The other half of the same rule: the threshold must not be so blunt
      // that a genuinely two-tone cover reads as greyscale.
      final path = await _greyWithPatch(
        temp,
        'half',
        const Color(0xFFE01B24),
        share: 0.45,
      );

      final tint = await ArtworkPalette.resolve(path);
      expect(HSLColor.fromColor(tint).saturation, greaterThan(0.12));
      expect(PosterPalette.fromTint(tint), isNot(PosterPalette.neutral));
    });

    test('holds the tint in a band that stays readable on dark', () async {
      // A neon cover must not produce a wash that white text disappears into.
      final path = await _solidPng(temp, 'neon', const Color(0xFF00FF88));

      final hsl = HSLColor.fromColor(await ArtworkPalette.resolve(path));

      // The clamp is applied before the colour is quantised to 8-bit
      // channels, so the round-tripped value can sit a hair outside it.
      expect(hsl.saturation, inInclusiveRange(0.27, 0.63));
      expect(hsl.lightness, closeTo(0.30, 0.01));
    });

    test(
      'gives a monochrome sleeve a neutral wash, not an invented hue',
      () async {
        final path = await _solidPng(temp, 'grey', const Color(0xFF7A7A7A));

        final hsl = HSLColor.fromColor(await ArtworkPalette.resolve(path));

        expect(hsl.saturation, lessThan(0.1));
      },
    );

    test(
      'falls back to the generated colour when there is no artwork',
      () async {
        expect(
          await ArtworkPalette.resolve(null, seed: 'nirvana nevermind'),
          ArtworkPalette.seedColor('nirvana nevermind'),
        );
      },
    );

    test(
      'falls back rather than throwing when the file is unreadable',
      () async {
        final missing = '${temp.path}/gone.png';

        expect(
          await ArtworkPalette.resolve(missing, seed: 'seed'),
          ArtworkPalette.seedColor('seed'),
        );
      },
    );

    test(
      'caches by path so a revisited screen paints on its first frame',
      () async {
        final path = await _solidPng(temp, 'cached', const Color(0xFF3355EE));

        expect(ArtworkPalette.cached(path), isNull);
        final resolved = await ArtworkPalette.resolve(path);
        expect(ArtworkPalette.cached(path), resolved);
      },
    );

    test('generated colours are deterministic and distinct per seed', () {
      expect(
        ArtworkPalette.seedColor('abbey road'),
        ArtworkPalette.seedColor('abbey road'),
      );
      expect(
        ArtworkPalette.seedColor('abbey road'),
        isNot(ArtworkPalette.seedColor('revolver')),
      );
    });
  });

  group('PlayerRepeat', () {
    test('cycles off → all → one → off', () {
      expect(PlayerRepeat.off.next, PlayerRepeat.all);
      expect(PlayerRepeat.all.next, PlayerRepeat.one);
      expect(PlayerRepeat.one.next, PlayerRepeat.off);
    });
  });
}
