import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/features/player/video_view.dart';
import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart';

SwayveWebEmbed _embed({
  Set<SwayveEmbedControl> controls = const <SwayveEmbedControl>{
    SwayveEmbedControl.play,
    SwayveEmbedControl.pause,
    SwayveEmbedControl.seek,
    SwayveEmbedControl.positionUpdates,
  },
  String? document = '<!doctype html>',
  String uri = 'https://example.test/embed/one',
}) => SwayveWebEmbed(
  kind: SwayveWebEmbedKind.inAppWebView,
  uri: Uri.parse(uri),
  controls: controls,
  document: document,
);

/// Driving an embedded player the app knows nothing about.
///
/// The controller is the whole of the host's side of `SwayveEmbedBridge`: it
/// decides which controls may be drawn, and it reads the one input to this app
/// that arrives as a string from a page somebody else wrote.
void main() {
  group('what the interface is allowed to offer', () {
    test('a page with a document and controls can be driven', () {
      final controller = PluginVideoController(embed: _embed());

      expect(controller.canDrive, isTrue);
      expect(controller.canSeek, isTrue);
      expect(controller.reportsPosition, isTrue);
    });

    test('a page with no document keeps its own controls', () {
      final controller = PluginVideoController(embed: _embed(document: null));

      expect(
        controller.canDrive,
        isFalse,
        reason:
            'A plugin that cannot script its player should get the old '
            'behaviour, not a transport that does nothing.',
      );
      expect(controller.canSeek, isFalse);
    });

    test('an undeclared control is not offered', () {
      final controller = PluginVideoController(
        embed: _embed(
          controls: const <SwayveEmbedControl>{
            SwayveEmbedControl.play,
            SwayveEmbedControl.pause,
          },
        ),
      );

      expect(controller.canDrive, isTrue);
      expect(
        controller.canSeek,
        isFalse,
        reason:
            'The SDK says an absent control must be disabled rather than '
            'attempted, so a seek bar here would swallow a drag and do '
            'nothing.',
      );
      expect(controller.reportsPosition, isFalse);
    });
  });

  group('reading what the page says', () {
    test('nothing is accepted before the page says it is ready', () {
      final controller = PluginVideoController(embed: _embed());

      expect(controller.playback.ready, isFalse);

      controller.receive('{"type":"ready"}');

      expect(controller.playback.ready, isTrue);
    });

    test('a state event moves the scrubber', () {
      final controller = PluginVideoController(embed: _embed())
        ..receive('{"type":"ready"}')
        ..receive(
          '{"type":"state","playing":true,"position":30,"duration":210}',
        );

      expect(controller.playback.playing, isTrue);
      expect(controller.playback.position, const Duration(seconds: 30));
      expect(controller.playback.duration, const Duration(seconds: 210));
    });

    test('a duration once known survives an event that omits it', () {
      final controller = PluginVideoController(embed: _embed())
        ..receive('{"type":"ready"}')
        ..receive('{"type":"state","position":5,"duration":210}')
        ..receive('{"type":"state","position":6}');

      expect(
        controller.playback.duration,
        const Duration(seconds: 210),
        reason:
            'A scrubber that vanished on one malformed tick would flicker '
            'through the whole song.',
      );
    });

    test('ending holds the position at the end rather than resetting it', () {
      final controller = PluginVideoController(embed: _embed())
        ..receive('{"type":"ready"}')
        ..receive('{"type":"ended","duration":210}');

      expect(controller.playback.ended, isTrue);
      expect(controller.playback.playing, isFalse);
      expect(
        controller.playback.position,
        const Duration(seconds: 210),
        reason:
            '"It finished" and "it is back at the start" are different '
            'things, and only one of them happened.',
      );
    });

    test('the first error swaps the adapter for the service\'s own page', () {
      final controller = PluginVideoController(embed: _embed())
        ..receive('{"type":"ready"}')
        ..receive('{"type":"error","message":"Blocked in your country."}');

      expect(
        controller.showingPlainPage,
        isTrue,
        reason:
            'The adapter page claims the service\'s address without having '
            'been served from it, and a web view loading a string that way '
            'sends no referer — so the commonest reason a service refuses here '
            'is the frame rather than the video. Navigating to the address '
            'instead has none of that problem, because the view genuinely is '
            'at it.',
      );
      expect(
        controller.playback.error,
        isNull,
        reason:
            'What is about to be on screen is a different page. Carrying '
            'the old one\'s complaint onto it would put an error over a video '
            'that is about to play.',
      );
      expect(
        controller.canDrive,
        isFalse,
        reason:
            'The bridge is not on that page, so every call this app could '
            'make would land on nothing. The transport has to stand down with '
            'it.',
      );
    });

    test('the second error is the answer that stands', () {
      final controller = PluginVideoController(embed: _embed())
        ..receive('{"type":"ready"}')
        ..receive('{"type":"error","message":"Blocked in your country."}')
        ..receive('{"type":"error","message":"Blocked in your country."}');

      expect(controller.playback.error, 'Blocked in your country.');
      expect(controller.playback.playing, isFalse);
    });

    test('a page with no adapter to give up has nothing to retry', () {
      final controller = PluginVideoController(embed: _embed(document: null))
        ..receive('{"type":"error","message":"Blocked in your country."}');

      expect(controller.showingPlainPage, isFalse);
      expect(
        controller.playback.error,
        'Blocked in your country.',
        reason:
            'It was already the plain page. Swallowing this error would '
            'leave a black rectangle and no explanation.',
      );
    });

    test('the next song gets the adapter again', () {
      final controller = PluginVideoController(embed: _embed())
        ..receive('{"type":"error","message":"Blocked in your country."}');
      expect(controller.showingPlainPage, isTrue);

      controller.retarget(_embed(uri: 'https://example.test/embed/two'));

      expect(
        controller.showingPlainPage,
        isFalse,
        reason:
            'The refusal is per page. Giving up the host transport for the '
            'rest of the session over a song that has since changed would be '
            'paying for one failure forever.',
      );
      expect(controller.canDrive, isTrue);
    });

    test('a malformed message is dropped, not thrown over', () {
      final controller = PluginVideoController(embed: _embed())
        ..receive('{"type":"ready"}')
        ..receive('{"type":"state","position":9}');

      for (final String rubbish in <String>[
        'not json at all',
        '[]',
        'null',
        '"a string"',
        '{',
        '',
      ]) {
        expect(
          () => controller.receive(rubbish),
          returnsNormally,
          reason: 'A bad event must not take down the player it describes.',
        );
      }

      expect(
        controller.playback.position,
        const Duration(seconds: 9),
        reason: 'And it must not disturb what was already known.',
      );
    });

    test('being pointed at another song forgets the last one', () {
      final controller = PluginVideoController(embed: _embed())
        ..receive('{"type":"ready"}')
        ..receive('{"type":"state","playing":true,"position":30}');

      controller.retarget(_embed(uri: 'https://example.test/embed/two'));

      expect(controller.playback.ready, isFalse);
      expect(controller.playback.position, Duration.zero);
      expect(
        controller.playback.playing,
        isFalse,
        reason:
            'Otherwise the transport describes the previous video until '
            'the next one happens to report.',
      );
    });

    test('retargeting the same song leaves it alone', () {
      final controller = PluginVideoController(embed: _embed())
        ..receive('{"type":"ready"}')
        ..receive('{"type":"state","position":30}');

      controller.retarget(_embed());

      expect(controller.playback.position, const Duration(seconds: 30));
    });
  });
}
