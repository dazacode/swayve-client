/// Finding the encoder, and admitting when there isn't one.
///
/// The app ships an ffmpeg binary next to itself, but nothing here assumes it
/// arrived: a build made before `tool/fetch_ffmpeg.ps1` was run, or a folder
/// someone unzipped selectively, will not have it. That is a supported state,
/// not an error — the desktop simply reports that it cannot convert, and phones
/// receive original files as they always did.
library;

import 'dart:io';

import 'package:path/path.dart' as p;

/// An ffmpeg the app has actually run and got an answer from.
class Encoder {
  const Encoder({required this.path, required this.version});

  /// Absolute path, or the bare name when it was found on `PATH`.
  final String path;

  /// First line of `ffmpeg -version`, trimmed to something a settings screen
  /// can show without wrapping four times.
  final String version;

  @override
  String toString() => 'Encoder($version at $path)';
}

/// Why no encoder is available, in terms worth showing someone.
enum EncoderProblem {
  /// Nothing was found in any of the places worth looking.
  notFound,

  /// A binary is there but would not run — wrong architecture, blocked by
  /// policy, half-extracted.
  unusable,
}

class EncoderLookup {
  const EncoderLookup.found(Encoder this.encoder)
    : problem = null,
      detail = null;
  const EncoderLookup.missing(this.problem, this.detail) : encoder = null;

  final Encoder? encoder;
  final EncoderProblem? problem;

  /// The underlying failure, for the diagnostics line. Never the whole story
  /// shown on its own.
  final String? detail;

  bool get isAvailable => encoder != null;

  /// A sentence for the settings screen.
  String get message => switch (problem) {
    null => encoder!.version,
    EncoderProblem.notFound =>
      'No encoder found. Music is sent to phones exactly as it is stored, '
          'which works, but a lossless library will fill a phone quickly.',
    EncoderProblem.unusable =>
      'An encoder is present but would not run. Fetch it again with '
          '${Platform.isWindows ? 'tool/fetch_ffmpeg.ps1' : 'tool/fetch_ffmpeg.sh'}.',
  };
}

/// Locates an ffmpeg the app can use.
///
/// [overridePath] comes from settings, for anyone who would rather point at a
/// build they already trust than use the vendored one.
Future<EncoderLookup> findEncoder({String? overridePath}) async {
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
        '-hide_banner',
        '-version',
      ], stdoutEncoding: SystemEncoding());
      if (result.exitCode != 0) {
        lastError = 'exit ${result.exitCode}';
        continue;
      }

      final firstLine = '${result.stdout}'
          .split('\n')
          .map((line) => line.trim())
          .firstWhere((line) => line.isNotEmpty, orElse: () => 'ffmpeg');

      return EncoderLookup.found(
        Encoder(path: candidate, version: _shorten(firstLine)),
      );
    } on ProcessException catch (error) {
      lastError = error.message;
    }
  }

  return EncoderLookup.missing(
    sawSomething || lastError != null
        ? EncoderProblem.unusable
        : EncoderProblem.notFound,
    lastError,
  );
}

/// Where to look, best answer first.
Iterable<String> _candidates(String? overridePath) sync* {
  if (overridePath != null && overridePath.trim().isNotEmpty) {
    yield overridePath.trim();
  }

  final exeName = Platform.isWindows ? 'ffmpeg.exe' : 'ffmpeg';

  // 1. Beside the app. This is where the Windows install step puts it, for
  //    both a release folder and a `flutter run` build directory.
  yield p.join(p.dirname(Platform.resolvedExecutable), exeName);

  // 2. The vendored copy inside a checkout — reached when the host process is
  //    `dart` rather than the app, which is how tests and tooling run.
  //
  //    Named per runner rather than "Windows or else Linux": on a Mac that
  //    else-branch pointed at `linux/vendor/ffmpeg`, a directory that will
  //    never hold a Mac binary. It found nothing and fell through to PATH, so
  //    it was never visible as a bug — but it was the same mistake
  //    `_candidates()` in ../relay/cloudflared_binary.dart had, and it is
  //    worth not leaving one of the pair wrong.
  yield p.join(
    Directory.current.path,
    Platform.isWindows
        ? 'windows'
        : Platform.isMacOS
        ? 'macos'
        : 'linux',
    'vendor',
    'ffmpeg',
    exeName,
  );

  // 3. Whatever the system already has. On Linux and macOS this is doing the
  //    real work today: there is no bundled build yet on either (Linux has
  //    tool/fetch_ffmpeg.sh for whoever wants one; macOS has nothing to point
  //    it at, since the BtbN autobuilds the lock pins publish win64 and
  //    linux64 only). ffmpeg is common enough on distros, and one `brew
  //    install ffmpeg` away on a Mac, that PATH alone covers most machines.
  yield 'ffmpeg';
}

/// `ffmpeg version n7.1-latest-win64-lgpl Copyright (c) 2000-2024 …` is more
/// than anyone needs. Keep the version, drop the copyright notice.
String _shorten(String line) {
  final cut = line.indexOf(' Copyright');
  final trimmed = cut > 0 ? line.substring(0, cut) : line;
  return trimmed.length > 80 ? '${trimmed.substring(0, 77)}…' : trimmed;
}
