/// The first launch: what this is, that there is no account, and where music
/// can come from.
///
/// ## The problem this exists to fix
///
/// Until this flow existed, a stranger who opened Swayve for the first time saw
/// the launch animation and then an empty Home reading *NOTHING HERE YET*. The
/// product's entire thesis — your music, your sources, one player, and no
/// account anywhere — was invisible until somebody said it out loud, which is
/// precisely the thing a beta with real testers has to run without.
///
/// So this is deliberately not a feature tour. It is three screens: two that
/// land one idea each, and one that asks the only question the app genuinely
/// cannot answer for itself.
///
/// ## The rules it is built to
///
/// **It is written down the moment it is left, however it is left.** Skipping is
/// an answer. Backing out with the system gesture is an answer. Choosing a
/// source and then abandoning the screen it opened is an answer. An
/// introduction that comes back tomorrow because somebody chose "I'll do this
/// later" is not an introduction, it is a nag — so [markIntroSeen] runs on
/// every path out of here, including the ones nobody planned.
///
/// **It never holds the app hostage.** Skip is on screen from the first frame
/// to the last, the chooser's fourth option is "I'll do this later", and every
/// source it can open lands the person in the working app when they come back
/// out of it rather than at the start of this flow again.
///
/// **It does not know where anything is.** The three destinations — importing
/// files from this phone, pairing a computer, importing a plugin — are passed
/// in as callbacks. This feature imports nothing from `lib/app/router.dart` and
/// therefore cannot be broken by it, and the flow can be driven end to end in a
/// test with three spies and no navigator underneath it.
///
/// ## Wiring it up
///
/// One call, from wherever the launch sequence has finished:
///
/// ```dart
/// if (introNeeded(context.read<AppDatabase>())) {
///   await showIntro(
///     context,
///     onImportFromPhone: () => openImportMusic(context),
///     onConnectComputer: () => AppNavigator.openPairing(context),
///     onExplorePlugins: () => addPlugin(context),
///   );
/// }
/// ```
///
/// Each destination is a plain zero-argument callback returning a future, so
/// the closure captures the *caller's* context rather than one belonging to a
/// route that is about to be popped. That is the whole reason it takes no
/// [BuildContext] of its own: by the time a destination runs, the introduction
/// has already left the screen, and a context from inside it would be dead.
///
/// A destination left unset is not an error and not a dead end — the row still
/// works, and it leaves the introduction and lands in the app, which is the
/// same place "I'll do this later" goes.
///
/// ## The desktop half
///
/// [showDesktopIntro] is the same two thesis pages ending on one answer
/// instead of three. A computer has exactly one source — a folder on itself —
/// so [SourceChoice] would be asking a PC owner to pick between rows that do
/// not apply to them; the ending is a single "let's find your music" instead.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../app/shell/chrome_policy.dart';
import '../../core/database/app_database.dart';
import '../../core/native/chrome_bridge.dart';
import '../../core/utils/touch.dart';
import '../../core/widgets/app_button.dart';
import '../../design/design.dart';
import 'intro_pages.dart';
import 'source_choice.dart';

/// Which introduction this build shows.
///
/// Stored alongside the "seen" flag rather than folded into it, because the two
/// answer different questions. A future build that adds a whole new kind of
/// source has something to say to somebody who was introduced before it
/// existed; clearing the flag on upgrade could not tell that person apart from
/// a stranger. Raising this number is how a later introduction is offered to
/// people who have already had this one.
const int kIntroVersion = 1;

/// True when this install has never been introduced.
///
/// Two questions, both of which mean "show it": the flag was never written, or
/// it was written by an older introduction than the one this build carries.
/// The second is inert today — nothing ships a version below [kIntroVersion] —
/// and it exists now rather than later so that the upgrade path is a one-line
/// change to a constant instead of a migration.
bool introNeeded(AppDatabase database) {
  if (!database.getBoolSetting(SettingKeys.introDone)) return true;
  return database.getIntSetting(SettingKeys.introVersion) < kIntroVersion;
}

