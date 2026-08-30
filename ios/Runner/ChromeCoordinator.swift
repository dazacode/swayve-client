import Flutter
import Foundation
import UIKit

/// Coordinates native chrome — the tab bar row and the mini-player accessory
/// riding on top of it — with Flutter's own presentation state: sheets,
/// action-sheet-style popovers, and the immersive Now Playing screen.
///
/// Without this, a Flutter-only presentation is invisible to native
/// entirely. `showCupertinoModalPopup`/`CupertinoActionSheet` and
/// `CupertinoSheetRoute` are routes pushed on Flutter's own `Navigator`, and
/// the native tab bar lives outside that `Navigator` altogether (see
/// `SceneDelegate`'s own doc comment) — so nothing ever told it to recede.
/// That's what left the "Add a plugin" action sheet stacking underneath a
/// fully visible, fully interactive tab bar. See
/// `lib/core/native/chrome_bridge.dart`'s own doc comment for the Dart half
/// that now reports presentation intent centrally, from the two places
/// every sheet/menu in this app already funnels through, rather than each
/// feature screen calling this class directly.
///
/// Deliberately never touches `UITabBar` itself, or any state
/// `UITabBarController` manages (`selectedIndex`, `viewControllers`,
/// `bottomAccessory`) — see `NativeTabBarBridge`'s own doc comment for the
/// real, confirmed crash that taught this app not to
/// (`NSInternalInconsistencyException`, "Directly modifying a tab bar
/// managed by a tab bar controller is not allowed"). What this class
/// animates instead is `chromeView` — `tabBarController.view`, as added to
/// `flutterViewController` by `SceneDelegate.installNativeTabBar` via a
/// plain `addSubview` call. That view is this app's own subview, not
/// something `UITabBarController` manages the state of, so fading and
/// sliding it is an ordinary `UIView` animation, with none of that crash's
/// risk.
///
/// This class never decides whether the mini-player accessory itself should
/// be showing — that also depends on whether a track is loaded, which only
/// `NativePlayerStateBridge` knows. The combination, and the actual
/// `bottomAccessory` mutation, both stay inside `SceneDelegate`, which
/// already owned that mutation before this class existed — see
/// `onStateChanged` and `SceneDelegate.updateAccessoryVisibility`.
///
/// Carries no `@available(iOS 26.0, *)` of its own, matching
/// `NativeTabBarBridge`/`NativePlayerStateBridge`: nothing in this class's
/// own body actually calls an iOS-26-only API (`UIView.animate`, alpha and
/// `CGAffineTransform` are all older than that), only the *reason* it exists
/// is 26-only. It is only ever constructed from
/// `SceneDelegate.installNativeTabBar`, which is itself guarded — see that
/// method's own `@available`.
final class ChromeCoordinator: NSObject {
  static let channelName = "dev.seanmusic.music_sync/chrome"

  /// How long a chrome-visibility change takes to animate. Shared with
  /// `SceneDelegate.updateFlutterSafeArea` so the safe-area inset settles in
  /// the same span as the chrome view's own fade/slide, rather than snapping
  /// before or after it.
  static let animationDuration: TimeInterval = 0.28

  /// Held for the life of the process, the same reason every other bridge in
  /// this app holds itself: `FlutterMethodChannel` keeps only a weak
  /// reference to its handler, so nothing else keeps this alive.
  private static var attached: ChromeCoordinator?

  private let channel: FlutterMethodChannel

  /// Weak for the same reason `NativeTabBarBridge.tabBarController` is:
  /// `SceneDelegate` owns this view's lifetime, not this class.
  private weak var chromeView: UIView?

  /// What was last actually applied — not just the last thing Dart asked
  /// for. [debugCurrentState] answers with this rather than re-deriving it,
  /// so the integration test can catch a case where the channel call
  /// succeeded but the animation didn't: the same kind of gap that let the
  /// real tab-bar-mutation crash go unnoticed by code review alone until a
  /// physical device hit it.
  private(set) var currentState = "normal"

