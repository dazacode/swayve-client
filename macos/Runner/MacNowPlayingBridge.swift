import Cocoa
import FlutterMacOS
import MediaPlayer

/// Swayve in macOS's Now Playing — the Control Centre tile, the media keys on
/// the function row, and whatever else `MPRemoteCommandCenter` speaks for.
///
/// The Dart half is `native_now_playing_bridge.dart`, unchanged and already
/// running here: `NativeNowPlayingRelay` has been pushing `updateState` on this
/// same channel on every platform since it was written, and on a Mac those
/// calls have been landing on nothing. This is the other end of them.
///
/// ## What macOS needs that iOS did not
///
/// The channel and the snapshot are shared with `NativeNowPlayingBridge.swift`,
/// and the dictionary is built the same way. Three things are genuinely
/// different, and each of them is a thing that silently does nothing if it is
/// left out:
///
/// 1. **`playbackState` is mandatory here.** It is a macOS-only property, and
///    it is what actually enters an app into Now Playing: a process that fills
///    in `nowPlayingInfo` and never sets it is a process the Control Centre
///    tile never mentions and the media keys never reach. On iOS the audio
///    session carries that meaning instead and the property does not exist.
///
/// 2. **This owns the remote commands.** On iOS they are deliberately left
///    alone, because audio_service registers its own targets under
///    `just_audio_background` and a second set would handle every Lock Screen
///    tap twice — see `NowPlayingInfoPublisher`'s doc comment. That reasoning
///    inverts on a Mac: `main.dart` calls `JustAudioBackground.init` only on
///    iOS and Android, so audio_service is registered as a plugin here but
///    never started, and nothing is listening for a media key unless this
///    class does it. One writer, one set of targets, no repair timer.
///
/// 3. **Artwork is an `NSImage`.** `MPMediaItemArtwork` is the same type on
///    both platforms and takes the platform's image class, which is the whole
///    of why that method could not simply be shared.
///
/// The colours the relay sends — accent, field, ink — are read and dropped.
/// They exist for the iOS 26 accessory view, which draws itself and needs to
/// know what the record looks like. Control Centre draws its own chrome from
/// the artwork and has no use for them.
final class MacNowPlayingBridge: NSObject {
  /// The same name the iOS bridge answers on, because it is the same
  /// conversation with the same Dart object at the other end.
  static let channelName = "dev.seanmusic.music_sync/native_player_state"

  /// Held for the life of the process, for `WindowChromeBridge`'s reason: the
  /// channel keeps only a weak reference to its handler, and the command
  /// targets below are closures nothing else owns.
  private static var attached: MacNowPlayingBridge?

  private var channel: FlutterMethodChannel?

  /// How stale a published position may get while a track plays.
  ///
  /// Not a repair interval, which is what the identically-shaped constant on
  /// iOS is for: there is no second writer here to repair after. It is the
  /// scrubber's accuracy budget. macOS extrapolates the playhead from the
  /// elapsed time and the playback rate, so between writes the tile stays
  /// right on its own, and this only has to be often enough that a *seek* —
  /// which moves the position without changing anything else in the
  /// dictionary — is reflected promptly.
  private static let positionInterval: TimeInterval = 2

  private var info: [String: Any] = [:]

  /// Everything except the position, so a position tick can be told apart from
  /// a real change. A string because comparison is all it is ever for.
  private var signature = ""

  private var artworkPath: String?
  private var artwork: MPMediaItemArtwork?

  private var lastPublished = Date.distantPast
  private var hasPublished = false

  static func attach(messenger: FlutterBinaryMessenger) {
    let bridge = MacNowPlayingBridge()
    let channel = FlutterMethodChannel(name: channelName, binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak bridge] call, result in
      bridge?.handle(call, result: result)
    }
    bridge.channel = channel
    bridge.registerCommands()
    attached = bridge
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "updateState":
      apply(MacNowPlayingSnapshot(call.arguments as? [String: Any] ?? [:]))
      result(nil)
    default:
      // `updateAnimatedArtwork` lands here and is meant to: animated covers are
      // an iOS 26 `MPNowPlayingInfoCenter` feature with no macOS counterpart,
      // and the relay already knows not to send one — it returns early on
      // anything but iOS rather than pay for a plugin round trip per track.
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: - Publishing

