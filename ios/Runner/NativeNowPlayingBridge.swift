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
    guard #available(iOS 26.0, *), let raw else { return }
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

    // Apple takes two shapes and no others, and a source that authored its
    // film in a third is not a source to refuse — it is a film to reframe.
    // This used to accept only an exact 1:1 or 3:4 and drop everything else,
    // which meant a Spotify canvas (9:16, every time) never reached the lock
    // screen, the Dynamic Island or Control Center at all, while the same
    // asset played happily inside the app. The two surfaces disagreed about
    // whether this record had a moving cover.
    let supported = MPNowPlayingInfoCenter.supportedAnimatedArtworkKeys
    guard let plan = AnimatedArtworkPlan(
      aspect: aspect.doubleValue,
      supports: { supported.contains($0) }
    ) else {
      MPNowPlayingInfoCenter.default().nowPlayingInfo = info
      print("[IOS_NOW_PLAYING_ANIMATED] available=false reason=unsupportedOrInvalidAspect")
      return
    }
    let key = plan.key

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
          guard plan.needsReframing else { return temporaryURL }
          // A reframe that fails answers nil rather than handing back the
          // original. The key above already promised iOS a shape, and giving
          // it a film of some other shape is worse than giving it none: it
          // would be stretched to fit on a surface this app does not draw
          // and cannot correct.
          return try? await AnimatedArtworkPlan.reframe(temporaryURL, to: plan.targetAspect)
        } catch {
          return nil
        }
      }
    )
    info[key] = artwork
    MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    print("[IOS_NOW_PLAYING_ANIMATED] available=true variant=\(key == MPNowPlayingInfoProperty1x1AnimatedArtwork ? "1x1" : "3x4") reframed=\(plan.needsReframing) sourceAspect=\(String(format: "%.3f", aspect.doubleValue))")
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

  /// The ground the full player paints this record on, and the ink it sets
  /// type in — the same `PosterPalette` the Now Playing screen resolved, not
  /// a second guess at it.
  ///
  /// The field is used here; the ink deliberately is not used to tint the
  /// transport. See `_posterArgb` in `native_now_playing_bridge.dart` for the
  /// reasoning: ink is proven against the field, and this accessory has no
  /// field — it is clear over the system's tab-accessory material, which
  /// follows the OS's appearance rather than the record's. It is carried
  /// anyway because it costs one integer and it belongs to the same answer.
  let fieldColor: UIColor?
  let inkColor: UIColor?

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
    accentColor = Self.unpack(raw["accentArgb"])
    fieldColor = Self.unpack(raw["fieldArgb"])
    inkColor = Self.unpack(raw["inkArgb"])
  }

  /// One packed ARGB integer from the channel, or nil when the key is absent
  /// — which is a real answer rather than a failure, since every colour here
  /// is resolved from artwork asynchronously and a track can legitimately
  /// have none yet.
  private static func unpack(_ raw: Any?) -> UIColor? {
    guard let argb = (raw as? NSNumber)?.intValue else { return nil }
    return UIColor(
      red: CGFloat((argb >> 16) & 0xFF) / 255,
      green: CGFloat((argb >> 8) & 0xFF) / 255,
      blue: CGFloat(argb & 0xFF) / 255,
      alpha: CGFloat((argb >> 24) & 0xFF) / 255
    )
  }
}


/// Which of Apple's two animated-artwork shapes a source's film should be
/// offered as, and what has to happen to it first.
///
/// `MPNowPlayingInfoCenter` accepts 1:1 and 3:4 and nothing else. Sources do
/// not care: TIDAL authors square covers, which fit, and Spotify authors 9:16
/// canvases, which do not fit either shape and are the common case. Refusing
/// those was the whole reason the lock screen, the Dynamic Island and Control
/// Center stayed still for a record whose cover was moving inside the app.
///
/// The rule is "nearest supported shape, trimmed about the centre, never
/// scaled". A 9:16 canvas becomes 3:4 by losing an eighth of its height from
/// the top and the same from the bottom, which is where a canvas is least
/// likely to be carrying its subject — they are authored for a phone's
/// full-bleed player with the action in the middle band.
@available(iOS 26.0, *)
struct AnimatedArtworkPlan {
  /// How far from an exact shape still counts as that shape. Wide enough to
  /// absorb a source rounding 3:4 to three decimal places, narrow enough that
  /// nothing genuinely differently shaped slips through unreframed.
  private static let tolerance = 0.08

  let key: String
  let targetAspect: Double

