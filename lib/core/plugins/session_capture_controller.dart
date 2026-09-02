/// The host's real implementation of `SwayveSessionCaptureController` —
/// Android and iOS only, matching `PluginVideoView`'s "only where there is a
/// web view to render into" rule.
///
/// ## What this does, and why it is safe
///
/// `session_capture` exists so a phone-only user can sign in to a plugin's
/// service the ordinary way — tap "Sign in", do what the page asks — instead
/// of the desktop-only DevTools flow `plugins_settings_screen.dart`'s
/// `_CookieCaptureHelp`/`_PageIdCaptureHelp` still document for everyone
/// else. Principle 5 still holds even though this class touches things a
/// plugin's own `webView` facility never could: the plugin never runs code
/// inside this page, never reads a cookie jar, and never receives the values
/// this extracts. It names a closed set of artifacts in its manifest's
/// `session_capture` block — `cookie_header`, or the host-owned
/// `page_script:youtube_page_id` — and the *host* is what reads them, writing
/// each straight to [SwayveCredentialStore] under the key the manifest
/// declared. [presentForSessionCapture] hands back only whether that
/// succeeded and the URL that completed it.
///
/// ## Presenting without a `BuildContext`
///
/// [presentForSessionCapture] takes no `BuildContext` — the SDK's contract
/// doesn't have one to give, and this class is built once per plugin
/// activation (`PluginManager._activate`), long before any particular
/// settings screen exists to hand one over. It reaches a live `Navigator`
/// through [ShellNavigation.current] instead — the same no-`BuildContext`
/// mechanism `AppNavigator._push` already uses to send a caller "into the
/// shell" from outside it (see `app/router.dart`) — and pushes
/// [SessionCaptureView] there directly. This is what makes the call
/// genuinely self-contained: whoever holds a [SwayveSessionCaptureController]
/// can await one call and get back a result, without also having to thread a
/// `BuildContext` through to get there.
///
/// [WidgetsBinding.rootElement] looks like the obvious alternative and is not
/// one: it is the root of the *entire* widget tree, sitting above
/// `MaterialApp`/`Navigator` rather than inside it, and `Navigator.of` only
/// ever searches an element's ancestors. Asking it to find a `Navigator` from
/// there fails every time, not occasionally — there is no ancestor to find.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';
import 'package:webview_flutter_wkwebview/webview_flutter_wkwebview.dart';

import '../../app/router.dart' show ShellNavigation;
import '../diagnostics/log.dart';
import '../diagnostics/log_event.dart';
import '../widgets/session_capture_view.dart';

/// Whether [uri] is the one confirmed live to trigger a Universal Link
/// hand-off to the native YouTube app mid-sign-in — see
/// `onNavigationRequest`'s doc comment in [SessionCaptureController] for the
/// full account.
///
/// This has narrowed twice now, each time because the wider version actively
/// broke the flow rather than merely failing to help it:
///
/// - Matching the whole `youtube.com` family put `www.youtube.com`'s own
///   `/feed/library` into a reload loop roughly every 1.5 seconds that never
///   resolved — reissuing it this way drops whatever referrer or in-flight
///   cookie state a page-driven redirect there carries, and its own client
///   treated that as a reason to retry forever.
/// - Matching *any* request to the bare host `m.youtube.com` reissued
///   `m.youtube.com/signin` too — a path that was never actually handed off
///   to the native app, and which 404'd once reissued without the referrer
///   a real in-page navigation would have carried. A Universal Link is
///   registered against specific path *patterns*, never "the whole host";
///   treating the host as the unit to match on was the mistake both times.
///
/// The one address actually seen hand off to the native app carried
/// `mode=identity_prompt` in its query string
/// (`https://m.youtube.com/?feature=…&mode=identity_prompt&next=…#channel_switcher`).
/// Matching that specific parameter, not the host alone, is what keeps this
/// from reaching `/signin` or anything else on the same host that was never
/// actually at risk.
bool _isKnownUniversalLinkRequest(Uri uri) =>
    uri.host.toLowerCase() == 'm.youtube.com' &&
    uri.queryParameters['mode'] == 'identity_prompt';

