import Flutter
import AVFoundation
import Foundation
import MediaPlayer
import UIKit

/// The playback half of the native shell's contract with Flutter. It owns the
/// mini-player accessory and augments the system Now Playing dictionary with
/// source-provided animated artwork when available.
///
/// Navigation and playback are separate domains and have separate bridges:
/// `NativeTabBarBridge` owns `dev.seanmusic.music_sync/native_tab_bar` and
/// nothing but the four tabs' selection, this class owns
/// `dev.seanmusic.music_sync/native_player_state` and nothing but the
/// accessory's content. Neither can reach the other's UIKit object, which is
/// the structural reason a playback event can no longer alter the tab
/// configuration — see `SceneDelegate`'s own doc comment for the version where
/// it could, and did.
///
/// ## One channel now, not two
///
/// This class used to relay between two Flutter engines. The accessory was a
/// second `FlutterEngine` running an `accessoryMain` entrypoint, and since two
/// engines are two isolates with no Dart-level connection, native was the only
/// party both could reach: the main engine pushed a snapshot in here, this
/// class forwarded it out over a second
/// `dev.seanmusic.music_sync/accessory_player_state` channel, and taps came
/// back the same way in reverse.
///
/// The accessory is UIKit now (`NowPlayingAccessoryView`), so the second
/// engine, the second channel, the second isolate and the round trip are all
/// gone. What is left is the shape this always should have been: one channel
/// carrying state out of the one real engine and taps back into it, and a
/// `UIView` that draws whatever it is handed.
///
/// Holds no playback logic. The latest snapshot is cached only so an accessory
/// view built after the first real update — which is every launch, since
/// `AppDelegate` attaches this before `SceneDelegate` builds any UI — can be
/// painted correctly the moment it is attached instead of sitting blank until
/// the next change.
final class NativeNowPlayingBridge: NSObject {
  static let shared = NativeNowPlayingBridge()

  static let channelName = "dev.seanmusic.music_sync/native_player_state"

  /// Held on this singleton, not as a local anywhere else:
  /// `FlutterMethodChannel` keeps only a weak reference to its handler, so
  /// nothing else keeps the channel or this object's closures alive.
  private var channel: FlutterMethodChannel?

  /// The latest known snapshot, so a late attachment starts current.
  private(set) var state = NowPlayingState.empty

  /// Fired on every relayed update, including position ticks.
  /// `SceneDelegate` hands this straight to `NowPlayingAccessoryView.apply`.
  var onStateChanged: ((NowPlayingState) -> Void)?

  /// Fired only when `visible` actually flips, because that is the one change
  /// that has to add or remove `UITabBarController.bottomAccessory` rather
  /// than just repaint it.
  var onVisibilityChanged: ((Bool) -> Void)?

  var isVisible: Bool { state.visible }

  private override init() {
    super.init()
  }

  /// Wires the channel up. Called from
  /// `AppDelegate.didInitializeImplicitFlutterEngine`, the same place
  /// `HapticsBridge` and friends attach — this bridge is ready the moment the
  /// main engine exists, unlike `NativeTabBarBridge`, which needs a
  /// `UITabBarController` that does not exist that early.
  func attach(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: Self.channelName, binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
    self.channel = channel
  }

  /// Relays a tap on the accessory's play/pause button to the one real
  /// `PlayerController`. The accessory never toggles anything itself — see
  /// `NowPlayingAccessoryView`'s own doc comment.
  func togglePlayPause() {
    channel?.invokeMethod("togglePlayPause", arguments: nil)
  }

