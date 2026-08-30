import Flutter
import UIKit

/// The app's native entry point, and the home of its real 4-tab
/// `UITabBarController` shell (iOS 26+ only).
///
/// Everything Flutter has always done here is untouched: `super.scene(...)`
/// runs first and completes the ordinary implicit-engine setup exactly as it
/// always has — one `FlutterEngine`, one `FlutterViewController`, set as the
/// window's root. Only after that does this override do anything new — and
/// unlike an earlier version of this file, it no longer *replaces* that root;
/// see the next section for why.
///
/// ## The constraint everything below answers to, and what a real crash on a
/// real device taught this file about it
///
/// There is exactly one real `FlutterViewController` in this app, so a native
/// `UITabBarController` needing four distinct, independently-selectable
/// `UITabBarItem`s cannot have a real Flutter surface behind more than one of
/// them. An earlier version of this file solved that by putting the real
/// `flutterViewController` in the tab bar controller's own `viewControllers`
/// array (Home's slot) alongside three empty placeholders for the other
/// three, snapping `selectedViewController` back to Flutter whenever a
/// placeholder was tapped, and — this is the part that was wrong — trying to
/// restore the tab bar's highlighted item afterwards by assigning
/// `tabBarController.tabBar.selectedItem` directly.
///
/// That crashed a real device on the very first launch, confirmed from the
/// device's own crash report: `NSInternalInconsistencyException`, reason
/// *"Directly modifying a tab bar managed by a tab bar controller is not
/// allowed."* This is not a beta bug or an edge case — it is a hard, always
/// enforced UIKit rule: once a `UITabBar` belongs to a `UITabBarController`
/// (`tabBarController.tabBar`), nothing may touch its `items`/`selectedItem`
/// directly. Only the tab bar controller's own supported API
/// (`selectedIndex`/`selectedViewController`) may change what it shows — and
/// that API couples the highlighted item to the *displayed content* as one
/// atomic thing, with no supported way to move one without the other.
///
/// That coupling is exactly what made the earlier design impossible to fix
/// narrowly: it needed the highlight to move to whichever tab was tapped
/// while the content stayed on the one real Flutter surface, and
/// `UITabBarController` does not offer that split. So this version stops
/// fighting the coupling instead: **none of the four tabs hold real content.**
/// All four — Home included — are cheap, empty placeholder view controllers
/// that exist solely to carry a `UITabBarItem`; `tabBarController.selectedIndex`
/// is free to move between them via its own supported setter, because moving
/// between four blank views is invisible. The one real Flutter surface never
/// sits inside the tab bar controller's content area at all — instead,
/// `flutterViewController` stays the window's actual root (restoring the
/// simple, original assignment), and `tabBarController` is embedded as its
/// *child*, with its own view added as a transparent overlay pinned to
/// Flutter's full bounds. Flutter's content is visible everywhere except
/// where the tab bar row and accessory actually paint pixels, because the tab
/// bar controller's own content region is always blank. Tapping a tab now
/// touches nothing but `UITabBarController`'s own supported surface, in
/// either direction — see `tabBarController(_:didSelect:)` and
/// `NativeTabBarBridge.setSelectedIndex`.
///
/// The one thing this design has to do by hand that plain view-controller
/// containment used to do for free: Flutter is no longer a *child* of the tab
/// bar controller, so it no longer automatically inherits `safeAreaInsets`
/// reflecting the tab bar row and accessory's real height. `updateFlutterSafeArea`
/// is what replaces that — see its own doc comment.
///
/// Pre-26, none of the above exists: the tab bar controller still wraps the
/// app as a plain single-tab container, exactly as the very first version of
/// this file did, and `MobileShell`'s own Dart-drawn tab bar remains the only
/// one visible, as it does above iOS 26 too until `MobileShell`'s own
/// `_nativeShellActive` check finds the native shell active.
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

  /// The one real Flutter surface — the window's actual root now, not a tab
  /// bar controller child. Held so `updateFlutterSafeArea` can keep telling
  /// it how much of its own bottom is covered by the tab bar chrome sitting
  /// on top of it.
  private var flutterViewController: FlutterViewController?

  /// Owns the `dev.seanmusic.music_sync/native_tab_bar` channel once the
  /// real 4-tab bar exists. Held here for the same reason `flutterEngine`
  /// and friends are held rather than left local: nothing else keeps it
  /// alive.
  private var tabBarBridge: NativeTabBarBridge?

  /// Owns the `dev.seanmusic.music_sync/chrome` channel once the real 4-tab
  /// bar exists — see its own doc comment for what it coordinates and why.
  /// Held for the same reason `tabBarBridge` is.
  private var chromeCoordinator: ChromeCoordinator?

  /// Held so [updateAccessoryVisibility] can show or hide it without
  /// rebuilding it — its `contentView` never changes, only whether the tab
  /// bar controller is holding onto it.
  private var bottomAccessory: Any?

  /// Weak: `SceneDelegate` doesn't own the tab bar controller's lifetime any
  /// more here than `NativeTabBarBridge` does (see its own doc comment for
  /// the same reasoning) — this is only kept to flip `bottomAccessory` on and
  /// off as `NativePlayerStateBridge` reports the mini player's visibility,
  /// and to read the tab bar's own laid-out height for `updateFlutterSafeArea`.
  private weak var tabBarControllerForAccessory: UITabBarController?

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
      installNativeTabBar(flutterViewController: flutterViewController)
      print("Navigation shell: native UITabBarController")
      print("Liquid Glass eligible: true")
    } else {
      installLegacyTabBar(flutterViewController: flutterViewController, window: window)
      print("Navigation shell: single-tab UITabBarController wrapper (pre-iOS 26 fallback)")
      print("Liquid Glass eligible: false (iOS major version below 26)")
    }
  }

  // MARK: - iOS 26: real 4-tab bar

  /// Builds the tab bar controller and embeds it as a *child* of
  /// `flutterViewController` — which stays the window's own root throughout
  /// this method, unlike the version of this file that used to replace it.
  /// See this file's own doc comment for why: all four tabs are blank, so
  /// `UITabBarController` never has real content to protect, and Flutter's
  /// real surface never has to fight the tab bar controller for the screen.
  @available(iOS 26.0, *)
  private func installNativeTabBar(flutterViewController: FlutterViewController) {
    let tabBarController = UITabBarController()
    tabBarController.delegate = self
    // Nothing behind any of the four tabs is ever meant to be seen — Flutter's
    // own view, sitting behind this whole controller, is what actually shows.
    // An opaque background here would paint over it wherever the tab bar
    // controller's content region sits, i.e. everywhere except the tab bar
    // row and accessory themselves.
    tabBarController.view.backgroundColor = .clear

    // Order and glyphs match `mobileDestinations` in
    // `lib/app/shell/nav_destination.dart` exactly: Home, Library, Explore,
    // Settings. That ordering is load-bearing on the Dart side too —
    // `ShellNavigation.homeTab`/`libraryTab`/`exploreTab` are index
    // constants other screens navigate by.
    let home = makePlaceholder(title: "Home", icon: "house", selectedIcon: "house.fill", tag: 0)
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
    tabBarController.viewControllers = [home, library, explore, settings]

    // `FlutterViewController.binaryMessenger` is a convenience for the
    // implicit engine's own messenger — the same one
    // `AppDelegate.didInitializeImplicitFlutterEngine` would have handed a
    // registrar-based bridge, had this one been able to attach that early.
    // It can't: it needs `tabBarController`, which doesn't exist until here.
    tabBarBridge = NativeTabBarBridge.attach(
      messenger: flutterViewController.binaryMessenger,
      tabBarController: tabBarController
    )

    // `tabBarController.view` is the one thing `ChromeCoordinator` is safe to
    // animate directly — see its own doc comment for why that's true of this
    // view and not of anything `UITabBarController` itself manages.
    chromeCoordinator = ChromeCoordinator.attach(
      messenger: flutterViewController.binaryMessenger,
      chromeView: tabBarController.view
    )
    chromeCoordinator?.onStateChanged = { [weak self] in
      // Chrome state is one of two inputs to whether the accessory should
      // show — see `updateAccessoryVisibility`'s own doc comment — so a
      // change here has to re-run that combination, not just re-apply
      // whatever `NativePlayerStateBridge` last reported on its own.
      self?.updateAccessoryVisibility(NativePlayerStateBridge.shared.isVisible)
    }

    // Standard UIKit child-view-controller containment: `tabBarController`
    // becomes a child of `flutterViewController` rather than the other way
    // around. Pinned to Flutter's full bounds with autoresizing rather than
    // Auto Layout constraints — this view's frame is being driven by a plain
    // `addSubview` onto a view whose own layout Flutter itself owns, and
    // autoresizing is the lighter-weight tool for "always match my
    // superview's bounds" when no other layout relationship is needed.
    flutterViewController.addChild(tabBarController)
    tabBarController.view.frame = flutterViewController.view.bounds
    tabBarController.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    flutterViewController.view.addSubview(tabBarController.view)
    tabBarController.didMove(toParent: flutterViewController)

    // The native tab bar is deliberately left visible rather than hidden,
    // even though it looks redundant above `MobileShell`'s own Dart-drawn
    // one — removing the Dart bar happens once `MobileShell`'s own
    // `_nativeShellActive` check confirms this bridge is live.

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

    // Matches `MiniPlayer`'s own "only exists while something is loaded"
    // rule: nothing has played yet in a fresh launch, so this starts hidden
    // and `updateAccessoryVisibility` brings it back the moment
    // `PlayerController` reports a track.
    updateAccessoryVisibility(NativePlayerStateBridge.shared.isVisible)

    updateFlutterSafeArea()
  }

  /// Tells `flutterViewController` how much of its own bottom edge the tab
  /// bar chrome sitting on top of it actually covers.
  ///
  /// Plain view-controller containment used to make this automatic — a child
  /// of `UITabBarController` inherits `safeAreaInsets` reflecting the tab
  /// bar's real height for free. Flutter isn't that child any more (see this
  /// file's own doc comment for why), so nothing tells it about the chrome
  /// overlapping it unless this does. `additionalSafeAreaInsets` is the
  /// supported way to add exactly that on top of whatever the device's own
  /// safe area already contributes (the home indicator), and
  /// `MobileShell`'s `MediaQuery.padding.bottom`/`listBottomPadding` already
  /// read it the same way they read any other safe-area source — see the
  /// long comment above `bottomNavigationBar` in `mobile_shell.dart`.
  ///
  /// Deferred one run-loop turn rather than read synchronously: called right
  /// after building the tab bar controller and right after toggling the
  /// accessory, both moments where `tabBarController.tabBar.frame` has not
  /// necessarily been through a layout pass yet and could still report a
  /// stale or zero height.
  ///
  /// When `ChromeCoordinator` has faded/slid the chrome fully out of the way
  /// (`currentState == "hidden"` — a sheet or the immersive Now Playing
  /// screen), the bottom inset drops to 0 rather than the tab bar's own
  /// height: the chrome is off-screen, so nothing is actually covering that
  /// space any more, and Flutter's content underneath should be able to use
  /// it. `"recede"` (a popover/action sheet) leaves the inset alone — the
  /// chrome is still there, just dimmed, so the space it occupies hasn't
  /// changed. Animated in the same span as `ChromeCoordinator`'s own
  /// fade/slide so the two settle together rather than one snapping ahead of
  /// the other.
  @available(iOS 26.0, *)
  private func updateFlutterSafeArea() {
    DispatchQueue.main.async { [weak self] in
      guard let self, let tabBarController = self.tabBarControllerForAccessory else { return }
      let bottom: CGFloat
      if self.chromeCoordinator?.currentState == "hidden" {
        bottom = 0
      } else {
        let accessoryHeight: CGFloat = tabBarController.bottomAccessory != nil ? 64 : 0
        bottom = tabBarController.tabBar.frame.height + accessoryHeight
      }
      UIView.animate(withDuration: ChromeCoordinator.animationDuration) {
        self.flutterViewController?.additionalSafeAreaInsets = UIEdgeInsets(
          top: 0, left: 0, bottom: bottom, right: 0
        )
        self.flutterViewController?.view.layoutIfNeeded()
      }
    }
  }

  /// Shows or hides the whole accessory rather than leaving an empty bar
  /// occupying space when nothing is playing — see `NativePlayerStateBridge
  /// .onVisibilityChanged`'s own doc comment for where `hasTrack` comes from.
  ///
  /// The accessory now has two independent inputs, combined here rather than
  /// in two separate places that would each reach for
  /// `tabBarController.bottomAccessory` on their own: whether a track is
  /// loaded (`hasTrack`) and whether `ChromeCoordinator` currently allows
  /// chrome to show at all (`currentState != "hidden"` — a sheet or the
  /// immersive player hides the accessory along with the tab bar, since the
  /// full player replaces the mini one). Both must be true for the accessory
  /// to actually show.
  ///
  /// Reassigns `bottomAccessory` to the same `UITabAccessory` instance built
  /// in `installNativeTabBar` rather than rebuilding one, since its
  /// `contentView` never changes either way.
  @available(iOS 26.0, *)
  private func updateAccessoryVisibility(_ hasTrack: Bool) {
    let chromeAllowsAccessory = chromeCoordinator?.currentState != "hidden"
    let visible = hasTrack && chromeAllowsAccessory
    tabBarControllerForAccessory?.bottomAccessory = visible
      ? (bottomAccessory as? UITabAccessory)
      : nil
    // The accessory appearing or disappearing changes how much of Flutter's
    // bottom edge is actually covered.
    updateFlutterSafeArea()
  }

  /// Builds one of the tab bar's four blank tabs: an empty view carrying only
  /// a `UITabBarItem`. See this file's own doc comment for why all four —
  /// Home included, now — are this and never a real content view.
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

  /// Fires when a person taps the tab bar itself.
  ///
  /// Nothing here touches `UITabBar`/`UITabBarController` state at all — by
  /// the time this runs, UIKit has already moved `selectedIndex` and the
  /// tab bar's own highlight to `viewController` on its own, as part of
  /// ordinary, fully supported tab bar behaviour. All four tabs being blank
  /// (see this file's own doc comment) is what makes that safe: there is no
  /// real content to protect from being swapped away from, so this method's
  /// only job is telling Flutter which tab a person actually tapped.
  func tabBarController(_ tabBarController: UITabBarController, didSelect viewController: UIViewController) {
    let tappedIndex = tabBarController.viewControllers?.firstIndex(of: viewController) ?? 0
    tabBarBridge?.notifyTabSelected(tappedIndex)
  }
}
