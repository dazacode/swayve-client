import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart';

import 'package:music_sync/design/design.dart';
import 'package:music_sync/features/player/visual_stage.dart';

void main() {
  test('visual media is rendered through a muted looping host document', () {
    final visual = SwayveVisual(
      uri: Uri.parse('https://cdn.tidal.com/video.mp4'),
      kind: SwayveVisualKind.video,
      loops: true,
    );

    final embed = visualAsEmbed(visual);

    expect(embed.kind, SwayveWebEmbedKind.inAppWebView);
    expect(embed.uri, visual.uri);
    expect(embed.document, contains('autoplay muted playsinline loop'));
    expect(embed.document, contains('https://cdn.tidal.com/video.mp4'));
  });

  test('visual URLs are escaped before entering HTML attributes', () {
    final visual = SwayveVisual(
      uri: Uri.parse('https://cdn.tidal.com/video.mp4?a=1&b=2'),
      kind: SwayveVisualKind.video,
    );

    expect(visualAsEmbed(visual).document, contains('&amp;'));
  });

  // The other half of the split: a `motionArtwork` never reaches the stage
  // above at all, it goes into the poster's own background stack. What is
  // tested here is the *placement*, because placement is the entire contract —
  // the widget that actually plays the media is a platform view with a network
  // fetch behind it and has nothing to say in a unit test.
  group('a moving cover is composed into the poster, not over it', () {
    const backdrop = Key('moving-cover');

    Widget host(Widget child) => MediaQuery(
      data: const MediaQueryData(size: Size(400, 800)),
      child: Directionality(textDirection: TextDirection.ltr, child: child),
    );

    /// The stack `PosterEnvironment` paints its layers into — the one holding
    /// the backdrop that was passed in.
    Stack environmentStack(WidgetTester tester) => tester
        .widgetList<Stack>(find.byType(Stack))
        .firstWhere(
          (stack) => stack.children.any((child) => child.key == backdrop),
        );

    testWidgets('it is drawn under the scrim rather than over it', (
      tester,
    ) async {
      await tester.pumpWidget(
        host(
          const PosterScaffold(
            artworkPath: null,
            seed: 'gnx',
            background: PosterBackground.environment,
            backdrop: SizedBox.shrink(key: backdrop),
            body: SizedBox.shrink(),
          ),
        ),
      );
      await tester.pump();

      final layers = environmentStack(tester).children;
      final moving = layers.indexWhere((child) => child.key == backdrop);
      final scrim = layers.indexWhere((child) => child is DecoratedBox);

      // The gradient that deepens to flat field is what keeps the title, the
      // figures and the transport legible over arbitrary video. A backdrop
      // painted after it would be painted over it, and the whole legibility
      // contract in `PosterEnvironment`'s class doc would be off.
      expect(moving, isNonNegative);
      expect(scrim, greaterThan(moving));
      // And the content is last of all, over both.
      expect(layers.length - 1, greaterThan(scrim));
    });

    testWidgets('the still cover stays composed underneath it', (tester) async {
      await tester.pumpWidget(
        host(
          const PosterScaffold(
            artworkPath: 'nowhere/cover.jpg',
            seed: 'gnx',
            background: PosterBackground.environment,
            backdrop: SizedBox.shrink(key: backdrop),
            body: SizedBox.shrink(),
          ),
        ),
      );
      await tester.pump();

      // Not removed, only occluded. The page's whole palette is decoded from
      // this path rather than read off the screen, and the still is also what
      // is on show for the round trip before the first video frame arrives and
      // for ever after if it never does.
      expect(find.byType(MusicArtwork), findsOneWidget);

      final layers = environmentStack(tester).children;
      expect(
        layers.indexWhere((child) => child.key == backdrop),
        greaterThan(0),
        reason: 'the blurred still is the layer below the moving cover',
      );
    });

    testWidgets('a flat poster refuses one rather than dropping it', (
      tester,
    ) async {
      // `PosterField` is one flat colour edge to edge by its own contract, so
      // there is no layer for a backdrop to be. Failing loudly is what stops a
      // caller from spending a video decode on a picture nothing will ever
      // draw.
      expect(
        () => PosterScaffold(
          artworkPath: null,
          seed: 'gnx',
          backdrop: const SizedBox.shrink(key: backdrop),
          body: const SizedBox.shrink(),
        ),
        throwsAssertionError,
      );
    });
  });
}
