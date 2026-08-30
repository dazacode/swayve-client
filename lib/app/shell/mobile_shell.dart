import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/diagnostics/log.dart';
import '../../core/diagnostics/log_event.dart';
import '../../core/native/chrome_bridge.dart';
import '../../core/native/native_tab_bar_bridge.dart';
import '../../core/utils/haptics.dart';
import '../../core/utils/touch.dart';
import '../../design/design.dart';
import '../../features/explore/explore_screen.dart';
import '../../features/home/home_screen.dart';
import '../../features/library/library_screen.dart';
import '../../features/player/mini_player.dart';
import '../../features/settings/settings_screen.dart';
import '../../mobile/mobile_controller.dart';
import '../router.dart';
import '../theme/platform.dart';
import 'chrome_policy.dart';
import 'nav_destination.dart';

/// Phone layout: four tabs, a floating player card above the tab bar, and sync
/// tucked away behind the home screen's status chip.
///
/// The rule that shapes it — the same one the desktop shell follows — is that
/// **the chrome never moves**. Opening an album or an artist routes *inside*
/// the current tab, so the player and the tabs stay where they are. That is
/// what each tab owning its own [Navigator] buys: pushing onto the root
/// navigator instead would cover the whole screen and take the player with it,
/// which is exactly what a music app must not do. You should be able to walk
/// the whole library with a song playing and never lose sight of it.
///
/// Only the deliberately modal screens — Now Playing, pairing — go to the root
/// navigator, because covering everything is the point of those.
///
/// Settings is now one of the four rather than a push from a glyph in the
/// corner of Home; the reasoning for that lives beside [mobileDestinations],
/// which is also where the ordering that keeps `ShellNavigation`'s index
/// constants correct is written down.
class MobileShell extends StatefulWidget {
  const MobileShell({super.key});

  @override
  State<MobileShell> createState() => _MobileShellState();
}

