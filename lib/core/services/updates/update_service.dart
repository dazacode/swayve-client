import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../diagnostics/log.dart';
import '../../diagnostics/log_event.dart';
import '../app_paths.dart';
import '../update_checker.dart';
import 'update_applier.dart';
import 'update_artifact.dart';
import 'update_downloader.dart';

/// Where an update has got to.
enum UpdateStage {
  /// Nothing has been asked yet, or the last answer has been dismissed.
  idle,

  /// Asking GitHub.
  checking,

  /// GitHub answered and this is the newest build there is.
  upToDate,

  /// A newer release exists and can be fetched.
  available,

  /// Fetching it.
  downloading,

  /// Putting it in place, or handing it to whoever installs it here.
  applying,

  /// Somebody else has it now — the Android installer, AltStore — and this app
  /// has done everything it can.
  handedOff,

  /// It didn't work, and [UpdateService.message] says why.
  failed,
}

/// The whole update path, from "is there one" to "it is installed", as one
/// object a screen can watch.
///
/// ## Why this is a service rather than a screen's state
///
/// Because the interesting part outlives any screen. A download runs for a
/// minute over a phone connection, and the person who started it will put the
/// app in their pocket, play something, and come back — a `State` object that
/// owns the download would cancel it the moment they navigated away. The check
/// also has two entry points that must not disagree: the launch notice and the
/// About screen are two views of one fact.
///
/// ## What it deliberately does not do
///
/// It never starts a download by itself. Checking is cheap, silent, and
/// something the app is allowed to do at launch when the setting is on;
/// spending somebody's data on forty megabytes is not, and no amount of
/// convenience justifies deciding that for them. Every download in here begins
/// with a person pressing a button.
class UpdateService extends ChangeNotifier {
  UpdateService({
    UpdateChecker checker = const UpdateChecker(),
    UpdateDownloader downloader = const UpdateDownloader(),
    InstallKind? kind,
    /// How the process ends when an update needs a restart. A seam for tests,
    /// which would otherwise take the runner down with them, and never
    /// something the app passes.
    @visibleForTesting void Function(int code)? exitProcess,
  }) : _checker = checker,
       _downloader = downloader,
       _kind = kind ?? detectInstallKind(),
       _exit = exitProcess ?? exit;

  final UpdateChecker _checker;
  final UpdateDownloader _downloader;
  final InstallKind _kind;
  final void Function(int code) _exit;

  UpdateStage _stage = UpdateStage.idle;
  ReleaseInfo? _release;
  UpdateArtifact? _artifact;
  double? _progress;
  String? _message;
  CancellationSignal? _cancel;

  UpdateStage get stage => _stage;

  /// The newest release GitHub knows about, once something has asked.
  ReleaseInfo? get release => _release;

  /// The file this device would take from it, when there is one it can use.
  UpdateArtifact? get artifact => _artifact;

  /// 0 to 1 while downloading; null when the length is unknown.
  double? get progress => _progress;

  /// The sentence to show when [stage] is [UpdateStage.failed].
  String? get message => _message;

  /// How this copy of Swayve was installed, and therefore how far it can go.
  InstallKind get installKind => _kind;

  bool get isBusy =>
      _stage == UpdateStage.checking ||
      _stage == UpdateStage.downloading ||
      _stage == UpdateStage.applying;

  /// Asks GitHub what the newest release is.
  ///
  /// Safe to call repeatedly; a second call while one is running is ignored
  /// rather than queued.
  Future<void> check() async {
    if (isBusy) return;
    _set(stage: UpdateStage.checking, clearMessage: true);

    final result = await _checker.check();
    _release = result.release;

    switch (result.outcome) {
      case UpdateOutcome.updateAvailable:
        _artifact = await _artifactForThisDevice(result.release!);
        _set(stage: UpdateStage.available);
      case UpdateOutcome.upToDate:
        _artifact = null;
        _set(stage: UpdateStage.upToDate);
      case UpdateOutcome.noReleases:
        _artifact = null;
        _set(
          stage: UpdateStage.failed,
          message: 'No releases have been published yet.',
        );
      case UpdateOutcome.unreachable:
        _artifact = null;
        _set(
          stage: UpdateStage.failed,
          message: "Couldn't reach GitHub just now.",
        );
    }
  }

  /// Adopts a release someone else already found — the launch check — so
  /// opening the updater doesn't ask GitHub the same question twice.
  Future<void> adopt(ReleaseInfo release) async {
    if (isBusy) return;
    _release = release;
    _artifact = await _artifactForThisDevice(release);
    _set(
      stage: release.isNewerThanThisBuild
          ? UpdateStage.available
          : UpdateStage.upToDate,
    );
  }

