import Foundation

#if os(macOS)
  import FlutterMacOS
#else
  import Flutter
#endif

/// The Apple half of the sound engine — iOS and macOS both.
///
/// Three jobs, all of them things only the platform can answer:
///
/// * run the signal chain Dart designed, inside the playback path;
/// * say what the audio is coming out of, and what it's called;
/// * ask the hardware to run at the recording's own sample rate.
///
/// Only the first of those three is the same call on both platforms, and it is
/// also the only one that matters most: `EqualizerTap` attaches an
/// `MTAudioProcessingTap` to whatever `AVPlayerItem` `just_audio` is playing,
/// and that works identically on the Mac — measured, not assumed. The other
/// two are `AVAudioSession` on iOS and CoreAudio on macOS, and they are the
/// entire reason `AudioSystem` exists. Nothing in this file is conditional
/// except which `AudioSystem` gets built, because nothing else needs to be.
public class SoundEnginePlugin: NSObject, FlutterPlugin {
  private let tap = EqualizerTap()

  /// The output hardware, however this platform lets one ask about it.
  private let audio: AudioSystem = {
    #if os(macOS)
      return CoreAudioSystem()
    #else
      return AudioSessionSystem()
    #endif
  }()
  private var routeSink: FlutterEventSink?

  private var levelsSink: FlutterEventSink?
  private var levelsTimer: Timer?

  /// Roughly video-frame rate — fast enough that a visualiser reads as live,
  /// not polled. The timer only runs while something is listening.
  private static let levelsInterval: TimeInterval = 1.0 / 30.0

  public static func register(with registrar: FlutterPluginRegistrar) {
    let instance = SoundEnginePlugin()

    // The one place the two registrars genuinely differ: `messenger` is a
    // property on macOS and a method on iOS. Everything below this line is
    // written once.
    #if os(macOS)
      let messenger = registrar.messenger
    #else
      let messenger = registrar.messenger()
    #endif

    let methodChannel = FlutterMethodChannel(
      name: "dev.seanmusic.music_sync/sound",
      binaryMessenger: messenger
    )
    registrar.addMethodCallDelegate(instance, channel: methodChannel)

    let routeChannel = FlutterEventChannel(
      name: "dev.seanmusic.music_sync/sound_route",
      binaryMessenger: messenger
    )
    routeChannel.setStreamHandler(instance)

    let levelsChannel = FlutterEventChannel(
      name: "dev.seanmusic.music_sync/sound_levels",
      binaryMessenger: messenger
    )
    levelsChannel.setStreamHandler(LevelsStreamHandler(owner: instance))

    instance.start()
  }

  private func start() {
    audio.observeRouteChanges { [weak self] in
      // The listener runs on whichever queue the platform chose — a CoreAudio
      // property-listener queue on the Mac. Re-attaching touches AVFoundation
      // and the tap's own state, so it belongs on the main thread.
      DispatchQueue.main.async { self?.routeChanged() }
    }

    // A format change means the coefficients were designed for the wrong rate.
    // Reporting it as a route update is enough: Dart redesigns whenever the
    // rate it is told about moves.
    tap.onFormatChanged = { [weak self] _ in
      self?.emitRoute()
    }
  }

  private func routeChanged() {
    // Headphones being connected can change the sample rate the output runs
    // at, so the tap may now be filtering at the wrong corners; re-attaching
    // and re-reporting covers both.
    tap.attachToKnownItems()
    emitRoute()
  }

  // MARK: - Method channel

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "probe":
      result([
        "available": true,
        "engine": "AVFoundation audio tap",
        "maxBands": DspChain.maxBands,
        // The tap sits in the playback path with the samples in hand, so every
        // stage of the chain runs here rather than only the ones an operating
        // system's own effect happens to offer.
        "runsChain": true,
        "precisionBits": 64,
        "sampleRate": currentSampleRate(),
        "supportsLevels": true,
        "maxLevelBands": DspChain.maxLevelBands,
      ])

    case "setEnabled":
      let arguments = call.arguments as? [String: Any]
      tap.chain.isEnabled = (arguments?["enabled"] as? Bool) ?? false
      tap.attachToKnownItems()
      result(nil)

    case "setChain":
      guard let arguments = call.arguments as? [String: Any] else {
        result(FlutterError(code: "bad_arguments",
                            message: "setChain needs a program",
                            details: nil))
        return
      }
      let coefficients = doubles(arguments["coefficients"])
      guard !coefficients.isEmpty else {
        result(FlutterError(code: "bad_arguments",
                            message: "setChain needs coefficients",
                            details: nil))
        return
      }
      tap.chain.setProgram(
        coefficients: coefficients,
        bandCount: (arguments["bandCount"] as? Int) ?? 0,
        gain: (arguments["gain"] as? Double) ?? 1,
        crossfeed: doubles(arguments["crossfeed"]),
        limiter: doubles(arguments["limiter"]),
        bypass: (arguments["bypass"] as? Bool) ?? false
      )
      // A chain edit is also the moment to catch any item the notification
      // missed, which is what keeps opportunistic discovery honest.
      tap.attachToKnownItems()
      result(nil)

