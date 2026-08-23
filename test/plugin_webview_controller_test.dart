import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/plugins/plugin_webview_controller.dart';

/// [matchCompletionUrl] is the one decision `PluginWebViewController`'s
/// `onNavigationRequest` makes on every navigation attempt — extracted out of
/// that closure specifically so it has something to be exercised against
/// here without a real WKWebView/Android WebView runtime, which this repo
/// has no way to run in CI. Mirrors
/// `plugin_webview_controller_desktop_test.dart`'s identical group for the
/// desktop sibling of this function.
void main() {
  group('matchCompletionUrl', () {
    test('returns the parsed url when isComplete says yes', () {
      final result = matchCompletionUrl(
        'https://swayve.app/callback?code=abc',
        (url) => url.path == '/callback',
      );
      expect(result, Uri.parse('https://swayve.app/callback?code=abc'));
    });

    test('returns null when isComplete says no', () {
      final result = matchCompletionUrl(
        'https://oauth.ibroadcast.com/authorize',
        (url) => url.path == '/callback',
      );
      expect(result, isNull);
    });

    test('never calls isComplete for a null url', () {
      var called = false;
      final result = matchCompletionUrl(null, (url) {
        called = true;
        return true;
      });
      expect(result, isNull);
      expect(called, isFalse);
    });

    test('returns null for an unparseable url without calling isComplete', () {
      var called = false;
      // A raw string with an illegal character in the authority — the one
      // shape `Uri.tryParse` actually refuses rather than parsing loosely.
      final result = matchCompletionUrl('http://[::not-an-ip]', (url) {
        called = true;
        return true;
      });
      expect(result, isNull);
      expect(called, isFalse);
    });
  });
}
