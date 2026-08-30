import Flutter
import Foundation

/// The only thing that can carry the mini player's real state from the main
/// Flutter engine to the accessory Flutter engine, and taps the other way —
/// the two are separate isolates with no Dart-level connection to each
/// other, so native Swift is the one party both can reach.
///
/// Two channels, both owned here:
///
/// - `dev.seanmusic.music_sync/native_player_state`, between this class and
///   the MAIN engine (`AppDelegate.didInitializeImplicitFlutterEngine` calls
///   [attachMain]). The main engine calls `updateState` with the real
///   snapshot every time `PlayerController` notifies; this class calls back
///   `togglePlayPause`/`openNowPlaying` on the same channel when the
///   accessory relays a tap, so the real controller and the real navigation
///   stack are what actually respond.
/// - `dev.seanmusic.music_sync/accessory_player_state`, between this class
///   and the ACCESSORY engine (`SceneDelegate` calls [attachAccessory] once
///   that engine exists). This class forwards the latest snapshot there
///   whenever it changes; the accessory calls back `playPauseTapped`/
///   `cardTapped`, which are relayed straight through as
///   `togglePlayPause`/`openNowPlaying` on the channel above.
///
/// This class holds no playback logic of its own — only the latest snapshot,
/// so a late-attaching accessory engine (built after the first real state
/// update already happened) can be handed the current state immediately
/// instead of sitting blank until the next change.
///
/// ## The one thing this class knows that isn't playback state
///
/// [updateCompact] carries a second, unrelated signal: whether iOS currently
/// reports the accessory's content view as running in its `.inline`
/// (minimized/sandwiched-with-the-tab-bar) environment rather than
/// `.regular` (expanded). `SceneDelegate` is the one that observes this —
/// see its own comments for how — and hands it here purely because this is
/// already the object relaying every other field of the accessory's state to
/// its engine. This class stays ignorant of `UITabAccessory`/trait-collection
/// specifics either way: it just merges one more key into the same
/// dictionary and forwards it the same way.
///
/// A note on what this does *not* cover: the compact signal above answers
/// "did iOS report the tab bar's own minimize state," which is real and
/// documented (`UITraitTabAccessoryEnvironment`, observed via
/// `registerForTraitChanges`). It is a different question from "does the
/// accessory shrink when *Flutter's own* scrollable content underneath it
/// scrolls" — Flutter draws its own scrolling internally rather than through
/// a `UIScrollView`, so UIKit has no native signal to observe for that case
/// at all. That is a harder, separate problem this pass does not attempt.
final class NativePlayerStateBridge: NSObject {
  static let shared = NativePlayerStateBridge()

  static let mainChannelName = "dev.seanmusic.music_sync/native_player_state"
  static let accessoryChannelName = "dev.seanmusic.music_sync/accessory_player_state"

  /// Held on this singleton, not as locals anywhere else — `FlutterMethodChannel`
  /// keeps only a weak reference to its handler, so nothing else keeps either
  /// channel, or this object's method-call closures, alive.
  private var mainChannel: FlutterMethodChannel?
  private var accessoryChannel: FlutterMethodChannel?

  /// The latest known snapshot, merged field-by-field rather than replaced
  /// outright on every `updateState` — see [handleMain] and [updateCompact]
  /// for why: `compact` is set independently of the main engine's own calls
  /// and must survive them, and a late `attachAccessory` needs this to be
  /// current the moment it wires up.
  private var latestState: [String: Any] = ["visible": false]

  /// True whenever `latestState`'s own `visible` flag is true. `SceneDelegate`
  /// reads this once, right after [attachAccessory], to decide whether the
  /// accessory should start out shown or hidden — [onVisibilityChanged] only
  /// fires on a *change*, so it says nothing about the state as it already
  /// stood.
  var isVisible: Bool { (latestState["visible"] as? Bool) ?? false }

  /// Set by `SceneDelegate` so it can show or hide `bottomAccessory` entirely
  /// when `visible` changes, rather than leaving an empty bar occupying
  /// space. Deliberately just a closure, not a delegate protocol: this class
  /// has nothing else to tell `SceneDelegate` and no reason to know what a
  /// `UITabAccessory` even is.
  var onVisibilityChanged: ((Bool) -> Void)?

  private override init() {
    super.init()
  }

  /// Wires up channel 1. Called from
  /// `AppDelegate.didInitializeImplicitFlutterEngine`, the same place
  /// `HapticsBridge` and friends attach — this bridge is ready the moment the
  /// main engine exists, unlike `NativeTabBarBridge`, which needs a
  /// `UITabBarController` that doesn't exist yet at that point.
  func attachMain(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: Self.mainChannelName, binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handleMain(call, result: result)
    }
    mainChannel = channel
  }

  /// Wires up channel 2 and immediately pushes whatever the cached state
  /// already is, so the accessory isn't blank until the next real change —
  /// see this class's own doc comment for why that matters.
  func attachAccessory(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: Self.accessoryChannelName, binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handleAccessory(call, result: result)
    }
    accessoryChannel = channel
    channel.invokeMethod("updateState", arguments: latestState)
  }

  private func handleMain(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "updateState":
      guard let state = call.arguments as? [String: Any] else {
        result(nil)
        return
      }
      let wasVisible = isVisible
      var merged = state
      // `compact` is this class's own addition, not something the main
      // engine's `PlayerController` snapshot ever carries — preserve
      // whatever was already cached rather than letting an ordinary
      // playback update erase it.
      merged["compact"] = latestState["compact"]
      latestState = merged
      accessoryChannel?.invokeMethod("updateState", arguments: latestState)
      let nowVisible = isVisible
      if nowVisible != wasVisible {
        onVisibilityChanged?(nowVisible)
      }
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func handleAccessory(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "playPauseTapped":
      mainChannel?.invokeMethod("togglePlayPause", arguments: nil)
      result(nil)
    case "cardTapped":
      mainChannel?.invokeMethod("openNowPlaying", arguments: nil)
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// Merges iOS's own minimize/inline signal for the accessory's content
  /// view into the cached snapshot and forwards it, same as any other field.
  /// A no-op when the value hasn't actually changed, so `SceneDelegate` can
  /// call this from a trait-change handler without needing to de-duplicate
  /// itself.
  func updateCompact(_ compact: Bool) {
    if (latestState["compact"] as? Bool) == compact { return }
    latestState["compact"] = compact
    accessoryChannel?.invokeMethod("updateState", arguments: latestState)
  }
}