  /// Called whenever [currentState] changes, so `SceneDelegate` can
  /// recompute whether the accessory should be showing — its own decision
  /// combines this with whether a track is loaded, which this class has no
  /// way to know — and refresh the safe-area inset. Not a stored "should the
  /// accessory show" bool itself; just a notification that the input this
  /// class owns has moved.
  var onStateChanged: (() -> Void)?

  /// How far down `hidden` has to slide the chrome to clear the screen.
  ///
  /// Asked for rather than derived from `chromeView.bounds`, which is the
  /// whole screen: that view is pinned over Flutter's full bounds and only
  /// paints pixels along its bottom edge, so translating it by its own height
  /// sends the bar a screen-length away in 0.28s to travel the ~150pt that
  /// actually matters. `SceneDelegate` already measures the real chrome
  /// height for the safe-area inset and answers with the same number.
  ///
  /// Falls back to the view's own height when unset, which is wrong-looking
  /// but never wrong — the chrome still ends up off-screen.
  var chromeHeightProvider: (() -> CGFloat)?

  /// Whether the tab bar row itself should be taken away while the
  /// mini-player accessory stays — see `SceneDelegate.applyTabBarHidden`.
  private(set) var isMinimized = false

  /// Called when [isMinimized] changes. `SceneDelegate` owns the actual
  /// `setTabBarHidden` call for the same reason it owns the `bottomAccessory`
  /// mutation: this class deliberately touches nothing but its own
  /// `chromeView`.
  var onMinimizeChanged: ((Bool) -> Void)?

  /// The last bottom obstruction reported to Dart, so a layout pass that
  /// re-measures the same number does not send it again.
  private var lastInset: CGFloat?

  /// Tells Flutter how many points of its own bottom edge the native chrome is
  /// covering, in logical pixels.
  ///
  /// This replaced setting `additionalSafeAreaInsets` on the
  /// `FlutterViewController`, and the reason is the whole of why the tab bar
  /// used to float halfway up the screen. Safe area propagates *down* a view
  /// hierarchy, and the tab bar controller is a child of that very view
  /// controller — so an inset published for Flutter's benefit was inherited by
  /// the native chrome that produced it, and `UITabBarController` dutifully
  /// lifted its bar clear of a safe area that did not exist. Worse, it fed
  /// back: a higher bar measures as taller chrome, which publishes a larger
  /// inset, which raises the bar again.
  ///
  /// Reporting rather than imposing breaks that loop by giving each side sole
  /// ownership of its own geometry. UIKit positions the bar against the
  /// window's real safe area and nothing ever writes to that chain; Flutter is
  /// *told* the obstruction and decides for itself what to do about it — which
  /// is what `ChromeBridge`'s listener and `app.dart`'s `MediaQuery` do.
  func publishInset(_ bottom: CGFloat) {
    if let lastInset, abs(lastInset - bottom) < 0.5 { return }
    lastInset = bottom
    channel.invokeMethod("chromeInset", arguments: bottom)
  }

  /// Sends a line of native geometry to Dart's own log, where it lands in
  /// Diagnostics beside everything else and can be read off the device.
  ///
  /// There is no Xcode on the machine this app is developed on, so the only
  /// alternative to this is inferring native layout from photographs of a
  /// phone — which is exactly how a tab bar floating a third of the way up the
  /// screen got diagnosed three times before the cause was found. Numbers are
  /// cheaper than another build.
  ///
  /// Deliberately not throttled by value the way [publishInset] is: a reading
  /// that has *not* changed when it should have is itself the interesting
  /// event, and this only fires on install and on real layout changes.
  func debugReport(_ fields: [String: Any]) {
    channel.invokeMethod("chromeDebug", arguments: fields)
  }

  private init(channel: FlutterMethodChannel, chromeView: UIView) {
    self.channel = channel
    self.chromeView = chromeView
  }