/// The real, platform-backed [SwayveSessionCaptureController].
///
/// One instance per running plugin, built by `PluginHostContext` alongside
/// the same [SwayveCredentialStore] instance `credentials` already is — never
/// a second one, so a capture and a manually pasted secret always land in the
/// same place.
class SessionCaptureController implements SwayveSessionCaptureController {
  SessionCaptureController({
    required SwayveCredentialStore credentials,
    required Map<String, Object?>? manifest,
  }) : _credentials = credentials,
       _entries = _parseSessionCaptureEntries(manifest);

  final SwayveCredentialStore _credentials;
  final List<_SessionCaptureEntry> _entries;

  @override
  Future<SwayveSessionCaptureResult> presentForSessionCapture(
    Uri start, {
    required bool Function(Uri url) isComplete,
    Duration? timeout,
  }) async {
    final stopwatch = Stopwatch()..start();
    Log.info(
      LogSubsystem.plugin,
      'session_capture: starting',
      data: {'start': start.toString(), 'timeoutMs': timeout?.inMilliseconds},
    );
    try {
      return await _presentForSessionCapture(
        start,
        isComplete: isComplete,
        timeout: timeout,
        stopwatch: stopwatch,
      );
    } catch (error, stack) {
      // Every anticipated failure below already logs its own reason before
      // throwing or returning — this is the backstop for one that was not
      // anticipated at all (a webview_flutter `PlatformException`, say),
      // which would otherwise reach `_signIn`'s `on SwayvePluginException`
      // catch clause, miss it, and surface as an uncaught zone error with no
      // record of what this method was actually doing when it happened.
      if (error is! SwayvePluginException) {
        Log.error(
          LogSubsystem.plugin,
          'session_capture: unanticipated exception',
          data: {
            'elapsedMs': stopwatch.elapsedMilliseconds,
            'errorType': error.runtimeType.toString(),
          },
          error: error,
          stack: stack,
        );
      }
      rethrow;
    }
  }

