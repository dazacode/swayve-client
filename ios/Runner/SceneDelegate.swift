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
  /// The mini player itself — a plain UIKit view, with no view controller,
  /// no engine and no lifecycle of its own. See `NowPlayingAccessoryView`'s
  /// own doc comment for what it replaced and why: the second `FlutterEngine`
  /// this used to be needed a parent view controller to produce frames at
  /// all, and parenting it to the tab bar controller is what silently created
  /// a fifth tab.
  private var accessoryView: NowPlayingAccessoryView?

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
  /// off as `NativeNowPlayingBridge` reports the mini player's visibility,
  /// and to read the tab bar's own laid-out height for `updateFlutterSafeArea`.
  private weak var tabBarControllerForAccessory: UITabBarController?

  /// The transparent-to-touch container the tab bar controller's view is
  /// pinned inside — see `ChromeContainerView`'s own doc comment for the two
  /// problems it solves. Held so its `onLayoutChanged` closure survives.
  private var chromeContainer: ChromeContainerView?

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
      print("[IOS_SHELL] UITabBarController initialized")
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
    chromeCoordinator?.chromeHeightProvider = { [weak self, weak tabBarController] in
      guard let self, let tabBarController, let container = self.chromeContainer else { return 0 }
      return self.measuredChromeHeight(tabBarController, in: container)
    }
    chromeCoordinator?.onMinimizeChanged = { [weak self] minimized in
      self?.applyTabBarHidden(minimized)
    }
    chromeCoordinator?.onStateChanged = { [weak self] in
      // Chrome state is one of two inputs to whether the accessory should
      // show — see `updateAccessoryVisibility`'s own doc comment — so a
      // change here has to re-run that combination, not just re-apply
      // whatever `NativeNowPlayingBridge` last reported on its own.
      self?.updateAccessoryVisibility(NativeNowPlayingBridge.shared.isVisible)
    }

    // Standard UIKit child-view-controller containment: `tabBarController`
    // becomes a child of `flutterViewController` rather than the other way
    // around.
    //
    // What sits between them is `ChromeContainerView`, and it is not
    // decoration — without it this whole arrangement swallows every touch on
    // the screen, and the chrome's slide-away animation is undefined
    // behaviour on rotation. Both reasons are written out in that class's own
    // doc comment. The container is the view pinned to Flutter's bounds by
    // autoresizing; the tab bar controller's view is pinned to the container
    // by Auto Layout, because that is the half `ChromeCoordinator` transforms.
    let container = ChromeContainerView(frame: flutterViewController.view.bounds)
    container.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    container.backgroundColor = .clear
    container.tabBar = tabBarController.tabBar
    container.onLayoutChanged = { [weak self] in
      self?.updateFlutterSafeArea(animated: false)
    }
    chromeContainer = container

    flutterViewController.addChild(tabBarController)
    container.addSubview(tabBarController.view)
    tabBarController.view.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      tabBarController.view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      tabBarController.view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
      tabBarController.view.topAnchor.constraint(equalTo: container.topAnchor),
      tabBarController.view.bottomAnchor.constraint(equalTo: container.bottomAnchor),
    ])
    flutterViewController.view.addSubview(container)
    tabBarController.didMove(toParent: flutterViewController)

    // The native tab bar is deliberately left visible rather than hidden,
    // even though it looks redundant above `MobileShell`'s own Dart-drawn
    // one — removing the Dart bar happens once `MobileShell`'s own
    // `_nativeShellActive` check confirms this bridge is live.

    assertFourTabs(tabBarController, stage: "tab bar installed")

    // The mini player. A `UIView` handed straight to `UITabAccessory` — no
    // view controller, no `addChild`, and therefore no way for building the
    // accessory to touch the tab configuration at all.
    //
    // The line this replaces was `tabBarController.addChild(accessoryVC)`,
    // and it is worth naming precisely, because "add a child to park it
    // somewhere" is a reasonable-looking thing to write and is catastrophic
    // here: a `UITabBarController`'s `viewControllers` array *is* its
    // `children`, so `addChild` appends a fifth tab. That produced both
    // reported symptoms from one cause — an empty, selectable fifth region on
    // the right of the bar, and, because UIKit only sends appearance
    // callbacks to the selected tab, a Flutter engine that was never asked
    // for a frame and so left the accessory on screen as an empty glass
    // strip. See `NowPlayingAccessoryView`'s own doc comment.
    print("[IOS_ACCESSORY] creating Now Playing accessory")
    let accessoryView = NowPlayingAccessoryView()
    accessoryView.onCardTapped = { NativeNowPlayingBridge.shared.openNowPlaying() }
    accessoryView.onPlayPauseTapped = { NativeNowPlayingBridge.shared.togglePlayPause() }
    self.accessoryView = accessoryView

    // Touches inside the mini player have to survive the container's
    // pass-through filter, which returns `nil` for everything that isn't
    // chrome. See `ChromeContainerView.hitTest`.
    container.accessoryContentView = accessoryView

    bottomAccessory = UITabAccessory(contentView: accessoryView)
    tabBarControllerForAccessory = tabBarController
    print("[IOS_ACCESSORY] accessory attached")

    assertFourTabs(tabBarController, stage: "accessory built")

    // Content updates and visibility changes are two different subscriptions
    // deliberately: content arrives on every position tick and only ever
    // repaints a view, while visibility flips rarely and is the only one
    // allowed to touch `bottomAccessory`. Keeping them apart is what stops a
    // routine metadata update from being able to restructure the shell.
    NativeNowPlayingBridge.shared.onStateChanged = { [weak self] state in
      self?.accessoryView?.apply(state)
    }
    NativeNowPlayingBridge.shared.onVisibilityChanged = { [weak self] visible in
      self?.updateAccessoryVisibility(visible)
    }

    // Whatever the bridge already knows. `AppDelegate` attaches it before any
    // of this exists, so on a launch with something already loaded the first
    // real update has usually landed before this method runs, and
    // `onStateChanged` fires only on *changes*.
    accessoryView.apply(NativeNowPlayingBridge.shared.state)

    // Matches `MiniPlayer`'s own "only exists while something is loaded"
    // rule: nothing has played yet in a fresh launch, so this starts hidden
    // and `updateAccessoryVisibility` brings it back the moment
    // `PlayerController` reports a track.
    updateAccessoryVisibility(NativeNowPlayingBridge.shared.isVisible)

    updateFlutterSafeArea()
    observeSceneLifecycle()
  }

  /// The four-tab invariant, checked out loud.
  ///
  /// Playback is not navigation, and nothing in the playback path is allowed
  /// to change how many destinations the shell has. That was not true until
  /// recently — `installNativeTabBar` used to call `addChild` on the tab bar
  /// controller to give the accessory's Flutter view controller a parent, and
  /// a `UITabBarController`'s children *are* its `viewControllers`, so
  /// starting a track quietly grew the bar to five.
  ///
  /// The counting is unconditional, and that is the part that matters.
  /// `assertionFailure` compiles out of a release build, and a release build
  /// on a real device is the only place this has ever gone wrong — the
  /// previous version of this bug survived several builds and left no trace
  /// anywhere except a photograph of a phone, because nothing ever counted out
  /// loud. The assertion is the extra that stops a debug run early; the
  /// reporting below is what would actually have caught it.
  ///
  /// It reports twice on purpose. `print` reaches the Xcode console, which is
  /// the right place when there is an Xcode; `ChromeCoordinator.debugReport`
  /// carries the same numbers into Dart's own log, where Diagnostics writes
  /// them into the report a person can read off the device and paste back.
  /// There is no Xcode on the machine this app is developed on, so the second
  /// one is not the redundant copy — it is the one that gets read. It is also
  /// exactly how this bug was finally confirmed: a Diagnostics report showing
  /// `tabCount=5  itemCount=4`, which is `addChild` having appended the
  /// accessory's view controller as a fifth destination with no item to draw.
  @available(iOS 26.0, *)
  private func assertFourTabs(_ tabBarController: UITabBarController, stage: String) {
    let controllers = tabBarController.viewControllers?.count ?? 0
    let items = tabBarController.tabBar.items?.count ?? 0
    let ok = controllers == 4 && items == 4

    print(
      "[IOS_SHELL] validating navigation (\(stage)): controllers = \(controllers), "
        + "items = \(items), selectedIndex = \(tabBarController.selectedIndex)"
    )
    chromeCoordinator?.debugReport([
      "reason": "shellInvariant",
      "stage": stage,
      "controllers": controllers,
      "items": items,
      "selectedIndex": tabBarController.selectedIndex,
      "ok": ok,
    ])

    guard !ok else { return }
    print(
      """
      [IOS_SHELL][ERROR]
      Unexpected tab configuration at \(stage).
      Expected 4.
      Received controllers = \(controllers), items = \(items).
      """
    )
    assertionFailure(
      "Tab invariant violated at \(stage): \(controllers) controllers, \(items) items"
    )
  }

  /// Tells Flutter how much of its own bottom edge the native chrome covers.
  ///
  /// ## Why this reports a number instead of setting one
  ///
  /// It used to write `flutterViewController.additionalSafeAreaInsets`, which
  /// is the obvious API for "something is covering the bottom of this view"
  /// and was wrong here for a reason worth writing down, because the symptom
  /// looked nothing like the cause: **the tab bar floated a third of the way
  /// up the screen.**
  ///
  /// Safe area propagates *down* a view hierarchy, and the tab bar controller
  /// is a child of `flutterViewController` (see this file's own doc comment
  /// for why the containment runs that way). So an inset published for
  /// Flutter's benefit was inherited by the native chrome that produced it,
  /// and `UITabBarController` — behaving exactly as documented — lifted its bar
  /// clear of a safe area nothing was actually occupying. It also fed back: a
  /// higher bar measures as taller chrome, which publishes a larger inset,
  /// which raises the bar again. Reading the device strip off the window
  /// rather than off Flutter's view avoided *one* loop and left this one.
  ///
  /// Reporting rather than imposing gives each side sole ownership of its own
  /// geometry, which is the only arrangement that cannot produce this class of
  /// bug. UIKit positions the bar against the window's real safe area and
  /// nothing ever writes to that chain. Flutter is told the obstruction and
  /// decides what to do about it — `ChromeBridge` receives the number and
  /// `app.dart` folds it into `MediaQuery.padding.bottom`, where
  /// `listBottomPadding` and every `SafeArea(bottom: true)` already read it.
  ///
  /// ## What the number is
  ///
  /// The full height of the chrome measured from the screen's bottom edge —
  /// home indicator strip included, because the tab bar's own frame runs into
  /// it. It is measured rather than assembled from constants: summing
  /// `tabBar.frame.height` and a hard-coded accessory height gets the
  /// inter-element spacing wrong while the bar is expanded and is simply
  /// untrue once the bar is hidden and only the accessory remains. Dart takes
  /// `max` of this and the device's own inset, so a stale zero can never
  /// under-pad a list.
  ///
  /// Zero while the chrome is `hidden` — a sheet or the immersive player —
  /// because nothing is covering that space any more. `recede` leaves it
  /// alone: the chrome is still there, just dimmed.
  ///
  /// Two entry points. An explicit call — install, the accessory appearing, a
  /// chrome-state change — is deferred one run-loop turn, because `tabBar.frame`
  /// at those moments has not necessarily been through a layout pass and can
  /// still read zero. A call arriving from `ChromeContainerView`'s own layout
  /// (rotation, a window resize) is immediate: the frames are already correct
  /// by then.
  @available(iOS 26.0, *)
  private func updateFlutterSafeArea(animated: Bool = true) {
    guard animated else {
      applyFlutterSafeArea()
      return
    }
    DispatchQueue.main.async { [weak self] in
      self?.applyFlutterSafeArea()
    }
  }

  @available(iOS 26.0, *)
  private func applyFlutterSafeArea() {
    guard let tabBarController = tabBarControllerForAccessory,
          let container = chromeContainer
    else { return }

    let bottom: CGFloat
    if chromeCoordinator?.currentState == "hidden" {
      bottom = 0
    } else {
      bottom = measuredChromeHeight(tabBarController, in: container)
    }
    chromeCoordinator?.publishInset(bottom)
    reportChromeGeometry("inset")
  }

  /// Everything about the native chrome's real geometry, in one line, sent to
  /// Dart's log so it can be read off a device without Xcode.
  ///
  /// The fields are chosen to answer the questions that have actually come up,
  /// rather than to be exhaustive: where the bar really is (`tabBar`), whether
  /// its items are laid out across the width it was given (`itemWidths`),
  /// whether the accessory exists and has a non-zero size (`accessory`), what
  /// the window thinks its safe area is (`windowSafeBottom`), and what all of
  /// that added up to (`published`). A bar whose `tabBar.origin.y` is far above
  /// `container.height - windowSafeBottom` is floating; an `accessory` of zero
  /// width is an accessory nobody can see.
  @available(iOS 26.0, *)
  private func reportChromeGeometry(_ reason: String) {
    guard let tabBarController = tabBarControllerForAccessory,
          let container = chromeContainer
    else { return }

    let bar = tabBarController.tabBar
    let barInContainer = bar.convert(bar.bounds, to: container)
    var fields: [String: Any] = [
      "reason": reason,
      "container": describe(container.bounds),
      "windowSafeBottom": round(container.window?.safeAreaInsets.bottom ?? -1),
      "tabBar": describe(barInContainer),
      "tabBarHidden": tabBarController.isTabBarHidden,
      "tabCount": tabBarController.viewControllers?.count ?? 0,
      "chromeState": chromeCoordinator?.currentState ?? "?",
      "minimized": chromeCoordinator?.isMinimized ?? false,
      "measuredChrome": round(measuredChromeHeight(tabBarController, in: container)),
    ]

    // Where each tab item actually landed. The bar being wider than the span
    // its items occupy is what "the buttons aren't centred" looks like from
    // here, and it is not something a screenshot can be measured for reliably.
    if let items = bar.items {
      fields["itemCount"] = items.count
    }
    let itemFrames = bar.subviews
      .filter { NSStringFromClass(type(of: $0)).contains("ButtonBar") == false }
      .filter { $0.bounds.width > 0 && $0.bounds.height > 0 }
      .map { round($0.frame.minX) }
    fields["barSubviewOriginsX"] = itemFrames

    if tabBarController.bottomAccessory != nil, let accessory = accessoryView {
      fields["accessory"] = describe(accessory.convert(accessory.bounds, to: container))
      fields["accessoryInWindow"] = accessory.window != nil
    } else {
      fields["accessory"] = "none"
    }
    chromeCoordinator?.debugReport(fields)
  }

  private func describe(_ rect: CGRect) -> String {
    "\(round(rect.origin.x)),\(round(rect.origin.y)) \(round(rect.width))x\(round(rect.height))"
  }

  private func round(_ value: CGFloat) -> Double {
    (value * 10).rounded() / 10
  }

  /// Takes the tab bar row away while leaving the mini-player accessory
  /// exactly where it is — the `setTabBarMinimized` axis, used by the album
  /// and artist pages so a record's artwork gets the whole screen without the
  /// playing track disappearing along with the bar.
  ///
  /// `setTabBarHidden(_:animated:)` is `UITabBarController`'s own supported
  /// API, in the same family as `selectedIndex` and `bottomAccessory` — not
  /// the direct `UITabBar` mutation that threw
  /// `NSInternalInconsistencyException` on a device's first launch. That
  /// crash's rule is "never touch the bar the controller manages"; asking the
  /// controller itself is how you are meant to do this.
  ///
  /// It is deliberately *not* `tabBarMinimizeBehavior`, despite that being
  /// the API this state is named after. Minimize behaviour is driven by UIKit
  /// observing a real `UIScrollView`, and this app has none for it to watch:
  /// Flutter renders its own scrolling internally and never creates one, so
  /// there is nothing for `.onScrollDown` to hook into and no supported way
  /// to force the minimized state by hand. What that would have bought is the
  /// pill-shaped collapse animation; what this buys instead is the same
  /// outcome — bar gone, accessory kept — with UIKit's ordinary hide
  /// transition. Worth revisiting if Flutter ever exposes a real scroll view
  /// to the platform.
  @available(iOS 26.0, *)
  private func applyTabBarHidden(_ hidden: Bool) {
    guard let tabBarController = tabBarControllerForAccessory,
          tabBarController.isTabBarHidden != hidden
    else { return }
    if let failure = RunCatchingObjCException({
      tabBarController.setTabBarHidden(hidden, animated: true)
    }) {
      print("SceneDelegate.applyTabBarHidden(\(hidden)) failed: \(failure)")
    }
    // The bar leaving or returning changes how much of Flutter's bottom edge
    // is covered, and by more than the accessory toggle does.
    updateFlutterSafeArea()
  }

  /// How tall the native chrome actually is right now, measured from the top
  /// edge of whichever piece reaches highest down to the bottom of the screen
  /// — home indicator strip included, since the tab bar's own frame runs into
  /// it.
  ///
  /// Everything is converted into `container`'s coordinate space so the bar
  /// and the accessory are measured against one origin regardless of how they
  /// happen to be nested this frame: the accessory is a sibling of the bar
  /// while the bar is expanded and a descendant of it once the bar minimises,
  /// and neither arrangement should need a different sum here.
  ///
  /// Views not yet in a window are skipped rather than measured. Their frames
  /// are not meaningful before the first layout pass, and a zero read would
  /// be published as a real inset.
  @available(iOS 26.0, *)
  private func measuredChromeHeight(
    _ tabBarController: UITabBarController,
    in container: UIView
  ) -> CGFloat {
    var chromeTop = container.bounds.maxY
    let bar = tabBarController.tabBar
    if bar.window != nil {
      chromeTop = min(chromeTop, bar.convert(bar.bounds, to: container).minY)
    }
    if tabBarController.bottomAccessory != nil,
       let accessory = accessoryView,
       accessory.window != nil {
      chromeTop = min(chromeTop, accessory.convert(accessory.bounds, to: container).minY)
    }
    return max(0, container.bounds.maxY - chromeTop)
  }

  /// Shows or hides the whole accessory rather than leaving an empty bar
  /// occupying space when nothing is playing — see `NativeNowPlayingBridge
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
    print("[IOS_ACCESSORY] accessory \(visible ? "visible" : "hidden")")
    // The accessory appearing or disappearing changes how much of Flutter's
    // bottom edge is actually covered.
    updateFlutterSafeArea()
    // The whole point of the invariant: showing or hiding the mini player is
    // the one playback event that touches `UITabBarController` at all, so it
    // is the one that has to prove it left the four destinations alone.
    if let tabBarController = tabBarControllerForAccessory {
      assertFourTabs(tabBarController, stage: visible ? "accessory shown" : "accessory hidden")
    }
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
    if #available(iOS 26.0, *) {
      assertFourTabs(tabBarController, stage: "native tab tapped")
    }
  }

  // MARK: - Scene lifecycle

  /// Re-checks the invariant across a foreground trip.
  ///
  /// Not paranoia for its own sake: UIKit restores scene state on the way back
  /// in, and the failure this file guards against — a fifth destination
  /// appearing without anyone asking for one — went unnoticed for three builds
  /// precisely because nothing ever counted. Counting is nearly free.
  ///
  /// Observed through `NotificationCenter` rather than by overriding
  /// `sceneWillEnterForeground(_:)`/`sceneDidEnterBackground(_:)`, and that is
  /// not a style choice. `FlutterSceneDelegate` implements both in its own
  /// `.mm` — each forwards to `sceneLifeCycleDelegate`, which is how the engine
  /// learns the app is going away — but declares neither in its public header.
  /// Swift can therefore see no method to `override`, and writing them without
  /// `override` would not extend the superclass's behaviour: at the Objective-C
  /// runtime it would *replace* it, silently cutting the engine out of its own
  /// lifecycle to add a log line. Observing the notifications the same events
  /// post leaves that chain completely untouched.
  private func observeSceneLifecycle() {
    let center = NotificationCenter.default
    center.addObserver(
      forName: UIScene.willEnterForegroundNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      self?.validateShell("foregrounded")
    }
    center.addObserver(
      forName: UIScene.didEnterBackgroundNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      self?.validateShell("backgrounded")
    }
  }

  /// [assertFourTabs] with the availability check and the optional unwrap
  /// folded in, so the notification observers above stay one line each.
  private func validateShell(_ stage: String) {
    guard #available(iOS 26.0, *), let tabBarController = tabBarControllerForAccessory
    else { return }
    assertFourTabs(tabBarController, stage: stage)
  }
}