  /// Wires the channel up. Called from `SceneDelegate.installNativeTabBar`,
  /// once `tabBarController.view` — the view this class animates — actually
  /// exists.
  @discardableResult
  static func attach(messenger: FlutterBinaryMessenger, chromeView: UIView) -> ChromeCoordinator {
    let channel = FlutterMethodChannel(name: channelName, binaryMessenger: messenger)
    let coordinator = ChromeCoordinator(channel: channel, chromeView: chromeView)
    channel.setMethodCallHandler { [weak coordinator] call, result in
      coordinator?.handle(call, result: result)
    }
    attached = coordinator
    return coordinator
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "setVisibility":
      let args = call.arguments as? [String: Any]
      let state = (args?["state"] as? String) ?? "normal"
      let animated = (args?["animated"] as? Bool) ?? true
      setVisibility(state, animated: animated)
      result(nil)
    case "setKeyboardVisible":
      // Accepted rather than left unimplemented so Dart's fire-and-forget
      // call doesn't read as a missing feature — chrome doesn't yet change
      // for the keyboard, only the safe-area/layout side does, which
      // Flutter already receives on its own via `MediaQuery.viewInsets`.
      // A dedicated keyboard-aware chrome behaviour is a follow-up, not
      // answered here — see `chrome_bridge.dart`'s own doc comment.
      result(nil)
    case "setTabBarMinimized":
      // A second, independent axis rather than another value of
      // `setVisibility`'s state string, because the two genuinely compose:
      // opening an action sheet on an album page has to dim the chrome
      // (`recede`) *without* bringing back the tab bar that page had already
      // taken away. Folding them into one enum forced a strictness ordering
      // between two things that aren't ordered, and whichever way that
      // ordering fell, one of the two cases came out wrong.
      let minimized = (call.arguments as? Bool) ?? false
      if minimized != isMinimized {
        isMinimized = minimized
        onMinimizeChanged?(minimized)
      }
      result(nil)
    case "debugCurrentState":
      result(currentState)
    case "debugMinimized":
      result(isMinimized)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// Applies `state`, animating [chromeView]'s presence rather than its
  /// content — see this file's own doc comment for why that's the safe
  /// mutation here.
  ///
  /// `normal` restores full opacity and position. `recede` dims the chrome,
  /// matching how a real action sheet dims what's behind it rather than
  /// removing it — used for popovers/action sheets, which sit above
  /// everything but don't claim the whole screen. `hidden` fades and slides
  /// the chrome fully out of the way, for a sheet or the immersive Now
  /// Playing screen.
  private func setVisibility(_ state: String, animated: Bool) {
    guard state != currentState, let chromeView else { return }
    currentState = state

    let alpha: CGFloat
    let translationY: CGFloat
    switch state {
    case "recede":
      alpha = 0.55
      translationY = 0
    case "hidden":
      alpha = 0
      translationY = chromeHeightProvider?() ?? chromeView.bounds.height
    default:
      alpha = 1
      translationY = 0
    }

    // Interaction is not the same question as opacity, and conflating them is
    // what left the original bug half-fixed. `recede` was introduced for the
    // "Add a plugin" action sheet stacking underneath a tab bar that was both
    // *visible* and *interactive*; dimming to 0.55 answered only the first
    // half, and a dimmed bar that still switches tabs out from under an open
    // action sheet is arguably worse than one that never dimmed. At `hidden`
    // the alpha reaches 0 and UIKit stops hit-testing the view anyway, so
    // this is belt and braces there and load-bearing at `recede`.
    chromeView.isUserInteractionEnabled = (state != "recede" && state != "hidden")

    let apply = {
      chromeView.alpha = alpha
      chromeView.transform = translationY == 0
        ? .identity
        : CGAffineTransform(translationX: 0, y: translationY)
    }

    if animated {
      UIView.animate(
        withDuration: Self.animationDuration,
        delay: 0,
        options: [.curveEaseInOut],
        animations: apply
      )
    } else {
      apply()
    }

    // After `currentState` above so a listener reading it sees the new
    // value, not the one this call is replacing.
    onStateChanged?()
  }
}
