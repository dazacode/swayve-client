import Flutter
import MediaPlayer
import UIKit

/// A platform view that wraps `MPVolumeView`'s slider — Apple's own,
/// AirPlay-aware system volume control — rather than drawing one against the
/// app's own audio engine.
///
/// `MPVolumeView`'s route-button half has been deprecated since iOS 13 in
/// favour of `AVRoutePickerView`, which is what `OutputRoutePickerView`
/// already wraps — this view exists for the *other* half, the volume slider,
/// which is not deprecated and has no `AVKit` replacement. Both halves are
/// switched off except the one each view is for, so the two can sit side by
/// side without duplicating either control.
final class VolumeSliderPickerViewFactory: NSObject, FlutterPlatformViewFactory {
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
    VolumeSliderPickerView(frame: frame, arguments: args)
  }

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    FlutterStandardMessageCodec.sharedInstance()
  }
}

final class VolumeSliderPickerView: NSObject, FlutterPlatformView {
  private let volumeView: MPVolumeView

  init(frame: CGRect, arguments args: Any?) {
    volumeView = MPVolumeView(frame: frame)
    volumeView.showsRouteButton = false
    volumeView.showsVolumeSlider = true
    volumeView.accessibilityLabel = NSLocalizedString(
      "Volume",
      comment: "Accessibility label for the system volume control"
    )

    if let hex = args as? String, let color = Self.color(fromHex: hex) {
      volumeView.tintColor = color
    }

    super.init()
  }

  func view() -> UIView {
    volumeView
  }

  /// Parses `#RRGGBB`, the same helper `OutputRoutePickerView` carries —
  /// duplicated rather than shared, because two four-line functions cost less
  /// than the shared file this app has no other reason to add.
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
