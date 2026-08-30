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
final class NativePlayerStateBridge: NSObject {
  static let shared = NativePlayerStateBridge()

  static let mainChannelName = "dev.seanmusic.music_sync/native_player_state"
  static let accessoryChannelName = "dev.seanmusic.music_sync/accessory_player_state"

  /// Held on this singleton, not as locals anywhere else — `FlutterMethodChannel`
  /// keeps only a weak reference to its handler, so nothing else keeps either
  /// channel, or this object's method-call closures, alive.
  private var mainChannel: FlutterMethodChannel?
  private var accessoryChannel: FlutterMethodChannel?

  /// The latest known snapshot. A late `attachAccessory` needs this to be
  /// current the moment it wires up, rather than sitting blank until the
  /// next real change.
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
      latestState = state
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
}