  Future<SwayveSessionCaptureResult> _presentForSessionCapture(
    Uri start, {
    required bool Function(Uri url) isComplete,
    required Duration? timeout,
    required Stopwatch stopwatch,
  }) async {
    final webController = _buildWebViewController();
    final resultCompleter = Completer<SwayveSessionCaptureResult>();
    var routePopped = false;

    // Set to a URL this delegate just reissued itself, via `loadRequest`
    // below — see `onNavigationRequest`'s doc for why a reissue is needed
    // at all, and why it has to be told apart from a fresh request for the
    // same address rather than reissuing forever.
    String? reissuedUrl;

    // WebKit-only: whatever a page logs on its way through this flow,
    // matched or not — a signed-in page reporting a script error, say. The
    // Diagnostics report redacts every real host to `«host»`, so this and
    // the `document.title` probe on every finish below are what tell two
    // otherwise-identical log lines apart: Google's sign-in, the
    // channel-switcher step, and the final signed-in page all show up as
    // `«host»`, but rarely share a title or log the same thing.
    final platformController = webController.platform;
    if (platformController is WebKitWebViewController) {
      unawaited(
        platformController.setOnConsoleMessage((
          JavaScriptConsoleMessage message,
        ) {
          Log.debug(
            LogSubsystem.plugin,
            'session_capture: console message',
            data: {
              'elapsedMs': stopwatch.elapsedMilliseconds,
              'level': message.level.name,
              'message': message.message,
            },
          );
        }),
      );
    }

    // A page's own uncaught exception is otherwise invisible: a production
    // bundle typically strips `console.*` entirely, so this and the console
    // capture above can each catch a failure the other cannot. See
    // `PluginWebViewController`'s matching hook for the full account of why
    // `webview_flutter` needs this installed by hand at all, and why
    // `onPageStarted` — used just below — is as early as it can be done.
    unawaited(
      webController.addJavaScriptChannel(
        'SwayveWebViewError',
        onMessageReceived: (JavaScriptMessage message) {
          Log.warn(
            LogSubsystem.plugin,
            'session_capture: uncaught JS error',
            data: {
              'elapsedMs': stopwatch.elapsedMilliseconds,
              'payload': message.message,
            },
          );
        },
      ),
    );

    webController.setNavigationDelegate(
      NavigationDelegate(
        // Installs the `window.onerror`/`unhandledrejection` hook above.
        // Best-effort, not a guarantee: this is as early as any
        // cross-platform callback runs, but a page's very first inline
        // script could in principle still execute before this round trip
        // lands.
        //
        // Logged in its own right, too — confirmed live, a rapid run of
        // redirects between Google and YouTube can interrupt each other
        // (a `Frame load interrupted` / `-999` pair through
        // `onWebResourceError` for each one superseded) without any of them
        // ever reaching `onPageFinished` at all. Without a start logged for
        // every attempt, that whole sequence — which one began, which one
        // won — was invisible; only the interruptions were.
        onPageStarted: (url) {
          Log.debug(
            LogSubsystem.plugin,
            'session_capture: page started',
            data: {'elapsedMs': stopwatch.elapsedMilliseconds, 'url': url},
          );
          unawaited(
            webController.runJavaScript('''
(function () {
  if (window.__swayveErrorHookInstalled) return;
  window.__swayveErrorHookInstalled = true;
  window.onerror = function (message, source, lineno, colno, error) {
    try {
      window.SwayveWebViewError.postMessage(JSON.stringify({
        type: 'onerror',
        message: String(message),
        source: String(source),
        lineno: lineno,
        colno: colno,
        stack: error && error.stack ? String(error.stack) : null
      }));
    } catch (e) {}
  };
  window.addEventListener('unhandledrejection', function (event) {
    try {
      var reason = event.reason;
      window.SwayveWebViewError.postMessage(JSON.stringify({
        type: 'unhandledrejection',
        reason: reason && reason.stack ? String(reason.stack) : String(reason)
      }));
    } catch (e) {}
  });
})();
'''),
          );
        },
        // A transport-level failure — DNS, connection refused, a
        // certificate problem — for any request, main frame or not.
        onWebResourceError: (error) {
          Log.warn(
            LogSubsystem.plugin,
            'session_capture: resource error',
            data: {
              'elapsedMs': stopwatch.elapsedMilliseconds,
              'isForMainFrame': error.isForMainFrame,
              'errorType': error.errorType?.name,
              'errorCode': error.errorCode,
              'description': error.description,
              'url': error.url,
            },
          );
        },
        // A request that reached the server and got a real HTTP error back
        // — invisible to `onWebResourceError` above, which only sees a
        // request that never reached one at all.
        onHttpError: (error) {
          Log.warn(
            LogSubsystem.plugin,
            'session_capture: http error',
            data: {
              'elapsedMs': stopwatch.elapsedMilliseconds,
              'statusCode': error.response?.statusCode,
              'url': error.request?.uri.toString(),
            },
          );
        },
        // A custom URL scheme (`youtube://`, the App Store's
        // `itms-apps://`, …) is refused outright — a sign-in flow never
        // legitimately needs anything but `http(s)`, so this can only stop
        // an app hand-off, never break a real page.
        //
        // A plain `https://` address can *still* hand the user to a native
        // app, though, and confirmed live: YouTube Music's own sign-in
        // detour through `m.youtube.com` (an "identity_prompt" /
        // "channel_switcher" step, no less real a part of finishing sign-in
        // than any other) is exactly such an address — one the YouTube app
        // claims as a Universal Link. Blocking it outright would break that
        // legitimate detour rather than the hand-off; the fix instead is to
        // let the navigation happen, but never let *iOS* be the one deciding
        // how — cancelling the request WKWebView received from the page and
        // reissuing the identical URL through `loadRequest` ourselves is not
        // subject to the same Universal Link resolution a page-driven
        // navigation is, which is the standard fix for exactly this WKWebView
        // behaviour.
        //
        // Scoped to [_isKnownUniversalLinkRequest] specifically — see that
        // function's doc for why casting this wider, twice now, caused a
        // real regression each time — rather than to every navigation: the
        // cross-platform request here carries no HTTP method, so blindly
        // reissuing a page's own form submission (Google's sign-in pages are
        // full of those — a password, a 2FA code) would silently turn a
        // `POST` into a lost `GET`. This one exact address is never that.
        onNavigationRequest: (request) {
          final uri = Uri.tryParse(request.url);
          final scheme = uri?.scheme.toLowerCase();
          if (scheme != 'http' && scheme != 'https') {
            Log.debug(
              LogSubsystem.plugin,
              'session_capture: navigation request blocked (scheme)',
              data: {
                'elapsedMs': stopwatch.elapsedMilliseconds,
                'url': request.url,
                'isMainFrame': request.isMainFrame,
              },
            );
            return NavigationDecision.prevent;
          }
          if (uri != null &&
              _isKnownUniversalLinkRequest(uri) &&
              request.url != reissuedUrl) {
            reissuedUrl = request.url;
            Log.debug(
              LogSubsystem.plugin,
              'session_capture: reissuing navigation to dodge a universal '
              'link',
              data: {
                'elapsedMs': stopwatch.elapsedMilliseconds,
                'url': request.url,
              },
            );
            unawaited(webController.loadRequest(uri));
            return NavigationDecision.prevent;
          }
          if (request.url == reissuedUrl) reissuedUrl = null;
          Log.debug(
            LogSubsystem.plugin,
            'session_capture: navigation request',
            data: {
              'elapsedMs': stopwatch.elapsedMilliseconds,
              'url': request.url,
              'isMainFrame': request.isMainFrame,
            },
          );
          return NavigationDecision.navigate;
        },
        onPageFinished: (url) {
          final target = Uri.tryParse(url);
          final matched = target != null && isComplete(target);
          Log.debug(
            LogSubsystem.plugin,
            'session_capture: page finished',
            data: {
              'elapsedMs': stopwatch.elapsedMilliseconds,
              'url': url,
              'isCompleteMatch': matched,
              'alreadyCompleted': resultCompleter.isCompleted,
            },
          );
          // The redacted `«host»` a Diagnostics report shows for every one
          // of these lines makes Google's sign-in, the channel-switcher
          // step and the final signed-in page look identical; the page's
          // own title rarely is. Logged separately rather than folded into
          // the line above because it is a JavaScript round trip, not a
          // fact the navigation delegate already has in hand.
          unawaited(
            webController
                .runJavaScriptReturningResult('document.title')
                .then(
                  (title) {
                    Log.debug(
                      LogSubsystem.plugin,
                      'session_capture: page title',
                      data: {
                        'elapsedMs': stopwatch.elapsedMilliseconds,
                        'url': url,
                        'title': title,
                      },
                    );
                  },
                  onError: (Object error) {
                    Log.debug(
                      LogSubsystem.plugin,
                      'session_capture: page title probe failed',
                      data: {
                        'elapsedMs': stopwatch.elapsedMilliseconds,
                        'url': url,
                        'errorType': error.runtimeType.toString(),
                      },
                    );
                  },
                ),
          );
          if (resultCompleter.isCompleted || !matched) return;
          unawaited(_finishCapture(webController, target, resultCompleter));
        },
      ),
    );
    await webController.loadRequest(start);
    Log.debug(
      LogSubsystem.plugin,
      'session_capture: initial loadRequest returned',
      data: {'elapsedMs': stopwatch.elapsedMilliseconds},
    );

    final navigator = await _requireShellNavigator(stopwatch);
    final pushed = navigator.push<void>(
      MaterialPageRoute<void>(
        builder: (_) => SessionCaptureView(controller: webController),
      ),
    );
    Log.debug(
      LogSubsystem.plugin,
      'session_capture: pushed the sign-in view',
      data: {'elapsedMs': stopwatch.elapsedMilliseconds},
    );
    unawaited(
      pushed.then((_) {
        routePopped = true;
        if (!resultCompleter.isCompleted) {
          Log.info(
            LogSubsystem.plugin,
            'session_capture: dismissed without completing',
            data: {'elapsedMs': stopwatch.elapsedMilliseconds},
          );
          resultCompleter.complete(SwayveSessionCaptureResult.dismissed);
        }
      }),
    );

    final SwayveSessionCaptureResult result;
    try {
      result = timeout == null
          ? await resultCompleter.future
          : await resultCompleter.future.timeout(timeout);
    } on TimeoutException {
      Log.warn(
        LogSubsystem.plugin,
        'session_capture: timed out',
        data: {
          'elapsedMs': stopwatch.elapsedMilliseconds,
          'limitMs': timeout?.inMilliseconds,
        },
      );
      _popIfStillShowing(navigator, routePopped: routePopped);
      throw SwayvePluginTimeoutException(
        'Signing in to ${start.host} timed out.',
        limit: timeout,
      );
    }

    Log.info(
      LogSubsystem.plugin,
      'session_capture: finished',
      data: {
        'elapsedMs': stopwatch.elapsedMilliseconds,
        'outcome': result.outcome.name,
      },
    );
    _popIfStillShowing(navigator, routePopped: routePopped);
    return result;
  }

