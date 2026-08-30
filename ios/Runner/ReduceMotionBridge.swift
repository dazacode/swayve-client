import Flutter
import Foundation
import UIKit

/// Answers "is Reduce Motion on" directly, because Flutter's own answer to
/// that question is wrong on this platform.
///
/// `MediaQuery.disableAnimations` is supposed to carry the system Reduce
/// Motion setting into every Flutter widget that asks for it — and does, on
/// Android. On iOS the engine never wires it up at all (a long-standing, still
/// open Flutter issue: flutter/flutter#65874), so every `AnimatedContainer`,
/// `AnimatedScale` and cross-fade in this app that trusts that flag is
/// silently non-compliant for an iOS user who turned the setting on. This
/// bridge exists because that gap is real today, not because iOS 26 changed
/// anything about `UIAccessibility.isReduceMotionEnabled` — it has answered
/// this exact question since iOS 8.
final class ReduceMotionBridge: NSObject {
  static let channelName = "dev.seanmusic.music_sync/reduce_motion"

  /// Held for the life of the process, the same reason `SyncActivityBridge`
  /// holds itself: the method channel keeps only a weak reference back, and
  /// without this the bridge is deallocated the instant `attach` returns.
  private static var attached: ReduceMotionBridge?

  private var channel: FlutterMethodChannel?

  static func attach(to registrar: FlutterPluginRegistrar?) {
    guard let registrar else { return }
    let bridge = ReduceMotionBridge()
    let channel = FlutterMethodChannel(
      name: channelName,
      binaryMessenger: registrar.messenger()
    )
    channel.setMethodCallHandler { [weak bridge] call, result in
      bridge?.handle(call, result: result)
    }
    bridge.channel = channel
    bridge.observe()
    attached = bridge
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "isEnabled":
      result(UIAccessibility.isReduceMotionEnabled)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// Pushes the setting to Dart the moment somebody changes it, rather than
  /// leaving every screen already on-screen mid-animation until its next
  /// rebuild happens to ask again.
  private func observe() {
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(reduceMotionChanged),
      name: UIAccessibility.reduceMotionStatusDidChangeNotification,
      object: nil
    )
  }

  @objc private func reduceMotionChanged() {
    channel?.invokeMethod("changed", arguments: UIAccessibility.isReduceMotionEnabled)
  }

  deinit {
    NotificationCenter.default.removeObserver(self)
  }
}
