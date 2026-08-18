/// The two pages that say what Swayve is, before it asks for anything.
///
/// ## Why there are only two
///
/// Because a first launch is not a manual, and the number of ideas somebody
/// retains from a carousel they did not ask for is close to one. So there is
/// one idea per page and no third page arguing for a feature:
///
/// 1. **Your music. Your sources. One player.** — what the product is.
/// 2. **Nothing to sign up for.** — the thing nobody expects, said before they
///    have had time to start looking for the sign-in button.
///
/// Everything else this app does is discoverable by using it. These two are
/// not: the first is a thesis and the second is an absence, and an absence is
/// the one kind of feature that cannot be noticed by looking around.
///
/// ## Why they look different from each other
///
/// `PRODUCT.md` asks that every screen earn its own composition rather than
/// arrive as the same layout with different words in it, and a carousel is the
/// place that rule is most often broken — three identical pages of centred
/// icon, centred title, centred sentence. So the two pages here are composed
/// differently on purpose. The first is a colour plate: a saturated Signal Blue
/// panel bleeding to both edges with the headline set on it in white, which is
/// the colour-blocked panel the visual reference is built around and the
/// natural continuation of the blue the launch animation has just faded out of.
/// The second is a quiet page of type on the app's own canvas, because "there
/// is nothing here to sign up for" is an argument, and an argument is read
/// rather than looked at.
///
/// Both grounds are handled without either page branching on the theme. The
/// panel carries its own ink — the brand's field is the same blue on light and
/// dark, by [AccentPalette]'s own rule that a filled block does not change
/// colour because the lights came on — and everything outside it reads
/// `context.music`, which is live.
library;

import 'package:material_ui/material_ui.dart';

import '../../design/design.dart';

/// The brand's own palette, resolved for the ground actually in force.
///
/// Read through [AccentPalette.signalFor] rather than off [AppColors] because
/// the accent slot is live: with nothing playing it is Signal Blue, but the
/// moment a record starts it belongs to that record. The introduction is the
/// brand's moment and not any record's, so it asks for the brand by name
/// instead of borrowing whatever the accent happens to be holding.
AccentPalette introBrand(BuildContext context) => AccentPalette.signalFor(
      GroundPalette.of(
        Theme.of(context).brightness,
        highContrast: MediaQuery.highContrastOf(context),
      ),
    );

/// The vertical composition every page in the introduction shares.
///
/// Two things at once, and they are both needed. The content is **centred in
/// the page** rather than stacked from the top, because a headline and a
/// paragraph pinned under the masthead of a tall phone leave two thirds of the
/// screen empty and read as a page that failed to load. And it **scrolls when
/// it has to**, because the same content at the largest text size the app
/// allows, on the shortest phone anybody is still holding, does not fit — and
/// an introduction whose last line is off the bottom of the screen is worse
/// than no introduction.
///
/// The order matters: the scroll view is on the outside, which is what gives
/// the column a tight width to stretch into. Centring on the outside instead
/// would leave the column shrink-wrapped to its widest child, and the colour
/// plate on the first page would stop reaching the edges.
class IntroPageLayout extends StatelessWidget {
  const IntroPageLayout({required this.children, super.key});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: constraints.maxHeight),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children,
          ),
        ),
      ),
    );
  }
}

/// Page one: what this is.
///
/// The headline is the product's whole thesis and it is set as large as the
/// column will carry it, on the brand's blue. Three short lines, stacked, with
/// the line breaks written into the copy rather than left to the layout — the
/// break after each full stop is the rhythm of the sentence and a wrap decided
/// by the available width would put it somewhere else on every phone.
class IntroThesisPage extends StatelessWidget {
  const IntroThesisPage({
    required this.gutter,
    required this.columnWidth,
    super.key,
  });

  /// The page's horizontal margin, from [Layout.gutter]. Applied per block
  /// rather than to the page as a whole, because the panel is the one thing
  /// here that deliberately ignores it and runs edge to edge.
  final double gutter;