/// Writes down that the introduction has been given.
///
/// Idempotent, and called from every way out of the flow rather than from one
/// tidy exit point. The tidy version is the one that loses the answer when
/// somebody leaves by a route nobody thought of — the Android back gesture, an
/// iOS swipe, a source chosen from the chooser — and the cost of losing it is
/// the whole introduction appearing again on the next launch.
void markIntroSeen(AppDatabase database) {
  database
    ..setBoolSetting(SettingKeys.introDone, true)
    ..setIntSetting(SettingKeys.introVersion, kIntroVersion);
}

/// Somewhere the introduction can send somebody.
///
/// Deliberately takes no [BuildContext]. See the wiring note at the top of this
/// file: these run after the flow has left the screen, so the context they need
/// is the one the caller held all along, captured in the closure.
typedef IntroDestination = Future<void> Function();

/// The whole first launch, as a full-screen route.
///
/// Completes when the person leaves it, however they leave it. The future does
/// **not** wait for whatever destination they chose — pairing a computer can
/// take as long as it likes, and the caller's next step should not be behind
/// it.
///
/// [context] must be able to reach an [AppDatabase] through Provider, and must
/// still be mounted; it is the context every destination closure will use, so
/// it should be one that outlives this call.
Future<void> showIntro(
  BuildContext context, {
  IntroDestination? onConnectComputer,
  IntroDestination? onExplorePlugins,
  IntroDestination? onImportFromPhone,
}) {
  return Navigator.of(context, rootNavigator: true).push<void>(
    _introRoute(
      context,
      IntroFlow(
        onConnectComputer: onConnectComputer,
        onExplorePlugins: onExplorePlugins,
        onImportFromPhone: onImportFromPhone,
      ),
    ),
  );
}

/// The desktop ending of the same first launch — see the wiring note at the
/// top of this file.
///
/// [context] holds the same requirements [showIntro] does.
Future<void> showDesktopIntro(
  BuildContext context, {
  required IntroDestination onFindMusic,
}) {
  return Navigator.of(
    context,
    rootNavigator: true,
  ).push<void>(_introRoute(context, IntroFlow(onFindMusic: onFindMusic)));
}

/// How the introduction arrives.
///
/// A fade, and not a slide, because of what is underneath it. This route is
/// pushed as the launch animation dissolves, and the launch animation is itself
/// a fade into the app — so a page sliding in from the right at that moment
/// reads as a second, unrelated thing happening. Opaque, because it covers
/// every pixel and there is no reason to keep painting the shell behind it.
Route<void> _introRoute(BuildContext context, Widget child) {
  return ChromePolicy.tag(
    PageRouteBuilder<void>(
      transitionDuration: AppMotion.of(context, AppMotion.expressive),
      reverseTransitionDuration: AppMotion.of(context, AppMotion.standard),
      opaque: true,
      pageBuilder: (context, animation, _) => child,
      transitionsBuilder: (context, animation, _, child) => FadeTransition(
        opacity: CurvedAnimation(parent: animation, curve: AppMotion.curve),
        child: child,
      ),
    ),
    // Nobody being introduced to the app has anywhere to go yet, and four
    // destinations across the bottom of a welcome screen invite somebody to
    // leave it. This is a `PageRoute` rather than a popup, so nothing else
    // about it tells the chrome policy that — an ordinary push is the one
    // shape that deliberately leaves the tab bar alone, and without this tag
    // the introduction is exactly that.
    ChromePresentationKind.immersive,
  );
}

/// The introduction, as a widget.
///
/// Usable on its own — the flow is a `PageView`, three pages and a footer, and
/// it needs nothing but an [AppDatabase] above it — but [showIntro] (or
/// [showDesktopIntro]) is how the app should reach it, because the route it
/// wants is part of the design.
class IntroFlow extends StatefulWidget {
  const IntroFlow({
    this.onConnectComputer,
    this.onExplorePlugins,
    this.onImportFromPhone,
    this.onFindMusic,
    super.key,
  });

