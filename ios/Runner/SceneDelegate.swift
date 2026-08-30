import Flutter
import UIKit

/// The app's native entry point, and the home of its real 4-tab
/// `UITabBarController` shell (iOS 26+ only).
///
/// Everything Flutter has always done here is untouched: `super.scene(...)`
/// runs first and completes the ordinary implicit-engine setup exactly as it
/// always has — one `FlutterEngine`, one `FlutterViewController`, set as the
/// window's root. Only after that does this override do anything new.
///
/// ## The constraint everything below answers to
///
/// There is exactly one real `FlutterViewController` in this app — Flutter's
/// implicit-engine one — and it is neither safe nor supported to put the
/// same `UIViewController` instance into `UITabBarController.viewControllers`
/// more than once, nor to run three more real `FlutterViewController`s
/// against the same engine (an engine supports one attached, visible view
/// controller at a time). But a native `UITabBarController` still needs four
/// distinct, independently-selectable `UITabBarItem`s to be a real tab bar
/// rather than a single-tab wrapper wearing a costume.
///
/// The answer: the tab bar controller is handed four view controllers — the
/// one real `flutterViewController` in the Home slot, and three cheap,
/// otherwise-inert placeholder `UIViewController`s (empty view, no content)
/// for Library, Explore and Settings, each carrying the right
/// `UITabBarItem`. Tapping any of the three placeholders is intercepted in
/// `tabBarController(_:didSelect:)` below, which immediately snaps
/// `selectedViewController` back to the real Flutter view controller on the
/// same run-loop turn — so a placeholder is never actually visible for a
/// frame — while restoring the tab bar's own highlighted item to the one
/// that was actually tapped, and forwarding that tap to Flutter over
/// `NativeTabBarBridge` so `MobileShell`'s `IndexedStack` shows the matching
/// page. The tab bar *row* is real UIKit the whole time; the *content* area
/// underneath it is always the one real Flutter surface. That is what makes
/// "Flutter owns Swayve's content, UIKit owns the iOS 26 tab/navigation
/// container" true without needing multiple engines.
///
/// Pre-26, none of the above exists: the tab bar controller still wraps the
/// app as a plain single-tab container, exactly as it did before this file
/// grew a real tab bar, and `MobileShell`'s own Dart-drawn tab bar remains
/// the only one visible — as it does above iOS 26 too, for now; removing the
/// Dart bar once this bridge is verified on-device is deliberately a later,
/// separate step.
class SceneDelegate: FlutterSceneDelegate, UITabBarControllerDelegate {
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

  /// The one real Flutter surface. Held so `tabBarController(_:didSelect:)`
  /// can always snap selection back to it, whichever placeholder was tapped.
  private var flutterViewController: FlutterViewController?

  /// Owns the `dev.seanmusic.music_sync/native_tab_bar` channel once the
  /// real 4-tab bar exists. Held here for the same reason `flutterEngine`
  /// and friends are held rather than left local: nothing else keeps it
  /// alive.
  private var tabBarBridge: NativeTabBarBridge?

  /// Held so [updateAccessoryVisibility] can show or hide it without
  /// rebuilding it — its `contentView` never changes, only whether the tab
  /// bar controller is holding onto it.
  private var bottomAccessory: Any?

  /// Weak: `SceneDelegate` doesn't own the tab bar controller's lifetime any
  /// more here than `NativeTabBarBridge` does (see its own doc comment for
  /// the same reasoning) — this is only kept to flip `bottomAccessory` on and
  /// off as `NativePlayerStateBridge` reports the mini player's visibility.
  private weak var tabBarControllerForAccessory: UITabBarController?

