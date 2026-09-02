/// Puts the sync's progress somewhere it can be read without opening the app.
///
/// Syncing a real library is seven hundred songs over Wi-Fi, which is tens of
/// minutes of nobody wanting to keep the app on screen. Each phone has one
/// place to say what it is doing while it isn't being looked at, so that is
/// where the count goes: a Live Activity on the iPhone's Lock Screen and
/// Dynamic Island, an ongoing notification with a progress bar on Android.
///
/// The same seven fields describe the run to both, and this class does not
/// know which of them is listening. What it does know is that the two report
/// *different truths*, because the platforms behave differently once the app
/// is off screen. iOS suspends within seconds unless music is playing, so the
/// sync is stopped deliberately on the way out and the activity says "paused".
/// Android runs a foreground service, so the count genuinely keeps climbing.
/// Neither is allowed to claim the other's behaviour.
///
/// Everywhere else this is a series of no-ops. Windows has no channel to call;
/// an older iPhone answers that it did nothing; a build whose widget extension
/// was stripped on the way in — an ordinary outcome of sideloading — answers
/// the same. None of those are errors and none of them are shown to anybody,
/// because a sync that transfers every song correctly has not failed at
/// anything worth mentioning.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/sync_status.dart';
import '../utils/external_url.dart';

/// Whether the Lock Screen half of a sync can happen, and if not, why not.
///
/// Each of these has a different answer, and only one of them is something the
/// person holding the phone can do anything about — so they are kept apart
/// rather than collapsed into a single "unavailable".
enum LiveActivitySupport {
  /// An activity will be shown when a sync runs.
  ready,

  /// Switched off for this app, or for the phone, in Settings. The only case
  /// with a fix, and the fix is two taps away.
  turnedOff,

  /// The extension is installed but under an identifier that no longer sits
  /// beneath this app's, so iOS will never run it.
  ///
  /// This is what a sideloading tool does when it gives the app a unique
  /// identifier — which a free Apple ID obliges it to — and does not rename the
  /// extension to match. Everything looks installed and the Live Activity comes
  /// out as an empty black capsule.
  renamedApart,

  /// The app was installed without its widget extension. Sideloading tools
  /// offer to strip extensions — with a free Apple ID each one costs an App ID
  /// out of a small weekly allowance, so the option exists for a real reason
  /// and is easy to leave on by accident.
  missingExtension,

  /// Live Activities arrived in iOS 16.2. Nothing to be done on an older phone.
  systemTooOld,

  /// Windows, where the idea does not apply.
  ///
  /// Android is deliberately not here. It draws an ongoing notification
  /// instead of a Live Activity, but it can be switched off in the same way
  /// and is worth reporting in the same words, so it answers with [ready] or
  /// [turnedOff] like an iPhone. The three failures above it are Apple's
  /// alone — Android reports no extension identifier, which skips them.
  notThisPlatform;

  bool get isReady => this == LiveActivitySupport.ready;
}

/// What the platform said, including the two identifiers when they disagree.
///
/// The identifiers are carried rather than described because they are the
/// evidence: "installed as one thing, its extension as another" is a sentence
/// nobody can act on until they can see both names.
class LiveActivityReport {
  const LiveActivityReport(
    this.support, {
    this.appId = '',
    this.extensionId = '',
  });

  final LiveActivitySupport support;
  final String appId;
  final String extensionId;
}

class SyncActivity {
  static const MethodChannel _channel = MethodChannel(
    'dev.seanmusic.music_sync/sync_activity',
  );

  /// How often the in-flight file's progress is allowed to move the bar.
  ///
  /// ActivityKit budgets how much an app may redraw an activity, and spending
  /// that budget on the two hundred progress callbacks a single FLAC produces
  /// would leave nothing for the song changes anyone actually reads. Song and
  /// count changes are never throttled — only the bar between them is.
  static const _minimumGap = Duration(seconds: 3);

  /// Whether an activity is on screen, as last reported by the platform.
  bool _live = false;

  /// Set once the platform has proved there is nothing on the other end, so
  /// the remaining hours of a sync don't keep asking.
  bool _absent = false;

