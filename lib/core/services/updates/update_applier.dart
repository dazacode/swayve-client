import 'dart:async';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../diagnostics/log.dart';
import '../../diagnostics/log_event.dart';
import 'update_artifact.dart';

/// What happened when the app tried to put a downloaded update in place.
enum AppliedOutcome {
  /// The app is about to close and come back as the new version. Nothing else
  /// should be started after this.
  relaunching,

  /// Somebody else is finishing the job — the Android installer, AltStore —
  /// and has the file. The app stays running; whether it is replaced is now
  /// out of its hands.
  handedOff,

  /// It could not be done, and the message says why in a sentence a person
  /// can act on.
  failed,
}

typedef ApplyResult = ({AppliedOutcome outcome, String? message});

/// Puts a downloaded release in place, however this platform allows.
///
/// Four genuinely different mechanisms sit behind one method, and the
/// differences are not incidental:
///
/// * **Windows** rewrites its own folder. It cannot do that while it is
///   running out of it, so it hands the job to a script that waits for this
///   process to exit first.
/// * **Linux AppImage** replaces one file with a rename, which is atomic and
///   safe against the running process because the old inode stays alive until
///   it exits.
/// * **Android** cannot install anything itself, ever. It asks the system
///   installer, which asks the person, and the answer arrives as a dialog this
///   app does not control.
/// * **iOS** cannot even do that. A sideloaded app has no route to installing
///   anything, so the only honest move is to hand the IPA's address to the
///   tool that put the app there — AltStore or SideStore, both of which take a
///   `install?url=` link and re-sign with the person's own Apple ID.
///
/// Everything else — `.deb`, `.rpm`, macOS, a debug session — is a
/// [NoSelfInstall], which opens the releases page and says so plainly.
abstract class UpdateApplier {
  const UpdateApplier();

  /// Builds the applier this device needs.
  factory UpdateApplier.forKind(InstallKind kind) => switch (kind) {
    InstallKind.windowsFolder => const WindowsFolderApplier(),
    InstallKind.linuxAppImage => const LinuxAppImageApplier(),
    InstallKind.androidPackage => const AndroidPackageApplier(),
    InstallKind.iosSideload => const IosSideloadApplier(),
    InstallKind.linuxSystemPackage ||
    InstallKind.unknown => const NoSelfInstall(),
  };

  Future<ApplyResult> apply(File downloaded, {required Uri releasePage});
}

/// Windows: unzip beside the install, then let a script do the swap.
///
/// The script is the whole trick, and it is the oldest one there is. A running
/// executable cannot be overwritten on Windows — the file is locked for as long
/// as the process lives — so nothing the app does to its own folder can
/// succeed while it is the one doing it. So it writes a small batch file,
/// starts it detached, and exits: the script waits for the process id to
/// disappear, copies the new files over the old ones, and starts the app again.
///
/// `robocopy` rather than a copy loop, and without `/MIR`: mirroring would
/// delete anything in the folder that is not in the new build, and people keep
/// things next to the executable. Files that are gone in the new version stay
/// behind, which is untidy and harmless — the alternative is deleting somebody's
/// file because it was in the wrong folder.
class WindowsFolderApplier extends UpdateApplier {
  const WindowsFolderApplier();

  @override
  Future<ApplyResult> apply(File downloaded, {required Uri releasePage}) async {
    final exe = File(Platform.resolvedExecutable);
    final installDir = exe.parent;

    if (!await _isWritable(installDir)) {
      return (
        outcome: AppliedOutcome.failed,
        message:
            'Swayve is installed somewhere it cannot rewrite itself '
            '(${installDir.path}). Download it from the releases page and '
            'unzip it over this folder.',
      );
    }

    final staging = Directory(
      '${Directory.systemTemp.path}\\swayve-update\\staged',
    );
    if (await staging.exists()) await staging.delete(recursive: true);
    await staging.create(recursive: true);

    try {
      await extractFileToDisk(downloaded.path, staging.path);
    } catch (error) {
      return (
        outcome: AppliedOutcome.failed,
        message: "The downloaded zip couldn't be opened: $error",
      );
    }

    // The zip holds the contents of the build folder rather than the folder
    // itself (`Compress-Archive -Path "$src/*"` in swayve-ci), so what was just
    // extracted is what has to land on top of the install directory. Checked
    // rather than assumed: copying the wrong level would put a folder called
    // `Release` inside the app and leave the old exe running forever.
    final root = await _buildRootIn(staging);
    if (root == null) {
      return (
        outcome: AppliedOutcome.failed,
        message: "The downloaded zip didn't contain a Swayve build.",
      );
    }

    final script = File(
      '${Directory.systemTemp.path}\\swayve-update\\apply.cmd',
    );
    await script.writeAsString(_swapScript);

    Log.info(
      LogSubsystem.app,
      'Handing the update to the swap script',
      data: {'from': root.path, 'to': installDir.path},
    );

    await Process.start(
      'cmd.exe',
      [
        '/c',
        script.path,
        '$pid',
        root.path,
        installDir.path,
        exe.path,
      ],
      mode: ProcessStartMode.detached,
      runInShell: false,
    );

    return (outcome: AppliedOutcome.relaunching, message: null);
  }