  /// Downloads the new build and puts it in place.
  ///
  /// On Windows and Linux this ends with the process exiting and coming back
  /// as the new version, so nothing after the call runs. On Android and iOS it
  /// ends at somebody else's dialog.
  Future<void> downloadAndInstall() async {
    final release = _release;
    final artifact = _artifact;
    if (release == null || artifact == null || isBusy) return;

    // iOS never downloads: the sideloader fetches the IPA itself, from the
    // same public address this app would have used. See [IosSideloadApplier].
    if (_kind == InstallKind.iosSideload) {
      _set(stage: UpdateStage.applying, progress: null);
      final result = await IosSideloadApplier.handOff(
        ipa: artifact.url,
        releasePage: release.page,
      );
      _finish(result);
      return;
    }

    final cancel = _cancel = CancellationSignal();
    _set(stage: UpdateStage.downloading, progress: 0, clearMessage: true);

    File file;
    try {
      file = await _downloader.download(
        artifact,
        directory: await _downloadDirectory(),
        cancel: cancel,
        onProgress: (fraction) {
          if (_stage != UpdateStage.downloading) return;
          _progress = fraction;
          notifyListeners();
        },
      );
    } on UpdateDownloadException catch (error) {
      Log.warn(
        LogSubsystem.app,
        'Update download failed',
        data: {'version': release.version, 'error': error.message},
      );
      _set(stage: UpdateStage.failed, message: error.message, progress: null);
      return;
    } finally {
      _cancel = null;
    }

    Log.info(
      LogSubsystem.app,
      'Update downloaded',
      data: {
        'version': release.version,
        'file': artifact.name,
        'bytes': artifact.size,
      },
    );

    _set(stage: UpdateStage.applying, progress: null);
    final result = await UpdateApplier.forKind(
      _kind,
    ).apply(file, releasePage: release.page);
    _finish(result);
  }

  /// Stops a download in progress. Anything already written is thrown away —
  /// see [UpdateDownloader] for why there is no resume.
  void cancel() {
    _cancel?.cancel();
    if (_stage == UpdateStage.downloading) {
      _set(stage: UpdateStage.available, progress: null);
    }
  }

  /// Puts the updater back to a resting state after a failure has been read.
  void dismiss() {
    if (isBusy) return;
    _set(
      stage: _release?.isNewerThanThisBuild ?? false
          ? UpdateStage.available
          : UpdateStage.idle,
      clearMessage: true,
    );
  }

  void _finish(ApplyResult result) {
    switch (result.outcome) {
      case AppliedOutcome.relaunching:
        _set(stage: UpdateStage.applying, message: 'Restarting Swayve…');
        // The swap happens after this process is gone — on Windows because the
        // running executable is locked, on Linux because the new AppImage is
        // already started. Flushed first so the log of this session survives
        // an exit that is deliberate rather than a crash.
        unawaited(Log.flush().whenComplete(() => _exit(0)));
      case AppliedOutcome.handedOff:
        _set(stage: UpdateStage.handedOff, message: result.message);
      case AppliedOutcome.failed:
        _set(stage: UpdateStage.failed, message: result.message);
    }
  }

  /// Where the downloaded file has to land, which is not always a temp folder.
  ///
  /// The Linux case is the one with a rule behind it: replacing an AppImage is
  /// a `rename`, and rename cannot cross a filesystem — so the download has to
  /// happen in the same directory as the image it is going to replace, not in
  /// `/tmp`, which on most desktops is a different mount.
  Future<Directory> _downloadDirectory() async {
    if (_kind == InstallKind.linuxAppImage) {
      final image = Platform.environment['APPIMAGE'];
      if (image != null && image.isNotEmpty) {
        return File(image).parent;
      }
    }

    if (_kind == InstallKind.androidPackage) {
      // App-private storage, which is where a downloaded APK belongs: the
      // installer session reads it through this process rather than through a
      // world-readable path.
      try {
        return Directory(
          '${AppPaths.instance.root.path}${Platform.pathSeparator}updates',
        );
      } catch (_) {
        // Storage not resolved yet. The temp directory still works.
      }
    }

    return Directory(
      '${Directory.systemTemp.path}${Platform.pathSeparator}swayve-update',
    );
  }

  Future<UpdateArtifact?> _artifactForThisDevice(ReleaseInfo release) async {
    final abis = _kind == InstallKind.androidPackage
        ? await AndroidPackageApplier.supportedAbis()
        : const <String>[];
    final artifact = artifactFor(release, kind: _kind, abis: abis);

    if (artifact == null) {
      Log.info(
        LogSubsystem.app,
        'No installable file in the newest release',
        data: {
          'version': release.version,
          'kind': _kind.name,
          'assets': release.assets.length,
        },
      );
    }
    return artifact;
  }

  void _set({
    UpdateStage? stage,
    String? message,
    double? progress,
    bool clearMessage = false,
  }) {
    if (stage != null) _stage = stage;
    if (message != null || clearMessage) _message = message;
    _progress = progress;
    notifyListeners();
  }
}
