/// The question the introduction ends on: where is your music?
///
/// ## Why it is a question and not a wizard
///
/// Swayve has three sources and no opinion about which one somebody has. A
/// wizard would have to guess an order — files, then a computer, then plugins —
/// and every guess is wrong for two thirds of the people holding the phone. So
/// all three are put on one page, each described in a single line, and the
/// person picks the one that is true about them.
///
/// ## Why "I'll do this later" is a row and not a get-out
///
/// It is the fourth option, in the same list, at the same size, always present
/// and always working. Not a greyed link in the corner, and not a dialog that
/// asks whether they are sure.
///
/// This is the rule the whole flow turns on: **nothing here holds the app
/// hostage.** A first launch that cannot be left is a first launch somebody
/// force-quits, and a person who wanted to look around before connecting
/// anything has made a perfectly good decision. The introduction is marked as
/// seen either way, because being asked the same question tomorrow is how an
/// introduction turns into a nag.
///
/// The three sources themselves live elsewhere in the app and are reached
/// through callbacks rather than imported. That is deliberate: this screen has
/// no business knowing that pairing is a sheet on the root navigator or that
/// plugins are imported from a link. It knows there are three answers and it
/// reports which one was given.
library;

import 'package:material_ui/material_ui.dart';

import '../../core/utils/touch.dart';
import '../../core/widgets/adaptive.dart';
import '../../design/design.dart';
import 'intro_pages.dart';

/// Which answer somebody gave.
///
/// Named after the *source*, not after the screen it opens, so that moving
/// pairing or the plugin importer somewhere else does not rename anything
/// here.
enum IntroSource {
  /// Music files already sitting on this phone.
  thisPhone,

  /// A PC or a server on the same network.
  computer,

  /// A streaming service, brought in by a plugin.
  plugins,

  /// Not now. Straight into the app.
  later,
}

/// The chooser.
///
/// Stateless and destination-free: it draws four rows and calls [onChosen].
/// Everything about what happens next — marking the introduction as seen,
/// leaving the flow, opening the destination — belongs to the flow that hosts
/// it, which is the only thing that knows the order those have to happen in.
class SourceChoice extends StatelessWidget {
  const SourceChoice({
    required this.gutter,
    required this.columnWidth,
    required this.onChosen,
    super.key,
  });

  final double gutter;

  /// What the type ramp is measured against — the column the flow has clamped
  /// itself to, not the width of the window. See `IntroThesisPage.columnWidth`.
  final double columnWidth;

  final ValueChanged<IntroSource> onChosen;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    return IntroPageLayout(
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(gutter, AppSpace.xl, gutter, AppSpace.xl),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                "WHERE'S YOUR\nMUSIC?",
                style: AppType.heroFor(columnWidth),
              ),
              const SizedBox(height: AppSpace.md),
              Text(
                'Pick whichever is true about you. Nothing has to be decided '
                'now — any of these can be added later, from Explore.',
                style: AppType.body.copyWith(color: music.textSecondary),
              ),
              const SizedBox(height: AppSpace.xl),
              _SourceRow(
                icon: Icons.smartphone_rounded,
                label: 'On this phone',
                detail: 'Music files you already have on this device.',
                onTap: () => onChosen(IntroSource.thisPhone),
              ),
              _SourceRow(
                icon: Icons.desktop_windows_rounded,
                label: 'A computer',
                detail: 'A PC or a server on the same Wi-Fi.',
                onTap: () => onChosen(IntroSource.computer),
              ),
              _SourceRow(
                icon: Icons.extension_rounded,
                label: 'Plugins',
                detail: 'Bring in a streaming service you already use.',
                onTap: () => onChosen(IntroSource.plugins),
              ),
              const SizedBox(height: AppSpace.md),
              // The one row drawn without an accent mark, and set apart by
              // space rather than by being made smaller or greyer. It is a real
              // answer, and an answer that looks like a dismissal is one people
              // decline to give — which is how somebody ends up pairing a
              // computer they do not own in order to get past a screen.
              _SourceRow(
                label: "I'll do this later",
                detail: 'Go straight in and look around.',
                onTap: () => onChosen(IntroSource.later),
                quiet: true,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// One answer.
///
/// A row with a hairline over it rather than a card: the design system
/// separates with space, type and a single rule, and four identical rounded
/// tiles is the exact shape `PRODUCT.md` names as the thing to avoid. The mark
/// on the left is drawn in the accent because these four rows are the only
/// things on the page that do anything.
class _SourceRow extends StatelessWidget {
  const _SourceRow({
    required this.label,
    required this.detail,
    required this.onTap,
    this.icon,
    this.quiet = false,
  });

  /// Absent on the "later" row, which is an answer rather than a source and
  /// has nothing to draw.
  final IconData? icon;

  final String label;
  final String detail;
  final VoidCallback onTap;

  /// Whether this row is the way out rather than a source. It keeps the row's
  /// size and its rule, and only gives up the accent.
  final bool quiet;

  /// The lane the mark sits in. Equal to [AppSizes.rowArtwork] so these rows
  /// line up with every other row in the product that has something square on
  /// its left.
  static const double _lane = AppSizes.rowArtwork;

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    final tint = quiet ? music.textSecondary : music.accent;

    return Semantics(
      button: true,
      label: label,
      hint: detail,
      onTap: onTap,
      excludeSemantics: true,
      child: GestureDetector(
        onTap: onTap,
        // Opaque, so the gap between the text and the chevron is part of the
        // target rather than a hole in it.
        behavior: HitTestBehavior.opaque,
        child: Container(
          constraints: BoxConstraints(minHeight: AppTouch.minTarget),
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: music.divider)),
          ),
          padding: const EdgeInsets.symmetric(vertical: AppSpace.md),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: _lane,
                child: icon == null
                    ? null
                    : Icon(icon, size: 22, color: tint),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(label, style: AppType.title.copyWith(color: tint)),
                    const SizedBox(height: AppSpace.xxs),
                    Text(
                      detail,
                      style: AppType.metadata
                          .copyWith(color: music.textSecondary),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpace.sm),
              // Asked of [AppIcons] rather than named directly, because iOS
              // never uses Material's chevron and a row that ends in the wrong
              // one is the sort of thing that makes an app feel ported.
              Icon(AppIcons.forward, size: 20, color: music.textDisabled),
            ],
          ),
        ),
      ),
    );
  }
}
