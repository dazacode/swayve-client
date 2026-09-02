/// The host's real implementation of `SwayveWebViewController` on Windows —
/// the desktop counterpart of `plugin_webview_controller.dart`'s
/// `PluginWebViewController`, which covers Android/iOS.
///
/// `webview_flutter` (the mobile implementation's package) ships no Windows
/// or Linux backend at all, which is what left `PluginHostContext._webView`
/// throwing `SwayvePluginUnsupportedException` unconditionally on every
/// desktop platform — invisible until a plugin actually needed a real
/// interactive OAuth flow there (iBroadcast, then SoundCloud) rather than
/// only the mobile-only `session_capture` shortcut `_UnsupportedSessionCaptureController`
/// still refuses on desktop today (see `plugin_host_context.dart` — that
/// refusal is unrelated to this class and stays exactly as it is).
/// `flutter_inappwebview` is the package chosen to close that gap: one API
/// with a genuine Windows (WebView2-backed) platform implementation behind
/// it. `flutter_inappwebview` also ships a Linux backend (WPE-WebKit-backed,
/// added in its `6.2.0-beta` line), but this repo stays pinned to the
/// `6.1.5` stable line, which has no Linux implementation at all — see that
/// dependency's doc comment in pubspec.yaml for why (a WebKitGTK 2.40+
/// toolchain no mainstream distro packages yet). `PluginHostContext` routes
/// Linux to `UnsupportedPluginWebViewController` accordingly, same as macOS,
/// which is deliberately left there too — this repo has no `macos/` runner
/// project to wire a native backend into yet, even though
/// `flutter_inappwebview` itself also covers macOS.
///
/// ## Same contract, different package
///
/// This mirrors `PluginWebViewController` behaviour for behaviour: navigate
/// to a start URL, watch every navigation for a match against the caller's
/// `isComplete`, block any non-http(s) navigation attempt, respect an
/// optional timeout, resolve to `null` on a dismiss without completing, and
/// log through `Log`/`LogSubsystem.plugin` with the same message strings and
/// data shapes that class uses — so a Diagnostics export reads the same way
/// regardless of which platform produced it. What does not carry over is the
/// mobile file's DataDome/console-probing diagnostics
/// (`probeDom`, the injected `window.onerror` hook): those exist to chase one
/// specific mobile bug (SoundCloud's sign-in bundle silently failing to mount
/// under WKWebView's default user agent) that has no proven desktop
/// equivalent — WebView2 and WPE WebKit both present as their own real
/// browser engines already, and live verification against iBroadcast's and
/// SoundCloud's own sign-in pages on Windows (see this PR's own notes) showed
/// no reason to carry the extra machinery over speculatively. If a real
/// desktop rendering bug turns up later, that diagnostic can be ported the
/// same way this whole file was.
///
/// ## No pre-built controller to configure
///
/// `webview_flutter`'s `WebViewController` is built and configured before
/// the widget that shows it exists — `PluginWebViewController._buildWebViewController`
/// does that, then hands the finished controller to `SessionCaptureView`.
/// `flutter_inappwebview`'s `InAppWebView` is the opposite shape: it owns its
/// own controller lifecycle, handed back only once through `onWebViewCreated`
/// after the widget has actually mounted. Every callback this class cares
/// about — navigation policy, load-finished, errors — is instead wired
/// directly onto the `InAppWebView` widget's own constructor parameters, all
/// closing over the same `resultCompleter`/`stopwatch` state
/// `PluginWebViewController._present` uses.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:material_ui/material_ui.dart';
import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart';

import '../../app/router.dart' show ShellNavigation;
import '../diagnostics/log.dart';
import '../diagnostics/log_event.dart';
import '../widgets/plugin_webview_desktop_view.dart';