class _MobileShellState extends State<MobileShell>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  int _index = 0;

  /// Fades a tab in when it becomes the visible one. Rests at 1, which is free
  /// — `FadeTransition` skips its layer entirely at full opacity — so this
  /// costs nothing except during the [_tabFade] it is running. See
  /// [_fadesBetweenTabs] for why it only runs on Android.
  ///
  /// Built in [initState] rather than lazily in the field, even though Apple
  /// never touches it. A `late` initialiser would first run inside [dispose],
  /// where creating a ticker means an inherited-widget lookup from an element
  /// that is already defunct — an assertion failure in every debug build on
  /// iOS, in exchange for saving an unstarted controller on the one platform
  /// that would not use it.
  late final AnimationController _arrival;

  /// In the order [mobileDestinations] presents them, which is the contract
  /// between this list and the tab bar.
  static const _pages = <Widget>[
    HomeScreen(),
    LibraryScreen(),
    // Explore, not Search. The desktop keeps `SearchScreen` as its own
    // destination — one computer, one library, one set of results — while the
    // phone's third tab is the wider question that search is only part of:
    // which libraries this player can reach at all, and what is on them.
    ExploreScreen(),
    // `embedded` exactly as [DesktopShell] passes it, and for the same two
    // reasons: the flag drops the screen's own `Scaffold`, which here would be
    // a second one inside this one, and its back button, which a tab root has
    // nothing to point at — it *is* the bottom of its stack. Settings pushed
    // from Home still passes `embedded: false` and still gets both, because
    // that copy really does have somewhere to go back to.
    SettingsScreen(embedded: true),
  ];

  late final List<GlobalKey<NavigatorState>> _navigatorKeys = [
    for (var i = 0; i < _pages.length; i++) GlobalKey<NavigatorState>(),
  ];

  /// One per tab, and they cannot be shared: `Navigator` asserts that an
  /// observer handed to it is not already serving another one. Built once
  /// here rather than in `build`, which runs on every tab change.
  late final List<ChromeRouteObserver> _chromeObservers = [
    for (var i = 0; i < _pages.length; i++) ChromeRouteObserver(),
  ];

  /// Whether iOS 26's real `UITabBarController` shell is actually running
  /// underneath this widget right now — not just "the OS is new enough to
  /// support it", but that `SceneDelegate.installNativeTabBar` actually ran
  /// and stood up its channel.
  ///
  /// Starts `false` deliberately: that is the safe default while
  /// [NativeTabBarBridge.isActive] hasn't resolved yet, and it renders the
  /// first frame exactly as every build before this one did — the Dart tab
  /// bar and mini player both visible. See [build] for what flips once this
  /// becomes `true`.
  bool _nativeShellActive = false;

  /// The controller whose pending-download count the native tab bar's Library
  /// badge is following, and the last count actually sent to it.
  ///
  /// Held rather than read at each use because this is a subscription that has
  /// to be taken down again in [dispose], and because it is the only way to
  /// tell a genuine change of controller from a rebuild. The count is
  /// remembered for a plainer reason: `MobileController` notifies for every
  /// step of a sync, and a channel call per notification to say "still three"
  /// is traffic that buys nothing.
  MobileController? _mobile;
  int? _relayedPending;

  @override
  void initState() {
    super.initState();
    // Asked, not waited for — see [NativeTabBarBridge.isActive]'s own doc
    // comment for why a query started here, this late, cannot lose the race
    // that a native push arriving earlier could have. Not awaited: nothing
    // before the first frame should block on it, and the safe `false`
    // default already covers that frame.
    //
    // The `try`/`catchError` pair below are diagnostic-only — [isActive]
    // already swallows its own failures and resolves `false` — but this is
    // fire-and-forget code running moments after `MobileShell` first mounts,
    // exactly the window a real device is known to go blank in with no
    // crash log yet retrievable, so an otherwise-invisible failure here logs
    // itself instead of silently becoming "false" without a scrap of
    // evidence.
    try {
      unawaited(
        NativeTabBarBridge.isActive()
            .then((active) {
              if (mounted) setState(() => _nativeShellActive = active);
            })
            .catchError((Object error, StackTrace stack) {
              Log.error(
                LogSubsystem.ui,
                'NativeTabBarBridge.isActive query failed',
                error: error,
                stack: stack,
              );
            }),
      );
    } catch (error, stack) {
      Log.error(
        LogSubsystem.ui,
        'NativeTabBarBridge.isActive threw synchronously',
        error: error,
        stack: stack,
      );
    }
    _arrival = AnimationController(vsync: this, duration: _tabFade, value: 1);
    // The tab bar draws [mobileDestinations] and this list answers for it, so
    // the two lengths are a contract rather than a coincidence. A destination
    // added without a page is a RangeError on first tap; a page added without a
    // destination is a screen nobody can reach and nothing at all to see.
    assert(
      _pages.length == mobileDestinations.length,
      'Every mobile destination needs a page behind it.',
    );
    WidgetsBinding.instance.addObserver(this);
    // Lets Now Playing — which is presented over this whole shell — send
    // someone to an album inside it.
    ShellNavigation.register(this, () => _navigatorKeys[_index].currentState);
    // And lets a screen inside one tab send somebody to another, which is the
    // only honest way to say "go to your library" from the sync screen.
    ShellNavigation.registerTabs(this, _goToTab);
    // iOS 26's native tab bar (see `SceneDelegate.swift`) forwards a tap on
    // its own row here. `_showTab` rather than `_select`: the native bar
    // already gave its own system haptic for the tap that triggered this,
    // and `_select` exists to answer a *Dart* tab-bar tap, which this is
    // not.
    NativeTabBarBridge.register(this, _showTab);
    // The four tabs now exist, so the bar that navigates them may appear. It
    // has been held off since `main` — see `ChromeBridge.holdForBoot` for what
    // it was covering up until this moment.
    ChromeBridge.shellMounted(this);
    // Forces native's own highlighted item back in line with this instance's
    // actual starting tab (always 0 — see `_index`'s own field). This is not
    // redundant with `_showTab`'s own call to `setSelectedIndex`: this shell
    // may not be the first one. `MobileShell` is confirmed to remount once,
    // moments after the first-launch introduction hands off (see
    // `ShellNavigation`'s own doc comments) — and if the outgoing instance's
    // native tab bar was ever moved off tab 0 before that remount (a native
    // placeholder tapped while the introduction was covering the shell,
    // still registered and listening underneath it), nothing else would ever
    // tell native to move its highlight back to 0 for the replacement
    // instance that starts there. Cheap and always correct to send even when
    // nothing was ever out of sync: native just reassigns the same item to
    // itself.
    //
    // `try` here for the same diagnostic reason as the `isActive` query
    // above: [setSelectedIndex] already swallows its own failures
    // internally, so this can only ever catch a failure this method itself
    // doesn't yet know about — and this call sits in the same suspect window
    // of `initState`.
    try {
      NativeTabBarBridge.setSelectedIndex(_index);
    } catch (error, stack) {
      Log.error(
        LogSubsystem.ui,
        'NativeTabBarBridge.setSelectedIndex threw synchronously',
        error: error,
        stack: stack,
      );
    }
    // `identityHashCode` here is what makes two log lines fifteen seconds
    // apart provably the same (or a different) shell instance — plain
    // "MobileShell registered" twice tells you it happened twice, not
    // whether the second one replaced the first mid-flow.
    //
    // `Log.info` rather than `Log.debug`: `Log.debug` is a silent no-op
    // unless `Log.verbose` is turned on, which it is not by default — so a
    // Diagnostics report taken by someone who never flipped that on could
    // never actually show whether this shell had registered at all. That
    // gap is exactly what made a real "the shell never registered" failure
    // indistinguishable from "not enough evidence to tell" the first time
    // this was diagnosed from a device.
    Log.info(
      LogSubsystem.ui,
      'MobileShell registered its navigator resolver',
      data: {'instance': identityHashCode(this)},
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Subscribed to directly rather than read through `context.select` in
    // [build], because the thing that has to change is not in the widget tree:
    // once iOS 26's native shell is active this widget draws no tab bar at
    // all, so no rebuild would ever be scheduled by the count moving, and the
    // one frame that did rebuild would be the wrong place to make a platform
    // call from anyway.
    final mobile = context.read<MobileController>();
    if (identical(mobile, _mobile)) return;
    _mobile?.removeListener(_pendingChanged);
    _mobile = mobile;
    mobile.addListener(_pendingChanged);
    _pendingChanged();
  }

  /// Keeps the native Library tab badged with however many songs are still on
  /// their way — the one thing [_Badge] draws on the Dart bar that the native
  /// bar would otherwise simply drop.
  ///
  /// Formatted through [_badgeText] rather than sent as a number so both bars
  /// round off at the same place; see that function and
  /// [NativeTabBarBridge.setBadge]. Harmless everywhere there is no native bar
  /// listening, which is every platform but iOS 26.
  void _pendingChanged() {
    final count = _mobile?.pendingCount ?? 0;
    if (count == _relayedPending) return;
    _relayedPending = count;
    NativeTabBarBridge.setBadge(
      ShellNavigation.libraryTab,
      count > 0 ? _badgeText(count) : null,
    );
  }

  /// Shows a tab, from outside the tab bar.
  ///
  /// The tab is returned to its root on the way, because arriving somewhere by
  /// being sent should look the same as arriving there by tapping — and the tab
  /// may well be several screens deep from something done half an hour ago.
  ///
  /// No haptic here, unlike [_select]: nobody's thumb is on the glass. A buzz
  /// that answers a tap is confirmation; a buzz that answers a redirect the
  /// app decided on by itself is the phone talking to nobody.
  void _goToTab(int index) {
    if (index < 0 || index >= _pages.length || !mounted) return;
    _navigatorKeys[index].currentState?.popUntil((route) => route.isFirst);
    if (index != _index) _showTab(index);
  }

  @override
  void dispose() {
    // `Log.info` for the same reason the matching call in [initState] is —
    // see that comment.
    Log.info(
      LogSubsystem.ui,
      'MobileShell unregistered its navigator resolver',
      data: {'instance': identityHashCode(this)},
    );
    ShellNavigation.unregister(this);
    ShellNavigation.unregisterTabs(this);
    NativeTabBarBridge.unregister(this);
    // Take the bar back with the shell it belongs to. Whatever replaces this
    // — the introduction remounting it, a rebuild of the root — will release
    // it again from its own `initState`.
    ChromeBridge.shellDisposed(this);
    _mobile?.removeListener(_pendingChanged);
    WidgetsBinding.instance.removeObserver(this);
    _arrival.dispose();
    super.dispose();
  }

  /// Swaps the visible tab and, on Android, fades the new one in.
  void _showTab(int next) {
    setState(() => _index = next);
    // Keeps iOS 26's native `UITabBar` highlight in sync whenever Flutter
    // changes tab on its own — a Dart tab-bar tap, or a
    // `ShellNavigation.goToTab` call from elsewhere. Harmless, not a loop,
    // when this call itself originated from the native bar, and the loop is
    // broken twice over. Native's `setSelectedIndex` returns early unless the
    // index actually differs from the one already selected; and UIKit does
    // not call `UITabBarControllerDelegate.tabBarController(_:didSelect:)`
    // for a selection made in code rather than by a tap. See
    // `NativeTabBarBridge.swift` for the native half.
    //
    // (It used to say the handler assigned `UITabBar.selectedItem` directly.
    // It did, and that is precisely what threw
    // `NSInternalInconsistencyException` on a real device's first launch —
    // it now goes through `UITabBarController.selectedIndex`, the only
    // supported way. The conclusion survived the fix; the reason did not.)
    NativeTabBarBridge.setSelectedIndex(next);
    if (!_fadesBetweenTabs) return;
    // Read through [AppMotion.of] rather than trusting the controller's own
    // duration, because "reduce motion" can be turned on while the app is
    // running. Zero is handled by hand rather than handed to `forward`: an
    // `AnimationController` with a zero duration still schedules a tick, and
    // a one-frame flash at opacity 0 is exactly the flicker the setting exists
    // to remove.
    final duration = AppMotion.of(context, _tabFade);
    if (duration == Duration.zero) {
      _arrival.value = 1;
      return;
    }
    _arrival
      ..duration = duration
      ..forward(from: 0);
  }

  void _select(int next) {
    // The tab bar is the one control on the phone that is pressed without
    // being looked at — a thumb finds the bottom edge by feel — so it answers
    // by feel. `toggle` rather than `tap`: this is a selection moving between
    // fixed choices, which is what `selectionClick` is for, and it keeps the
    // transport taps in the player above distinguishable from navigation.
    Haptics.toggle();
    if (next == _index) {
      // Tapping the tab you are already on returns it to its root. Standard
      // behaviour everywhere, and the only way back out of a deep stack
      // without walking every screen in reverse.
      _navigatorKeys[next].currentState?.popUntil((route) => route.isFirst);
      return;
    }
    _showTab(next);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // "Open the app and new music is there" — re-check the computer whenever
    // the app comes back to the foreground.
    if (state != AppLifecycleState.resumed) return;
    final mobile = context.read<MobileController>();
    if (!mobile.isPaired || mobile.isBusy) return;
    mobile.refresh(autoDownload: mobile.autoSync);
  }

  @override
  Widget build(BuildContext context) {
    Widget body = IndexedStack(
      index: _index,
      children: [
        for (var i = 0; i < _pages.length; i++)
          // Android's back gesture reaches the root navigator, which only
          // knows about the shell — so without this, back would close the
          // app while an album was open inside a tab. `enabled` is what
          // stops the two tabs nobody is looking at from answering.
          NavigatorPopHandler(
            enabled: i == _index,
            onPopWithResult: (_) => _navigatorKeys[i].currentState?.maybePop(),
            child: Navigator(
              key: _navigatorKeys[i],
              // Tells iOS 26's native tab bar about the pages pushed *inside*
              // this tab — which is where the album and artist posters live,
              // and they are the only in-tab pushes that ask the chrome for
              // anything. One observer per navigator, because `Navigator`
              // asserts that an observer is not already serving another; see
              // `chrome_policy.dart`.
              observers: [_chromeObservers[i]],
              // Zero, and it stays zero, but not for the reason it looks like.
              //
              // This builder only ever produces a tab's *root* page — it
              // ignores `settings` and returns `_pages[i]` whatever is asked
              // for — and a navigator's first route is pushed already
              // complete, so neither duration has ever been able to run. They
              // are a statement of intent about a transition that does not
              // exist. What actually changes tab is the [IndexedStack] above,
              // and that is where the ease belongs; see [_fadesBetweenTabs].
              //
              // Left at zero rather than deleted because a non-zero value here
              // would be a promise the next reader would spend an afternoon
              // trying to see on a device.
              onGenerateRoute: (settings) => PageRouteBuilder<void>(
                settings: settings,
                transitionDuration: Duration.zero,
                reverseTransitionDuration: Duration.zero,
                pageBuilder: (_, _, _) => _pages[i],
              ),
            ),
          ),
      ],
    );
    if (_fadesBetweenTabs) {
      body = FadeTransition(opacity: _arrival, child: body);
    }

    return Scaffold(
      backgroundColor: context.music.canvas,
      // `extendBody`, reversing the decision that stood here.
      //
      // What that decision said was true of the layout it described: the
      // chrome was opaque, so letting pages run underneath it would only have
      // hidden a strip of every list behind a solid bar, and the Scaffold
      // subtracting the chrome from the body was the honest arrangement.
      //
      // What changed is the chrome. On a phone this block is 150-160pt —
      // roughly a fifth of the viewport — permanently subtracted from every
      // screen before a single row is drawn, and no amount of shrinking makes
      // a fifth of the screen free. The fix is not to make it smaller, it is
      // to stop it *costing* anything: content now scrolls beneath it, the
      // tab bar is translucent on Apple so you can see it doing so, and the
      // last row of a list passes under the bar instead of stopping short of
      // it. See `_TabBar` for why Android is treated differently.
      //
      // The inset the pages still need has not gone away; it has moved. With
      // `extendBody` the Scaffold publishes the measured height of this whole
      // block — mini player, tab bar, home indicator, whatever the block
      // happens to be this frame — into the body's own `MediaQuery` as
      // `padding.bottom`. `listBottomPadding` already reads exactly that, and
      // `SafeArea(bottom: true)` already honours it, so every screen picks the
      // new number up without being edited and without this shell inventing an
      // InheritedWidget nobody would remember to read. The one thing that
      // *is* now wrong lives in the callers: a screen passing
      // `extra: AppSizes.miniPlayerHeight` is adding the player a second time,
      // on top of a measurement that already includes it.
      extendBody: true,
      body: body,
      // The player sits directly above the tabs, inside the same slot, so the
      // Scaffold treats the whole block as one piece of chrome — one measured
      // height, published once, in the note above.
      //
      // The left/right safe-area inset used to be taken here, for the block as
      // a whole, on the argument that the card and the tab bar should measure
      // their gutters from the same edge. The gutter argument survives; taking
      // it here does not. An inset applied to the block moves the tab bar's
      // *background* inboard too, and with `extendBody` that leaves a strip of
      // scrolling list either side of the bar in landscape on a notched phone
      // — content passing through what is supposed to be furniture. So the
      // card keeps its inset here and the bar takes its own, inside its
      // decoration, where it insets the labels without shortening the surface
      // they stand on. Both still measure from the same edge; only the paint
      // reaches past it.
      //
      // Bottom stays untouched at this level: `_TabBar`'s own
      // `SafeArea(top: false)` reserves the home-indicator strip, and it is
      // the last thing in the column, which is the only place that strip can
      // honestly be reserved.
      //
      // `null` once iOS 26's native shell is actually active
      // (`_nativeShellActive`): native now owns both the tab bar (Wave 1) and
      // the mini player (Wave 2's `bottomAccessory`), so drawing this Dart
      // pair on top would be a second, redundant navigation system stacked
      // under the first, which is exactly what this wave exists to stop.
      // With no `bottomNavigationBar` child, standard `UIKit` containment —
      // the same ordinary mechanism that already made a single-tab-wrapped
      // `FlutterViewController` report a sane `safeAreaInsets.bottom` before
      // any of this native-shell work started — is what the body's own
      // `MediaQuery.padding.bottom` (and therefore `listBottomPadding`) picks
      // up instead: `Scaffold`'s `extendBody` layout takes
      // `max(rawSafeAreaBottom, bottomWidgetsHeight)`, and with no
      // `bottomNavigationBar` child `bottomWidgetsHeight` is `0`, so the raw
      // number UIKit reports for the real tab bar + accessory passes straight
      // through unmodified.
      bottomNavigationBar: _nativeShellActive
          ? null
          : Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SafeArea(top: false, bottom: false, child: MiniPlayer()),
                _TabBar(index: _index, onSelect: _select),
              ],
            ),
    );
  }
}