  Future<void> _finishCapture(
    WebViewController webController,
    Uri matchedUrl,
    Completer<SwayveSessionCaptureResult> resultCompleter,
  ) async {
    final captured = await _captureAll(webController, matchedUrl);
    if (resultCompleter.isCompleted) return;
    resultCompleter.complete(
      SwayveSessionCaptureResult(
        outcome: captured
            ? SwayveSessionCaptureOutcome.succeeded
            : SwayveSessionCaptureOutcome.captureFailed,
        completionUrl: matchedUrl,
      ),
    );
  }

  /// Extracts every declared artifact and writes it to [_credentials], or
  /// leaves the store untouched and returns false.
  ///
  /// `cookie_header` is a hard requirement — a plugin cannot sign in without
  /// one, so a failure here fails the whole capture. An empty
  /// `page_script:youtube_page_id` is not: see
  /// `plugins_settings_screen.dart`'s `_PageIdCaptureHelp` — most accounts
  /// have no secondary channel at all, and "nothing to write" is the correct,
  /// ordinary answer for those, not a failure. That help text is also why
  /// this treats an unrecognised `from` conservatively as a hard failure
  /// rather than silently skipping it: the manifest's own validation closes
  /// the vocabulary already, so reaching that branch means something this
  /// host does not understand was declared, and guessing at it is worse than
  /// refusing.
  Future<bool> _captureAll(
    WebViewController webController,
    Uri matchedUrl,
  ) async {
    Log.debug(
      LogSubsystem.plugin,
      'session_capture: capturing',
      data: {
        'matchedUrl': matchedUrl.toString(),
        'entries': _entries.map((e) => e.from).toList(),
      },
    );
    final toWrite = <String, String>{};
    for (final entry in _entries) {
      switch (entry.from) {
        case 'cookie_header':
          final value = await _captureCookieHeader(matchedUrl);
          Log.debug(
            LogSubsystem.plugin,
            'session_capture: cookie_header capture',
            data: {
              'found': value != null && value.isNotEmpty,
              // A count, never the cookies themselves — enough to tell "no
              // session at all" apart from "a session, just not the one
              // this needs" without logging anything sensitive.
              'cookieCount': value == null || value.isEmpty
                  ? 0
                  : value.split('; ').length,
            },
          );
          if (value == null || value.isEmpty) return false;
          toWrite[entry.asSecret] = value;
        case 'page_script:youtube_page_id':
          final value = await _capturePageId(webController);
          Log.debug(
            LogSubsystem.plugin,
            'session_capture: page_script:youtube_page_id capture',
            data: {'found': value != null && value.isNotEmpty},
          );
          if (value != null && value.isNotEmpty) {
            toWrite[entry.asSecret] = value;
          }
        default:
          Log.warn(
            LogSubsystem.plugin,
            'session_capture: unrecognised capture source',
            data: {'from': entry.from},
          );
          return false;
      }
    }
    for (final entry in toWrite.entries) {
      await _credentials.writeSecret(entry.key, entry.value);
    }
    return true;
  }