/// Best-effort count of live `msedgewebview2.exe` processes, logged around
/// every present/dispose to chase a suspected leak: a Windows user hit
/// `CONNECTION_ABORTED` on a second sign-in attempt in the same app session
/// right after a first attempt that loaded fine, with dozens of
/// `msedgewebview2.exe` processes still alive at the time. That process count
/// alone is not proof of a leak — WebView2 legitimately spawns several child
/// processes (GPU, network service, crashpad, one or more renderers) per
/// active page — but logging it on every call turns "is this number growing
/// call over call, and does it fall back down after disposal" from a guess
/// into something the next Diagnostics export can actually show. Windows
/// only (`tasklist`); a no-op everywhere else this controller could
/// theoretically run.
Future<void> _logWebviewProcessCount(String label, Stopwatch stopwatch) async {
  if (!Platform.isWindows) return;
  try {
    final result = await Process.run('tasklist', const [
      '/FI',
      'IMAGENAME eq msedgewebview2.exe',
      '/FI',
      'STATUS eq RUNNING',
      '/NH',
    ], stdoutEncoding: SystemEncoding());
    final lines = (result.stdout as String)
        .split('\n')
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList();
    // A clean "no tasks" reply from `tasklist` is itself one non-empty line
    // (an INFO message, not a process row), so a real count of zero would
    // otherwise register as one.
    final count = lines
        .where((line) => line.contains('msedgewebview2.exe'))
        .length;
    Log.debug(
      LogSubsystem.plugin,
      'webview: msedgewebview2.exe process count',
      data: {
        'elapsedMs': stopwatch.elapsedMilliseconds,
        'label': label,
        'count': count,
      },
    );
  } catch (error) {
    // Diagnostic-only: never let a failure to shell out to `tasklist` affect
    // the sign-in flow itself.
    Log.debug(
      LogSubsystem.plugin,
      'webview: msedgewebview2.exe process count failed',
      data: {
        'elapsedMs': stopwatch.elapsedMilliseconds,
        'label': label,
        'errorType': error.runtimeType.toString(),
      },
    );
  }
}

/// Whether [url] is a scheme this webview is willing to navigate to.
///
/// http(s)-only — see `shouldOverrideUrlLoading`'s doc comment in
/// [DesktopPluginWebViewController._present] for why. Pulled out as its own
/// function, rather than left inline in that closure, purely so it has
/// something to be tested against directly: everything else in this file's
/// navigation handling needs a live `InAppWebViewController`
/// (`flutter_inappwebview`'s own object, backed by a real WebView2/WPE
/// WebKit runtime) to even construct, but this one decision — allow or
/// refuse — never touches either.
@visibleForTesting
bool isAllowedWebviewScheme(Uri? url) {
  final scheme = url?.scheme.toLowerCase();
  return scheme == 'http' || scheme == 'https';
}

/// Parses [rawUrl] and returns it as a [Uri] only if it both parses and
/// satisfies [isComplete] — the same two checks `onLoadStop` runs before
/// deciding whether a finished page load is the sign-in flow's actual
/// completion, extracted for the same testability reason as
/// [isAllowedWebviewScheme] above. Returns `null` for an unparseable URL or
/// one [isComplete] does not recognise — both read as "not done yet" to the
/// caller, exactly as they do inline in `onLoadStop`.
@visibleForTesting
Uri? matchCompletionUrl(String? rawUrl, bool Function(Uri url) isComplete) {
  if (rawUrl == null) return null;
  final target = Uri.tryParse(rawUrl);
  if (target == null || !isComplete(target)) return null;
  return target;
}

/// The real, `flutter_inappwebview`-backed [SwayveWebViewController] for
/// Windows.
///
/// Stateless and shared across every plugin, for the same reason
/// [PluginWebViewController] on mobile is: `isComplete` is supplied fresh on
/// every call, and nothing plugin-specific needs to live on this object
/// between calls.
class DesktopPluginWebViewController implements SwayveWebViewController {
  const DesktopPluginWebViewController();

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
      // Same split as the mobile implementation: the SDK's own exceptions
      // (a timeout, most often) already say what happened, so only an
      // unanticipated one is worth its own error line.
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
    final resultCompleter = Completer<Uri?>();
    var routePopped = false;

    await _logWebviewProcessCount('before-present', stopwatch);