  /// The extracted build's top level: the directory holding `music_sync.exe`.
  Future<Directory?> _buildRootIn(Directory staging) async {
    if (await File('${staging.path}\\music_sync.exe').exists()) return staging;
    await for (final entry in staging.list()) {
      if (entry is Directory &&
          await File('${entry.path}\\music_sync.exe').exists()) {
        return entry;
      }
    }
    return null;
  }

  Future<bool> _isWritable(Directory dir) async {
    final probe = File('${dir.path}\\.swayve-write-test');
    try {
      await probe.writeAsString('x', flush: true);
      await probe.delete();
      return true;
    } catch (_) {
      return false;
    }
  }

  static const _swapScript = r'''
@echo off
rem Written by Swayve's updater. Waits for the app to close, replaces its files
rem with the ones just downloaded, and starts it again.
rem   %1 process id   %2 new files   %3 install folder   %4 executable
setlocal
set "APPPID=%~1"
set "SRC=%~2"
set "DEST=%~3"
set "EXE=%~4"

set /a TRIES=0
:wait
tasklist /FI "PID eq %APPPID%" 2>nul | find "%APPPID%" >nul
if errorlevel 1 goto swap
set /a TRIES+=1
if %TRIES% GEQ 60 goto swap
timeout /t 1 /nobreak >nul
goto wait

:swap
robocopy "%SRC%" "%DEST%" /E /IS /IT /NFL /NDL /NJH /NJS /R:3 /W:1 >nul
rem robocopy says 0-7 for success; 8 and up is a real copy failure.
if %ERRORLEVEL% GEQ 8 (
  start "" "%EXE%"
  exit /b 1
)

start "" "%EXE%"
rmdir /s /q "%SRC%" 2>nul
exit /b 0
''';
}

/// Linux AppImage: swap the file, then start the new one.
///
/// `rename()` over a running AppImage is safe and is what makes this simple.
/// The kernel keeps the old inode alive for as long as this process has it
/// open, so the running app carries on out of a file that no longer has a
/// name, while the name now points at the new build. Writing *into* the
/// running image instead would corrupt it mid-execution.
///
/// The download therefore has to land in the same directory as the image —
/// rename cannot cross filesystems — which is why this applier is handed a
/// file it asked to be put there.
class LinuxAppImageApplier extends UpdateApplier {
  const LinuxAppImageApplier();

  @override
  Future<ApplyResult> apply(File downloaded, {required Uri releasePage}) async {
    final current = Platform.environment['APPIMAGE'];
    if (current == null || current.isEmpty) {
      return (
        outcome: AppliedOutcome.failed,
        message: 'This build is not running as an AppImage.',
      );
    }

    try {
      await Process.run('chmod', ['+x', downloaded.path]);
      await downloaded.rename(current);
    } catch (error) {
      return (
        outcome: AppliedOutcome.failed,
        message:
            "Swayve couldn't replace its own file at $current: $error. "
            'Download the new AppImage and overwrite it yourself.',
      );
    }

    Log.info(LogSubsystem.app, 'AppImage replaced', data: {'path': current});
    await Process.start(
      current,
      const [],
      mode: ProcessStartMode.detached,
      runInShell: false,
    );
    return (outcome: AppliedOutcome.relaunching, message: null);
  }
}

/// Android: hand the APK to the system installer.
///
/// There is no such thing as a silent install for an ordinary app, and there
/// should not be. What this does is the most an app is allowed: with
/// `REQUEST_INSTALL_PACKAGES` held and "install unknown apps" granted once, it
/// opens a `PackageInstaller` session, streams the APK into it and commits,
/// and Android shows its own confirmation. The person is always the one who
/// says yes.
///
/// The install replaces Swayve in place, keeping the library, the downloads and
/// the pairing — but *only* because both APKs are signed with the same key.
/// Android refuses the upgrade outright otherwise, which is what every beta
/// before 1.2.0-beta.5.2 did (see `android/app/build.gradle.kts`).
class AndroidPackageApplier extends UpdateApplier {
  const AndroidPackageApplier();

  static const _channel = MethodChannel('dev.seanmusic.music_sync/updates');