  /// Set for the duration of the snap-back reassignment inside
  /// `tabBarController(_:didSelect:)`. Long-standing, widely-documented
  /// UIKit behaviour is that this delegate callback only fires for a
  /// person's own tap on the bar, never for a programmatic change to
  /// `selectedViewController`/`selectedIndex` — which is exactly what the
  /// snap-back does — so this guard should never actually trip. It costs
  /// one `Bool` to turn "should never" into "can't", rather than trusting an
  /// unenforced assumption about undocumented recursion on some future iOS
  /// point release.
  private var isSnappingBack = false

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
      // Should not happen given the storyboard's own setup, but code that
      // crashes the app when its own assumption is wrong is worse than code
      // that quietly leaves the app exactly as it was.
      return
    }
    self.flutterViewController = flutterViewController

    if #available(iOS 26.0, *) {
      installNativeTabBar(flutterViewController: flutterViewController, window: window)
      print("Navigation shell: native UITabBarController")
      print("Liquid Glass eligible: true")
    } else {
      installLegacyTabBar(flutterViewController: flutterViewController, window: window)
      print("Navigation shell: single-tab UITabBarController wrapper (pre-iOS 26 fallback)")
      print("Liquid Glass eligible: false (iOS major version below 26)")
    }
  }

  // MARK: - iOS 26: real 4-tab bar

  @available(iOS 26.0, *)
  private func installNativeTabBar(flutterViewController: FlutterViewController, window: UIWindow) {
    let tabBarController = UITabBarController()
    tabBarController.delegate = self

    // Order and glyphs match `mobileDestinations` in
    // `lib/app/shell/nav_destination.dart` exactly: Home, Library, Explore,
    // Settings. That ordering is load-bearing on the Dart side too —
    // `ShellNavigation.homeTab`/`libraryTab`/`exploreTab` are index
    // constants other screens navigate by.
    flutterViewController.tabBarItem = UITabBarItem(
      title: "Home",
      image: UIImage(systemName: "house"),
      selectedImage: UIImage(systemName: "house.fill")
    )
    flutterViewController.tabBarItem.tag = 0

    let library = makePlaceholder(
      title: "Library",
      icon: "square.stack",
      selectedIcon: "square.stack.fill",
      tag: 1
    )
    let explore = makePlaceholder(
      title: "Explore",
      icon: "safari",
      selectedIcon: "safari.fill",
      tag: 2
    )
    let settings = makePlaceholder(
      title: "Settings",
      icon: "gearshape",
      selectedIcon: "gearshape.fill",
      tag: 3
    )

    // The real Flutter view controller occupies index 0 (Home); the other
    // three are the inert placeholders described in this file's own doc
    // comment.
    tabBarController.viewControllers = [flutterViewController, library, explore, settings]

    // `FlutterViewController.binaryMessenger` is a convenience for the
    // implicit engine's own messenger — the same one
    // `AppDelegate.didInitializeImplicitFlutterEngine` would have handed a
    // registrar-based bridge, had this one been able to attach that early.
    // It can't: it needs `tabBarController`, which doesn't exist until here.
    tabBarBridge = NativeTabBarBridge.attach(
      messenger: flutterViewController.binaryMessenger,
      tabBarController: tabBarController
    )

    // The native tab bar is deliberately left visible rather than hidden,
    // even though it looks redundant above `MobileShell`'s own Dart-drawn
    // one — removing the Dart bar is a later, separate step once this
    // bridge is verified on-device (see this file's own doc comment).

    let engine = FlutterEngine(name: "accessory")
    // No plugin registration: this engine's one platform-channel dependency
    // is `NativePlayerStateBridge`'s accessory channel, attached directly
    // below rather than through `GeneratedPluginRegistrant` — there is
    // nothing else here for that registrant to wire up.
    engine.run(withEntrypoint: "accessoryMain")
    accessoryEngine = engine

    let accessoryVC = FlutterViewController(engine: engine, nibName: nil, bundle: nil)
    let contentView = accessoryVC.view!
    contentView.backgroundColor = .clear
    contentView.translatesAutoresizingMaskIntoConstraints = false
    contentView.heightAnchor.constraint(equalToConstant: 64).isActive = true
    accessoryViewController = accessoryVC

    let accessory = UITabAccessory(contentView: contentView)
    bottomAccessory = accessory
    tabBarControllerForAccessory = tabBarController

    // The mini player's real state, relayed across from the main engine —
    // see NativePlayerStateBridge's own doc comment. Attached here, not from
    // `AppDelegate`, because the accessory engine doesn't exist until this
    // method builds it.
    NativePlayerStateBridge.shared.attachAccessory(messenger: engine.binaryMessenger)
    NativePlayerStateBridge.shared.onVisibilityChanged = { [weak self] visible in
      self?.updateAccessoryVisibility(visible)
    }

    // iOS's own signal for whether this accessory's content view is running
    // expanded or minimized/inline with the tab bar — a real, documented
    // trait (`UITraitTabAccessoryEnvironment`), not a guess. Registering
    // only fires on a later *change*, so the current value is also read and
    // forwarded once immediately below, the same reason `attachAccessory`
    // pushes its own cached state right away rather than waiting.
    accessoryVC.registerForTraitChanges(
      [UITraitTabAccessoryEnvironment.self]
    ) { (viewController: FlutterViewController, _: UITraitCollection) in
      NativePlayerStateBridge.shared.updateCompact(
        viewController.traitCollection.tabAccessoryEnvironment == .inline
      )
    }
    NativePlayerStateBridge.shared.updateCompact(
      accessoryVC.traitCollection.tabAccessoryEnvironment == .inline
    )

    // Matches `MiniPlayer`'s own "only exists while something is loaded"
    // rule: nothing has played yet in a fresh launch, so this starts hidden
    // and `updateAccessoryVisibility` brings it back the moment
    // `PlayerController` reports a track.
    updateAccessoryVisibility(NativePlayerStateBridge.shared.isVisible)

    window.rootViewController = tabBarController
  }

  /// Shows or hides the whole accessory rather than leaving an empty bar
  /// occupying space when nothing is playing — see `NativePlayerStateBridge
  /// .onVisibilityChanged`'s own doc comment for where this is called from.
  ///
  /// Reassigns `bottomAccessory` to the same `UITabAccessory` instance built
  /// in `installNativeTabBar` rather than rebuilding one, since its
  /// `contentView` never changes either way.
  @available(iOS 26.0, *)
  private func updateAccessoryVisibility(_ visible: Bool) {
    tabBarControllerForAccessory?.bottomAccessory = visible
      ? (bottomAccessory as? UITabAccessory)
      : nil
  }

  /// Builds one of the three inert placeholder tabs: an empty view carrying
  /// only a `UITabBarItem`. See this file's own doc comment for why these
  /// exist instead of three more `FlutterViewController`s.
  @available(iOS 26.0, *)
  private func makePlaceholder(
    title: String,
    icon: String,
    selectedIcon: String,
    tag: Int
  ) -> UIViewController {
    let controller = UIViewController()
    controller.view.backgroundColor = .clear
    let item = UITabBarItem(
      title: title,
      image: UIImage(systemName: icon),
      selectedImage: UIImage(systemName: selectedIcon)
    )
    item.tag = tag
    controller.tabBarItem = item
    return controller
  }

  // MARK: - Pre-26 fallback

  private func installLegacyTabBar(flutterViewController: FlutterViewController, window: UIWindow) {
    let tabBarController = UITabBarController()
    flutterViewController.tabBarItem = UITabBarItem(title: "Swayve", image: nil, tag: 0)
    tabBarController.viewControllers = [flutterViewController]
    window.rootViewController = tabBarController
  }

  // MARK: - UITabBarControllerDelegate

  /// Fires when a person taps the tab bar itself. See `isSnappingBack`'s own
  /// doc comment for why the reassignment below is guarded even though it
  /// should not be able to recursively call back into this method.
  func tabBarController(_ tabBarController: UITabBarController, didSelect viewController: UIViewController) {
    guard !isSnappingBack, let flutterViewController else { return }

    let tappedIndex = tabBarController.viewControllers?.firstIndex(of: viewController) ?? 0

    if viewController !== flutterViewController {
      let tappedItem = viewController.tabBarItem
      isSnappingBack = true
      // Snap straight back to the one real Flutter surface — see this
      // file's own doc comment for why a placeholder must never actually be
      // shown, even for a frame.
      tabBarController.selectedViewController = flutterViewController
      // `selectedViewController`'s setter just moved the tab bar's own
      // highlight to Flutter's slot (index 0). Put it back on the tab that
      // was actually tapped. Ordered after the reassignment above rather
      // than before, because that side effect has to be overwritten, not
      // raced.
      tabBarController.tabBar.selectedItem = tappedItem
      isSnappingBack = false
    }

    // Either way — Home tapped directly, or a placeholder tapped and
    // snapped back — Flutter needs to know which tab was requested so
    // `MobileShell`'s `IndexedStack` can show the matching page.
    tabBarBridge?.notifyTabSelected(tappedIndex)
  }
}