  /// Calls are queued rather than raced.
  ///
  /// Starting an activity is asynchronous, and a sync produces its first two
  /// status updates within the same millisecond. Sent in parallel, the second
  /// would arrive while the first was still deciding whether an activity
  /// existed, and the phone would end up with two.
  Future<void> _queue = Future<void>.value();

  DateTime? _lastSent;
  String? _lastSong;
  int _lastCompleted = -1;

  /// Both phones can draw this; they draw different things.
  ///
  /// iOS puts a Live Activity on the Lock Screen and in the Dynamic Island,
  /// Android an ongoing notification with a progress bar. The seven fields
  /// below describe the run, not the drawing, so nothing here has to know
  /// which of the two is listening.
  bool get _possible => !_absent && (Platform.isIOS || Platform.isAndroid);

  /// Shows, or refreshes, a run in progress.
  ///
  /// Nothing is shown until the run knows how many songs it is fetching: an
  /// activity that says "0 of 0" for the half-minute the library check takes
  /// is worse than one that appears when the first song does.
  void showProgress(SyncStatus status) {
    if (!_possible || status.total <= 0) return;

    final song =
        '${status.currentTitle ?? ''}\u0000${status.currentArtist ?? ''}';
    final worthIt =
        !_live ||
        song != _lastSong ||
        status.completed != _lastCompleted ||
        _lastSent == null ||
        DateTime.now().difference(_lastSent!) >= _minimumGap;
    if (!worthIt) return;

    _lastSong = song;
    _lastCompleted = status.completed;
    _lastSent = DateTime.now();

    _send('show', {
      'phase': 'running',
      'completed': status.completed,
      'total': status.total,
      'title': status.currentTitle ?? '',
      'artist': status.currentArtist ?? '',
      'fileProgress': status.currentFileProgress ?? 0.0,
      'failures': status.failures,
    });
  }

  /// Says the run has stopped and what it would take to continue it.
  ///
  /// Only ever a change to an activity already on screen. Starting one to
  /// announce that nothing is happening would be an odd thing to do to
  /// somebody's Lock Screen, and iOS would refuse it anyway once the app is no
  /// longer in the foreground.
  void showPaused({required int completed, required int total}) {
    if (!_possible || !_live) return;
    _reset();
    _send('show', {
      'phase': 'paused',
      'completed': completed,
      'total': total,
      'title': '',
      'artist': '',
      'fileProgress': 0.0,
      'failures': 0,
    });
  }

  /// Reports the finished run, and lets it dismiss itself shortly after.
  ///
  /// The delay is there so that a sync which completes while the phone is in a
  /// pocket still gets read: the answer to "did it finish" is on the Lock
  /// Screen for a few seconds after it did, rather than the activity vanishing
  /// at the same instant.
  void showFinished({
    required int completed,
    required int total,
    required int failures,
  }) {
    if (!_possible || !_live) return;
    _reset();
    _send('end', {
      'phase': 'finished',
      'completed': completed,
      'total': total,
      'title': '',
      'artist': '',
      'fileProgress': 1.0,
      'failures': failures,
      'dismissIn': 12.0,
    });
  }

  /// Takes the activity away now, for a run that is no longer a run at all.
  ///
  /// Unlike the others this does not first check that an activity is on
  /// screen, because the case it exists for is precisely the one Dart cannot
  /// see: an activity left behind when the app was killed mid-sync, which the
  /// native side claims on launch and which this is the only way to clear.
  void hide() {
    if (!_possible) return;
    _reset();
    _send('end', const {'dismissIn': 0.0});
  }

  /// Puts a sample activity on screen, and takes it away again shortly after.
  ///
  /// A rendering fault in a Live Activity is invisible from inside the app —
  /// the widget is a separate binary drawing on a surface this process cannot
  /// see — and the only way to find one used to be to start a real sync,
  /// background the app, and look. That is a slow way to check a layout, and a
  /// slower one to check a fix. This shows the running state with plausible
  /// numbers in it so the thing can simply be looked at.
  ///
  /// Returns whether one appeared, which is also the most direct answer there
  /// is to "does this work on my phone at all".
  Future<bool> showSample() async {
    if (!_possible) return false;
    _reset();
    _send('show', const {
      'phase': 'running',
      'completed': 3,
      'total': 10,
      'title': 'A Song',
      'artist': 'An Artist',
      'fileProgress': 0.4,
      'failures': 0,
    });
    await _queue;
    if (!_live) return false;

    // Long enough to unlock the phone and look, short enough that a card
    // describing songs nobody is transferring does not outstay its welcome.
    Future<void>.delayed(const Duration(seconds: 30), hide);
    return true;
  }