  /// The `Cookie:`-header-style string a plugin's plain HTTP requests need —
  /// every cookie the native cookie jar holds for [forUrl]'s host, joined the
  /// way a browser joins them onto one request rather than the
  /// `document.cookie`-shaped subset a page's own script could ever see. That
  /// distinction is the entire reason this capture method exists instead of
  /// running page script for it — see `_CookieCaptureHelp`'s doc comment for
  /// why `HttpOnly` cookies (the ones that actually carry a Google session)
  /// are invisible to `document.cookie` but not to this.
  Future<String?> _captureCookieHeader(Uri forUrl) async {
    try {
      final cookies = await WebViewCookieManager().getCookies(domain: forUrl);
      if (cookies.isEmpty) return null;
      return cookies
          .map((cookie) => '${cookie.name}=${cookie.value}')
          .join('; ');
    } catch (error, stack) {
      Log.warn(
        LogSubsystem.plugin,
        'session_capture: cookie_header capture threw',
        error: error,
      );
      Log.debug(LogSubsystem.plugin, stack.toString());
      return null;
    }
  }

  Future<String?> _capturePageId(WebViewController webController) async {
    try {
      final raw = await webController.runJavaScriptReturningResult(
        _pageIdExtractionScript,
      );
      return _decodeJsResult(raw);
    } catch (error, stack) {
      Log.warn(
        LogSubsystem.plugin,
        'session_capture: page_script:youtube_page_id capture threw',
        error: error,
      );
      Log.debug(LogSubsystem.plugin, stack.toString());
      return null;
    }
  }