  /// The processors this phone can run, best first, from `Build.SUPPORTED_ABIS`.
  static Future<List<String>> supportedAbis() async {
    try {
      final abis = await _channel.invokeListMethod<String>('supportedAbis');
      return abis ?? const [];
    } on PlatformException catch (error) {
      Log.warn(
        LogSubsystem.app,
        'Could not read the supported ABIs',
        data: {'error': error.message ?? error.code},
      );
      return const [];
    } on MissingPluginException {
      return const [];
    }
  }

  /// Whether Android will let this app start an install at all.
  static Future<bool> canInstall() async {
    try {
      return await _channel.invokeMethod<bool>('canInstallPackages') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// Opens the one Settings page that grants it. Returns false if it could not
  /// be opened, which is the only case where somebody has to be told where to
  /// go by hand.
  static Future<bool> requestInstallPermission() async {
    try {
      return await _channel.invokeMethod<bool>('requestInstallPermission') ??
          false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<ApplyResult> apply(File downloaded, {required Uri releasePage}) async {
    if (!await canInstall()) {
      final opened = await requestInstallPermission();
      return (
        outcome: AppliedOutcome.failed,
        message: opened
            ? 'Allow Swayve to install apps, then tap Update again.'
            : 'Android needs "install unknown apps" turned on for Swayve '
                  'before it can update itself.',
      );
    }

    try {
      await _channel.invokeMethod<void>('installApk', {
        'path': downloaded.path,
      });
      // The system dialog is up. Whether it is accepted, and when, is out of
      // this app's hands from here — and if it is accepted, this process is
      // killed and replaced rather than told anything.
      return (outcome: AppliedOutcome.handedOff, message: null);
    } on PlatformException catch (error) {
      return (
        outcome: AppliedOutcome.failed,
        message: error.message ?? 'The installer refused the file.',
      );
    } on MissingPluginException {
      return (
        outcome: AppliedOutcome.failed,
        message: 'This build cannot install updates by itself.',
      );
    }
  }
}

/// iOS: hand the IPA's address to whatever sideloaded the app.
///
/// iOS has no API for installing an app from inside an app, and no amount of
/// entitlement work changes that for a free-Apple-ID sideload. What does exist
/// is the tool that put Swayve on the phone in the first place: AltStore and
/// SideStore both register a URL scheme that takes the address of an IPA,
/// downloads it, re-signs it with the person's own Apple ID and installs it
/// over the existing app — keeping its data, because the bundle id and the
/// signing identity both match.
///
/// So this never downloads anything. Handing over the *address* is strictly
/// better than handing over a file: the sideloader fetches it itself, and the
/// app is not carrying a sixteen-megabyte IPA around a phone that cannot use
/// it.
///
/// The order is AltStore, then SideStore, then the releases page in Safari,
/// which is the manual route and always works.
class IosSideloadApplier extends UpdateApplier {
  const IosSideloadApplier();

  /// Tried in order. Both take the same `install?url=` shape.
  static const _sideloaders = ['altstore', 'sidestore'];

  /// The IPA's address is handed over rather than a downloaded file, so this
  /// applier is called with the artifact's URL and never touches [downloaded].
  static Future<ApplyResult> handOff({
    required Uri ipa,
    required Uri releasePage,
  }) async {
    for (final scheme in _sideloaders) {
      final link = Uri.parse(
        '$scheme://install?url=${Uri.encodeComponent(ipa.toString())}',
      );
      try {
        if (await canLaunchUrl(link) &&
            await launchUrl(link, mode: LaunchMode.externalApplication)) {
          Log.info(
            LogSubsystem.app,
            'Handed the update to a sideloader',
            data: {'scheme': scheme},
          );
          return (outcome: AppliedOutcome.handedOff, message: null);
        }
      } catch (_) {
        // Not installed, or refused the link. Try the next one.
      }
    }

    try {
      await launchUrl(releasePage, mode: LaunchMode.externalApplication);
    } catch (_) {
      // Nothing else to try; the message below is the whole answer.
    }
    return (
      outcome: AppliedOutcome.failed,
      message:
          'Install AltStore or SideStore to update from inside the app. '
          'Until then, download the IPA and sideload it the way you did last '
          'time.',
    );
  }

  @override
  Future<ApplyResult> apply(File downloaded, {required Uri releasePage}) async =>
      (
        outcome: AppliedOutcome.failed,
        message: 'iOS updates are handed to AltStore, not installed here.',
      );
}

/// Everything that has to be updated by somebody else: `.deb`, `.rpm`, macOS.
class NoSelfInstall extends UpdateApplier {
  const NoSelfInstall();

  @override
  Future<ApplyResult> apply(File downloaded, {required Uri releasePage}) async {
    try {
      await launchUrl(releasePage, mode: LaunchMode.externalApplication);
    } catch (_) {
      // The message carries the address either way.
    }
    return (
      outcome: AppliedOutcome.failed,
      message: 'Update Swayve with your package manager, or from $releasePage.',
    );
  }
}
