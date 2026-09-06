import Foundation

/// The handful of questions only the operating system can answer.
///
/// Everything else in this package is genuinely shared between iOS and macOS —
/// `DspChain`, `EqualizerTap` and `AudioFixup` compile for both without a
/// single conditional, which is the whole reason `darwin/` exists. What does
/// *not* survive the move is `AVAudioSession`: it is an iOS type with no macOS
/// counterpart, and the three things the plugin asks it are answered on the
/// Mac by CoreAudio's hardware object instead.
///
/// So this protocol is drawn exactly around that seam and no wider. Three
/// questions, two implementations, one plugin:
///
/// * what is the output running at,
/// * please run at this instead, and what did you settle on,
/// * what is it, what is it called, and tell me when it changes.
protocol AudioSystem: AnyObject {
  /// The rate the output hardware is currently running at, or `0` when the
  /// platform will not say.
  var hardwareSampleRate: Double { get }

  /// Asks the output to run at `rate` and reports what it actually settled
  /// on. The answer is read back rather than assumed, because a device is
  /// free to refuse — over Bluetooth it always does.
  func applyPreferredSampleRate(_ rate: Double) -> Double

  /// The current output as a port-type hint and a human name, or `nil` when
  /// there is nothing to report.
  ///
  /// The type hint is a short token that Dart's `classifyOutput` already
  /// understands — `bluetooth`, `usbAudio`, `builtInSpeaker` and so on. Dart
  /// owns the classification rules so that one set of them covers every
  /// platform; this only has to name the port honestly.
  func describeRoute() -> (type: String, name: String)?

  /// Calls `onChange` on an arbitrary queue whenever the output route moves.
  /// Called once, at registration.
  func observeRouteChanges(_ onChange: @escaping () -> Void)
}