  WebViewController _buildWebViewController() {
    final params = switch (WebViewPlatform.instance) {
      WebKitWebViewPlatform() => WebKitWebViewControllerCreationParams(),
      AndroidWebViewPlatform() => AndroidWebViewControllerCreationParams(),
      _ => const PlatformWebViewControllerCreationParams(),
    };
    final controller = WebViewController.fromPlatformCreationParams(params)
      // The page-id extraction step below is JavaScript from end to end;
      // there is no version of this feature that works with it off.
      ..setJavaScriptMode(JavaScriptMode.unrestricted);
    return controller;
  }

  /// A live `Navigator`, reached without a `BuildContext` — see this file's
  /// doc comment for why that is what [presentForSessionCapture] needs to be
  /// a complete, self-contained call.
  ///
  /// [ShellNavigation.current] is ordinarily non-null the instant a shell has
  /// ever built a frame, but `MobileShell` re-registers on every
  /// `initState`/`dispose` pair, and this method's caller reaches it right
  /// after `await`ing a WebView's first `loadRequest` — the one `await` in
  /// this whole flow with no bound on how long a cold WKWebView engine spin-up
  /// takes. If that happens to land inside the narrow window between an old
  /// shell instance disposing and a new one registering, a single read would
  /// fail a sign-in that a moment's patience would have found. Retried for a
  /// few seconds, briefly, rather than trusted on the first read alone.
  Future<NavigatorState> _requireShellNavigator(Stopwatch stopwatch) async {
    const pollInterval = Duration(milliseconds: 100);
    const giveUpAfter = Duration(seconds: 3);
    final deadline = DateTime.now().add(giveUpAfter);
    var attempts = 0;
    while (true) {
      final registered = ShellNavigation.isRegistered;
      final navigator = ShellNavigation.current;
      attempts++;
      // One line per attempt rather than only the outcome: a `false ->
      // true` flip partway through would prove the retry itself is what
      // fixed it; `false` (or `true` with `current` still null) for every
      // single attempt proves it never would have, no matter how long this
      // waited.
      Log.debug(
        LogSubsystem.plugin,
        'session_capture: navigator poll',
        data: {
          'attempt': attempts,
          'elapsedMs': stopwatch.elapsedMilliseconds,
          'shellRegistered': registered,
          'foundNavigator': navigator != null,
        },
      );
      if (navigator != null) {
        Log.info(
          LogSubsystem.plugin,
          'session_capture: found a shell navigator',
          data: {
            'attempts': attempts,
            'elapsedMs': stopwatch.elapsedMilliseconds,
          },
        );
        return navigator;
      }
      if (DateTime.now().isAfter(deadline)) {
        // Real diagnostics rather than a second guess: `isRegistered` tells
        // apart "no shell is alive at all" from "a shell is alive but its
        // GlobalKey never attached," which are different bugs with different
        // fixes.
        Log.warn(
          LogSubsystem.plugin,
          'session_capture: gave up waiting for a shell navigator',
          data: {
            'attempts': attempts,
            'elapsedMs': stopwatch.elapsedMilliseconds,
            'shellRegistered': registered,
            'hasBuiltAFrame': WidgetsBinding.instance.rootElement != null,
            'platform': Platform.operatingSystem,
          },
        );
        throw const SwayvePluginUnavailableException(
          'The app is not ready to present a sign-in view yet.',
        );
      }
      await Future<void>.delayed(pollInterval);
    }
  }