  /// Pairing a PC or a server on the same network. Unused on the desktop
  /// ending.
  final IntroDestination? onConnectComputer;

  /// The plugin importer: a streaming service, brought in from a link or a
  /// file. Unused on the desktop ending.
  final IntroDestination? onExplorePlugins;

  /// Taking in music files that are already on this phone. Unused on the
  /// desktop ending.
  final IntroDestination? onImportFromPhone;

  /// The desktop ending's one answer: go and look at this computer's own
  /// folders. Non-null is what tells this widget it is showing the desktop
  /// ending in place of [SourceChoice] — see [showDesktopIntro].
  final IntroDestination? onFindMusic;

  @override
  State<IntroFlow> createState() => _IntroFlowState();
}

class _IntroFlowState extends State<IntroFlow> {
  /// The widest a column of this flow is allowed to get.
  ///
  /// The same number the listening test uses, and for the same reason: this
  /// column holds type set at hero scale, and a headline needs to break into
  /// two or three words a line to read as a headline rather than as a banner.
  /// The introduction is a phone experience, but the app is one codebase and
  /// this must not look broken in a maximised desktop window.
  static const double _column = 560;

  final PageController _pages = PageController();

  /// Resolved once, on the first build, and held.
  ///
  /// Held rather than looked up each time because the answer has to be written
  /// down on the way *out*, from a subtree that is already coming apart, and
  /// reaching for a provider at that point is how a perfectly good answer turns
  /// into a thrown exception nobody sees.
  late final AppDatabase _database = context.read<AppDatabase>();

  int _index = 0;

  /// True once the answer has been written down. Not a guard against a second
  /// write, which would be harmless, but a guard against the *provider* being
  /// asked again from a subtree that is already coming apart.
  bool _seen = false;

  /// The pages, in order. The chooser is the last one rather than a screen
  /// after the flow, so that the whole introduction is one horizontal movement
  /// with one indicator under it.
  static const int _pageCount = 3;

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  void _markSeen() {
    if (_seen) return;
    _seen = true;
    markIntroSeen(_database);
  }

  /// Leaves, having written the answer down first.
  ///
  /// Everything that ends this flow goes through here, including the system
  /// back gesture — see the [PopScope] in [build].
  void _leave() {
    _markSeen();
    Navigator.of(context).pop();
  }

  /// Leaves, and then opens the source they picked.
  ///
  /// The order matters and it is the whole of what makes "back out of pairing
  /// and land in the app" work. The introduction is gone before the destination
  /// arrives, so the destination has nothing behind it but the shell — which is
  /// where somebody who changes their mind should end up, rather than back at
  /// page one of an introduction they have already read.
  void _leaveFor(IntroSource source) {
    final destination = switch (source) {
      IntroSource.thisPhone => widget.onImportFromPhone,
      IntroSource.computer => widget.onConnectComputer,
      IntroSource.plugins => widget.onExplorePlugins,
      IntroSource.later => null,
    };
    _leaveAndRun(destination);
  }

  /// Leaves, then runs whatever was chosen — or nothing, for "I'll do this
  /// later" and for a destination nobody wired up.
  ///
  /// The destination is not awaited. This flow is over the moment it pops, and
  /// the future it hands back to [showIntro]/[showDesktopIntro] says exactly
  /// that.
  void _leaveAndRun(IntroDestination? destination) {
    _leave();
    if (destination != null) unawaited(destination());
  }

  /// Goes to a page by number, from wherever the flow currently is.
  ///
  /// Every movement through this flow that is not a swipe ends up here — the
  /// Next button, the arrow keys, Return, and the bars in the footer — so
  /// there is one place that knows what a page change is and one place that
  /// knows a request for a page that does not exist is simply nothing to do.
  /// That last part is what lets the callers stay arithmetic: `_index + 1` on
  /// the final page and `_index - 1` on the first are ordinary answers here
  /// rather than errors to be guarded against at each call site.
  void _goTo(int target) {
    if (target < 0 || target >= _pageCount || target == _index) return;
    final duration = AppMotion.of(context, AppMotion.standard);
    // `animateToPage` on a zero duration is not a jump, it is an assertion
    // failure — so reduce-motion takes the other branch rather than a shorter
    // version of this one.
    if (duration == Duration.zero) {
      _pages.jumpToPage(target);
      return;
    }
    _pages.animateToPage(target, duration: duration, curve: AppMotion.curve);
  }

