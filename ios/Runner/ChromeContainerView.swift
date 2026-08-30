import UIKit

/// The view that holds the native tab bar controller's own view on top of
/// Flutter, and the reason a tap on a Flutter button still reaches Flutter.
///
/// ## Why this exists
///
/// `SceneDelegate.installNativeTabBar` embeds `UITabBarController` as a child
/// of the app's one real `FlutterViewController` and pins the tab bar
/// controller's view over Flutter's full bounds — see that file's own doc
/// comment for why the containment runs in that direction rather than the
/// usual one. That arrangement gets the tab bar drawn in the right place, and
/// on its own it also swallows every touch on the screen.
///
/// The reason is ordinary `UIView` hit-testing rather than anything exotic.
/// `hitTest(_:with:)` returns the deepest subview containing the point, and
/// failing that returns *the view itself* as long as it is interactive and
/// not hidden — a clear background does not change that. So a tap anywhere in
/// the tab bar controller's content region, which is the whole screen above
/// the bar, resolves to the tab bar controller's own container view and stops
/// there. Nothing below it in Flutter's view is ever offered the touch,
/// because `hitTest` has already found a taker. Disabling interaction on the
/// four blank placeholder view controllers is not enough by itself: it stops
/// the *placeholders* from taking the touch and leaves the container above
/// them taking it instead.
///
/// This class is the answer: a plain container whose only job is to be
/// transparent to hit-testing everywhere the chrome does not actually paint.
/// Anything landing on the tab bar row or inside the accessory is a real
/// press on real chrome and is returned; everything else returns `nil`, which
/// is `hitTest`'s way of saying "not mine", and UIKit carries on to the next
/// sibling — Flutter's own view, sitting directly underneath.
///
/// ## Why the tab bar controller's view is constrained rather than autoresized
///
/// `ChromeCoordinator` animates the chrome away by setting a `transform` on
/// it. A view whose `frame` is being driven by an `autoresizingMask` while it
/// carries a non-identity `transform` is explicitly undefined behaviour in
/// UIKit — `frame` is not meaningful once a transform is applied, and
/// autoresizing writes `frame`. Rotating the device with the chrome hidden
/// under a sheet is exactly that combination.
///
/// So the two responsibilities are split. *This* view is the one pinned to
/// Flutter's bounds with an autoresizing mask, and it never carries a
/// transform. The tab bar controller's view is pinned to *this* view with
/// Auto Layout, which drives `center` and `bounds` rather than `frame` and is
/// therefore safe to transform on top of.
final class ChromeContainerView: UIView {
  /// The tab bar row. Touches on it, or on anything inside it, belong to
  /// UIKit. Weak because `UITabBarController` owns it.
  weak var tabBar: UITabBar?

  /// The accessory's content view — the mini player's own Flutter surface.
  /// Held separately from [tabBar] because the accessory is a sibling of the
  /// bar rather than a subview of it while it is expanded, and becomes a
  /// descendant of it once the bar minimises. The descendant check below
  /// covers both without needing to know which state it is in.
  weak var accessoryContentView: UIView?

  /// Fired whenever this view lays out or its safe area changes — the two
  /// moments the chrome's real height can have moved without anybody asking
  /// it to. `SceneDelegate` uses it to re-publish the bottom inset, which is
  /// otherwise read once at install time and never again.
  var onLayoutChanged: (() -> Void)?

  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    guard let hit = super.hitTest(point, with: event) else { return nil }
    if let tabBar, hit === tabBar || hit.isDescendant(of: tabBar) { return hit }
    if let accessoryContentView,
       hit === accessoryContentView || hit.isDescendant(of: accessoryContentView) {
      return hit
    }
    return nil
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    onLayoutChanged?()
  }

  override func safeAreaInsetsDidChange() {
    super.safeAreaInsetsDidChange()
    onLayoutChanged?()
  }

  /// The first moment any of this is actually knowable.
  ///
  /// `installNativeTabBar` runs inside `scene(_:willConnectTo:options:)`, and
  /// everything it measures there is measured before the view is in a window —
  /// so the safe area is zero, and the tab bar has laid out against a size it
  /// is about to be given a different one of. Re-reporting here is what turns
  /// the install-time guess into the real number.
  override func didMoveToWindow() {
    super.didMoveToWindow()
    onLayoutChanged?()
  }
}

/// The box the mini player's Flutter surface sits in, inside `UITabAccessory`.
///
/// It exists to answer one question UIKit asks and a `FlutterView` cannot: how
/// tall is this, and how wide does it want to be?
///
/// `UITabAccessory(contentView:)` puts its content into an Auto Layout
/// hierarchy, and a `FlutterViewController`'s view has no intrinsic content
/// size at all — Flutter's whole layout model is "you tell me the constraints
/// and I fill them", which is the exact opposite of what a view being asked to
/// size itself has to do. Handing that view over directly with only a height
/// anchor on it leaves the width completely undetermined, and an ambiguous
/// layout does not throw: UIKit resolves it to something, and what it resolved
/// it to was an accessory nobody could see.
///
/// So this wrapper carries the height as a real intrinsic size and lets the
/// width come from the accessory, which is the one participant that actually
/// knows it. The Flutter view is then pinned to this view's edges, where it is
/// given a size rather than asked for one — the arrangement Flutter expects
/// everywhere else it is embedded.
final class TabAccessoryContentView: UIView {
  /// Matches `AppSizes.miniPlayerHeight` plus the card's own padding, which is
  /// what `MiniPlayer` occupies on the platforms that still draw it in Dart.
  static let contentHeight: CGFloat = 64

  override var intrinsicContentSize: CGSize {
    CGSize(width: UIView.noIntrinsicMetric, height: Self.contentHeight)
  }
}
