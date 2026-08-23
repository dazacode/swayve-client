/// The host's real implementation of `SwayveWebViewController` — Android and
/// iOS only, matching `PluginVideoView`'s and `SessionCaptureController`'s
/// own "only where there is a web view to render into" rule.
///
/// This is the generic half of what `session_capture_controller.dart`
/// documents at length: `presentForResult` hands a plugin back the URL that
/// completed a web-view presentation, and does nothing else with it — no
/// cookie extraction, no page script, no credential ever passes through this
/// class. What the plugin does with that URL (read a `code` query
/// parameter, exchange it for a token, whatever) happens entirely on the
/// plugin's own side of `SwayvePluginContext`, over `context.http`. This is
/// what makes `SwayveCapability.webview`'s own doc comment true in practice
/// — "a sign-in flow needs a chrome, a cancel, a way to read the address it
/// is really talking to, and a redirect matcher" — those four things are
/// all this class provides, and nothing more.
///
/// Was a stub (`_UnsupportedWebViewController`, still in
/// `plugin_host_context.dart` for desktop) until the SoundCloud plugin
/// became the first in this codebase to actually call `context.webView`
/// directly for a real OAuth authorization-code flow — every plugin before
/// it that declared `webview` used it only for the *capability* (an embedded
/// playback surface, or the host-owned `session_capture` flow), never this
/// interface.
///
/// Deliberately its own implementation rather than sharing
/// `SessionCaptureController`'s internals, even though the two solve
/// overlapping problems (present a web view, find a navigator, handle
/// dismiss/timeout): that class is already shipped and in active use by the
/// YouTube Music sign-in flow, and refactoring it to share code with
/// something new is a regression risk on a working path for no benefit a
/// user would ever see. The two can be unified later if a third caller ever
/// makes the duplication actually cost something.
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

/// A real mobile Safari user agent — see `_buildWebViewController`'s doc for
/// why this is set explicitly rather than left at WKWebView's own default.
/// The exact iOS/WebKit point version does not need to track the device's
/// real one: a site checking for the `Version/x Safari/y` tokens at all is
/// checking for their presence, not pinning a specific release.
const String _iosSafariUserAgent =
    'Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) '
    'AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 '
    'Safari/604.1';

/// Parses [rawUrl] and returns it as a [Uri] only if it both parses and
/// satisfies [isComplete] — mirrors `plugin_webview_controller_desktop.dart`'s
/// function of the same name; kept as a separate top-level copy rather than a
/// shared import because the two files otherwise share no code and a
/// three-line pure function is not worth a coupling between them. Returns
/// `null` for an unparseable URL or one [isComplete] does not recognise —
/// both read as "not a completion" to every caller.
@visibleForTesting
Uri? matchCompletionUrl(String? rawUrl, bool Function(Uri url) isComplete) {
  if (rawUrl == null) return null;
  final target = Uri.tryParse(rawUrl);
  if (target == null || !isComplete(target)) return null;
  return target;
}

/// The real, platform-backed [SwayveWebViewController].
///
/// Stateless and shared across every plugin — unlike
/// [SwayveSessionCaptureController], which is built once per plugin so it
/// can carry that plugin's own manifest, this class needs nothing plugin-
/// specific: `isComplete` is supplied fresh on every call.
class PluginWebViewController implements SwayveWebViewController {
  const PluginWebViewController();