/// Icon size in the tab bar. A step above the theme's 20: at the bottom of a
/// phone the glyph is doing most of the work and the label is confirming it.
const double _tabIconSize = 23;

/// How long a tab takes to arrive. Under Material's own fade-through, and
/// deliberately: this is navigation between four peers, not a reveal.
const Duration _tabFade = Duration(milliseconds: 120);

/// Whether changing tab should fade rather than cut.
///
/// Android only. Material's fade-through is the platform's way of saying "you
/// are somewhere else now" between peer destinations, and a hard cut there
/// reads as a screenshot being swapped. Apple's tab controller has never
/// animated and an iPhone user reads a fade between tabs as lag, so iOS keeps
/// the cut it already had. Off on a desktop preview for the same reason
/// [AppTouch] gates on the device: motion is behaviour, and the override that
/// forces a mobile role onto a Windows machine is for looking at styling.
///
/// The fade is one opacity layer over the body for [_tabFade] and nothing at
/// rest, which is what makes it affordable over four live screens; a true
/// cross-fade would mean painting the outgoing tab as well, and an
/// [IndexedStack] paints one child by design.
bool get _fadesBetweenTabs => AppTouch.isPhone && !AppPlatform.isAppleDevice;

/// The tab bar.
///
/// Two treatments, and the split is not cosmetic.
///
/// **Apple.** A [BackdropFilter] under a partly transparent surface, so the
/// list you were reading stays visible, blurred, behind the labels. This
/// reverses the note that used to stand here — "there is no blur and there is
/// not meant to be", on the grounds that labels over passing album artwork sit
/// on whatever colour happens to be underneath. That objection is real and is
/// answered rather than ignored: the fill is still [MusicTheme.playerSurface],
/// still opaque enough (see [GlassSurface]'s `nav` tier) to hold the label
/// contrast on its own, and the blur is what stops the artwork behind it from
/// contributing any edge for the type to compete with. What the old note got
/// wrong is that it was arguing against translucency while the bar was also
/// stealing a fixed strip of every screen; translucency was the only thing
/// that made giving the strip back possible.
///
/// Which Apple material is not a free choice — see [AppPlatform.material].
/// [AppleMaterial.frostedBlur] is the flat translucency of iOS 18 and earlier;
/// [AppleMaterial.liquidGlass] is iOS 26's, which is the same blur pushed
/// further, saturated so colour survives the blur, thinner in fill, and lit
/// along its leading edge. Running either on the other's OS looks wrong in
/// opposite directions, so this asks rather than picks — [GlassSurface] is
/// what actually decides between them now.
///
/// **Android.** Opaque [MusicTheme.playerSurface] and a hairline: exactly what
/// stood here before, kept deliberately. Blurred chrome is an Apple idiom, and
/// a Material app whose navigation bar is frosted glass reads as an iOS port
/// wearing the wrong icons. Material separates a navigation bar from content
/// by surface value, which is what this already does, and the surface stays
/// [MusicTheme.playerSurface] rather than the accent because the bar is the
/// quiet half of this block — the player card above it is the coloured one,
/// and two saturated surfaces would leave the phone with no chrome at all.
class _TabBar extends StatelessWidget {
  const _TabBar({required this.index, required this.onSelect});

