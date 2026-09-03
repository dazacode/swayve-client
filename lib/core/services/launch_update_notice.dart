import '../app_info.dart';
import '../database/app_database.dart';
import 'update_checker.dart';

/// What this launch has to say about the version it is running.
enum LaunchNotice {
  /// Nothing worth interrupting anybody for.
  silent,

  /// This build has just been confirmed as the newest published release, and
  /// this is the first launch on which that was true. The celebration case.
  confirmedLatest,

  /// Something newer than this build has been published.
  updateAvailable,
}

/// A [LaunchNotice] and, when there is one, the release it is about.
typedef LaunchAnnouncement = ({LaunchNotice notice, ReleaseInfo? release});

/// Decides what the app says about itself on the way in.
///
/// ## Why this exists at all, when Settings already checks
///
/// The About screen has been able to check for updates for as long as the
/// check has existed, and that is the wrong place for the only copy of it: a
/// person finds out there is a new build by going and looking, which is
/// exactly what somebody who does not already suspect there is one will never
/// do. So the check moved to launch, where it costs one request and reaches
/// the people it is for.
///
/// The second half is the part with no precedent in the app, and it is
/// deliberately the *positive* case. When the check comes back saying this
/// build is the newest one published, and it has not said so about this
/// version before, the app celebrates — see `showConfettiBurst`. That is not
/// decoration for its own sake. Every other outcome of the update path is
/// invisible when it works and invisible when it is broken: a checker pointed
/// at a private repository answered "nothing published" to everyone for weeks
/// (see [kReleaseRepo]) and nothing on any screen looked different. A build
/// that throws confetti the first time it verifies itself against GitHub turns
/// "did the release, the tag, the assets and the comparison all line up" into
/// something a tester can answer by opening the app.
///
/// ## What it will not do
///
/// It never reaches the network unless the person turned the check on. That is
/// the same promise [UpdateChecker] itself makes, kept one level up: the
/// setting is off by default, and a launch-time check is a request from a
/// device that otherwise makes none. No setting, no request, no notice — the
/// app is silent rather than quietly celebrating something it did not check.
class LaunchUpdateNotice {
  const LaunchUpdateNotice({
    required this.database,
    this.checker = const UpdateChecker(),
    this.version = kAppVersion,
  });

  final AppDatabase database;

  /// Overridable so a test can answer without GitHub.
  final UpdateChecker checker;

  /// The running build. An argument rather than a constant read inside, so a
  /// test can pretend to be any version without rebuilding with a
  /// `--dart-define`.
  final String version;

  /// Whether nobody has ever been asked whether this app may check.
  ///
  /// Distinct from the switch being off, and the distinction is the whole
  /// reason the app can ask at all: an absent row means the question has never
  /// been put, while `false` is somebody's answer and must be left alone.
  ///
  /// It matters more than it looks. A fresh install starts with no row — and
  /// on Android *every* install before 1.2.0-beta.5.2 was a fresh install,
  /// because the signing key changed every build and testers had to uninstall
  /// first. Without asking, the people most in need of automatic updates are
  /// exactly the ones who would never be offered them.
  bool get hasNeverBeenAsked =>
      database.getSetting(SettingKeys.checkForUpdates) == null;

  /// Records the answer to that question, whichever way it went.
  void recordAnswer({required bool allowed}) =>
      database.setBoolSetting(SettingKeys.checkForUpdates, allowed);

  Future<LaunchAnnouncement> check() async {
    if (!database.getBoolSetting(SettingKeys.checkForUpdates)) {
      return (notice: LaunchNotice.silent, release: null);
    }

    final result = await checker.check();

    switch (result.outcome) {
      case UpdateOutcome.updateAvailable:
        // Deliberately not written to [SettingKeys.confirmedLatestVersion]:
        // this build is not the latest, and the next launch should ask again
        // rather than treat today's answer as settled.
        return (notice: LaunchNotice.updateAvailable, release: result.release);

      case UpdateOutcome.upToDate:
        // Already celebrated on an earlier launch. Being up to date is the
        // ordinary state of a working install; it is only news the first time.
        if (database.getSetting(SettingKeys.confirmedLatestVersion) == version) {
          return (notice: LaunchNotice.silent, release: result.release);
        }
        database.setSetting(SettingKeys.confirmedLatestVersion, version);
        return (notice: LaunchNotice.confirmedLatest, release: result.release);

      case UpdateOutcome.noReleases:
      case UpdateOutcome.unreachable:
        // Nothing is known, so nothing is said and nothing is recorded — an
        // offline launch must not spend the celebration, and must not report
        // an absent answer as good news. The next launch asks again.
        return (notice: LaunchNotice.silent, release: null);
    }
  }
}