  void _popIfStillShowing(
    NavigatorState navigator, {
    required bool routePopped,
  }) {
    if (routePopped) return;
    try {
      if (navigator.canPop()) navigator.pop();
    } catch (_) {
      // Best-effort. Whatever left the navigator in a state this couldn't
      // pop cleanly is not a reason to turn a finished capture into a crash.
    }
  }
}

// -------------------------------------------------------------- js decoding

/// Ported from `plugins_settings_screen.dart`'s `_pageIdBookmarklet` — the
/// exact same `window.ytcfg.data_`/`yt.config_` reading and
/// `DELEGATED_SESSION_ID`/`DATASYNC_ID` fallback logic, minus the
/// bookmarklet's overlay UI and clipboard step, which existed only for a
/// human to copy-paste a value this class now writes straight to the
/// credential store itself.
///
/// Always evaluates to a string, never to `null` — an empty string stands
/// for "no secondary channel here", which mirrors `_PageIdCaptureHelp`'s own
/// account-has-no-second-channel message. This matters beyond style:
/// `webview_flutter_wkwebview`'s `runJavaScriptReturningResult` throws an
/// `ArgumentError` on iOS if the JavaScript result is actually `null`, so a
/// script whose "nothing found" answer is `null` would make the ordinary,
/// most common case throw on every single-channel account.
const String _pageIdExtractionScript = '''
(function() {
  var cfg = (window.ytcfg && window.ytcfg.data_) || (window.yt && window.yt.config_) || {};
  var pageId = cfg.DELEGATED_SESSION_ID || null;
  if (!pageId && cfg.DATASYNC_ID) {
    var parts = String(cfg.DATASYNC_ID).split('||');
    if (parts[1]) pageId = parts[0];
  }
  return pageId || '';
})();
''';

/// Reads what [_pageIdExtractionScript] returned, on whichever of the two
/// shapes `runJavaScriptReturningResult` actually hands back.
///
/// `webview_flutter_wkwebview` (iOS) bridges the JavaScript value directly:
/// the script above always returns a JS string, so [result] arrives as a
/// plain Dart `String` already. `webview_flutter_android` instead hands back
/// whatever Android's native `evaluateJavascript` gave it, which is the
/// *JSON encoding* of the JavaScript result — a string return value arrives
/// quoted and escaped (`"abc123"`, or `""` for the empty-string case), so it
/// has to be run back through [jsonDecode] before it means anything.
String? _decodeJsResult(Object result) {
  if (!Platform.isAndroid) {
    return result is String && result.isNotEmpty ? result : null;
  }
  if (result is! String || result.isEmpty || result == 'null') return null;
  try {
    final decoded = jsonDecode(result);
    return decoded is String && decoded.isNotEmpty ? decoded : null;
  } catch (_) {
    return null;
  }
}

// --------------------------------------------------------- manifest parsing

/// One entry from a manifest's `session_capture.capture` list.
class _SessionCaptureEntry {
  const _SessionCaptureEntry({required this.from, required this.asSecret});

  final String from;
  final String asSecret;
}

/// Reads `session_capture.capture` out of a plugin's raw manifest JSON.
///
/// Forgiving on purpose, the same way `InstalledPlugin.secretSettings` is:
/// manifest validation (`swayve-plugins`' own tooling) is what guarantees a
/// published plugin's block is well-formed before it ever reaches this app,
/// so a malformed entry reaching here means treating it as absent rather than
/// crashing a plugin's whole activation over one bad object.
List<_SessionCaptureEntry> _parseSessionCaptureEntries(
  Map<String, Object?>? manifest,
) {
  final capture = manifest?['capture'];
  if (capture is! List<Object?>) return const [];
  return [
    for (final item in capture)
      if (item is Map<String, Object?> &&
          item['from'] is String &&
          item['as_secret'] is String)
        _SessionCaptureEntry(
          from: item['from']! as String,
          asSecret: item['as_secret']! as String,
        ),
  ];
}
