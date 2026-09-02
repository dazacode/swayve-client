import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../core/database/app_database.dart';
import '../../core/diagnostics/log.dart';
import '../../core/diagnostics/log_event.dart';
import '../../core/services/app_paths.dart';
import 'cloudflared_binary.dart';

/// Which kind of tunnel is in use.
enum RelayMode {
  /// Zero setup: a random `*.trycloudflare.com` URL, minted fresh every time
  /// the tunnel starts and gone the moment it stops. The default, because it
  /// costs a person nothing to try.
  quick,

  /// A stable hostname under a domain the person owns, on a free Cloudflare
  /// account. Needs one-time setup ([RelayManager.beginNamedTunnelSetup] and
  /// [RelayManager.createNamedTunnel]) before it can be started.
  named,
}

enum RelayState { off, starting, running, failed }

/// What the off-Wi-Fi sharing switch reads.
class RelayStatus {
  const RelayStatus({
    required this.state,
    this.mode,
    this.publicUrl,
    this.error,
  });

  static const off = RelayStatus(state: RelayState.off);

  final RelayState state;
  final RelayMode? mode;

  /// The address a phone can reach this library at from off this network.
  /// Set only once [state] is [RelayState.running].
  final String? publicUrl;

  /// Why it is not running, as a sentence for the person at this computer.
  ///
  /// Set only once [state] is [RelayState.failed]. This is shown verbatim on
  /// the Sharing screen, which is why nothing that reaches it is allowed to
  /// be an exception's `toString`, an exit code, or the name of the program
  /// this feature happens to run underneath. None of those three are things
  /// somebody chose to install or can do anything about; the matching detail
  /// goes to the log instead, at the moment the status is set.
  final String? error;
}

/// A relay failure that already knows how to explain itself.
///
/// The two places that give up on a tunnel used to `throw Exception(...)`,
/// and [RelayManager.start] caught it and put `'$error'` on screen — which
/// rendered the literal word `Exception: ` in front of a developer's
/// sentence, on the Sharing screen, in a product that has an error style. The
/// exception now carries the two halves separately: [message] is what the
/// screen gets, [detail] is what the log gets, and neither is asked to do the
/// other's job.
class _RelayFailure implements Exception {
  const _RelayFailure(this.message, this.detail);

  /// A sentence for the Sharing screen.
  final String message;

  /// What actually happened, for the log.
  final String detail;

  @override
  String toString() => detail;
}

/// Runs cloudflared as a subprocess so a Library Card's invite can be
/// redeemed from off this Wi-Fi network.
///
/// Purely a transport. Nothing here knows about invites, tokens or grants —
/// it hands `LibraryServer` a public URL that proxies straight to the same
/// `127.0.0.1:<port>` it already answers on, and every request that arrives
/// through it is authenticated exactly as a LAN one is. Turning this on
/// widens *where* a phone can reach the library from; it does not widen what
/// the library will answer once it is reached.
class RelayManager extends ChangeNotifier {
  RelayManager({
    required AppDatabase database,
    required int? Function() portProvider,
  }) : _db = database,
       _portProvider = portProvider;

  final AppDatabase _db;

  /// Asked for live, at every start — never cached. The library server can
  /// walk to a different port than its preferred one (`kPortSearchSpan`), and
  /// a relay pointed at a stale one would proxy to nothing.
  final int? Function() _portProvider;

  Process? _process;
  StreamSubscription<String>? _stderrSub;
  RelayStatus _status = RelayStatus.off;

  RelayStatus get status => _status;

  void _setStatus(RelayStatus status) {
    _status = status;
    notifyListeners();
  }

  // ------------------------------------------------------------- lifecycle