  /// What the type ramp is measured against.
  ///
  /// The column the flow has clamped itself to, not the width of the window.
  /// [AppType.heroFor] answers a 1400-point desktop with a 72-point headline,
  /// and this page is never wider than its column however wide the window gets
  /// — so asking the window would set three lines of 72-point type in a
  /// 560-point lane and wrap every one of them.
  final double columnWidth;

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    final brand = introBrand(context);

    return IntroPageLayout(
      children: [
        // The plate. Its padding is generous vertically and equal to the
        // gutter horizontally, so the type inside it lines up with the prose
        // underneath even though the colour behind it does not.
        Container(
          color: brand.field,
          padding: EdgeInsets.fromLTRB(
            gutter,
            AppSpace.xxl,
            gutter,
            AppSpace.xxl,
          ),
          // Pushed into the ambient style rather than set on the Text, so
          // anything added inside this panel later inherits legible ink
          // instead of the canvas's near-white or near-black.
          child: DefaultTextStyle.merge(
            style: TextStyle(color: brand.onField),
            child: Text(
              'YOUR MUSIC.\nYOUR SOURCES.\nONE PLAYER.',
              style: AppType.heroFor(columnWidth),
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(
            gutter,
            AppSpace.lg,
            gutter,
            AppSpace.lg,
          ),
          child: Text(
            'Files on this phone, a library on your computer, a streaming '
            'service through a plugin. Swayve plays all of it, in one place, '
            'the same way.',
            style: AppType.body.copyWith(color: music.textSecondary),
          ),
        ),
      ],
    );
  }
}

/// Page two: there is no account.
///
/// The one fact a stranger will otherwise spend the first minute looking for,
/// and the reason the headline is phrased as something they do not have to do
/// rather than as something the app does not have. "No accounts" describes a
/// missing feature; "nothing to sign up for" describes the same fact from the
/// side somebody actually stands on.
///
/// The three lines underneath exist because the headline alone is deniable.
/// Somebody who has been handed a phone and told nothing will read "nothing to
/// sign up for" as "you can start without signing up" — the free-trial reading
/// — which is exactly the thing this page is trying to rule out. So each half
/// of the claim is written down separately and plainly: no account, no cloud
/// library, no subscription. Stated as facts on their own lines rather than as
/// ticks in a feature grid, which is the shape that would make them read as a
/// sales page.
class IntroNoAccountPage extends StatelessWidget {
  const IntroNoAccountPage({
    required this.gutter,
    required this.columnWidth,
    super.key,
  });

  final double gutter;

  /// See [IntroThesisPage.columnWidth].
  final double columnWidth;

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
                'NOTHING TO\nSIGN UP FOR.',
                style: AppType.heroFor(columnWidth),
              ),
              const SizedBox(height: AppSpace.lg),
              Text(
                'Swayve has no accounts and no servers of its own. Nothing is '
                'uploaded, nothing is stored on a machine of ours, and nobody '
                '— us included — is keeping a list of what you play.',
                style: AppType.body.copyWith(color: music.textSecondary),
              ),
              const SizedBox(height: AppSpace.xl),
              const _Fact(
                claim: 'No account',
                detail: 'There is nothing to create and nothing to sign in to.',
              ),
              const _Fact(
                claim: 'No cloud library',
                detail: 'Your music stays on the devices you keep it on.',
              ),
              const _Fact(
                claim: 'No subscription',
                detail: 'Swayve does not charge you to play your own music.',
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// One of the three things that are true about not having an account.
///
/// A claim in the page's primary voice with its consequence set quietly under
/// it. No icon, no tick, no panel: three ticked rows in a bordered box is the
/// pricing table this product is explicitly not, and the claim is short enough
/// to carry itself at title size.
class _Fact extends StatelessWidget {
  const _Fact({required this.claim, required this.detail});

  final String claim;
  final String detail;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpace.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(claim, style: AppType.section),
          const SizedBox(height: AppSpace.xxs),
          Text(
            detail,
            style: AppType.metadata.copyWith(color: music.textSecondary),
          ),
        ],
      ),
    );
  }
}
