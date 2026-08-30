import Flutter
import UIKit

/// The app's native entry point, and — as of this file — an experimental
/// spike testing whether a Flutter surface can live inside iOS 26's
/// `UITabAccessory`.
///
/// Everything Flutter has always done here is untouched: `super.scene(...)`
/// runs first and completes the ordinary implicit-engine setup exactly as it
/// always has — one `FlutterEngine`, one `FlutterViewController`, set as the
/// window's root. Only after that does this override do anything new, and
/// what it does is additive: the existing Flutter view becomes the one tab
/// of a `UITabBarController` wrapped around it, so the app gains a real
/// `UITabBarController` to attach `bottomAccessory` to. Nothing about the
/// app's own screens, its Dart-owned tab bar, or its navigation changes —
/// they are still the single Flutter view they always were, now sitting one
/// layer deeper.
///
/// The open question this file exists to answer: `UITabAccessory` takes a
/// plain `UIView` (confirmed against Apple's own iOS 26 documentation), and
/// nobody — not Apple, not the Flutter team, not any third party — has
/// published an example of a Flutter-rendered view living inside one. This
/// spike puts a second, independent Flutter engine's view there and nothing
/// more: a static mock mini-player with no real playback state, specifically
/// so a crash, a blank view, or a broken layout is attributable to the
/// accessory mechanism itself rather than to anything the real mini-player
/// depends on.
class SceneDelegate: FlutterSceneDelegate {
  /// Runs the accessory's own Dart isolate, entirely separate from the
  /// engine the app's real screens run on — iOS Flutter has no supported way
  /// to render two simultaneously-visible surfaces from one engine, so this
  /// is a second, independent one. Held here, not as a local, or ARC drops
  /// it the instant this method returns and the accessory goes blank.
  private var accessoryEngine: FlutterEngine?

  /// Held for the same reason as the engine above: this view controller's
  /// own `viewWillAppear`/`viewDidAppear` are what tell Flutter's engine to
  /// start actually producing frames, and a deallocated controller stops
  /// firing them even if its `view` is still attached to something on
  /// screen.
  private var accessoryViewController: FlutterViewController?

  override func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    // Everything Flutter normally does: creates the window, the app's one
    // real `FlutterViewController`, and sets it as the root. Unmodified.
    super.scene(scene, willConnectTo: session, options: connectionOptions)

    guard let window = self.window,
          let flutterViewController = window.rootViewController as? FlutterViewController
    else {
      // Should not happen given the storyboard's own setup, but a spike that
      // crashes the app when its own assumption is wrong is worse than a
      // spike that quietly leaves the app exactly as it was.
      return
    }

    let tabBarController = UITabBarController()
    flutterViewController.tabBarItem = UITabBarItem(title: "Swayve", image: nil, tag: 0)
    tabBarController.viewControllers = [flutterViewController]

    // The native tab bar is deliberately left visible rather than hidden,
    // even though it will look redundant above the app's own Dart-drawn
    // one. Hiding `UITabBar` would mean testing two unknowns at once —
    // whether `bottomAccessory` works at all, and whether it still works
    // with no bar to dock against, which nobody has documented either. This
    // spike is about the first question only.

    if #available(iOS 26.0, *) {
      let engine = FlutterEngine(name: "accessory")
      // No plugin registration: this engine runs a self-contained static
      // mock with no platform-channel dependencies, so there is nothing for
      // `GeneratedPluginRegistrant` to wire up — skipping it keeps this
      // spike's surface area to exactly the one thing being tested.
      engine.run(withEntrypoint: "accessoryMain")
      accessoryEngine = engine

      let accessoryVC = FlutterViewController(engine: engine, nibName: nil, bundle: nil)
      let contentView = accessoryVC.view!
      contentView.backgroundColor = .clear
      contentView.translatesAutoresizingMaskIntoConstraints = false
      contentView.heightAnchor.constraint(equalToConstant: 64).isActive = true
      accessoryViewController = accessoryVC

      let accessory = UITabAccessory(contentView: contentView)
      tabBarController.bottomAccessory = accessory
    }
    // Pre-26: the tab bar controller still wraps the app correctly as a
    // plain single-tab container, just with no accessory to set.

    window.rootViewController = tabBarController
  }
}
