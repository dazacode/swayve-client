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
import 'package:provider/provider.dart';

import '../../app/shell/chrome_policy.dart';
import '../../core/database/app_database.dart';
import '../../core/native/chrome_bridge.dart';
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

  void _next() {
    final duration = AppMotion.of(context, AppMotion.standard);
    final target = _index + 1;
    if (target >= _pageCount) return;
    // `animateToPage` on a zero duration is not a jump, it is an assertion
    // failure — so reduce-motion takes the other branch rather than a shorter
    // version of this one.
    if (duration == Duration.zero) {
      _pages.jumpToPage(target);
      return;
    }
    _pages.animateToPage(target, duration: duration, curve: AppMotion.curve);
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
                      onPageChanged: (index) => setState(() => _index = index),
                      children: [
                        IntroThesisPage(gutter: gutter, columnWidth: width),
                        IntroNoAccountPage(gutter: gutter, columnWidth: width),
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
                  ),
                ],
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
  });

  final double gutter;
  final int index;
  final int count;

  /// Null on the last page.
  final VoidCallback? onNext;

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
            _PageBars(index: index, count: count),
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

/// Where you are in the introduction.
///
/// A row of short bars rather than dots, and the shape is not arbitrary: the
/// Swayve mark is a four-bar level meter, so the product already has an idiom
/// for "a small row of bars, one of them the live one". It reads as the page
/// indicator everybody expects — same place, same size, same behaviour — while
/// being the one the mark would have drawn.
///
/// Not tappable. Three bars are too small a target to aim at, and the two
/// things they would offer are already on screen: the swipe and the button.
/// They are announced instead, so anything driving this by voice or by switch
/// still knows how long the flow is.
class _PageBars extends StatelessWidget {
  const _PageBars({required this.index, required this.count});

  final int index;
  final int count;

  /// The live bar is wider as well as brighter, because "brighter" alone is
  /// colour carrying state on its own — which the accessibility rules in
  /// `PRODUCT.md` rule out.
  static const double _restingWidth = 14;
  static const double _liveWidth = 28;
  static const double _height = 3;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    return Semantics(
      label: 'Page ${index + 1} of $count',
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var page = 0; page < count; page++) ...[
            if (page > 0) const SizedBox(width: AppSpace.xxs),
            AnimatedContainer(
              duration: AppMotion.of(context, AppMotion.fast),
              curve: AppMotion.curve,
              width: page == index ? _liveWidth : _restingWidth,
              height: _height,
              decoration: BoxDecoration(
                color: page == index ? music.accent : music.dividerStrong,
                borderRadius: AppRadii.allPill,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