  Future<void> start({RelayMode mode = RelayMode.quick}) async {
    if (_status.state == RelayState.starting ||
        _status.state == RelayState.running) {
      return;
    }

    final port = _portProvider();
    if (port == null) {
      _setStatus(
        RelayStatus(
          state: RelayState.failed,
          mode: mode,
          error: 'This computer is not sharing on this Wi‑Fi network yet.',
        ),
      );
      return;
    }

    final lookup = await locateCloudflared(
      overridePath: _db.getSetting(SettingKeys.relayCloudflaredPath),
    );
    if (!lookup.isAvailable) {
      // `CloudflaredLookup.message` names the program, a PowerShell script and
      // Windows Security. Every one of those is true and none of them is the
      // person's business: they turned on a switch called off-Wi-Fi sharing,
      // and what they need to know is that it cannot start here. The whole
      // sentence, plus whatever the lookup saw, goes to the log so that the
      // one person who *can* act on it — whoever reads a diagnostics export —
      // still gets it in full.
      Log.error(
        LogSubsystem.network,
        'Relay binary unavailable',
        data: {'problem': '${lookup.problem}', 'detail': lookup.detail},
        error: lookup.message,
      );
      _setStatus(
        RelayStatus(
          state: RelayState.failed,
          mode: mode,
          error:
              'This computer cannot share outside this Wi‑Fi network. '
              'Everything on this network still works as it did.',
        ),
      );
      return;
    }

    _setStatus(RelayStatus(state: RelayState.starting, mode: mode));

    try {
      if (mode == RelayMode.quick) {
        await _runQuickTunnel(lookup.binary!.path, port);
      } else {
        await _runNamedTunnel(lookup.binary!.path, port);
      }
    } catch (error, stack) {
      Log.error(
        LogSubsystem.network,
        'Relay failed to start',
        data: {'mode': mode.name},
        error: error,
        stack: stack,
      );
      _setStatus(
        RelayStatus(
          state: RelayState.failed,
          mode: mode,
          // A [_RelayFailure] has already been written for a reader. Anything
          // else is a genuine surprise, and the honest thing to say about a
          // surprise is what it cost rather than what it was.
          error: error is _RelayFailure
              ? error.message
              : 'Off‑Wi‑Fi sharing did not start. Try again, or leave it off '
                    'and share on this network.',
        ),
      );
    }
  }

  Future<void> stop() async {
    await _stderrSub?.cancel();
    _stderrSub = null;

    final process = _process;
    // Nulled before the kill, not after: `_handleExit` reads this to tell a
    // stop we asked for from a crash nobody did, and a process signalled here
    // is always the first kind.
    _process = null;
    if (process != null) {
      process.kill(ProcessSignal.sigterm);
      try {
        await process.exitCode.timeout(const Duration(seconds: 2));
      } on TimeoutException {
        process.kill(ProcessSignal.sigkill);
      }
    }

    _setStatus(RelayStatus.off);
  }

  @override
  void dispose() {
    unawaited(_stderrSub?.cancel());
    _process?.kill(ProcessSignal.sigkill);
    super.dispose();
  }

  void _handleExit(int code) {
    // Already stopped by us — `stop()` already set the status this exit
    // would otherwise overwrite with a false alarm.
    if (_process == null) return;
    _process = null;
    // The exit code and the program that produced it are the log's business.
    // Nobody at this computer asked for cloudflared, chose it, or can read an
    // exit status; what they can act on is that sharing is off and can be
    // switched back on.
    Log.error(
      LogSubsystem.network,
      'Relay process exited unexpectedly',
      data: {'exit': code, 'mode': '${_status.mode?.name}'},
    );
    _setStatus(
      RelayStatus(
        state: RelayState.failed,
        mode: _status.mode,
        error:
            'Off‑Wi‑Fi sharing stopped on its own. Turn it back on to keep '
            'invites working from anywhere.',
      ),
    );
  }

  // ---------------------------------------------------------- quick tunnel

  static final _quickTunnelUrl = RegExp(
    r'https://[a-zA-Z0-9-]+\.trycloudflare\.com',
  );

