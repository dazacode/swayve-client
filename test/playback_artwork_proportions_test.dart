import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_sync/design/design.dart';

/// What happens to a cover that is not square on its way to the screen.
///
/// Every image in the app is drawn inside a square box, and the crop that makes
/// a rectangular photograph fit one is [BoxFit.cover]'s job. That only works if
/// the bitmap handed to it still has its own proportions — and for a while it
/// did not: the decode was bounded by passing both `cacheWidth` and
/// `cacheHeight`, which builds a `ResizeImage` at [ResizeImagePolicy.exact],
/// whose own documentation says the result has the given width and height
/// "regardless of whether it matches the source image's intrinsic aspect
/// ratio … similar to `BoxFit.fill`". The bitmap arrived already squashed
/// square and `cover` had nothing left to crop. The visible cost was worst on
/// [ArtworkShape.artist], where a portrait — never square, from Wikipedia or
/// fanart — came out as a stretched face inside a circle.
///
/// This is asserted on the image provider rather than by decoding a file,
/// deliberately. The distortion is not a matter of degree that a tolerance
/// could catch: it is one enum value, it is invisible in any test that uses a
/// square fixture, and the provider is where the decision is actually taken.
void main() {
  Widget host(Widget child) => MediaQuery(
    data: const MediaQueryData(devicePixelRatio: 2),
    child: MaterialApp(
      theme: AppTheme.dark(),
      home: Scaffold(body: Center(child: child)),
    ),
  );

  /// The provider [MusicArtwork] hands to the framework for a file on disk.
  ResizeImage resizeFor(WidgetTester tester) {
    final image = tester.widget<Image>(find.byType(Image));
    expect(
      image.image,
      isA<ResizeImage>(),
      reason:
          'The decode is still bounded — a 3000×3000 cover decoded at full '
          'size for a 44pt row is about 36MB of image cache, and a shelf of '
          'them is how a phone runs out of memory scrolling a library.',
    );
    return image.image as ResizeImage;
  }

  testWidgets('a cover is decoded to fit its box, not to fill it', (
    tester,
  ) async {
    await tester.pumpWidget(
      host(
        const MusicArtwork(
          size: 100,
          shape: ArtworkShape.album,
          path: '/covers/wide.jpg',
          label: 'Album',
        ),
      ),
    );

    final resize = resizeFor(tester);
    expect(
      resize.policy,
      ResizeImagePolicy.fit,
      reason:
          'With `exact`, a 3000×2000 cover is decoded as a square and the '
          'BoxFit.cover below it has nothing left to crop — every non-square '
          'cover in the library is drawn horizontally squashed.',
    );
    expect(
      (resize.width, resize.height),
      (200, 200),
      reason:
          'Both axes are still bounded, at the device pixel ratio. Under '
          '`fit` that pair is a bounding box rather than an output size, so '
          'the memory ceiling is unchanged and the proportions survive.',
    );
  });

  testWidgets('an artist portrait keeps its proportions too', (tester) async {
    await tester.pumpWidget(
      host(
        const MusicArtwork(
          size: 160,
          shape: ArtworkShape.artist,
          path: '/portraits/singer.jpg',
          label: 'Singer',
        ),
      ),
    );

    expect(resizeFor(tester).policy, ResizeImagePolicy.fit);
  });

  testWidgets('the crop stays the widget\'s job', (tester) async {
    await tester.pumpWidget(
      host(
        const MusicArtwork(
          size: 100,
          shape: ArtworkShape.album,
          path: '/covers/wide.jpg',
        ),
      ),
    );

    final image = tester.widget<Image>(find.byType(Image));
    expect(image.fit, BoxFit.cover);
    expect(
      image.gaplessPlayback,
      isTrue,
      reason:
          'Without it, changing tracks blanks the artwork for a frame '
          'before the next one decodes, which reads as a flicker in the mini '
          'player.',
    );
  });
}
