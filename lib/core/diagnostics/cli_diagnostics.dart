/// The escape hatch that lets a build answer for itself.
///
/// Everything else in this app is written on the assumption that somebody is
/// looking at a window — the widget tree, the database, the audio stack all
/// exist to be seen and heard. CI has none of that: a Linux runner building
/// this app has no display to drive, and "the binary launched" is the whole
/// question it needs answered, not "does the library screen render". `--version`
/// and `--diagnostics` are the two questions worth a flag rather than a script
/// that pokes at the GUI: what build is this, and does it start up sane.
///
/// Neither flag touches the library, the plugins or anything a person put
/// into the app — see [DiagnosticReport] for why that line matters and where
/// it is drawn for the *human-facing* diagnostics screen. This one is drawn
/// tighter still: nothing here runs without a person at the keyboard passing
/// a flag, but a CI log is read by more eyes than a bug report ever is, so
/// the same discipline applies twice over.
library;

import 'dart:async' show TimeoutException;
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:flutter/widgets.dart' show WidgetsFlutterBinding;

import '../../desktop/transcode/encoder.dart';
import '../app_info.dart';
import '../audio/sound_bridge.dart';
import '../services/app_paths.dart';
import '../services/app_role.dart';
import 'diagnostic_report.dart';

/// True when [args] named one of the flags this file answers.
///
/// Checked as the first thing `main()` does, ahead of everything else in
/// startup: no `WidgetsFlutterBinding`, no database, no plugins, no audio
/// stack, and critically, no `runApp`. A window on every desktop shell here
/// is only ever shown once the engine reports its first drawn frame (see
/// `windows/runner/flutter_window.cpp` and `linux/runner/my_application.cc`),
/// so a process that answers one of these flags and calls `exit` before
/// producing one never puts anything on screen.
bool wantsCliDiagnostics(List<String> args) =>
    args.contains('--version') || args.contains('--diagnostics');

/// Answers whichever flag is in [args] and terminates the process.
///
/// Returns only if neither flag was actually present — which should not
/// happen given [wantsCliDiagnostics] guards every call site, but a function
/// that can silently do nothing when its precondition is skipped is worse
/// than one that says so.
///
/// Initialises `WidgetsFlutterBinding` itself rather than expecting `main` to
/// have done it: `--version` never needs a binding at all, and paying for one
/// only on the path that actually asks for it (`--diagnostics`, so that
/// `AppPaths` can resolve storage the way a real launch would) keeps
/// `--version` the fastest possible answer to "does this binary run".
///
/// Calls [exit] itself rather than returning a code for `main` to act on.
/// `--diagnostics` runs on an app still mid-bootstrap: the binding exists by
/// the time it's needed, but no window has ever been shown and the
/// platform's own message loop may or may not be pumping yet (see
/// [_probeAudioEngine]). Returning normally and letting `main` fall through
/// to the rest of startup would mean every future change to this file also
/// has to reason about what state that leaves things in. Exiting here means
/// it never has to.
///
/// Wrapped in its own `try`/`catch` rather than left to `main`'s zone guard:
/// that zone exists to keep a *user's* session alive through an unexpected
/// failure, which is the wrong instinct here. A CI job wants to know the
/// moment something in this path throws, in its exit code, not a process
/// that quietly falls through and reports success anyway.
Future<void> runCliDiagnostics(List<String> args) async {
  try {
    if (args.contains('--version')) {
      _printVersion();
      exit(0);
    }
    if (args.contains('--diagnostics')) {
      WidgetsFlutterBinding.ensureInitialized();
      await _printDiagnosticsReport();
      exit(0);
    }
  } catch (error, stack) {
    stderr.writeln('diagnostics failed: $error');
    stderr.writeln(stack);
    exit(1);
  }
}

void _printVersion() {
  _line('version', kAppVersion);
  _line('build', '$kBuildNumber');
  _line('channel', kReleaseChannel);
  _line('build_label', kBuildLabel);
}

/// The report CI greps. Plain `key: value` lines, one fact per line, in the
/// order a person reading top-to-bottom would want them: what this build is,
/// then what it's running on, then whether the two things it depends on but
/// does not vendor — an audio engine and an encoder — are actually there.
///
/// Every value here is either a compile-time constant, a path under this
/// app's own storage, or the result of asking the OS a question that carries
/// nothing about the person running it. See the module doc for why that
/// matters more here than almost anywhere else in the app.
Future<void> _printDiagnosticsReport() async {
  _printVersion();

  _line('platform', DiagnosticReport.describePlatform());
  _line('architecture', Abi.current().toString());
  _line('os_version', Platform.operatingSystemVersion);

  final role = detectAppRole();
  _line('role', role.name);

  // Storage is namespaced per role — see `AppPaths` — so this is also a real
  // exercise of the path resolution every other launch depends on, not a
  // hardcoded guess at where things live.
  final paths = await AppPaths.init(role);
  _line('database_path', paths.databaseFile);
  // `transcodeDir` rather than a fresh cache lookup: it is already the one
  // directory `AppPaths` documents as holding nothing but rebuildable derived
  // files, which is exactly what "cache" means here — see its doc comment.
  _line('cache_path', paths.transcodeDir.path);

  _line('audio_engine', await _probeAudioEngine());

  final encoder = await findEncoder();
  _line(
    'ffmpeg',
    encoder.isAvailable ? 'found at ${encoder.encoder!.path}' : 'not found',
  );

  _line('session_type', _sessionType());
}

/// Best-effort, because the honest answer is that this cannot be done
/// reliably from here.
///
/// [SoundBridge.probe] is a `MethodChannel` call, and a method channel reply
/// has to be delivered by the platform side's own event loop — the Win32
/// message loop, GTK's main loop — pumping. That loop is driven by the native
/// runner (`windows/runner/main.cpp`, `linux/runner/main.cc`), which starts
/// pumping at its own pace relative to when the Dart entrypoint begins
/// running, and `--diagnostics` deliberately never calls `runApp` to give it
/// a reason to hurry. Sometimes the reply arrives in time; sometimes the
/// loop is not yet servicing platform tasks and it never will, because this
/// process is about to call `exit`. Both are legitimate outcomes of the same
/// call, which is why this reports "unknown" on a timeout instead of hanging
/// the process CI is waiting on.
Future<String> _probeAudioEngine() async {
  try {
    final info = await const SoundBridge()
        .probe()
        .timeout(const Duration(seconds: 2));
    return info.available
        ? 'available (${info.detail})'
        : 'unavailable (${info.name})';
  } on TimeoutException {
    return 'unknown (probe needs a running platform event loop)';
  } catch (_) {
    return 'unknown';
  }
}

/// `XDG_SESSION_TYPE` is the cheap, standard way an X11 session and a
/// Wayland session tell a process apart on Linux, and the window-chrome work
/// this diagnostics mode exists to support cares which one it is running
/// under. Every other platform answers `n/a`: the variable means nothing
/// there, and a blank line is easy to misread as "not captured" rather than
/// "does not apply".
String _sessionType() {
  if (!Platform.isLinux) return 'n/a';
  final value = Platform.environment['XDG_SESSION_TYPE'];
  return value == null || value.isEmpty ? 'unknown' : value;
}

void _line(String key, String value) {
  stdout.writeln('$key: $value');
}
