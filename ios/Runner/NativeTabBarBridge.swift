import Flutter
import Foundation
import UIKit

/// Keeps the native `UITabBar`'s highlighted item and Flutter's own
/// `MobileShell._index` pointed at the same tab, in both directions.
///
/// This exists because of one constraint that shapes all of
/// `SceneDelegate.swift`'s iOS 26 tab bar: there is only one real
/// `FlutterViewController` in the whole app, so only one of the tab bar's
/// four slots can ever show real content — the other three are empty,
/// inert placeholders that exist solely to carry a `UITabBarItem`. Tapping
/// one of them still has to *feel* like switching to a real tab, so
/// `SceneDelegate` snaps `selectedViewController` straight back to the one
/// real Flutter surface every time (see its `UITabBarControllerDelegate`
/// conformance) and relies on this bridge to tell Flutter which tab was
/// actually tapped, so `MobileShell`'s `IndexedStack` can show the matching
/// page underneath. Without this channel the tab bar row would change but
/// the content never would.
///
/// The reverse direction exists for the same reason `MobileShell`'s own
/// Dart-drawn tab bar still works today: when Flutter changes tab on its
/// own (a tap on the Dart bar, or `ShellNavigation.goToTab` from a deep
/// link), native's highlighted item has to follow along cosmetically even
/// though the real content never moves off the one Flutter view controller.
final class NativeTabBarBridge: NSObject {
  static let channelName = "dev.seanmusic.music_sync/native_tab_bar"

  /// Held for the life of the process, the same reason every other bridge in
  /// this app holds itself: `FlutterMethodChannel` keeps only a weak
  /// reference to its handler, so nothing else keeps this alive.
  private static var attached: NativeTabBarBridge?

  private let channel: FlutterMethodChannel

  /// Weak, not because of a retain cycle risk with the channel — this class
  /// isn't retained by the tab bar controller either way — but because the
  /// tab bar controller is `SceneDelegate`'s to own; this bridge only needs
  /// to reach it to move the highlight, never to keep it alive.
  private weak var tabBarController: UITabBarController?

  private init(channel: FlutterMethodChannel) {
    self.channel = channel
  }

  /// Wires the channel up and remembers the tab bar controller whose
  /// highlight `setSelectedIndex` calls should move.
  ///
  /// Takes the binary messenger directly rather than a
  /// `FlutterPluginRegistrar`, unlike `HapticsBridge` and friends: those are
  /// attached from `AppDelegate.didInitializeImplicitFlutterEngine`, which
  /// runs before the `UITabBarController` this bridge needs even exists.
  /// `SceneDelegate` constructs this once it has built that controller,
  /// using `FlutterViewController.binaryMessenger` — the same engine's
  /// messenger the registrar-based bridges would have handed over anyway.
  @discardableResult
  static func attach(
    messenger: FlutterBinaryMessenger,
    tabBarController: UITabBarController
  ) -> NativeTabBarBridge {
    let channel = FlutterMethodChannel(name: channelName, binaryMessenger: messenger)
    let bridge = NativeTabBarBridge(channel: channel)
    bridge.tabBarController = tabBarController
    channel.setMethodCallHandler { [weak bridge] call, result in
      bridge?.handle(call, result: result)
    }
    attached = bridge
    return bridge
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "setSelectedIndex":
      let index = (call.arguments as? [String: Any])?["index"] as? Int
        ?? call.arguments as? Int
      if let index {
        setSelectedIndex(index)
      }
      result(nil)
    case "isActive":
      // No stored flag needed: this channel is only ever created inside
      // `installNativeTabBar` (iOS 26+, and only once that method actually
      // ran) — see `NativeTabBarBridge.dart`'s own doc comment for why that
      // makes a bare `true` here, and `MissingPluginException` on every other
      // platform, the whole answer.
      result(true)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// Moves the tab bar's highlighted item to `index`, purely cosmetically.
  ///
  /// Goes straight at `UITabBar.selectedItem` rather than through
  /// `UITabBarController.selectedIndex`/`selectedViewController` — both of
  /// which would actually swap the visible view controller to one of the
  /// three empty placeholders. Apple's own documentation for
  /// `UITabBarDelegate.tabBar(_:didSelect:)` says that method "is not
  /// called when you set the selected item programmatically", so setting
  /// `selectedItem` directly is also what keeps this call from looping back
  /// into `SceneDelegate`'s `UITabBarControllerDelegate` callback as if a
  /// person had tapped the bar again.
  private func setSelectedIndex(_ index: Int) {
    guard let items = tabBarController?.tabBar.items,
          index >= 0, index < items.count
    else { return }
    tabBarController?.tabBar.selectedItem = items[index]
  }

  /// Tells Flutter which tab a person actually tapped, so `MobileShell` can
  /// bring up the matching page in its `IndexedStack`. Called by
  /// `SceneDelegate` from `UITabBarControllerDelegate.tabBarController(_:didSelect:)`.
  func notifyTabSelected(_ index: Int) {
    channel.invokeMethod("onTabSelected", arguments: index)
  }
}