  final int index;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final pending = context.select<MobileController, int>(
      (controller) => controller.pendingCount,
    );

    // `SafeArea` here rather than around the whole bar: it insets the labels
    // and reserves the home-indicator strip, while the decoration outside it
    // keeps running to the physical edge. See the note in the shell's
    // `bottomNavigationBar` for why that distinction started mattering.
    //
    // Each tab clears [AppTouch.minTarget] in both directions without needing
    // a constraint to say so, and it is worth writing the arithmetic down
    // because only one half of it is obvious. Vertically:
    // [AppSizes.tabBarHeight] is 56, against a floor of 48. Horizontally: four
    // `Expanded` tabs across the narrowest phone anyone runs this on — 320pt —
    // is 80pt each, and a fifth destination would still leave 64.
    final Widget row = SafeArea(
      top: false,
      child: SizedBox(
        height: AppSizes.tabBarHeight,
        child: Row(
          children: [
            for (var i = 0; i < mobileDestinations.length; i++)
              Expanded(
                child: _Tab(
                  destination: i == ShellNavigation.libraryTab
                      ? mobileDestinations[i].withBadge(pending)
                      : mobileDestinations[i],
                  selected: i == index,
                  onTap: () => onSelect(i),
                ),
              ),
          ],
        ),
      ),
    );

