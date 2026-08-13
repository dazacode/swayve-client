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
  }
}
