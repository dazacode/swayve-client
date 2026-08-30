import Flutter
import Foundation
import UIKit

/// Keeps the native `UITabBar`'s highlighted item and Flutter's own
/// `MobileShell._index` pointed at the same tab, in both directions.
///
/// All four of `SceneDelegate`'s tabs are blank placeholder view controllers
/// — see its own doc comment for why, and for the real, confirmed crash
/// (`NSInternalInconsistencyException`: *"Directly modifying a tab bar
/// managed by a tab bar controller is not allowed"*) that an earlier design
/// hit by trying to move the tab bar's highlight without also moving its
/// content. Because none of the four tabs hold real content, this bridge is
/// free to use `UITabBarController`'s own supported `selectedIndex` setter in
/// both directions — moving between four equally blank views has nothing
/// visible to protect, so the highlight and the "content" (nothing) can move
/// together exactly the way `UITabBarController` expects, with no need to
/// touch `UITabBar` directly at all. The one real Flutter surface lives
/// entirely outside this controller now (see `SceneDelegate`'s own doc
/// comment), so nothing here has any content to keep in sync — only Flutter's
/// own `IndexedStack`, on the Dart side, does that.
///
/// Native → Dart: `SceneDelegate.tabBarController(_:didSelect:)` calls
/// [notifyTabSelected] whenever a person taps the bar, so `MobileShell` can
/// show the matching page.
///
/// Dart → native: [setSelectedIndex] exists for the same reason
/// `MobileShell`'s own (now retired) Dart-drawn tab bar used to keep native in
/// sync — when Flutter changes tab on its own (`ShellNavigation.goToTab` from
/// a deep link, or a freshly (re)mounted shell catching native up to its real
/// starting index), native's highlighted item has to follow along.
///
/// [setBadge] is the other thing the Dart bar drew that native has to be told
/// about. `MobileShell`'s own `_Badge` puts the number of songs still waiting
/// to be fetched on the Library tab, and that number simply vanished the moment
/// the native shell took the bar over — a person mid-sync had no way at all of
/// telling from the bottom edge that anything was still on its way. It is
/// carried as a formatted string rather than a count because `badgeValue` is
/// one: "99+" is a decision about what a bar this size can legibly hold, and
/// the Dart half already makes it for the bar it draws itself.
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
    case "setBadge":
      let args = call.arguments as? [String: Any]
      if let index = args?["index"] as? Int {
        // A missing `value` is the clear, not a malformed call: Dart sends
        // `null` for "nothing waiting", which is exactly what `badgeValue`
        // wants to be set to.
        setBadge(index, value: args?["value"] as? String)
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

  /// Moves the tab bar's highlighted item to `index`.
  ///
  /// Goes through `UITabBarController.selectedIndex` — the controller's own
  /// supported way to change its selection — never `UITabBar.selectedItem`
  /// directly, which UIKit forbids once a tab bar belongs to a controller
  /// (see this file's own doc comment for the real crash that taught this
  /// the hard way). Apple's documentation for
  /// `UITabBarControllerDelegate.tabBarController(_:didSelect:)` states it
  /// "is not called when your code changes the tab bar contents
  /// programmatically", so this cannot loop back into `SceneDelegate`'s
  /// delegate callback as if a person had tapped the bar again — no
  /// re-entrancy guard is needed for that reason.
  ///
  /// Still wrapped in `RunCatchingObjCException` (`ExceptionCatcher.h`/`.m`):
  /// this is API surface — a real `UITabBarController` composited with a real
  /// `bottomAccessory` — that no prior example anywhere has exercised, on a
  /// pre-release OS, and Swift's own `do`/`catch` cannot see an `NSException`
  /// at all. A cosmetic highlight that occasionally fails to move is a
  /// rendering detail; a process that aborts over it is not an acceptable
  /// trade for either, and this class would rather stay defensive here than
  /// assume the one bug already found and fixed was the only one there was
  /// to find.
  private func setSelectedIndex(_ index: Int) {
    guard let tabBarController,
          let count = tabBarController.viewControllers?.count,
          index >= 0, index < count,
          tabBarController.selectedIndex != index
    else { return }

    if let failure = RunCatchingObjCException({ tabBarController.selectedIndex = index }) {
      print("NativeTabBarBridge.setSelectedIndex(\(index)) failed: \(failure)")
    }
  }

  /// Puts `value` in the badge on tab `index`, or clears it when `value` is
  /// `nil`.
  ///
  /// Goes through the *view controller's* own `tabBarItem` rather than through
  /// `tabBarController.tabBar.items`, and the distinction is the same one that
  /// runs through this whole file. `UITabBar`'s `items`/`selectedItem` are the
  /// state a `UITabBarController` manages, and touching them is what threw
  /// `NSInternalInconsistencyException` on a real device's first launch; an
  /// item's own `badgeValue` is not that state. It is the property Apple's own
  /// documentation demonstrates setting from a view controller, it changes
  /// nothing about how many destinations exist or which one is selected, and
  /// it is the only supported way to badge a tab at all.
  ///
  /// The system's own badge colour is kept rather than tinted to the app's
  /// accent. A badge is the one piece of this bar that is not navigation — it
  /// is the platform saying "there is something here" in the vocabulary every
  /// other app on the phone already uses, and repainting it in Swayve's colour
  /// would make it read as decoration on the Library tab instead.
  private func setBadge(_ index: Int, value: String?) {
    guard let tabBarController,
          let controllers = tabBarController.viewControllers,
          index >= 0, index < controllers.count
    else { return }

    // Defensive for the same reason [setSelectedIndex] is, and no more: this
    // is a `UITabBarController` composited with a real `bottomAccessory` on an
    // OS with no prior examples to check against, and a badge that fails to
    // appear is a cosmetic loss where an uncaught `NSException` is the process.
    if let failure = RunCatchingObjCException({
      controllers[index].tabBarItem.badgeValue = value
    }) {
      print("NativeTabBarBridge.setBadge(\(index)) failed: \(failure)")
    }
  }

  /// Tells Flutter which tab a person actually tapped, so `MobileShell` can
  /// bring up the matching page in its `IndexedStack`. Called by
  /// `SceneDelegate` from `UITabBarControllerDelegate.tabBarController(_:didSelect:)`.
  func notifyTabSelected(_ index: Int) {
    channel.invokeMethod("onTabSelected", arguments: index)
  }
}