  void _next() => _goTo(_index + 1);

  void _previous() => _goTo(_index - 1);

  /// What Return does, which is whatever the biggest button on this page does.
  ///
  /// Apple treats the default button answering Return as a floor rather than a
  /// refinement, and a first-run flow that ignores it reads as broken rather
  /// than as minimal — but "the primary action" is not the same action on all
  /// three pages, so this has to be derived rather than fixed. It is derived
  /// from exactly what the footer and the last page already draw: while
  /// [_Footer] is showing Next, Return is Next; on the desktop ending, whose
  /// last page is a single "Let's go", Return is that button.
  ///
  /// On the phone ending's last page it is deliberately nothing. That page is
  /// [SourceChoice], four rows of which none is the default — picking one for
  /// somebody because they pressed Return would be choosing where their music
  /// lives on their behalf, and it is the one question in this flow the app
  /// cannot answer for itself.
  void _primary() {
    if (_index < _pageCount - 1) {
      _next();
      return;
    }
    if (widget.onFindMusic case final onFindMusic?) _leaveAndRun(onFindMusic);
  }

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    final breakpoint = Layout.of(context);
    final gutter = Layout.gutter(breakpoint);
    final width = math.min(MediaQuery.sizeOf(context).width, _column);

    return PopScope(
      // Back is allowed, and is a skip. Blocking the gesture would make this
      // the one screen in the app somebody cannot get out of the way they get
      // out of every other one, which is how a first launch turns into a
      // force-quit. The callback is what catches it: a pop this state did not
      // start still has to write the answer down.
      canPop: true,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _markSeen();
      },
      child: CallbackShortcuts(
        // The keyboard half of this flow, and it is here rather than on any one
        // control because there is no one control: the actions this screen
        // offers are spread across a masthead, a page and a footer, and a
        // keyboard expects to reach all of them without first pointing at
        // anything.
        //
        // Return and Escape are the pair that has to be here. This is the first
        // screen a stranger sees, and on a Mac the default button answering
        // Return and Escape backing out are not conveniences — an introduction
        // that ignores both is read as an introduction that is broken. Escape
        // is Skip rather than "go back a page" because Skip is what the corner
        // of this screen has always offered and what the system gesture already
        // does; a cancel key that only undid a page turn would be the one
        // control here that does not leave.
        //
        // The arrows are the same movement the swipe is, for the machine that
        // has no swipe. They are bound to the flow rather than to the
        // [PageView] because a `PageView` answers arrow keys only while
        // something inside it holds focus, which on the first frame of a first
        // launch is nothing at all.
        bindings: {
          const SingleActivator(LogicalKeyboardKey.enter): _primary,
          // The other Return. A full-size keyboard has two and they are not the
          // same key code; only one of them is on a laptop, which is why this
          // is easy to leave out and easy to miss.
          const SingleActivator(LogicalKeyboardKey.numpadEnter): _primary,
          const SingleActivator(LogicalKeyboardKey.escape): _leave,
          const SingleActivator(LogicalKeyboardKey.arrowLeft): _previous,
          const SingleActivator(LogicalKeyboardKey.arrowRight): _next,
        },
        // Somewhere for the key events to arrive, held from the first frame.
        // Without the autofocus the bindings above are live only once somebody
        // has clicked or tabbed into the flow, which on a screen whose whole
        // point is that nothing has happened yet means they are dead exactly
        // when they are needed.
        child: Focus(
          autofocus: true,
          child: Scaffold(
            backgroundColor: music.canvas,
            body: SafeArea(
              child: Center(
                child: SizedBox(
                  width: width,
                  height: double.infinity,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _Masthead(gutter: gutter, onSkip: _leave),
                      Expanded(
                        child: PageView(
                          controller: _pages,
                          onPageChanged: (index) =>
                              setState(() => _index = index),
                          children: [
                            IntroThesisPage(gutter: gutter, columnWidth: width),
                            IntroNoAccountPage(
                              gutter: gutter,
                              columnWidth: width,
                            ),
                            if (widget.onFindMusic case final onFindMusic?)
                              _FindMusicPage(
                                gutter: gutter,
                                columnWidth: width,
                                onContinue: () => _leaveAndRun(onFindMusic),
                              )
                            else
                              SourceChoice(
                                gutter: gutter,
                                columnWidth: width,
                                onChosen: _leaveFor,
                              ),
                          ],
                        ),
                      ),
                      _Footer(
                        gutter: gutter,
                        index: _index,
                        count: _pageCount,
                        // No forward button on the chooser: the rows are the
                        // actions there, and a "Next" beside them would be a
                        // fourth thing to press with nothing behind it.
                        onNext: _index < _pageCount - 1 ? _next : null,
                        onSelectPage: _goTo,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The desktop ending: one answer, because a computer only ever has one.
///
/// [SourceChoice] asks "where's your music?" because a phone's music could
/// genuinely be in any of three places. A computer's cannot — it is somewhere
/// on this machine, or it does not exist yet — so this page does not ask a
/// question at all. It says what happens next and offers the one button that
/// starts it, the same shape [IntroNoAccountPage] already uses for a claim
/// that needs no chooser under it.
class _FindMusicPage extends StatelessWidget {
  const _FindMusicPage({
    required this.gutter,
    required this.columnWidth,
    required this.onContinue,
  });

  final double gutter;
  final double columnWidth;
  final VoidCallback onContinue;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    return IntroPageLayout(
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
            gutter,
            AppSpace.xl,
            gutter,
            AppSpace.xl,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                "LET'S FIND\nYOUR MUSIC.",
                style: AppType.heroFor(columnWidth),
              ),
              const SizedBox(height: AppSpace.lg),
              Text(
                'Point Swayve at the folders on this computer that already '
                'hold your music, and it brings them together into one '
                'library. A phone, a plugin or another library can join it '
                'later, from Sync and Explore.',
                style: AppType.body.copyWith(color: music.textSecondary),
              ),
              const SizedBox(height: AppSpace.xl),
              AppButton(
                label: "Let's go",
                size: AppButtonSize.large,
                expand: true,
                onPressed: onContinue,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// The top of every page: a way out, and nothing else.
///
/// Skip sits alone on the right, above the content, on all three pages
/// including the chooser — where it does the same thing as "I'll do this
/// later". That duplication is on purpose. Somebody who has decided they are
/// not interested looks in the corner, not at the bottom of a list.
class _Masthead extends StatelessWidget {
  const _Masthead({required this.gutter, required this.onSkip});

  final double gutter;
  final VoidCallback onSkip;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(gutter, AppSpace.xs, gutter, AppSpace.none),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          AppButton(
            label: 'Skip',
            variant: AppButtonVariant.ghost,
            size: AppButtonSize.small,
            onPressed: onSkip,
          ),
        ],
      ),
    );
  }
}

/// The bottom of every page: where you are, and how to go on.
class _Footer extends StatelessWidget {
  const _Footer({
    required this.gutter,
    required this.index,
    required this.count,
    required this.onNext,
    required this.onSelectPage,
  });

  final double gutter;
  final int index;
  final int count;

  /// Null on the last page.
  final VoidCallback? onNext;

  /// Goes to a page by number — what the bars do where there is a pointer to
  /// aim one with. See [_PageBars].
  final ValueChanged<int> onSelectPage;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(gutter, AppSpace.sm, gutter, AppSpace.md),
      child: ConstrainedBox(
        // Holds the row's height steady when the button goes, so the pages do
        // not shuffle upwards on the way to the last one.
        constraints: const BoxConstraints(minHeight: AppSizes.minTouchTarget),
        child: Row(
          children: [
            _PageBars(index: index, count: count, onSelect: onSelectPage),
            const Spacer(),
            if (onNext != null)
              AppButton(
                label: 'Next',
                size: AppButtonSize.small,
                onPressed: onNext,
              ),
          ],
        ),
      ),
    );
  }
}

/// Where you are in the introduction — and, where there is something to aim
/// with, how to get there.
///
/// A row of short bars rather than dots, and the shape is not arbitrary: the
/// Swayve mark is a four-bar level meter, so the product already has an idiom
/// for "a small row of bars, one of them the live one". It reads as the page
/// indicator everybody expects — same place, same size, same behaviour — while
/// being the one the mark would have drawn.
///
/// **On a phone they stay what they were: status, and nothing to press.** The
/// original reason has not stopped being true. Three bars three points tall are
/// too small a thing to aim a thumb at, the two ways forward are already on the
/// screen — the swipe and the button — and a target that small next to the
/// bottom edge of a phone is one somebody hits by accident far more often than
/// on purpose. They are announced instead, as one node saying how far through
/// the flow this is, so anything driving the app by voice or by switch still
/// knows how long it is.
///
/// **Everywhere else they are controls.** A pointer lands where it is pointed
/// and a keyboard does not need a target at all, so the reason above simply
/// does not apply to a window on a desk — and there the indicator is the only
/// thing on screen that says how many pages there are and which one this is.
/// Anything that tells you where you are should also take you there; leaving it
/// as decoration on a machine with Tab on the keyboard is the sort of thing
/// that makes an app feel like a phone app someone stretched. Each bar is its
/// own button, reachable by Tab, activated by Return or Space, and it says
/// which page it goes to rather than being three anonymous ticks.
class _PageBars extends StatelessWidget {
  const _PageBars({
    required this.index,
    required this.count,
    required this.onSelect,
  });

  final int index;
  final int count;

  /// Goes to a page by number. Not called on a phone, where the bars are not
  /// controls at all — see the note above.
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final row = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var page = 0; page < count; page++) ...[
          if (page > 0) const SizedBox(width: AppSpace.xxs),
          if (AppTouch.isPhone)
            _Bar(live: page == index)
          else
            _PageBarButton(
              // Keyed so a test can name the bar it means. Finding these by
              // `find.byType(FocusableActionDetector)` and an index was how it
              // was done first, and it broke the day `AppButton` became
              // focusable and put two more of them on the same screen -- an
              // index into every focusable in the tree is a finder that any
              // unrelated widget can invalidate.
              key: introPageBarKey(page),
              page: page,
              count: count,
              live: page == index,
              onPressed: () => onSelect(page),
            ),
        ],
      ],
    );

    if (!AppTouch.isPhone) return row;

    // The phone's reading of the row: one thing, said once. Each bar carries no
    // node of its own here, so without this the indicator would be silent.
    return Semantics(
      label: 'Page ${index + 1} of $count',
      excludeSemantics: true,
      child: row,
    );
  }
}