  private func apply(_ state: MacNowPlayingSnapshot) {
    guard state.visible else {
      clear()
      return
    }

    loadArtwork(state.artworkPath)

    var next: [String: Any] = [:]
    // Absent rather than empty, for the same reason the Dart side builds its
    // `MediaItem` that way: an empty string still reserves the line it would
    // have filled.
    if !state.title.isEmpty { next[MPMediaItemPropertyTitle] = state.title }
    if !state.artist.isEmpty { next[MPMediaItemPropertyArtist] = state.artist }
    if !state.album.isEmpty { next[MPMediaItemPropertyAlbumTitle] = state.album }
    next[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.audio.rawValue
    // Zero is "not known yet" — a stream, or a duration the engine has not
    // read. Publishing it as a real length pins the scrubber to a zero-length
    // track, which reads as a broken one.
    if state.duration > 0 {
      next[MPMediaItemPropertyPlaybackDuration] = state.duration
    }
    next[MPNowPlayingInfoPropertyElapsedPlaybackTime] = max(0, state.position)
    // The rate is what lets the tile run its own playhead between writes, so a
    // position sampled up to a second ago still tracks correctly.
    next[MPNowPlayingInfoPropertyPlaybackRate] = state.isPlaying ? 1.0 : 0.0
    next[MPNowPlayingInfoPropertyDefaultPlaybackRate] = 1.0
    if let artwork { next[MPMediaItemPropertyArtwork] = artwork }

    let nextSignature = [
      state.title,
      state.artist,
      state.album,
      state.artworkPath ?? "",
      String(state.duration),
      state.isPlaying ? "1" : "0",
      artwork == nil ? "0" : "1",
    ].joined(separator: "\u{1}")

    let changed = nextSignature != signature
    signature = nextSignature
    info = next
    publish(force: changed, isPlaying: state.isPlaying)
  }

  /// Decodes a cover off the main thread and republishes once it is ready.
  ///
  /// `NSImage(contentsOfFile:)` on a 3000×3000 embedded cover is not a cheap
  /// call to make on the platform thread every time a track changes, and — on
  /// a fanless laptop especially — it is not one to make on the thread that
  /// also has to draw the window. Control Centre is perfectly happy to receive
  /// its picture a beat after its title.
  private func loadArtwork(_ path: String?) {
    guard path != artworkPath else { return }
    artworkPath = path
    artwork = nil
    guard let path else { return }
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let image = NSImage(contentsOfFile: path)
      DispatchQueue.main.async {
        // A newer track won the race while this one was decoding.
        guard let self, self.artworkPath == path, let image else { return }
        let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        self.artwork = artwork
        self.info[MPMediaItemPropertyArtwork] = artwork
        self.publish(force: true, isPlaying: nil)
      }
    }
  }

  /// Writes the dictionary, and the playback state that makes anything read
  /// it.
  ///
  /// `isPlaying` is optional because not every caller knows: the artwork
  /// decode above finishes long after the snapshot that started it, and
  /// guessing there would let a stale value fight the transport. Nil leaves
  /// the state alone and republishes the metadata only.
  private func publish(force: Bool, isPlaying: Bool?) {
    if let isPlaying {
      // The macOS-only property, and the one that decides whether any of the
      // rest of this is visible. Set on every publish rather than only on a
      // change: it is a cheap assignment, and the failure it prevents — an app
      // that has fallen out of Now Playing and cannot be seen to have — is
      // one that leaves no other trace.
      MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
    }

    let now = Date()
    guard force || now.timeIntervalSince(lastPublished) >= Self.positionInterval else {
      return
    }
    lastPublished = now
    hasPublished = true
    MPNowPlayingInfoCenter.default().nowPlayingInfo = info
  }

  private func clear() {
    signature = ""
    info = [:]
    artworkPath = nil
    artwork = nil
    guard hasPublished else { return }
    hasPublished = false
    lastPublished = .distantPast
    MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    // `.stopped` rather than leaving it paused, which is the difference
    // between a Control Centre tile that goes away when the queue empties and
    // one that sits there offering to resume nothing.
    MPNowPlayingInfoCenter.default().playbackState = .stopped
  }

  // MARK: - Remote commands

