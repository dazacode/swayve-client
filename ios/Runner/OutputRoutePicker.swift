import AVKit
import Flutter
import UIKit

/// A platform view that wraps `AVRoutePickerView` — Apple's own system audio
/// output picker — rather than drawing one. No custom UI, no entitlement, and
/// no App Store review concern: it is a stock AVKit class doing exactly what
/// it does everywhere else on iOS.
final class OutputRoutePickerViewFactory: NSObject, FlutterPlatformViewFactory {
  private let messenger: FlutterBinaryMessenger

  init(messenger: FlutterBinaryMessenger) {
    self.messenger = messenger
    super.init()
  }

  func create(
    withFrame frame: CGRect,
    viewIdentifier viewId: Int64,
    arguments args: Any?
  ) -> FlutterPlatformView {
    OutputRoutePickerView(frame: frame, arguments: args)
  }

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    FlutterStandardMessageCodec.sharedInstance()
  }
}

final class OutputRoutePickerView: NSObject, FlutterPlatformView {
  private let routePickerView: AVRoutePickerView

  init(frame: CGRect, arguments args: Any?) {
    routePickerView = AVRoutePickerView(frame: frame)

    // Audio-only: this app has no video route to prefer AirPlay video
    // receivers over, and the AVKit default of `false` is already correct.
    routePickerView.prioritizesVideoDevices = false
    routePickerView.accessibilityLabel = NSLocalizedString(
      "Audio Output",
      comment: "Accessibility label for the audio output picker"
    )
    routePickerView.accessibilityHint = NSLocalizedString(
      "Choose where audio plays",
      comment: "Accessibility hint for the audio output picker"
    )

    if let hex = args as? String, let color = Self.color(fromHex: hex) {
      routePickerView.tintColor = color
      routePickerView.activeTintColor = color
    }

    super.init()
  }

  func view() -> UIView {
    routePickerView
  }

  /// Parses `#RRGGBB`. Anything else — nil, malformed, missing the leading
  /// `#` — is left to Apple's own default tint rather than guessed at.
  private static func color(fromHex hex: String) -> UIColor? {
    guard hex.hasPrefix("#"), hex.count == 7,
          let value = UInt32(hex.dropFirst(), radix: 16)
    else {
      return nil
    }

    let red = CGFloat((value >> 16) & 0xFF) / 255
    let green = CGFloat((value >> 8) & 0xFF) / 255
    let blue = CGFloat(value & 0xFF) / 255
    return UIColor(red: red, green: green, blue: blue, alpha: 1)
  }
}