  /// Relays a tap on the accessory card to the one real navigation stack.
  func openNowPlaying() {
    channel?.invokeMethod("openNowPlaying", arguments: nil)
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "updateState":
      guard let raw = call.arguments as? [String: Any] else {
        result(nil)
        return
      }
      let previous = state
      state = NowPlayingState(raw)

      // Every one of these is guarded on an actual change, because this
      // handler also carries position ticks — several a second — and a log
      // line per tick is a log nobody can read off a device.
      if state.title != previous.title, !state.title.isEmpty {
        print("[IOS_ACCESSORY] metadata received: \(state.title)")
      }
      if state.artworkPath != previous.artworkPath {
        print("[IOS_ACCESSORY] artwork \(state.artworkPath == nil ? "cleared" : "received")")
      }
      if state.visible,
         state.isPlaying != previous.isPlaying || state.isBuffering != previous.isBuffering {
        print("[IOS_ACCESSORY] state = \(state.transportDescription)")
      }
      // Content first, then visibility: a listener that adds the accessory on
      // the visibility edge should find the view already painted rather than
      // animating an empty strip in and filling it a frame later.
      onStateChanged?(state)
      if state.visible != previous.visible {
        print("[IOS_PLAYBACK] playback became \(state.visible ? "active" : "inactive")")
        onVisibilityChanged?(state.visible)
      }
      result(nil)
    case "updateAnimatedArtwork":
      updateAnimatedArtwork(call.arguments as? [String: Any])
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// Adds or removes Apple's native animated-artwork metadata without taking
  /// ownership of the rest of the now-playing dictionary populated by
  /// just_audio_background.
  private func updateAnimatedArtwork(_ raw: [String: Any]?) {
    guard #available(iOS 17.0, *), let raw else { return }
    var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
    info.removeValue(forKey: MPNowPlayingInfoProperty1x1AnimatedArtwork)
    info.removeValue(forKey: MPNowPlayingInfoProperty3x4AnimatedArtwork)

    guard let urlString = raw["videoUrl"] as? String,
          let remoteURL = URL(string: urlString),
          let aspect = raw["aspectRatio"] as? NSNumber else {
      MPNowPlayingInfoCenter.default().nowPlayingInfo = info
      print("[IOS_NOW_PLAYING_ANIMATED] available=false reason=missingAsset")
      return
    }

    let supported = MPNowPlayingInfoCenter.supportedAnimatedArtworkKeys
    let key: String
    if abs(aspect.doubleValue - 1.0) < 0.08,
       supported.contains(MPNowPlayingInfoProperty1x1AnimatedArtwork) {
      key = MPNowPlayingInfoProperty1x1AnimatedArtwork
    } else if abs(aspect.doubleValue - 0.75) < 0.08,
              supported.contains(MPNowPlayingInfoProperty3x4AnimatedArtwork) {
      key = MPNowPlayingInfoProperty3x4AnimatedArtwork
    } else {
      MPNowPlayingInfoCenter.default().nowPlayingInfo = info
      print("[IOS_NOW_PLAYING_ANIMATED] available=false reason=unsupportedOrInvalidAspect")
      return
    }

    let previewPath = raw["artworkPath"] as? String
    let artworkID = "swayve:animated:\(raw["trackId"] as? String ?? UUID().uuidString):\(key)"
    let artwork = MPMediaItemAnimatedArtwork(
      artworkID: artworkID,
      previewImageRequestHandler: { _ in
        guard let previewPath else { return nil }
        return UIImage(contentsOfFile: previewPath)
      },
      videoAssetFileURLRequestHandler: { _ in
        do {
          let (temporaryURL, _) = try await URLSession.shared.download(from: remoteURL)
          return temporaryURL
        } catch {
          return nil
        }
      }
    )
    info[key] = artwork
    MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    print("[IOS_NOW_PLAYING_ANIMATED] available=true variant=\(key == MPNowPlayingInfoProperty1x1AnimatedArtwork ? "1x1" : "3x4") supported=true")
  }
}

/// One relayed snapshot of `PlayerController`, decoded once at the boundary
/// rather than re-read as `[String: Any]` at every use site.
struct NowPlayingState {
  static let empty = NowPlayingState([:])

  let visible: Bool
  let title: String
  let artist: String
  let artworkPath: String?
  let isPlaying: Bool
  let isBuffering: Bool

  /// Seconds. Zero means "not known" — a live stream, or a track whose
  /// duration has not been read yet — and the accessory hides its progress
  /// line rather than pinning it at zero.
  let duration: Double
  let position: Double

  /// The interface's current accent, as `AccentController` resolved it from
  /// the artwork. Optional because that resolution is asynchronous and can
  /// legitimately have no answer.
  let accentColor: UIColor?

  /// What the transport is doing, for the log line above.
  var transportDescription: String {
    if isBuffering { return "buffering" }
    return isPlaying ? "playing" : "paused"
  }

  init(_ raw: [String: Any]) {
    visible = raw["visible"] as? Bool ?? false
    title = raw["title"] as? String ?? ""
    artist = raw["artist"] as? String ?? ""
    artworkPath = raw["artworkPath"] as? String
    isPlaying = raw["isPlaying"] as? Bool ?? false
    isBuffering = raw["isBuffering"] as? Bool ?? false
    // `NSNumber` rather than `as? Double`: Flutter's standard codec sends a
    // Dart `double` and a Dart `int` as different NSNumber flavours, and a
    // straight `as? Double` returns nil for the integer one — a duration that
    // happens to land on a whole second would silently read as "unknown".
    duration = (raw["durationSeconds"] as? NSNumber)?.doubleValue ?? 0
    position = (raw["positionSeconds"] as? NSNumber)?.doubleValue ?? 0
    if let argb = (raw["accentArgb"] as? NSNumber)?.intValue {
      accentColor = UIColor(
        red: CGFloat((argb >> 16) & 0xFF) / 255,
        green: CGFloat((argb >> 8) & 0xFF) / 255,
        blue: CGFloat(argb & 0xFF) / 255,
        alpha: CGFloat((argb >> 24) & 0xFF) / 255
      )
    } else {
      accentColor = nil
    }
  }
}
