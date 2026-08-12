import AVFoundation
import Flutter
import UIKit

/// The iOS half of the sound engine.
///
/// Three jobs, all of them things only the platform can answer:
///
/// * run the equaliser coefficients Dart designed, inside the playback path;
/// * say what the audio is coming out of, and what it's called;
/// * ask the hardware to run at the recording's own sample rate.
public class SoundEnginePlugin: NSObject, FlutterPlugin {
  private let tap = EqualizerTap()
  private var routeSink: FlutterEventSink?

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
        "maxBands": FilterBank.maxBands,
        "sampleRate": currentSampleRate(),
      ])

    case "setEnabled":
      let arguments = call.arguments as? [String: Any]
      tap.bank.isEnabled = (arguments?["enabled"] as? Bool) ?? false
      tap.attachToKnownItems()
      result(nil)

    case "setCurve":
      guard let arguments = call.arguments as? [String: Any],
            let rows = arguments["coefficients"] as? [[Double]] else {
        result(FlutterError(code: "bad_arguments",
                            message: "setCurve needs coefficients",
                            details: nil))
        return
      }
      tap.bank.setCoefficients(
        rows.flatMap { $0 },
        preampDb: (arguments["preampDb"] as? Double) ?? 0
      )
      // A curve edit is also the moment to catch any item the notification
      // missed, which is what keeps opportunistic discovery honest.
      tap.attachToKnownItems()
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

    default:
      result(FlutterMethodNotImplemented)
    }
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
