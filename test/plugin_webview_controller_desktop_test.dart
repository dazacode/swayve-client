import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/plugins/plugin_webview_controller_desktop.dart';

/// [isAllowedWebviewScheme] and [matchCompletionUrl] are the two decisions
/// `DesktopPluginWebViewController._present` makes on every navigation and
/// every finished load — extracted out of their `InAppWebView` callback
/// closures specifically so they have something to be exercised against here
/// without a real WebView2/WPE WebKit runtime, which this repo has no way to
/// run in CI. Everything else in that class (pushing a route, awaiting a
/// `Completer`, `Future.timeout`) is either already covered by
/// `plugin_host_context_test.dart`'s permission-gating tests reaching
/// `context.webView`, or is plain Dart async plumbing with no
/// platform-specific behaviour of its own to regress.
void main() {
  group('isAllowedWebviewScheme', () {
    test('allows http', () {
      expect(isAllowedWebviewScheme(Uri.parse('http://example.com')), isTrue);
    });

    test('allows https', () {
      expect(
        isAllowedWebviewScheme(
          Uri.parse('https://oauth.ibroadcast.com/authorize'),
        ),
        isTrue,
      );
    });

    test('is case-insensitive about the scheme', () {
      expect(isAllowedWebviewScheme(Uri.parse('HTTPS://example.com')), isTrue);
    });

    test('refuses a custom app scheme', () {
      expect(isAllowedWebviewScheme(Uri.parse('myapp://callback')), isFalse);
    });

    test('refuses a native intent scheme', () {
      expect(
        isAllowedWebviewScheme(Uri.parse('intent://scan/#Intent;end')),
        isFalse,
      );
    });

    test('refuses a null url', () {
      expect(isAllowedWebviewScheme(null), isFalse);
    });
  });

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