/// One bar, drawn.
///
/// Split out from [_PageBars] because the phone and the desktop now build
/// different things around the same mark, and the mark itself should not be
/// written down twice — a page indicator that drifted into two sizes depending
/// on which branch drew it would be a strange bug to chase.
class _Bar extends StatelessWidget {
  const _Bar({required this.live, this.highlighted = false});

  /// The page this bar stands for is the one showing.
  final bool live;

  /// The pointer is over it. Only ever true where there is a pointer.
  final bool highlighted;

  /// The live bar is wider as well as brighter, because "brighter" alone is
  /// colour carrying state on its own — which the accessibility rules in
  /// `PRODUCT.md` rule out.
  static const double restingWidth = 14;
  static const double liveWidth = 28;
  static const double height = 3;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    return AnimatedContainer(
      duration: AppMotion.of(context, AppMotion.fast),
      curve: AppMotion.curve,
      width: live ? liveWidth : restingWidth,
      height: height,
      decoration: BoxDecoration(
        color: live
            ? music.accent
            : (highlighted ? music.textSecondary : music.dividerStrong),
        borderRadius: AppRadii.allPill,
      ),
    );
  }
}

/// One bar, as a control.
///
/// Three things a bar on its own is not, and all three are the point of it
/// being a separate widget:
///
/// * **A target.** The mark is three points tall, which is nothing to click.
///   The box around it is the full height the footer row already reserves, so
///   the thing you can hit is [AppSizes.minTouchTarget] tall while the thing
///   you can see is unchanged — and because the footer was already holding that
///   height open for the Next button, nothing moves.
/// * **Visibly focusable.** Focus that cannot be seen is the same as no focus
///   for the person using it, and a ring is what macOS's Full Keyboard Access
///   and every screen reader's caret expect to find. It is drawn around the
///   bar rather than by inflating it, so a bar the keyboard has reached is in
///   the same place as one it has not.
/// * **Answering its own keys.** The Return and Space bindings here are nearer
///   to the focused node than the flow's own Return binding is, which is what
///   stops Return on a focused bar going to the page *after* the one the person
///   was pointing at. Shortcuts resolve from the focus upwards, so "nearer"
///   is the whole mechanism.
/// Names one of the page bars, for tests. Zero-based, matching [_PageBarButton.page].
@visibleForTesting
Key introPageBarKey(int page) => ValueKey('intro-page-bar-$page');