    case "setLevelMeter":
      guard let arguments = call.arguments as? [String: Any] else {
        result(FlutterError(code: "bad_arguments",
                            message: "setLevelMeter needs a program",
                            details: nil))
        return
      }
      tap.chain.setLevelProgram(
        coefficients: doubles(arguments["coefficients"]),
        bandCount: (arguments["bandCount"] as? Int) ?? 0
      )
      result(nil)

    case "matchSampleRate":
      let arguments = call.arguments as? [String: Any]
      guard let requested = arguments?["sampleRate"] as? Int, requested > 0 else {
        result(nil)
        return
      }
      result(audio.applyPreferredSampleRate(Double(requested)))

    case "currentRoute":
      result(describeRoute())

    case "fixupAudioFile":
      guard let arguments = call.arguments as? [String: Any],
            let source = arguments["source"] as? String,
            let destination = arguments["destination"] as? String else {
        result(FlutterError(code: "bad_arguments",
                            message: "fixupAudioFile needs source and destination",
                            details: nil))
        return
      }
      AudioFixup.run(source: source, destination: destination) { path, error in
        DispatchQueue.main.async {
          if let error = error {
            result(FlutterError(code: "fixup_failed",
                                message: error.localizedDescription,
                                details: nil))
          } else {
            result(path)
          }
        }
      }

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// Reads one of the chain program's runs of doubles.
  ///
  /// Dart sends these as `Float64List`, which the standard codec delivers here
  /// as a `FlutterStandardTypedData` — a block of bytes, not a list. The array
  /// branch is not dead defensiveness: a list literal of doubles crosses as a
  /// boxed `NSArray`, and a program that arrived that way and was silently
  /// dropped would leave the equaliser sitting flat with no error anywhere to
  /// explain it.
  private func doubles(_ value: Any?) -> [Double] {
    if let typed = value as? FlutterStandardTypedData {
      let data = typed.data
      let count = data.count / MemoryLayout<Double>.size
      guard count > 0 else { return [] }
      var result = [Double](repeating: 0, count: count)
      // Copied rather than reinterpreted in place: the bytes sit at whatever
      // offset the message put them at, and loading a Double from an address
      // that is not eight-byte aligned is undefined behaviour rather than a
      // slow read.
      result.withUnsafeMutableBytes { data.copyBytes(to: $0) }
      return result
    }
    if let list = value as? [Double] { return list }
    return []
  }

  private func currentSampleRate() -> Double {
    // What the filters are actually running at beats what the hardware is
    // doing, when the two differ — and on the Mac they routinely do, because
    // AVFoundation hands the tap the *item's* rate while the device runs at
    // its own. That gap is exactly what `matchSampleRate` closes.
    let processing = tap.processingSampleRate
    return processing > 0 ? processing : audio.hardwareSampleRate
  }

  private func describeRoute() -> [String: Any]? {
    guard let route = audio.describeRoute() else { return nil }
    return [
      "type": route.type,
      "name": route.name,
      "sampleRate": currentSampleRate(),
    ]
  }

  private func emitRoute() {
    guard let sink = routeSink, let route = describeRoute() else { return }
    DispatchQueue.main.async { sink(route) }
  }

  // MARK: - Levels stream

  fileprivate func startLevels(_ events: @escaping FlutterEventSink) {
    levelsSink = events
    tap.chain.isLevelMeteringEnabled = true
    levelsTimer?.invalidate()
    levelsTimer = Timer.scheduledTimer(withTimeInterval: Self.levelsInterval, repeats: true) { [weak self] _ in
      self?.emitLevels()
    }
  }

  fileprivate func stopLevels() {
    levelsTimer?.invalidate()
    levelsTimer = nil
    tap.chain.isLevelMeteringEnabled = false
    levelsSink = nil
  }

  private func emitLevels() {
    guard let sink = levelsSink else { return }
    let reading = tap.chain.latestLevels()
    sink([
      "overall": reading.overall,
      "bands": reading.bands,
    ])
  }
}

// MARK: - Levels stream handler
//
// A separate object rather than a second `FlutterStreamHandler` conformance
// on `SoundEnginePlugin` itself, because Swift allows a type to conform to one
// protocol once — the route channel already claims that conformance above.
private final class LevelsStreamHandler: NSObject, FlutterStreamHandler {
  private weak var owner: SoundEnginePlugin?

  init(owner: SoundEnginePlugin) {
    self.owner = owner
  }

  func onListen(withArguments arguments: Any?,
               eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    owner?.startLevels(events)
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    owner?.stopLevels()
    return nil
  }
}

// MARK: - Route stream

extension SoundEnginePlugin: FlutterStreamHandler {
  public func onListen(withArguments arguments: Any?,
                       eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    routeSink = events
    emitRoute()
    return nil
  }

  public func onCancel(withArguments arguments: Any?) -> FlutterError? {
    routeSink = nil
    return nil
  }
}
