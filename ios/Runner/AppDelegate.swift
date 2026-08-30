import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    // The sync's Lock Screen and Dynamic Island display. Registered here beside
    // the plugins rather than being one, because nothing outside this app has
    // any use for it. A registrar the engine declines to hand over, or a phone
    // too old for Live Activities, simply leaves the channel unanswered — which
    // is what the Dart side already expects and treats as "no activity".
    SyncActivityBridge.attach(
      to: engineBridge.pluginRegistry.registrar(forPlugin: "SyncActivityBridge")
    )

    // Apple's own system output picker (speaker / AirPods / Bluetooth),
    // wrapped as a platform view rather than a method channel because this
    // one draws something rather than answering a call.
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "OutputRoutePicker") {
      registrar.register(
        OutputRoutePickerViewFactory(messenger: registrar.messenger()),
        withId: "dev.seanmusic.music_sync/output_route_picker"
      )
    }

    // The system volume slider — the other half of Apple's own output
    // controls, alongside the route picker above. See
    // VolumeSliderPickerView's own doc comment for why it is a separate view
    // rather than a second mode of the same one.
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "VolumeSliderPicker") {
      registrar.register(
        VolumeSliderPickerViewFactory(messenger: registrar.messenger()),
        withId: "dev.seanmusic.music_sync/volume_slider"
      )
    }

    // A plugin's own credentials (session cookies, tokens), Keychain-backed.
    // See SecretsBridge's doc comment for why this needs no entitlements
    // file.
    SecretsBridge.attach(
      to: engineBridge.pluginRegistry.registrar(forPlugin: "SecretsBridge")
    )

    // Reduce Motion, which `MediaQuery.disableAnimations` does not carry on
    // this platform. See ReduceMotionBridge's own doc comment.
    ReduceMotionBridge.attach(
      to: engineBridge.pluginRegistry.registrar(forPlugin: "ReduceMotionBridge")
    )

    // The two feedback-generator families Flutter's own HapticFeedback does
    // not expose. See HapticsBridge's own doc comment.
    HapticsBridge.attach(
      to: engineBridge.pluginRegistry.registrar(forPlugin: "HapticsBridge")
    )

    // The mini player's real state, and taps on it coming back the other way.
    // Attached here rather than from `SceneDelegate` so the bridge is already
    // listening before any UI exists — `SceneDelegate` then reads whatever
    // state has already arrived when it builds the accessory. See
    // NativeNowPlayingBridge's own doc comment.
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "NativeNowPlayingBridge") {
      NativeNowPlayingBridge.shared.attach(messenger: registrar.messenger())
    }
  }
}