  /// Wires the media keys, the Control Centre transport and anything else that
  /// speaks `MPRemoteCommandCenter` to the one real `PlayerController`.
  ///
  /// Nothing here decides anything. Every target relays across the channel and
  /// returns `.success`, for the reason the accessory's play/pause button has
  /// on iOS: a control that acts on its own is a second opinion about what is
  /// playing, and the app already has one that is right. `.success` is
  /// returned without waiting because the reply is asynchronous and
  /// `MPRemoteCommandHandlerStatus` is not — the alternative is blocking the
  /// main thread on a Dart round trip inside a media-key press.
  private func registerCommands() {
    let centre = MPRemoteCommandCenter.shared()

    centre.playCommand.isEnabled = true
    centre.playCommand.addTarget { [weak self] _ in
      self?.send("play")
      return .success
    }

    centre.pauseCommand.isEnabled = true
    centre.pauseCommand.addTarget { [weak self] _ in
      self?.send("pause")
      return .success
    }

    // The one the F8 key sends, and the one Control Centre's button sends when
    // it cannot tell which of the two it means.
    centre.togglePlayPauseCommand.isEnabled = true
    centre.togglePlayPauseCommand.addTarget { [weak self] _ in
      self?.send("togglePlayPause")
      return .success
    }

    centre.nextTrackCommand.isEnabled = true
    centre.nextTrackCommand.addTarget { [weak self] _ in
      self?.send("next")
      return .success
    }

    centre.previousTrackCommand.isEnabled = true
    centre.previousTrackCommand.addTarget { [weak self] _ in
      self?.send("previous")
      return .success
    }

    // What the Control Centre scrubber sends when it is let go of. Without
    // this the tile draws a progress line that cannot be dragged, which looks
    // like a bug in the app rather than a capability it never claimed.
    centre.changePlaybackPositionCommand.isEnabled = true
    centre.changePlaybackPositionCommand.addTarget { [weak self] event in
      guard let event = event as? MPChangePlaybackPositionCommandEvent else {
        return .commandFailed
      }
      self?.send("seek", arguments: ["positionSeconds": event.positionTime])
      return .success
    }

    // Turned off rather than left at their defaults, and this is the line that
    // decides what the transport *looks* like. With the skip commands enabled
    // — which is what they are if nobody says otherwise — the system offers
    // 15-second jumps in place of track skips, the podcast layout. Swayve is
    // an album player; the two buttons either side of play should change the
    // song.
    for command in [
      centre.skipForwardCommand,
      centre.skipBackwardCommand,
      centre.seekForwardCommand,
      centre.seekBackwardCommand,
    ] {
      command.isEnabled = false
    }
  }

  private func send(_ method: String, arguments: Any? = nil) {
    // The channel is only safe to touch from the platform thread, and a remote
    // command target is not guaranteed to arrive on one.
    DispatchQueue.main.async { [weak self] in
      self?.channel?.invokeMethod(method, arguments: arguments)
    }
  }
}

/// One relayed snapshot of what Swayve is playing.
///
/// The macOS half of the payload `native_now_playing_bridge.dart` sends. It is
/// deliberately a smaller reading of the same message than iOS's
/// `NowPlayingState`: the three colours are not decoded at all, because the
/// only thing that wanted them was a view this platform does not have.
struct MacNowPlayingSnapshot {
  let visible: Bool
  let title: String
  let artist: String
  let album: String
  let artworkPath: String?
  let isPlaying: Bool

  /// Seconds. Zero means "not known" — a stream, or a track whose duration has
  /// not been read yet.
  let duration: Double
  let position: Double

  init(_ raw: [String: Any]) {
    visible = raw["visible"] as? Bool ?? false
    title = raw["title"] as? String ?? ""
    artist = raw["artist"] as? String ?? ""
    album = raw["album"] as? String ?? ""
    artworkPath = raw["artworkPath"] as? String
    isPlaying = raw["isPlaying"] as? Bool ?? false
    // `NSNumber` rather than `as? Double`, for the reason iOS's copy of this
    // records: Flutter's standard codec sends a Dart `double` and a Dart `int`
    // as different NSNumber flavours, and a straight `as? Double` returns nil
    // for the integer one — so a duration landing on a whole second would
    // silently read as "unknown".
    duration = (raw["durationSeconds"] as? NSNumber)?.doubleValue ?? 0
    position = (raw["positionSeconds"] as? NSNumber)?.doubleValue ?? 0
  }
}