  Future<void> _runQuickTunnel(String cloudflaredPath, int port) async {
    final process = await Process.start(cloudflaredPath, [
      'tunnel',
      '--url',
      'http://127.0.0.1:$port',
      '--no-autoupdate',
    ], runInShell: false);

    // cloudflared writes nothing to stdout worth reading, and a full pipe
    // would otherwise block the process — the same reasoning
    // `TranscodeService` drains ffmpeg's.
    unawaited(process.stdout.drain<void>());

    // The quick-tunnel banner — including the assigned URL — is printed to
    // stderr, as a boxed log line, not as JSON.
    final urlFound = Completer<String>();
    _stderrSub = process.stderr
        .transform(const SystemEncoding().decoder)
        .transform(const LineSplitter())
        .listen((line) {
          if (urlFound.isCompleted) return;
          final match = _quickTunnelUrl.firstMatch(line);
          if (match != null) urlFound.complete(match.group(0));
        });

    final String url;
    try {
      url = await urlFound.future.timeout(const Duration(seconds: 20));
    } on TimeoutException {
      process.kill(ProcessSignal.sigkill);
      await _stderrSub?.cancel();
      _stderrSub = null;
      throw const _RelayFailure(
        'Sharing outside this Wi‑Fi network did not come up in time. Check '
            "this computer's internet connection and try again.",
        'cloudflared did not report a tunnel address within 20 seconds.',
      );
    }

    _process = process;
    unawaited(process.exitCode.then(_handleExit));

    // Display-only, in Advanced — never read back as "currently reachable".
    // A fresh quick tunnel mints a new URL on every start, so this is a
    // diagnostic breadcrumb, not a cache.
    _db.setSetting(SettingKeys.relayLastQuickUrl, url);
    _setStatus(
      RelayStatus(
        state: RelayState.running,
        mode: RelayMode.quick,
        publicUrl: url,
      ),
    );
  }

  // ---------------------------------------------------------- named tunnel

  // cloudflared itself resolves its home directory this way — `%USERPROFILE%`
  // on Windows, `$HOME` everywhere else — so a signed-in `cert.pem` from a
  // real `cloudflared tunnel login` run lands where this looks for it on
  // either platform.
  String get _cloudflaredHome => p.join(
    Platform.environment['USERPROFILE'] ?? Platform.environment['HOME'] ?? '',
    '.cloudflared',
  );

  String get _certPath => p.join(_cloudflaredHome, 'cert.pem');

  /// Whether `cloudflared tunnel login` has already been completed on this
  /// machine — the one-time step that has to happen before a named tunnel
  /// can be created.
  bool get isSignedIntoCloudflare => File(_certPath).existsSync();

  Process? _loginProcess;

  /// Opens the browser for Cloudflare's login flow and waits for it to
  /// finish. Returns once cloudflared's own process exits, which is how the
  /// CLI itself reports the flow being done — this has no way to see what
  /// happened inside the browser tab, only whether a certificate came back.
  Future<bool> beginNamedTunnelSetup() async {
    if (isSignedIntoCloudflare) return true;

    final lookup = await locateCloudflared(
      overridePath: _db.getSetting(SettingKeys.relayCloudflaredPath),
    );
    if (!lookup.isAvailable) return false;

    final process = await Process.start(lookup.binary!.path, [
      'tunnel',
      'login',
    ]);
    _loginProcess = process;
    unawaited(process.stdout.drain<void>());
    unawaited(process.stderr.drain<void>());

    try {
      await process.exitCode.timeout(const Duration(minutes: 5));
    } on TimeoutException {
      process.kill(ProcessSignal.sigkill);
      return false;
    } finally {
      _loginProcess = null;
    }
    return isSignedIntoCloudflare;
  }

  /// Stops waiting for [beginNamedTunnelSetup] — the person closed the
  /// browser tab, or changed their mind.
  void cancelNamedTunnelSetup() => _loginProcess?.kill(ProcessSignal.sigkill);

