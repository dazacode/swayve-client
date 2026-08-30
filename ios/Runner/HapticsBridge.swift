import Flutter
import Foundation
import UIKit

/// The two `UIFeedbackGenerator` families Flutter's own `HapticFeedback`
/// class does not expose at all.
///
/// Flutter's built-in API answers `lightImpact`/`mediumImpact`/`heavyImpact`/
/// `selectionClick`/`vibrate` — real `UIImpactFeedbackGenerator` styles and
/// `UISelectionFeedbackGenerator`, but nothing maps to `.soft`/`.rigid`
/// impact, and nothing maps to `UINotificationFeedbackGenerator` at all. That
/// second one is not a stronger impact — it is Apple's own pattern for "the
/// app just told you something happened" (`.success`/`.warning`/`.error`),
/// distinct in feel from a tap being acknowledged. This bridge answers both
/// gaps directly rather than approximating them with the wrong generator.
final class HapticsBridge: NSObject {
  static let channelName = "dev.seanmusic.music_sync/haptics"

  private static var attached: HapticsBridge?

  static func attach(to registrar: FlutterPluginRegistrar?) {
    guard let registrar else { return }
    let bridge = HapticsBridge()
    let channel = FlutterMethodChannel(
      name: channelName,
      binaryMessenger: registrar.messenger()
    )
    channel.setMethodCallHandler { [weak bridge] call, result in
      bridge?.handle(call, result: result)
    }
    attached = bridge
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let arguments = call.arguments as? [String: Any] ?? [:]

    switch call.method {
    case "impact":
      impact(style: arguments["style"] as? String)
    case "notification":
      notify(type: arguments["type"] as? String)
    default:
      result(FlutterMethodNotImplemented)
      return
    }
    result(nil)
  }

  private func impact(style: String?) {
    let generator: UIImpactFeedbackGenerator
    switch style {
    case "soft":
      generator = UIImpactFeedbackGenerator(style: .soft)
    case "rigid":
      generator = UIImpactFeedbackGenerator(style: .rigid)
    case "light":
      generator = UIImpactFeedbackGenerator(style: .light)
    case "heavy":
      generator = UIImpactFeedbackGenerator(style: .heavy)
    default:
      generator = UIImpactFeedbackGenerator(style: .medium)
    }
    generator.prepare()
    generator.impactOccurred()
  }

  private func notify(type: String?) {
    let generator = UINotificationFeedbackGenerator()
    generator.prepare()
    switch type {
    case "warning":
      generator.notificationOccurred(.warning)
    case "error":
      generator.notificationOccurred(.error)
    default:
      generator.notificationOccurred(.success)
    }
  }
}