  /// Whether the film has to be trimmed before iOS is given it. False for a
  /// source that already authored one of the two shapes, which is the case
  /// worth keeping free of an export.
  let needsReframing: Bool

  /// `supports` rather than the key collection itself, so this type never has
  /// to name the type `supportedAnimatedArtworkKeys` happens to be.
  init?(aspect: Double, supports: (String) -> Bool) {
    guard aspect.isFinite, aspect > 0 else { return nil }
    let square = MPNowPlayingInfoProperty1x1AnimatedArtwork
    let portrait = MPNowPlayingInfoProperty3x4AnimatedArtwork

    var chosen: String?
    var target = 0.0
    var reframe = false

    if abs(aspect - 1.0) < Self.tolerance, supports(square) {
      chosen = square
      target = 1.0
    } else if abs(aspect - 0.75) < Self.tolerance, supports(portrait) {
      chosen = portrait
      target = 0.75
    } else if aspect < 0.75, supports(portrait) {
      // Taller than 3:4 — every Spotify canvas lands here.
      chosen = portrait
      target = 0.75
      reframe = true
    } else if aspect < 1.0, supports(square) {
      // Between the two shapes: square is the nearer of them.
      chosen = square
      target = 1.0
      reframe = true
    }
    // Landscape is deliberately refused rather than cropped. Trimming a wide
    // shot to a square is a decision about what the picture is of, not a
    // reframe, and no source this app talks to produces one.

    guard let chosen else { return nil }
    key = chosen
    targetAspect = target
    needsReframing = reframe
  }

  /// [source] trimmed about its centre to [targetAspect], written to a new
  /// temporary file. Nil if anything about the asset makes that impossible.
  ///
  /// Trimmed, never scaled: the render size is a crop of the size the film
  /// arrived in, so a canvas keeps its own resolution and nothing is
  /// resampled. The export is a one-off per track, in the handler iOS calls
  /// when it actually wants the asset, so it costs nothing for a record
  /// nobody looks at on the lock screen.
  static func reframe(_ source: URL, to targetAspect: Double) async throws -> URL? {
    let asset = AVURLAsset(url: source)
    guard let track = try await asset.loadTracks(withMediaType: .video).first else {
      return nil
    }
    let naturalSize = try await track.load(.naturalSize)
    let preferred = try await track.load(.preferredTransform)

    // The film as it is meant to be seen: the natural size with the track's
    // own orientation applied, which for a rotated asset is not the same
    // rectangle and can sit at a negative origin.
    let displayed = CGRect(origin: .zero, size: naturalSize).applying(preferred)
    let displayWidth = abs(displayed.width)
    let displayHeight = abs(displayed.height)
    guard displayWidth > 1, displayHeight > 1 else { return nil }

    // Keep whichever edge is already correct and trim the other.
    var targetWidth = displayWidth
    var targetHeight = displayWidth / targetAspect
    if targetHeight > displayHeight {
      targetHeight = displayHeight
      targetWidth = displayHeight * targetAspect
    }
    // Even, because an odd render dimension is a dependable way to get a
    // stray half-pixel column out of a video encoder.
    targetWidth = (targetWidth / 2).rounded(.down) * 2
    targetHeight = (targetHeight / 2).rounded(.down) * 2
    guard targetWidth > 1, targetHeight > 1 else { return nil }

    let composition = AVMutableVideoComposition()
    composition.renderSize = CGSize(width: targetWidth, height: targetHeight)
    composition.frameDuration = CMTime(value: 1, timescale: 30)

    let instruction = AVMutableVideoCompositionInstruction()
    instruction.timeRange = CMTimeRange(
      start: .zero,
      duration: try await asset.load(.duration)
    )
    let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
    // Three moves, in order: the track's own orientation, then back to the
    // origin in case that orientation put it at negative coordinates, then
    // the centring offset that is the crop itself.
    layer.setTransform(
      preferred
        .concatenating(CGAffineTransform(
          translationX: -displayed.minX,
          y: -displayed.minY
        ))
        .concatenating(CGAffineTransform(
          translationX: -(displayWidth - targetWidth) / 2,
          y: -(displayHeight - targetHeight) / 2
        )),
      at: .zero
    )
    instruction.layerInstructions = [layer]
    composition.instructions = [instruction]

    guard let export = AVAssetExportSession(
      asset: asset,
      presetName: AVAssetExportPresetHighestQuality
    ) else { return nil }
    export.videoComposition = composition

    let output = FileManager.default.temporaryDirectory
      .appendingPathComponent("swayve-animated-\(UUID().uuidString).mp4")
    try await export.export(to: output, as: .mp4)
    return output
  }
}