    // The material itself — sigma, fill, saturation, the Liquid-Glass-vs-
    // frosted-blur-vs-opaque split — lives in `GlassSurface` now, shared with
    // whatever else in the product wants the same treatment. `nav` keeps this
    // bar's own numbers unchanged.
    return GlassSurface(
      tier: GlassTier.nav,
      border: true,
      child: row,
    );
  }
}

/// The ripple, on Android only.
///
/// The theme sets `NoSplash.splashFactory` and paints both splash and
/// highlight transparent, for a reason that is correct about a dense desktop
/// track table and wrong about a phone's navigation bar — so these three are
/// stated locally rather than by turning the global setting off. The tint is
/// the accent because the selected tab is already the accent: the ripple is
/// the tab arriving at the colour it is about to hold.
const double _rippleInk = 0.14;
const double _pressInk = 0.06;

class _Tab extends StatelessWidget {
  const _Tab({
    required this.destination,
    required this.selected,
    required this.onTap,
  });

  final NavDestination destination;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    final color = selected ? music.accent : music.textSecondary;

    final content = Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Stack(
          clipBehavior: Clip.none,
          children: [
            Icon(
              selected ? destination.selectedIcon : destination.icon,
              size: _tabIconSize,
              color: color,
            ),
            if (destination.badgeCount > 0)
              Positioned(
                right: -6,
                top: -3,
                child: _Badge(count: destination.badgeCount),
              ),
          ],
        ),
        // xs rather than the xxs this held before beta feedback called the
        // block above it "too compact": the tab bar has 8-12pt of headroom
        // under its 56pt height (see the arithmetic on `_TabBar.row`), so
        // there is room to let the label breathe without the tab needing to
        // grow.
        const SizedBox(height: AppSpace.xs),
        Text(
          destination.label,
          style: AppType.caption.copyWith(
            color: color,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
          ),
        ),
      ],
    );

    return Semantics(
      button: true,
      selected: selected,
      // The badge is a number floating beside a glyph; read aloud on its own it
      // is meaningless, so it is spoken as part of the tab instead.
      label: destination.badgeCount > 0
          ? '${destination.label}, ${destination.badgeCount} to download'
          : destination.label,
      // Excluding the children collapses the icon, the badge and the label into
      // one tab — but it also drops the gesture detector's own action, so the
      // tap has to be restated here or the tab cannot be activated by
      // TalkBack or VoiceOver.
      onTap: onTap,
      excludeSemantics: true,
      child: AppTouch.usesInk
          // The `Material` is not decoration and it is not optional: `InkWell`
          // paints its splash onto the nearest `Material` ancestor and asserts
          // if there is none, and nothing above this in the phone's chrome is
          // one — the bar is a `DecoratedBox`, the shell is a `Scaffold` body
          // slot. `MaterialType.transparency` gives the ink somewhere to land
          // without painting a surface over the bar's own.
          ? Material(
              type: MaterialType.transparency,
              child: InkWell(
                onTap: onTap,
                splashFactory: InkRipple.splashFactory,
                splashColor: music.accent.withValues(alpha: _rippleInk),
                highlightColor: music.accent.withValues(alpha: _pressInk),
                child: content,
              ),
            )
          // iOS says "that press registered" by changing what it draws, not by
          // spreading a circle, and the icon and label already swap weight and
          // colour on selection. So Apple keeps the bare detector — `opaque`
          // so the gaps between glyph and label are still the tab and not a
          // hole through to the bar behind it.
          : GestureDetector(
              onTap: onTap,
              behavior: HitTestBehavior.opaque,
              child: content,
            ),
    );
  }
}

/// What a tab badge says for `count`.
///
/// The cut-off is about the bar rather than about the number: four figures on
/// a glyph at the bottom edge of a phone is not a number anybody reads, it is
/// a smear, and past a hundred the exact count has stopped being the point —
/// "a lot, still going" is the whole message. Shared with the native bar
/// through [NativeTabBarBridge.setBadge] so both round off in the same place;
/// a `UITabBarItem` badge is text, and this is the text.
String _badgeText(int count) => count > 99 ? '99+' : '$count';

/// How many songs are still on their way, on the Library tab.
class _Badge extends StatelessWidget {
  const _Badge({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: AppSpace.xxs),
      constraints: const BoxConstraints(minWidth: AppSpace.md),
      decoration: BoxDecoration(
        color: context.music.accentField,
        borderRadius: AppRadii.allPill,
      ),
      child: Text(
        _badgeText(count),
        textAlign: TextAlign.center,
        style: AppType.caption.copyWith(
          color: context.music.onAccentField,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}