    final webView = InAppWebView(
      initialUrlRequest: URLRequest(url: WebUri(start.toString())),
      initialSettings: InAppWebViewSettings(javaScriptEnabled: true),
      // Confirms the native controller actually came up — a hang before this
      // fires would mean the WebView2 environment itself failed to
      // initialise, which would otherwise look identical to a slow page load
      // with only the callbacks below to go on.
      onWebViewCreated: (controller) {
        Log.debug(
          LogSubsystem.plugin,
          'webview: controller created',
          data: {'elapsedMs': stopwatch.elapsedMilliseconds},
        );
      },
      // Proves a navigation was actually attempted, not just requested —
      // `shouldOverrideUrlLoading` above only says whether a navigation was
      // *allowed*, not whether it went anywhere. Without this, a request
      // that never left the process (a DNS failure before any packet went
      // out, say) looks identical in the logs to one that started and then
      // aborted mid-flight.
      onLoadStart: (controller, url) {
        Log.debug(
          LogSubsystem.plugin,
          'webview: load started',
          data: {
            'elapsedMs': stopwatch.elapsedMilliseconds,
            'url': url?.toString(),
          },
        );
      },
      // Checked here, before the browser ever decides whether to render or
      // download the target, rather than only in `onLoadStop` below —
      // learned the hard way. A redirect target's own doc comment
      // (`kIBroadcastRedirectUri`/`kOAuthRedirectUri`) has always claimed
      // this "matches on the navigation attempt itself, not on what the
      // destination serves", but until this fix that was only true for a
      // destination that actually finishes as a rendered page. A redirect
      // target WebView2 decides to treat as a *download* (any response
      // without an HTML content type, including a plain extensionless static
      // file — exactly what this plugin's own GitHub Pages callback page
      // turned out to be) never fires `onLoadStop` for that navigation at
      // all: the main frame never really navigates there, so a
      // completion check that only lived in `onLoadStop` could never see it,
      // no matter what the user clicked. Matching here instead means the
      // browser is stopped from ever attempting to fetch the target as a
      // page or a download in the first place — the completion check no
      // longer depends on how the destination happens to respond.
      shouldOverrideUrlLoading: (controller, navigationAction) async {
        final url = navigationAction.request.url;
        final completionTarget = matchCompletionUrl(
          url?.toString(),
          isComplete,
        );
        if (completionTarget != null) {
          Log.debug(
            LogSubsystem.plugin,
            'webview: navigation request matched completion',
            data: {
              'elapsedMs': stopwatch.elapsedMilliseconds,
              'url': url?.toString(),
              'alreadyCompleted': resultCompleter.isCompleted,
            },
          );
          if (!resultCompleter.isCompleted) {
            resultCompleter.complete(completionTarget);
          }
          return NavigationActionPolicy.CANCEL;
        }
        // http(s)-only, for the same reason `PluginWebViewController`'s
        // `NavigationDelegate.onNavigationRequest` refuses everything else: a
        // sign-in page can offer, or itself trigger, a hand-off to some
        // other scheme (a native-app deep link, a custom protocol) that this
        // app has no business following from inside a plugin sign-in sheet.
        // Refusing is safe rather than a guess at which scheme to allow
        // through — it cannot break any real sign-in page, only stop this
        // app from leaving one.
        final allowed = isAllowedWebviewScheme(url);
        if (!allowed) {
          Log.debug(
            LogSubsystem.plugin,
            'webview: navigation request blocked',
            data: {
              'elapsedMs': stopwatch.elapsedMilliseconds,
              'url': url?.toString(),
              'isMainFrame': navigationAction.isForMainFrame,
            },
          );
        }
        return allowed
            ? NavigationActionPolicy.ALLOW
            : NavigationActionPolicy.CANCEL;
      },
      // Cheap and always available on every desktop backend, unlike the
      // mobile implementation's console hook, which only exists on the
      // WebKit branch because `webview_flutter`'s cross-platform delegate has
      // no equivalent. Left at `Log.debug` so it costs nothing unless
      // `Log.verbose` is already on.
      onConsoleMessage: (controller, consoleMessage) {
        Log.debug(
          LogSubsystem.plugin,
          'webview: console message',
          data: {
            'elapsedMs': stopwatch.elapsedMilliseconds,
            'level': consoleMessage.messageLevel.toString(),
            'message': consoleMessage.message,
          },
        );
      },
      // Logged on every finish, not only a completion match — see
      // `PluginWebViewController.onPageFinished`'s matching comment: without
      // this, a sheet that opened and sat there blank is indistinguishable
      // from one that never finished loading at all.
      onLoadStop: (controller, url) {
        final target = matchCompletionUrl(url?.toString(), isComplete);
        Log.debug(
          LogSubsystem.plugin,
          'webview: page finished',
          data: {
            'elapsedMs': stopwatch.elapsedMilliseconds,
            'url': url?.toString(),
            'isCompleteMatch': target != null,
            'alreadyCompleted': resultCompleter.isCompleted,
          },
        );
        if (resultCompleter.isCompleted || target == null) return;
        resultCompleter.complete(target);
      },
      // Transport-level failure — DNS, connection refused, a certificate
      // problem. Does not fire for a request that reached the server and got
      // a real HTTP error back; see `onReceivedHttpError` below for that.
      onReceivedError: (controller, request, error) {
        Log.warn(
          LogSubsystem.plugin,
          'webview: resource error',
          data: {
            'elapsedMs': stopwatch.elapsedMilliseconds,
            'isForMainFrame': request.isForMainFrame,
            'errorType': error.type.toString(),
            'description': error.description,
            'url': request.url.toString(),
          },
        );
      },
      // The one place a blocked bundle load — a bot-detection layer serving
      // a 403 to a script request, say — would show up: `onReceivedError`
      // above never fires for a request that reached the server and got a
      // real HTTP status back.
      onReceivedHttpError: (controller, request, errorResponse) {
        Log.warn(
          LogSubsystem.plugin,
          'webview: http error',
          data: {
            'elapsedMs': stopwatch.elapsedMilliseconds,
            'statusCode': errorResponse.statusCode,
            'url': request.url.toString(),
          },
        );
      },
    );

