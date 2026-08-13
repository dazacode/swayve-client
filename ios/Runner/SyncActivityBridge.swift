import Flutter
import Foundation
import UIKit

#if canImport(ActivityKit)
import ActivityKit
#endif

/// The app's half of the sync Live Activity.
///
/// Dart decides what the activity should say; this decides whether it can be
/// said at all. Four separate things have to be true before a Live Activity
/// exists — iOS 16.2 or newer, a build that actually contains the widget
/// extension, Live Activities not switched off in Settings, and the app in the
/// foreground at the moment one is started. None of those are worth telling
/// anybody about, and none of them are failures of the sync, so every path
/// here ends in "no activity" rather than in an error. Dart is told only
/// whether one is on screen, so it knows whether a later update has anywhere
/// to go.
///
/// That last condition is not a limitation being worked around: iOS only lets
/// a foreground app *start* an activity. Since a sync is always begun by
/// someone tapping something, that is exactly when the request happens.
final class SyncActivityBridge: NSObject {
  static let channelName = "dev.seanmusic.music_sync/sync_activity"

  /// Held for the life of the process. The method channel keeps only a weak
  /// reference back, so without this the bridge would be deallocated the
  /// moment [attach] returned and every call would go unanswered.
  private static var attached: SyncActivityBridge?

  /// The activity currently on screen, held as `Any` because a stored property
  /// cannot be marked `@available` and `Activity` does not exist below 16.2.
  /// Every read casts it back from behind an availability check.
  private var current: Any?

  /// Kept so the expiry of borrowed background time can be reported back.
  private var channel: FlutterMethodChannel?

  /// The background task iOS grants while the app is off screen, if it has one.
  private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

  /// Wires the channel up, if there is a registrar to wire it to.
  ///
  /// Deliberately not a `FlutterPlugin`: this is one app's own bridge rather
  /// than something another project could depend on, and it has no business
  /// appearing in the generated plugin registrant.
  static func attach(to registrar: FlutterPluginRegistrar?) {
    guard let registrar else { return }
    let bridge = SyncActivityBridge()
    let channel = FlutterMethodChannel(
      name: channelName,
      binaryMessenger: registrar.messenger()
    )
    channel.setMethodCallHandler { [weak bridge] call, result in
      bridge?.handle(call, result: result)
    }
    bridge.channel = channel
    bridge.adoptAbandonedActivity()
    attached = bridge
  }

  /// Picks up an activity left over from a previous run of the app.
  ///
  /// A phone that killed the app mid-sync — or somebody swiping it out of the
  /// switcher — leaves the activity on the Lock Screen with nobody holding a
  /// handle to it. Claiming it here means the next thing the sync says updates
  /// that card rather than stacking a second one beside it, and that Dart's
  /// request to take it away can actually take it away.
  private func adoptAbandonedActivity() {
    #if canImport(ActivityKit)
    guard #available(iOS 16.2, *) else { return }
    current = Activity<SyncActivityAttributes>.activities.first
    #endif
  }

  // MARK: - Method channel

  /// Answers with `true` when an activity is on screen afterwards.
  ///
  /// Dart is given nothing else: it does not need to know which of the reasons
  /// above applied, only whether there is still something worth updating.
  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let arguments = call.arguments as? [String: Any] ?? [:]

