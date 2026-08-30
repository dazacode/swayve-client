import 'package:flutter/widgets.dart';

import '../theme/music_theme.dart';
import '../theme/poster_palette.dart';
import '../tokens/app_space.dart';
import '../tokens/app_type.dart';
import 'pressable.dart';

/// The small uppercase editorial label.
///
/// ```text
/// RECENTLY ADDED / 12
/// ON DEVICE / 428
/// LOSSLESS / FLAC
/// ```
///
/// The slash-and-number form is the product's tic, and it does real work: it
/// puts the size of a collection next to its name without spending a second
/// line or a grey pill on it. The count is set a step dimmer than the label so
/// the eye reads the words first and the number only when it wants it.
///
/// Callers pass ordinary sentence case — the uppercasing happens here, so no
/// screen ends up holding a SHOUTED string literal.
class UtilityLabel extends StatelessWidget {
  const UtilityLabel(
    this.text, {
    this.trailing,
    this.color,
    super.key,
  });

  /// The label, in any case. Rendered uppercase.
  final String text;

  /// What follows the slash — usually a count, sometimes a format.
  final String? trailing;

  /// Overrides the label colour. The trailing half is derived from it, so both
  /// halves move together onto a lighter or darker ground.
  final Color? color;

  @override
  Widget build(BuildContext context) {
    // Inside a poster the palette's secondary ink stands in for
    // `textSecondary`, which is a fixed grey and lands anywhere between
    // invisible and off-key on a field taken from a record.
    final labelColor =
        color ?? PosterSurface.inkSoftOf(context);

    // The trailing half is derived rather than fixed.
    //
    // It used to be a hard-coded `textDisabled`, which is correct on the canvas
    // and unreadable everywhere else — on an album hero, where the ground is a
    // colour taken from the artwork, it fell to about 2.2:1. Stepping down from
    // whatever the label is means the two halves keep their relationship on any
    // ground the label itself is legible on.
    final trailingColor = labelColor.withValues(alpha: 0.62);

    return Text.rich(
      TextSpan(
        text: text.toUpperCase(),
        style: AppType.utility.copyWith(color: labelColor),
        children: trailing == null
            ? null
            : [
                TextSpan(
                  text: '  /  ',
                  style: AppType.utility.copyWith(color: trailingColor),
                ),
                TextSpan(
                  text: trailing!.toUpperCase(),
                  style: AppType.utility.copyWith(color: trailingColor),
                ),
              ],
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
  }
}

/// A section heading on a content page.
///
/// Two registers, chosen by [expressive]:
///
/// * **Expressive** — a large [AppType.section] title with a [UtilityLabel]
///   above it. For Home and the top of a library page, where a section is a
///   place you have arrived at.
/// * **Utility** — the utility label alone. For search results and dense
///   listings, where a section is only a divider between two runs of rows.
///
/// Neither draws a rule or a background. Sections are separated by space.
class SectionHeader extends StatelessWidget {
  const SectionHeader({
    required this.title,
    this.label,
    this.count,
    this.actionLabel,
    this.onAction,
    this.expressive = true,
    super.key,
  });

  final String title;

  /// The small uppercase line above [title], when it says something the title
  /// does not:
  ///
  /// ```text
  /// QUEUE / 12
  /// Ambient mixtape
  /// ```
  ///
  /// Omit it and the header is just the title with the count set quietly
  /// beside it. Repeating the title in both registers — "RECENTLY ADDED / 12"
  /// directly above "Recently added" — reads as a mistake, which is why this is
  /// a separate string rather than the same one twice.
  final String? label;

  /// Shown after the slash in the utility label. Usually how many things are
  /// in the section.
  final int? count;

  /// An optional trailing affordance — "See all", "Play all".
  final String? actionLabel;
  final VoidCallback? onAction;

  final bool expressive;

  @override
  Widget build(BuildContext context) {
    // Utility register: the whole header is one small uppercase line.
    if (!expressive) {
      return Row(
        children: [
          Expanded(
            child: UtilityLabel(label ?? title, trailing: count?.toString()),
          ),
          if (actionLabel != null && onAction != null)
            _Action(actionLabel!, onAction!),
        ],
      );
    }

    final heading = Text(
      title,
      style: AppType.section,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );

    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: label == null
              // No separate label: the title carries the section, and the count
              // sits beside it on the same baseline rather than restating it.
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    Flexible(child: heading),
                    if (count != null) ...[
                      const SizedBox(width: AppSpace.xs),
                      Padding(
                        // Optical, not systematic: the utility line is set much
                        // smaller than the heading, and sitting both on the same
                        // baseline leaves the small one looking dropped.
                        padding: const EdgeInsets.only(bottom: 1),
                        child: UtilityLabel('$count'),
                      ),
                    ],
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    UtilityLabel(label!, trailing: count?.toString()),
                    const SizedBox(height: AppSpace.xxs),
                    heading,
                  ],
                ),
        ),
        if (actionLabel != null && onAction != null) ...[
          const SizedBox(width: AppSpace.sm),
          _Action(actionLabel!, onAction!),
        ],
      ],
    );
  }
}

/// The trailing text affordance on a section header.
///
/// Text, not a button: it sits at the end of a heading, and a filled or
/// outlined control there would compete with the heading it belongs to.
///
/// ## Why it compresses rather than washing
///
/// This was the last hand-rolled `MouseRegion` over a `GestureDetector` in the
/// design system — a `_hovered` bool driving a colour, and nothing else. That
/// arrangement is correct under a pointer and is *nothing at all* under a
/// thumb: a hover cannot happen on a phone, so "See all" answered a finger with
/// no change of any kind until the next screen arrived. [Pressable] is where
/// the one answer to that lives, and it also brings the haptic every other
/// control in the product fires on a tap.
///
/// It takes the compression rather than the wash. A wash is drawn as a filled
/// box behind its child, and behind eleven pixels of uppercase type at the end
/// of a heading that is a small grey rectangle appearing beside the words —
/// which reads as a badge rather than as feedback. Three percent of compression
/// is the same acknowledgement without drawing a second object, and it is the
/// step every card and tile in the product already takes.
///
/// The hover colour is kept exactly as it was: on the desktop the pointer is
/// the primary input and stepping the label up to the primary ink is what says
/// the words are a link.
///
/// Nothing here changes the header's height. The vertical padding is left at
/// [AppSpace.xxs] deliberately rather than grown to a touch minimum: the header
/// is a [Row] aligned on its bottom edge, so a 44pt action would push every
/// heading that has one 20 points down the page and leave the sections that do
/// not exactly where they are — one page's headings set at two different
/// heights, to fix a target that is already the full width of a two-word label
/// at the edge of the screen where a thumb is most accurate.
class _Action extends StatelessWidget {
  const _Action(this.label, this.onPressed);

  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
      // The node carries the tap itself. `excludeSemantics` returns before
      // visiting the subtree, so an action left on the detector underneath
      // would never reach the tree — the header would be a node flagged as a
      // button with nothing a screen reader could press.
      onTap: onPressed,
      excludeSemantics: true,
      child: Pressable.builder(
        onTap: onPressed,
        overlay: false,
        pressedScale: Pressable.cardScale,
        builder: (context, state) => Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpace.xxs),
          child: Text(
            label.toUpperCase(),
            style: AppType.utility.copyWith(
              color: state.hovered
                  ? context.music.textPrimary
                  : context.music.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}
