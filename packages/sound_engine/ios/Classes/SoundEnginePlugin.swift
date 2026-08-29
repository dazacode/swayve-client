import AVFoundation
import Flutter
import UIKit

/// The iOS half of the sound engine.
///
/// Three jobs, all of them things only the platform can answer:
///
/// * run the signal chain Dart designed, inside the playback path;
/// * say what the audio is coming out of, and what it's called;
/// * ask the hardware to run at the recording's own sample rate.
public class SoundEnginePlugin: NSObject, FlutterPlugin {
  private let tap = EqualizerTap()
  private var routeSink: FlutterEventSink?

  private var levelsSink: FlutterEventSink?
  private var levelsTimer: Timer?

  /// Roughly video-frame rate — fast enough that a visualiser reads as live,
  /// not polled. The timer only runs while something is listening.
  private static let levelsInterval: TimeInterval = 1.0 / 30.0

  public static func register(with registrar: FlutterPluginRegistrar) {
    let instance = SoundEnginePlugin()

    let methodChannel = FlutterMethodChannel(
      name: "dev.seanmusic.music_sync/sound",
      binaryMessenger: registrar.messenger()
    )
    registrar.addMethodCallDelegate(instance, channel: methodChannel)

    let routeChannel = FlutterEventChannel(
      name: "dev.seanmusic.music_sync/sound_route",
      binaryMessenger: registrar.messenger()
    )
    routeChannel.setStreamHandler(instance)

    let levelsChannel = FlutterEventChannel(
      name: "dev.seanmusic.music_sync/sound_levels",
      binaryMessenger: registrar.messenger()
    )
    levelsChannel.setStreamHandler(LevelsStreamHandler(owner: instance))

    instance.start()
  }

  private func start() {
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(routeChanged),
      name: AVAudioSession.routeChangeNotification,
      object: nil
    )

    // A format change means the coefficients were designed for the wrong rate.
    // Reporting it as a route update is enough: Dart redesigns whenever the
    // rate it is told about moves.
    tap.onFormatChanged = { [weak self] _ in
      self?.emitRoute()
    }
  }

  @objc private func routeChanged(_ notification: Notification) {
    // Headphones being connected can change the sample rate the session runs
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
      result(applyPreferredSampleRate(Double(requested)))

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

  /// Asks the session to run at [rate] and reports what it settled on.
  ///
  /// The device is free to ignore this, and over Bluetooth it always does —
  /// which is why the answer is read back rather than assumed. Getting it on a
  /// wire is the difference between a CD rip reaching the DAC untouched and
  /// being resampled to 48 kHz on every play.
  private func applyPreferredSampleRate(_ rate: Double) -> Double {
    let session = AVAudioSession.sharedInstance()
    do {
      try session.setPreferredSampleRate(rate)
    } catch {
      // Not a failure worth surfacing: the real rate is returned either way.
    }
    return session.sampleRate
  }

  private func currentSampleRate() -> Double {
    // What the filters are actually running at beats what the hardware is
    // doing, when the two differ.
    let processing = tap.processingSampleRate
    return processing > 0 ? processing : AVAudioSession.sharedInstance().sampleRate
  }

  private func describeRoute() -> [String: Any]? {
    let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
    guard let output = outputs.first else { return nil }
    return [
      // The raw port type — "BluetoothA2DPOutput", "Headphones", "USBAudio" —
      // is passed through untranslated. Dart classifies it, using the same
      // rules it applies to what Windows reports, so one set of rules covers
      // both platforms.
      "type": output.portType.rawValue,
      "name": output.portName,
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