    switch call.method {
    case "show":
      show(arguments, result: result)
    case "end":
      end(arguments, result: result)
    case "support":
      result(Self.support())
    case "holdBackgroundTime":
      result(holdBackgroundTime())
    case "releaseBackgroundTime":
      releaseBackgroundTime()
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: - Borrowed time

  /// Asks iOS to keep the app running for a little while after it leaves the
  /// screen, and says whether it agreed.
  ///
  /// Without this a sync stops the instant the app is backgrounded, and the
  /// Live Activity that was put there to be watched says "paused" a second
  /// after anybody looks away from it — which makes a working feature read as a
  /// broken one. `beginBackgroundTask` buys around half a minute: a few more
  /// songs, and a progress bar that visibly moves for as long as somebody is
  /// likely to be watching it.
  ///
  /// It is borrowed, not owned. iOS calls the expiry handler shortly before it
  /// suspends the app anyway, and Dart is told so it can stop the transfer
  /// cleanly and say so on the Lock Screen — the same tidy pause it would have
  /// done immediately, only later and with more songs behind it. Nothing here
  /// pretends the app can keep downloading indefinitely, because it cannot.
  private func holdBackgroundTime() -> Bool {
    guard backgroundTask == .invalid else { return true }

    backgroundTask = UIApplication.shared.beginBackgroundTask(
      withName: "MusicSyncTransfer"
    ) { [weak self] in
      guard let self else { return }
      // Reported before the task is ended, so Dart is stopping the transfer
      // while the app is still allowed to run rather than after it is frozen.
      self.channel?.invokeMethod("backgroundTimeExpiring", arguments: nil)
      self.releaseBackgroundTime()
    }

    return backgroundTask != .invalid
  }

  private func releaseBackgroundTime() {
    guard backgroundTask != .invalid else { return }
    UIApplication.shared.endBackgroundTask(backgroundTask)
    backgroundTask = .invalid
  }

  /// The three separate reasons an activity may never appear.
  ///
  /// Reported rather than inferred from a failed request, because two of them
  /// are indistinguishable at that point: an app whose extension was stripped
  /// on the way in and an app whose owner turned Live Activities off both throw
  /// on the way past, and only one of those is worth telling somebody how to
  /// fix.
  ///
  /// The extension is looked for in the bundle rather than assumed present. It
  /// is a separate binary embedded under `PlugIns`, and the sideloading tools
  /// this app is installed with can be told to leave extensions out — with a
  /// free Apple ID every extension consumes one of a small weekly allowance of
  /// App IDs, so people turn that option on and then wonder where the feature
  /// went.
  private static func support() -> [String: Any] {
    var hasExtension = false
    var extensionId = ""

    if let plugIns = Bundle.main.builtInPlugInsURL,
       let contents = try? FileManager.default.contentsOfDirectory(
        at: plugIns,
        includingPropertiesForKeys: nil
       ) {
      for url in contents where url.pathExtension == "appex" {
        hasExtension = true
        // The identifier as *installed*, which is not necessarily the one that
        // was built. A sideloading tool signing with a free Apple ID has to
        // give the app an identifier nobody else has claimed, and if it renames
        // the app without renaming the extension underneath it, the extension
        // stops being part of this app as far as iOS is concerned. It installs,
        // it is never run, and the Live Activity it was supposed to draw comes
        // out as an empty black capsule — with nothing anywhere saying why.
        if let bundle = Bundle(url: url), let id = bundle.bundleIdentifier {
          extensionId = id
          break
        }
      }
    }

    let identity: [String: Any] = [
      "hasExtension": hasExtension,
      "appId": Bundle.main.bundleIdentifier ?? "",
      "extensionId": extensionId,
    ]

    #if canImport(ActivityKit)
    if #available(iOS 16.2, *) {
      return identity.merging([
        "systemTooOld": false,
        "enabled": ActivityAuthorizationInfo().areActivitiesEnabled,
      ]) { current, _ in current }
    }
    #endif

    return identity.merging(["systemTooOld": true, "enabled": false]) {
      current, _ in current
    }
  }

  #if canImport(ActivityKit)

  @available(iOS 16.2, *)
  private var live: Activity<SyncActivityAttributes>? {
    current as? Activity<SyncActivityAttributes>
  }

  private func show(_ arguments: [String: Any], result: @escaping FlutterResult) {
    guard #available(iOS 16.2, *) else {
      result(false)
      return
    }

    let content = Self.content(from: arguments)