  /// Creates a tunnel and points [hostname] at it. One-time setup, run once
  /// after [beginNamedTunnelSetup] has succeeded.
  ///
  /// Reads the new tunnel's id back through `tunnel list --output json`
  /// rather than scraping `create`'s text output — the list command is the
  /// one cloudflared actually promises a stable, structured shape for.
  Future<bool> createNamedTunnel(String hostname) async {
    final lookup = await locateCloudflared(
      overridePath: _db.getSetting(SettingKeys.relayCloudflaredPath),
    );
    if (!lookup.isAvailable) return false;
    final path = lookup.binary!.path;

    final tunnelName = 'swayve-${DateTime.now().millisecondsSinceEpoch}';
    final created = await Process.run(path, ['tunnel', 'create', tunnelName]);
    if (created.exitCode != 0) return false;

    final listed = await Process.run(path, [
      'tunnel',
      'list',
      '--output',
      'json',
    ]);
    if (listed.exitCode != 0) return false;

    String? tunnelId;
    try {
      final entries = jsonDecode('${listed.stdout}') as List<Object?>;
      for (final entry in entries) {
        if (entry is Map<String, Object?> && entry['name'] == tunnelName) {
          tunnelId = entry['id'] as String?;
          break;
        }
      }
    } catch (_) {
      return false;
    }
    if (tunnelId == null) return false;

    final routed = await Process.run(path, [
      'tunnel',
      'route',
      'dns',
      tunnelId,
      hostname,
    ]);
    if (routed.exitCode != 0) return false;

    final credentialsPath = p.join(_cloudflaredHome, '$tunnelId.json');
    _db
      ..setSetting(SettingKeys.relayNamedTunnelId, tunnelId)
      ..setSetting(SettingKeys.relayNamedHostname, hostname)
      ..setSetting(SettingKeys.relayNamedCredentialsPath, credentialsPath);
    return true;
  }

  /// Whether a named tunnel has finished [createNamedTunnel] and is ready to
  /// [start].
  bool get hasNamedTunnel =>
      _db.getSetting(SettingKeys.relayNamedTunnelId) != null;

  Future<void> _runNamedTunnel(String cloudflaredPath, int port) async {
    final tunnelId = _db.getSetting(SettingKeys.relayNamedTunnelId);
    final hostname = _db.getSetting(SettingKeys.relayNamedHostname);
    final credentialsPath = _db.getSetting(
      SettingKeys.relayNamedCredentialsPath,
    );
    if (tunnelId == null || hostname == null || credentialsPath == null) {
      throw const _RelayFailure(
        'This library has no permanent address set up yet. Share with a '
            'temporary one instead, or finish setting one up.',
        'Named tunnel requested with no id, hostname or credentials stored.',
      );
    }

    // Rewritten on every start rather than trusted from last time — the port
    // it points at can move (`kPortSearchSpan`), and a config a session
    // stale would proxy to nothing.
    final configFile = File(
      p.join(AppPaths.instance.relayDir.path, 'config.yml'),
    );
    await configFile.parent.create(recursive: true);
    await configFile.writeAsString(
      'tunnel: $tunnelId\n'
      'credentials-file: $credentialsPath\n'
      'ingress:\n'
      '  - hostname: $hostname\n'
      '    service: http://127.0.0.1:$port\n'
      '  - service: http_status:404\n',
    );

    final process = await Process.start(cloudflaredPath, [
      'tunnel',
      '--config',
      configFile.path,
      'run',
      '--no-autoupdate',
    ], runInShell: false);
    unawaited(process.stdout.drain<void>());
    unawaited(process.stderr.drain<void>());

    _process = process;
    unawaited(process.exitCode.then(_handleExit));

    // A named tunnel has no per-start URL to wait for and parse — the
    // hostname was chosen at `createNamedTunnel` time and stays put. What is
    // worth confirming is that the process didn't die immediately (a bad
    // credentials file, a tunnel deleted from the dashboard); a short grace
    // window is a pragmatic stand-in for parsing cloudflared's connection
    // log, which promises far less about its shape than `tunnel list` does.
    await Future<void>.delayed(const Duration(seconds: 3));
    if (_process != process) return; // already failed and reported

    _setStatus(
      RelayStatus(
        state: RelayState.running,
        mode: RelayMode.named,
        publicUrl: 'https://$hostname',
      ),
    );
  }
}