  /// Why there is, or is not, going to be an activity.
  ///
  /// Worth asking because every way this feature fails is silent. A sideloading
  /// tool set to strip app extensions removes the half that draws the thing; a
  /// switch in Settings turns it off; an older iPhone never had it. In all
  /// three the sync works perfectly and the Lock Screen simply stays empty,
  /// which is indistinguishable from a bug unless the app can say which one it
  /// is.
  Future<LiveActivityReport> support() async {
    if (!Platform.isIOS && !Platform.isAndroid) {
      return const LiveActivityReport(LiveActivitySupport.notThisPlatform);
    }
    if (_absent) {
      return const LiveActivityReport(LiveActivitySupport.missingExtension);
    }

    try {
      final answer = await _channel.invokeMapMethod<String, Object?>('support');
      if (answer == null) {
        return const LiveActivityReport(LiveActivitySupport.missingExtension);
      }

      final appId = (answer['appId'] as String?) ?? '';
      final extensionId = (answer['extensionId'] as String?) ?? '';

      if (answer['systemTooOld'] == true) {
        return const LiveActivityReport(LiveActivitySupport.systemTooOld);
      }
      if (answer['hasExtension'] != true) {
        return const LiveActivityReport(LiveActivitySupport.missingExtension);
      }

      // An extension belongs to an app by having the app's identifier as its
      // prefix. Nothing else connects the two, so when that stops being true
      // the extension is inert — installed, signed, and never asked to draw
      // anything.
      final nested =
          appId.isNotEmpty &&
          extensionId.isNotEmpty &&
          extensionId.startsWith('$appId.');
      if (extensionId.isNotEmpty && !nested) {
        return LiveActivityReport(
          LiveActivitySupport.renamedApart,
          appId: appId,
          extensionId: extensionId,
        );
      }

      if (answer['enabled'] != true) {
        return LiveActivityReport(
          LiveActivitySupport.turnedOff,
          appId: appId,
          extensionId: extensionId,
        );
      }
      return LiveActivityReport(
        LiveActivitySupport.ready,
        appId: appId,
        extensionId: extensionId,
      );
    } on MissingPluginException {
      _absent = true;
      return const LiveActivityReport(LiveActivitySupport.missingExtension);
    } catch (error) {
      debugPrint('Live Activity: could not read support ($error)');
      return const LiveActivityReport(LiveActivitySupport.missingExtension);
    }
  }

  /// Opens the page holding the switch that turns this off.
  ///
  /// Two different pages: iOS wants the app's own Settings entry, Android the
  /// notification channel's. Both are places the app cannot change for itself,
  /// which is the whole reason for offering the door rather than directions.
  Future<bool> openSettings() async {
    if (Platform.isIOS) return openAppSettings();
    if (!Platform.isAndroid) return false;

    try {
      return await _channel.invokeMethod<bool>('openNotificationSettings') ??
          false;
    } on MissingPluginException {
      return false;
    } catch (error) {
      debugPrint('Live Activity: could not open settings ($error)');
      return false;
    }
  }

  void _reset() {
    _lastSong = null;
    _lastCompleted = -1;
    _lastSent = null;
  }

  /// Queues one call, and never lets its failure reach the caller.
  void _send(String method, Map<String, Object?> arguments) {
    _queue = _queue.then((_) async {
      try {
        _live = await _channel.invokeMethod<bool>(method, arguments) ?? false;
      } on MissingPluginException {
        // Not iOS, or an iOS build without the bridge compiled in. There will
        // never be an activity, so stop asking for the rest of the session.
        _absent = true;
        _live = false;
      } catch (error) {
        _live = false;
        debugPrint('Live Activity: $method did nothing ($error)');
      }
    });
  }
}
