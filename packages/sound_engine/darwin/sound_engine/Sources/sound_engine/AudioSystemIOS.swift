#if os(iOS)

import AVFoundation
import Foundation

/// The iOS answers, which are all one object: `AVAudioSession`.
///
/// This is the code that used to sit inline in `SoundEnginePlugin`, moved out
/// unchanged in behaviour so that the plugin itself has no `#if` in it.
final class AudioSessionSystem: AudioSystem {
  private var observer: NSObjectProtocol?

  deinit {
    if let observer { NotificationCenter.default.removeObserver(observer) }
  }

  var hardwareSampleRate: Double {
    AVAudioSession.sharedInstance().sampleRate
  }

  /// Asks the session to run at `rate` and reports what it settled on.
  ///
  /// The device is free to ignore this, and over Bluetooth it always does —
  /// which is why the answer is read back rather than assumed. Getting it on a
  /// wire is the difference between a CD rip reaching the DAC untouched and
  /// being resampled to 48 kHz on every play.
  func applyPreferredSampleRate(_ rate: Double) -> Double {
    let session = AVAudioSession.sharedInstance()
    do {
      try session.setPreferredSampleRate(rate)
    } catch {
      // Not a failure worth surfacing: the real rate is returned either way.
    }
    return session.sampleRate
  }

  func describeRoute() -> (type: String, name: String)? {
    guard let output = AVAudioSession.sharedInstance().currentRoute.outputs.first else {
      return nil
    }
    // The raw port type — "BluetoothA2DPOutput", "Headphones", "USBAudio" —
    // is passed through untranslated. Dart classifies it, using the same
    // rules it applies to what Windows and macOS report, so one set of rules
    // covers every platform.
    return (type: output.portType.rawValue, name: output.portName)
  }

  func observeRouteChanges(_ onChange: @escaping () -> Void) {
    observer = NotificationCenter.default.addObserver(
      forName: AVAudioSession.routeChangeNotification,
      object: nil,
      queue: nil
    ) { _ in onChange() }
  }
}

#endif