class _PageBarButton extends StatefulWidget {
  const _PageBarButton({
    required this.page,
    required this.count,
    required this.live,
    required this.onPressed,
    super.key,
  });

  final int page;
  final int count;
  final bool live;
  final VoidCallback onPressed;

  @override
  State<_PageBarButton> createState() => _PageBarButtonState();
}

class _PageBarButtonState extends State<_PageBarButton> {
  bool _hovered = false;
  bool _focused = false;

  /// How far the focus ring stands off the mark it is drawn around.
  static const double _ringPadding = AppSpace.xxs;
  static const double _ringHeight = 14;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    return Semantics(
      button: true,
      selected: widget.live,
      label: 'Page ${widget.page + 1} of ${widget.count}',
      // Everything the node underneath would have said, said here instead.
      // Excluding the children is what stops a screen reader reading three
      // anonymous boxes out alongside the three buttons, but it also drops the
      // gesture detector's tap action and the focus node's own flags, and the
      // node left behind would be a button that announces itself and cannot be
      // pressed — the exact trap `_SearchButton` in `desktop_top_bar.dart`
      // records falling into. So the tap and the focus come back explicitly.
      onTap: widget.onPressed,
      focusable: true,
      focused: _focused,
      excludeSemantics: true,
      child: FocusableActionDetector(
        mouseCursor: SystemMouseCursors.click,
        onShowHoverHighlight: (hovered) => setState(() => _hovered = hovered),
        onShowFocusHighlight: (focused) => setState(() => _focused = focused),
        shortcuts: const <ShortcutActivator, Intent>{
          SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.numpadEnter): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
        },
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              widget.onPressed();
              return null;
            },
          ),
        },
        child: GestureDetector(
          // Opaque, or the only thing that can be clicked is the three points
          // of the mark itself and the box around it is decoration.
          behavior: HitTestBehavior.opaque,
          onTap: widget.onPressed,
          child: SizedBox(
            height: AppSizes.minTouchTarget,
            width: widget.live ? _Bar.liveWidth : _Bar.restingWidth,
            child: Center(
              child: Stack(
                clipBehavior: Clip.none,
                alignment: Alignment.center,
                children: [
                  // Outside the layout, so reaching a bar with the keyboard
                  // does not shove its neighbours along the row.
                  if (_focused)
                    Positioned(
                      left: -_ringPadding,
                      right: -_ringPadding,
                      child: Container(
                        height: _ringHeight,
                        decoration: BoxDecoration(
                          border: Border.all(color: music.accent),
                          borderRadius: AppRadii.allPill,
                        ),
                      ),
                    ),
                  _Bar(live: widget.live, highlighted: _hovered),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