    final navigator = await _requireShellNavigator(stopwatch);
    final pushed = navigator.push<void>(
      MaterialPageRoute<void>(
        builder: (_) => PluginWebViewDesktopView(webView: webView),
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
      unawaited(_logProcessCountAfterDisposal(stopwatch));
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
    unawaited(_logProcessCountAfterDisposal(stopwatch));
    return result;
  }

  /// Logs the process count once right after the route pops, and again a
  /// couple of seconds later, since WebView2 tearing down its child
  /// processes is not necessarily synchronous with the Flutter widget that
  /// hosted it leaving the tree — a count taken only at the moment of pop
  /// could read as "still leaking" when it was really just "hasn't finished
  /// closing yet".
  Future<void> _logProcessCountAfterDisposal(Stopwatch stopwatch) async {
    await _logWebviewProcessCount('after-pop', stopwatch);
    await Future<void>.delayed(const Duration(seconds: 3));
    await _logWebviewProcessCount('after-pop+3s', stopwatch);
  }

  /// A live `Navigator`, reached without a `BuildContext` — identical in
  /// every particular to `PluginWebViewController._requireShellNavigator`.
  /// See that method's doc comment for the full history of why this retries
  /// rather than reading `ShellNavigation.current` once.
  Future<NavigatorState> _requireShellNavigator(Stopwatch stopwatch) async {
    const pollInterval = Duration(milliseconds: 100);
    const giveUpAfter = Duration(seconds: 8);
    final deadline = DateTime.now().add(giveUpAfter);
    var attempts = 0;
    while (true) {
      final registered = ShellNavigation.isRegistered;
      final navigator = ShellNavigation.current;
      attempts++;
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
      // Best-effort, same as the mobile implementation: whatever left the
      // navigator in a state this couldn't pop cleanly is not a reason to
      // turn a finished flow into a crash.
    }
  }
}