  @override
  Future<Uri?> presentForResult(
    Uri start, {
    required bool Function(Uri url) isComplete,
    Duration? timeout,
  }) async {
    final stopwatch = Stopwatch()..start();
    Log.info(
      LogSubsystem.plugin,
      'webview: presenting',
      data: {'start': start.toString(), 'timeoutMs': timeout?.inMilliseconds},
    );
    try {
      return await _present(
        start,
        isComplete: isComplete,
        timeout: timeout,
        stopwatch: stopwatch,
      );
    } catch (error, stack) {
      // The SDK's own exceptions (a timeout, most often) already say what
      // happened; this is the backstop for one that was not anticipated —
      // the same "log the unforeseen, let the SDK's own exceptions speak for
      // themselves" split `SessionCaptureController` follows.
      if (error is! SwayvePluginException) {
        Log.error(
          LogSubsystem.plugin,
          'webview: unanticipated exception',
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

  Future<Uri?> _present(
    Uri start, {
    required bool Function(Uri url) isComplete,
    required Duration? timeout,
    required Stopwatch stopwatch,
  }) async {
    final webController = _buildWebViewController();
    final resultCompleter = Completer<Uri?>();
    var routePopped = false;

    // WebKit-only: the cross-platform `NavigationDelegate` below has no
    // equivalent, because there is nothing cross-platform about intercepting
    // a page's own `console.*` calls. The Safari user agent alone did not
    // get SoundCloud's auth bundle to mount anything into `#app` — this is
    // the next layer down: whatever it logs on its way to failing, if it
    // logs anything at all.
    final platformController = webController.platform;
    if (platformController is WebKitWebViewController) {
      unawaited(
        platformController.setOnConsoleMessage((
          JavaScriptConsoleMessage message,
        ) {
          Log.debug(
            LogSubsystem.plugin,
            'webview: console message',
            data: {
              'elapsedMs': stopwatch.elapsedMilliseconds,
              'level': message.level.name,
              'message': message.message,
            },
          );
        }),
      );
    }

    // `console.*` is silent by default in a production bundle — most
    // minifiers strip it — so an uncaught exception that never explicitly
    // logs itself would produce nothing on either channel above and look
    // identical to a page that simply chose not to log anything. Neither
    // `webview_flutter` nor its WebKit implementation exposes `window.onerror`
    // or `unhandledrejection` directly, so this installs both by hand: a
    // channel for the page to report through, and the actual hook injected
    // as early as `onPageStarted` fires (see the delegate below) — before
    // this page's own bundle scripts have had a chance to run, though not
    // necessarily before its very first inline `<script>` tag, which is as
    // early as a cross-process round trip can land.
    unawaited(
      webController.addJavaScriptChannel(
        'SwayveWebViewError',
        onMessageReceived: (JavaScriptMessage message) {
          Log.warn(
            LogSubsystem.plugin,
            'webview: uncaught JS error',
            data: {
              'elapsedMs': stopwatch.elapsedMilliseconds,
              'payload': message.message,
            },
          );
        },
      ),
    );

    // Called from `onPageFinished` below — see the comment there for why —
    // and again a couple of times after a delay, since a first probe taken
    // milliseconds after "finished" only proves what the page looked like
    // at that instant. A single-page app that is still fetching its own
    // config or hydrating would look identically sparse at that moment
    // whether it goes on to render a sign-in form a second later or never
    // does at all; only a later probe tells those apart.
    //
    // `JSON.stringify` rather than returning a bare JS object:
    // `runJavaScriptReturningResult`'s marshalling of a plain object differs
    // across the Android/iOS platform implementations, where a JSON string
    // is unambiguous on both and decoded here with `dart:convert` instead.
    // Best-effort and diagnostic-only throughout: a script error (a page
    // whose CSP disallows `evaluateJavaScript`) is logged and otherwise
    // ignored, never allowed to affect the sign-in flow itself.
    Future<void> probeDom(String label) async {
      // Diagnostic-only: nothing reads what this fetches unless [Log.debug]
      // would actually be recorded. The DOM dump itself — a JS round trip
      // per call, three of them scheduled per page finish — is skipped
      // entirely rather than fetched and then silently discarded, which is
      // what running unconditionally here amounted to now that the
      // DataDome/blank-sheet bug this exists to diagnose is understood and
      // fixed (see `_buildWebViewController`'s user-agent comment above).
      if (!Log.verbose) return;
      try {
        final raw = await webController.runJavaScriptReturningResult(
          'JSON.stringify({'
          'readyState: document.readyState,'
          'href: String(location.href),'
          'title: document.title,'
          'bodyLength: document.body ? document.body.innerHTML.length : -1,'
          'snippet: document.body ? document.body.innerHTML.slice(0, 1500) '
          ': null'
          '})',
        );
        final decoded =
            jsonDecode(raw is String ? raw : raw.toString())
                as Map<String, Object?>;
        Log.debug(
          LogSubsystem.plugin,
          'webview: rendered content probe',
          data: {
            'elapsedMs': stopwatch.elapsedMilliseconds,
            'label': label,
            ...decoded,
          },
        );
      } catch (error) {
        Log.debug(
          LogSubsystem.plugin,
          'webview: rendered content probe failed',
          data: {
            'elapsedMs': stopwatch.elapsedMilliseconds,
            'label': label,
            'errorType': error.runtimeType.toString(),
          },
        );
      }
    }

    webController.setNavigationDelegate(
      NavigationDelegate(
        // Checked here, before the browser ever decides whether to render or
        // download the target, rather than only in `onPageFinished` below —
        // ported from a real bug found on the desktop sibling of this class
        // (`DesktopPluginWebViewController`): a redirect target the browser
        // decides to treat as a *download* rather than a page (any response
        // whose content type isn't HTML) never fires `onPageFinished` for
        // that navigation, so a completion check living only there can never
        // see it, no matter what the user did. No mobile plugin's redirect
        // target has actually triggered this yet — SoundCloud's and YouTube
        // Music's both happen to render as real HTML — but the failure mode
        // is about how the *destination* responds, not about anything mobile
        // vs. desktop, so it is exactly as latent here. Matching in the
        // request itself means completion no longer depends on that at all.
        onNavigationRequest: (request) {
          final completionTarget = matchCompletionUrl(request.url, isComplete);
          if (completionTarget != null) {
            Log.debug(
              LogSubsystem.plugin,
              'webview: navigation request matched completion',
              data: {
                'elapsedMs': stopwatch.elapsedMilliseconds,
                'url': request.url,
                'alreadyCompleted': resultCompleter.isCompleted,
              },
            );
            if (!resultCompleter.isCompleted) {
              resultCompleter.complete(completionTarget);
            }
            return NavigationDecision.prevent;
          }
          // A sign-in page can offer, or itself trigger, a hand-off to a
          // native app that claims the destination via a custom URL scheme —
          // confirmed live on the YouTube Music session-capture flow this
          // class's own sibling drives (see that file's matching comment),
          // which dropped the user into the native YouTube app instead of
          // back inside Swayve. `http(s)` is the only thing a sign-in flow
          // ever legitimately needs, so refusing everything else is safe
          // rather than a guess at which scheme to block: it cannot break
          // any real page, only stop this app from leaving.
          final scheme = Uri.tryParse(request.url)?.scheme.toLowerCase();
          final allowed = scheme == 'http' || scheme == 'https';
          if (!allowed) {
            Log.debug(
              LogSubsystem.plugin,
              'webview: navigation request blocked',
              data: {
                'elapsedMs': stopwatch.elapsedMilliseconds,
                'url': request.url,
                'isMainFrame': request.isMainFrame,
              },
            );
          }
          return allowed
              ? NavigationDecision.navigate
              : NavigationDecision.prevent;
        },
        // Installs the `window.onerror`/`unhandledrejection` hook described
        // above. `onPageStarted` is as early as this delegate can act —
        // there is no earlier "before any of the page's own script has run"
        // callback available cross-platform — so this is a best effort, not
        // a guarantee: an exception thrown by the page's very first inline
        // script could in principle still beat this round trip. One later,
        // thrown from either of the two bundle scripts actually responsible
        // for mounting `#app`, should not.
        onPageStarted: (url) {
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
        // Logged on every finish, not only a completion match — the
        // completion-only version of this line left "the sheet opened and
        // sat there blank" indistinguishable from "the page never finished
        // loading at all". Both look identical from the caller's side: no
        // log line and an eventual manual dismiss.
        onPageFinished: (url) {
          final target = Uri.tryParse(url);
          final matched = target != null && isComplete(target);
          Log.debug(
            LogSubsystem.plugin,
            'webview: page finished',
            data: {
              'elapsedMs': stopwatch.elapsedMilliseconds,
              'url': url,
              'isCompleteMatch': matched,
              'alreadyCompleted': resultCompleter.isCompleted,
            },
          );
          // Distinguishes "the destination never rendered anything" from
          // "it rendered something the user never saw" — a blank sheet with
          // no resource error is consistent with either, and they call for
          // different fixes (the destination itself, versus this app's
          // WKWebView configuration). Reads the DOM the host's own web view
          // is already showing, not anything routed through the plugin — no
          // plugin ever sees this; `SwayveWebViewController.presentForResult`
          // still only ever hands one back a completion `Uri`.
          unawaited(probeDom('onPageFinished'));
          // Guarded on the way out, not just the way in: the sheet can be
          // dismissed during either delay, and probing a web view whose
          // route has already been popped would be reading a torn-down
          // platform view for a probe nobody can act on any more.
          unawaited(
            Future<void>.delayed(const Duration(seconds: 2)).then((_) {
              if (!routePopped) unawaited(probeDom('+2s'));
            }),
          );
          unawaited(
            Future<void>.delayed(const Duration(seconds: 5)).then((_) {
              if (!routePopped) unawaited(probeDom('+5s'));
            }),
          );
          if (resultCompleter.isCompleted || !matched) return;
          resultCompleter.complete(target);
        },
        // A main-frame load failure is exactly the other candidate for a
        // silently blank sheet — logged rather than surfaced, since this
        // delegate has no way to tell a fatal main-frame failure from a
        // subresource (an ad tracker, a font) failing on a page that still
        // renders fine.
        onWebResourceError: (error) {
          Log.warn(
            LogSubsystem.plugin,
            'webview: resource error',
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
        // `onWebResourceError` above is a transport-level failure (DNS,
        // connection refused, a certificate problem) — it does not fire for
        // a request that reached the server and got a real HTTP error back,
        // which is exactly what a bot-detection layer serving a 403 to a
        // script request would produce. This is the one place a blocked
        // bundle load would show up.
        onHttpError: (error) {
          Log.warn(
            LogSubsystem.plugin,
            'webview: http error',
            data: {
              'elapsedMs': stopwatch.elapsedMilliseconds,
              'statusCode': error.response?.statusCode,
              'url': error.request?.uri.toString(),
            },
          );
        },
      ),
    );
    await webController.loadRequest(start);

    final navigator = await _requireShellNavigator(stopwatch);
    final pushed = navigator.push<void>(
      MaterialPageRoute<void>(
        builder: (_) => SessionCaptureView(controller: webController),
      ),
    );
    unawaited(
      pushed.then((_) {
        routePopped = true;
        if (!resultCompleter.isCompleted) {
          Log.info(
            LogSubsystem.plugin,
            'webview: dismissed without completing',
            data: {'elapsedMs': stopwatch.elapsedMilliseconds},
          );
          resultCompleter.complete(null);
        }
      }),
    );

    final Uri? result;
    try {
      result = timeout == null
          ? await resultCompleter.future
          : await resultCompleter.future.timeout(timeout);
    } on TimeoutException {
      Log.warn(
        LogSubsystem.plugin,
        'webview: timed out',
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
      'webview: finished',
      data: {
        'elapsedMs': stopwatch.elapsedMilliseconds,
        'completed': result != null,
      },
    );
    _popIfStillShowing(navigator, routePopped: routePopped);
    return result;
  }

  WebViewController _buildWebViewController() {
    final params = switch (WebViewPlatform.instance) {
      WebKitWebViewPlatform() => WebKitWebViewControllerCreationParams(),
      AndroidWebViewPlatform() => AndroidWebViewControllerCreationParams(),
      _ => const PlatformWebViewControllerCreationParams(),
    };
    final controller = WebViewController.fromPlatformCreationParams(params)
      ..setJavaScriptMode(JavaScriptMode.unrestricted);
    // WKWebView's default user agent is real Safari's own string minus the
    // `Version/x.y Safari/z` tokens — the one difference a site's bot
    // detection needs to tell "an app's embedded browser" from "Safari
    // itself" apart, confirmed live against SoundCloud's own sign-in page:
    // it loads (200, no resource error) and its bundle scripts run, but
    // `#app` never gets anything mounted into it — a `window.__sc_features`
    // flag on that same page names DataDome as the thing guarding it.
    // Presenting as unmodified Safari is the standard way an embedded OAuth
    // web view avoids being singled out by that check; nothing else about
    // the request changes.
    if (Platform.isIOS) {
      controller.setUserAgent(_iosSafariUserAgent);
    }
    return controller;
  }

  /// A live `Navigator`, reached without a `BuildContext` — see
  /// `SessionCaptureController`'s matching method for why this class needs
  /// one at all and why a brief retry (rather than a single read) covers the
  /// genuine case: a shell not yet registered on the very first frame.
  ///
  /// [giveUpAfter] was once widened from `SessionCaptureController`'s three
  /// seconds to eight, on the theory that a slow real device just needed
  /// longer — it didn't; a device trace showed `shellRegistered=false` for
  /// the *entire* eight-second window, twice in the same session, well after
  /// the shell was visibly on screen. The real cause was
  /// `ShellNavigation.unregister` clearing the registration unconditionally:
  /// when `MobileShell` remounted once at launch (moving off the
  /// first-launch introduction), the outgoing instance's `dispose` ran after
  /// the incoming instance's `initState` and wiped out its registration for
  /// the rest of the process. Fixed at the source in `ShellNavigation`
  /// (ownership-checked register/unregister) — this retry is left in place
  /// only for the first-frame race it was always meant for.
  Future<NavigatorState> _requireShellNavigator(Stopwatch stopwatch) async {
    const pollInterval = Duration(milliseconds: 100);
    const giveUpAfter = Duration(seconds: 8);
    final deadline = DateTime.now().add(giveUpAfter);
    var attempts = 0;
    while (true) {
      final registered = ShellNavigation.isRegistered;
      final navigator = ShellNavigation.current;
      attempts++;
      // One line per attempt rather than only the outcome — see
      // `SessionCaptureController`'s matching comment: a `false -> true`
      // flip partway through proves the retry itself is what fixed it,
      // where `false` for every attempt proves it never would have.
      Log.debug(
        LogSubsystem.plugin,
        'webview: navigator poll',
        data: {
          'attempt': attempts,
          'elapsedMs': stopwatch.elapsedMilliseconds,
          'shellRegistered': registered,
          'foundNavigator': navigator != null,
        },
      );
      if (navigator != null) return navigator;
      if (DateTime.now().isAfter(deadline)) {
        Log.warn(
          LogSubsystem.plugin,
          'webview: gave up waiting for a shell navigator',
          data: {
            'attempts': attempts,
            'elapsedMs': stopwatch.elapsedMilliseconds,
            'shellRegistered': registered,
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
      // pop cleanly is not a reason to turn a finished flow into a crash.
    }
  }
}

/// No web view surface on a platform `webview_flutter` has no backend for —
/// the same refusal `SessionCaptureController`'s
/// `_UnsupportedSessionCaptureController` gives, for the same reason.
class UnsupportedPluginWebViewController implements SwayveWebViewController {
  const UnsupportedPluginWebViewController();

  @override
  Future<Uri?> presentForResult(
    Uri start, {
    required bool Function(Uri url) isComplete,
    Duration? timeout,
  }) {
    throw const SwayvePluginUnsupportedException(
      'The in-app web view is not available on this platform.',
    );
  }
}
