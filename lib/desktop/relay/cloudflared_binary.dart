/// Finding cloudflared, and admitting when there isn't one.
///
/// The app ships a cloudflared binary next to itself, but nothing here
/// assumes it arrived: a build made before `tool/fetch_cloudflared.ps1`
/// (Windows) or `tool/fetch_cloudflared.sh` (Linux and macOS) was run will not
/// have it.
/// That is a supported state, not an error — off-Wi-Fi sharing simply reports
/// that it is unavailable, and library sharing on the same network is
/// unaffected either way.
library;

import 'dart:io';

import 'package:path/path.dart' as p;

/// A cloudflared the app has actually run and got an answer from.
class CloudflaredBinary {
  const CloudflaredBinary({required this.path, required this.version});

  /// Absolute path, or the bare name when it was found on `PATH`.
  final String path;

  /// First line of `cloudflared --version`, trimmed to something a settings
  /// screen can show without wrapping.
  final String version;

  @override
  String toString() => 'CloudflaredBinary($version at $path)';
}

/// Why no cloudflared is available, in terms worth showing someone.
enum CloudflaredProblem {
  /// Nothing was found in any of the places worth looking.
  notFound,

  /// A binary is there but would not run — wrong architecture, blocked by
  /// antivirus or Windows SmartScreen, half-downloaded.
  unusable,
}

class CloudflaredLookup {
  const CloudflaredLookup.found(CloudflaredBinary this.binary)
    : problem = null,
      detail = null;
  const CloudflaredLookup.missing(this.problem, this.detail) : binary = null;

  final CloudflaredBinary? binary;
  final CloudflaredProblem? problem;

  /// The underlying failure, for the diagnostics line. Never the whole story
  /// shown on its own.
  final String? detail;

  bool get isAvailable => binary != null;

  /// Two scripts, three platforms: the shell one serves Linux and macOS both,
  /// deciding from `uname` which lock entry to read and which vendor
  /// directory to fill, so a Mac is told to run the same thing Linux is.
  static String get _fetchScript => Platform.isWindows
      ? 'tool/fetch_cloudflared.ps1'
      : 'tool/fetch_cloudflared.sh';

  /// A sentence for the sharing screen.
  String get message => switch (problem) {
    null => binary!.version,
    CloudflaredProblem.notFound =>
      'Sharing outside this Wi-Fi network needs cloudflared, which has '
          "not been fetched. Run $_fetchScript.",
    CloudflaredProblem.unusable =>
      Platform.isWindows
          ? 'cloudflared is present but would not run — Windows may have '
                'blocked it. Fetch it again with $_fetchScript, or allow it '
                'through Windows Security.'
          : 'cloudflared is present but would not run. Fetch it again with '
                '$_fetchScript.',
  };
}

/// Locates a cloudflared the app can use.
///
/// [overridePath] comes from settings, for anyone who would rather point at a
/// build they already trust than use the vendored one.
Future<CloudflaredLookup> locateCloudflared({String? overridePath}) async {
  final tried = <String>[];
  var sawSomething = false;
  String? lastError;

  for (final candidate in _candidates(overridePath)) {
    if (tried.contains(candidate)) continue;
    tried.add(candidate);

    // A bare name is resolved by the OS against PATH, so it is worth trying
    // even though it does not exist as a path.
    final isBareName = p.basename(candidate) == candidate;
    if (!isBareName && !File(candidate).existsSync()) continue;
    if (!isBareName) sawSomething = true;

    try {
      final result = await Process.run(candidate, const [
        '--version',
      ], stdoutEncoding: SystemEncoding());
      if (result.exitCode != 0) {
        sawSomething = true;
        lastError = 'exit ${result.exitCode}';
        continue;
      }

      final firstLine = '${result.stdout}'
          .split('\n')
          .map((line) => line.trim())
          .firstWhere((line) => line.isNotEmpty, orElse: () => 'cloudflared');

      return CloudflaredLookup.found(
        CloudflaredBinary(path: candidate, version: firstLine),
      );
    } on ProcessException catch (error) {
      // For a bare name this is what "not on PATH" looks like, not evidence
      // of a broken binary — counting it toward `sawSomething` would report
      // a fresh checkout that never ran the fetch script as `unusable`
      // ("present but would not run") instead of `notFound` ("has not been
      // fetched"). Only a candidate found on disk failing to run counts.
      if (!isBareName) sawSomething = true;
      lastError = error.message;
    }
  }

  return CloudflaredLookup.missing(
    sawSomething ? CloudflaredProblem.unusable : CloudflaredProblem.notFound,
    lastError,
  );
}

/// Where to look, best answer first — the same order [findEncoder] in
/// `encoder.dart` uses for ffmpeg, and for the same reasons.
Iterable<String> _candidates(String? overridePath) sync* {
  if (overridePath != null && overridePath.trim().isNotEmpty) {
    yield overridePath.trim();
  }

  final exeName = Platform.isWindows ? 'cloudflared.exe' : 'cloudflared';

  // The vendor directory is named after the runner it belongs to, which is
  // also what each fetch script writes into. Falling through to 'linux' on a
  // Mac would look right and find nothing, so macOS gets its own answer
  // rather than sharing the else branch.
  final vendorPlatform = Platform.isWindows
      ? 'windows'
      : Platform.isMacOS
      ? 'macos'
      : 'linux';

  // 1. Beside the app. This is where the install step puts it, for both a
  //    release folder and a `flutter run` build directory.
  yield p.join(p.dirname(Platform.resolvedExecutable), exeName);

  // 2. The vendored copy inside a checkout — reached when the host process is
  //    `dart` rather than the app, which is how tests and tooling run.
  yield p.join(
    Directory.current.path,
    vendorPlatform,
    'vendor',
    'cloudflared',
    exeName,
  );

  // 3. Whatever the system already has.
  yield exeName;
}