    // `.update()` on an activity the system has already ended or the person
    // has dismissed from the Lock Screen is not an error — it is a no-op that
    // still returns normally. Without the state check below that no-op would
    // report success, Dart would keep believing an activity was on screen,
    // and a sync could run to completion with nothing there to show it and
    // nothing left to notice.
    if let existing = live, existing.activityState == .active {
      Task { @MainActor in
        await existing.update(content)
        result(true)
      }
      return
    }

    // Switched off in Settings, or the phone is already carrying as many
    // activities as it will. Either way there is nothing to report and nothing
    // to retry; the sync itself is unaffected.
    guard ActivityAuthorizationInfo().areActivitiesEnabled else {
      result(false)
      return
    }

    do {
      // Spelled out rather than inferred: the result is stored as `Any`, so
      // there is nothing on the left of the assignment to infer it from.
      current = try Activity<SyncActivityAttributes>.request(
        attributes: SyncActivityAttributes(),
        content: content
      )
      result(true)
    } catch {
      // Much the commonest cause is a build whose widget extension was
      // stripped on the way in, which is a perfectly ordinary way for a
      // sideloaded app to be installed.
      current = nil
      result(false)
    }
  }

  private func end(_ arguments: [String: Any], result: @escaping FlutterResult) {
    guard #available(iOS 16.2, *) else {
      result(false)
      return
    }
    guard let existing = live else {
      result(false)
      return
    }
    current = nil

    let seconds = (arguments["dismissIn"] as? Double) ?? 0
    let policy: ActivityUIDismissalPolicy = seconds > 0
      ? .after(Date().addingTimeInterval(seconds))
      : .immediate

    // A final state comes with a finished sync, so the activity spends its
    // last few seconds saying how many songs arrived rather than freezing
    // part-way along a progress bar. A cancelled one sends none and just goes.
    var closing: ActivityContent<SyncActivityAttributes.ContentState>?
    if arguments["phase"] as? String != nil {
      closing = Self.content(from: arguments)
    }

    Task { @MainActor in
      await existing.end(closing, dismissalPolicy: policy)
      result(false)
    }
  }

  // MARK: - Payload

  /// Reads Dart's map, and says when the result stops being believable.
  ///
  /// The stale date is the honest part of this whole feature. iOS suspends the
  /// app within seconds of it leaving the screen, and a suspended app cannot
  /// update anything — so a "Syncing music" nobody can refresh would sit on
  /// the lock screen claiming songs were arriving while nothing at all was
  /// happening. Past this date the widget stops believing its own running
  /// state and says the sync is paused, which by then it is. The app normally
  /// gets its paused update in before that, and this only covers the times it
  /// cannot: a force quit, or a phone that ran out of patience early.
  @available(iOS 16.2, *)
  private static func content(
    from arguments: [String: Any]
  ) -> ActivityContent<SyncActivityAttributes.ContentState> {
    let state = SyncActivityAttributes.ContentState(
      phase: (arguments["phase"] as? String) ?? SyncActivityAttributes.ContentState.paused,
      completed: (arguments["completed"] as? Int) ?? 0,
      total: (arguments["total"] as? Int) ?? 0,
      title: (arguments["title"] as? String) ?? "",
      artist: (arguments["artist"] as? String) ?? "",
      fileProgress: (arguments["fileProgress"] as? Double) ?? 0,
      failures: (arguments["failures"] as? Int) ?? 0
    )
    return ActivityContent(
      state: state,
      staleDate: state.isRunning ? Date().addingTimeInterval(45) : nil
    )
  }

  #else

  // Built against an SDK that has no ActivityKit at all. Nothing can be shown,
  // and the app is otherwise exactly as it was.
  private func show(_ arguments: [String: Any], result: @escaping FlutterResult) {
    result(false)
  }

  private func end(_ arguments: [String: Any], result: @escaping FlutterResult) {
    result(false)
  }

  #endif
}
