import 'package:flutter/material.dart' show Scaffold;
import 'package:flutter/rendering.dart' show OverflowBoxFit;
import 'package:flutter/widgets.dart';

import '../theme/poster_palette.dart';
import '../tokens/app_colors.dart';
import '../tokens/app_motion.dart';
import '../tokens/app_type.dart';

/// A region that takes its entire colour from the record it is showing.
///
/// Not a tint, a wash or a gradient — one flat field edge to edge, with the ink
/// on it chosen by contrast. This is the difference between a page decorated by
/// the artwork and a page that *is* the artwork's colour.
///
/// The palette is seeded synchronously from the cache so returning to a screen
/// paints the right field on the first frame, then resolves and cross-fades if
/// this cover has never been read. The fade is the only animation: the field
/// itself never moves, because a background that slides is a background you
/// look at instead of through.
class PosterField extends StatefulWidget {
  const PosterField({
    required this.child,
    this.artworkPath,
    this.seed = '',
    this.fallback,
    super.key,
  });

  final Widget child;

  /// The cover this region takes its colour from.
  final String? artworkPath;

  /// Distinguishes one release from another when there is no artwork.
  final String seed;

  /// Used until the cover has been read, and when there is none.
  ///
  /// Left unset, "when there is none" resolves to [PosterPalette.seeded]
  /// instead of graphite — a release with no artwork still gets its own
  /// colour, deterministically, rather than falling out of the poster
  /// language entirely. Pass this only to pin a specific palette regardless
  /// of artwork (see the component gallery's hue swatches).
  final PosterPalette? fallback;

  @override
  State<PosterField> createState() => _PosterFieldState();
}

class _PosterFieldState extends State<PosterField> {
  late PosterPalette _palette = _seed();

  PosterPalette _seed() {
    final cached = PosterPalette.cached(widget.artworkPath);
    if (cached != null) return cached;
    if (widget.fallback != null) return widget.fallback!;

    final path = widget.artworkPath;
    return (path == null || path.isEmpty)
        ? PosterPalette.seeded(widget.seed)
        : PosterPalette.neutral;
  }

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  @override
  void didUpdateWidget(PosterField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.artworkPath == widget.artworkPath) return;
    setState(() => _palette = _seed());
    _resolve();
  }

  Future<void> _resolve() async {
    final path = widget.artworkPath;

    // An explicit fallback pins the palette regardless of artwork — resolving
    // anyway would overwrite it the moment this future completes, which is
    // precisely what that parameter exists to prevent.
    if ((path == null || path.isEmpty) && widget.fallback != null) return;

    final resolved = await PosterPalette.resolve(path, seed: widget.seed);
    // The track can change while a cover is being decoded, and landing a stale
    // colour on the new record is worse than never having resolved at all.
    if (!mounted || path != widget.artworkPath) return;
    if (resolved == _palette) return;
    setState(() => _palette = resolved);
  }

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<Color?>(
      tween: ColorTween(end: _palette.field),
      duration: AppMotion.of(context, AppMotion.expressive),
      curve: AppMotion.curve,
      builder: (context, field, child) => ColoredBox(
        color: field ?? _palette.field,
        child: child,
      ),
      child: PosterSurface(
        palette: _palette,
        // The ink is pushed into the default text style as well as the
        // inherited surface, so a plain `Text` inside a poster is legible
        // without every caller remembering to colour it.
        child: DefaultTextStyle.merge(
          style: TextStyle(color: _palette.ink),
          child: widget.child,
        ),
      ),
    );
  }
}

/// The shared shell for a full-screen poster: Now Playing, an album, an
/// artist.
///
/// Three screens used to hand-roll an identical
/// `Scaffold(backgroundColor: AppColors.canvas, body: PosterField(child:
/// SafeArea(...)))` wrapper — and one of them dropped it in its own empty
/// state, so an artist that had been removed from the library got a plain
/// grey page instead of the poster every other state of that screen
/// promised. Routing every poster screen's shell through here, empty states
/// included, is what stops that kind of drift from being possible again.
class PosterScaffold extends StatelessWidget {
  const PosterScaffold({
    required this.artworkPath,
    required this.seed,
    required this.body,
    this.fallback,
    this.safeAreaBottom = true,
    super.key,
  });

  /// The cover this page takes its colour from.
  final String? artworkPath;

  /// Distinguishes one release from another when there is no artwork.
  final String seed;

  /// Passed through to [PosterField] to pin a specific palette regardless of
  /// artwork — an empty state has no record to read a colour from, so it
  /// pins [PosterPalette.neutral] rather than resolving one.
  final PosterPalette? fallback;

  /// What sits inside the [SafeArea].
  final Widget body;

  /// False when [body] is a sliver list that already reserves its own bottom
  /// clearance (see `listBottomPadding`) — a second inset on top of that
  /// would only add dead space above the mini player.
  final bool safeAreaBottom;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      // Never seen — the field paints over all of it — but it keeps the
      // frame dark for the one frame between the route opening and the field
      // resolving, rather than flashing white.
      backgroundColor: AppColors.canvas,
      body: PosterField(
        artworkPath: artworkPath,
        seed: seed,
        fallback: fallback,
        child: SafeArea(bottom: safeAreaBottom, child: body),
      ),
    );
  }
}

/// Oversized editorial type that is allowed to run past the edge of the screen.
///
/// A headline that always fits is a headline that has been sized to the
/// container rather than to the composition. Letting a word leave the viewport
/// is what makes a layout read as a printed page instead of a form: the eye
/// understands the word continues, and the crop becomes part of the picture.
///
/// The text stays fully available to a screen reader — only the pixels are
/// cropped, and the semantics carry the whole string.
class BleedHeadline extends StatelessWidget {
  const BleedHeadline(
    this.text, {
    this.style,
    this.alignment = Alignment.centerLeft,
    this.maxLines = 2,
    super.key,
  });

  final String text;
  final TextStyle? style;

  /// Which edge the text is anchored to; the opposite edge is where it bleeds.
  final Alignment alignment;

  final int maxLines;

  @override
  Widget build(BuildContext context) {
    final resolved = style ??
        AppType.heroFor(MediaQuery.sizeOf(context).width)
            .copyWith(color: PosterSurface.inkOf(context));

    return Semantics(
      header: true,
      label: text,
      excludeSemantics: true,
      child: ClipRect(
        child: OverflowBox(
          alignment: alignment,
          maxWidth: double.infinity,
          fit: OverflowBoxFit.deferToChild,
          child: Text(
            text,
            style: resolved,
            maxLines: maxLines,
            softWrap: maxLines > 1,
            overflow: TextOverflow.clip,
          ),
        ),
      ),
    );
  }
}

/// The huge horizontal title-tabs from the reference: the selected section set
/// at display scale, with the next one running off the right edge.
///
/// It is a navigation control that looks like a magazine masthead. The word you
/// are not on is deliberately half-visible rather than tidy — that crop is the
/// affordance, and it says "there is more this way" better than a chevron does.
class PosterTabs extends StatelessWidget {
  const PosterTabs({
    required this.labels,
    required this.index,
    required this.onChanged,
    this.counts,
    this.style,
    super.key,
  });

  final List<String> labels;
  final int index;
  final ValueChanged<int> onChanged;

  /// How many things are in each section, set as a raised figure beside its
  /// word — the superscript that makes a masthead read as editorial rather than
  /// as a row of buttons. Must be the same length as [labels] when given.
  final List<int>? counts;

  /// Overrides the scale. Defaults to [AppType.displayFor], which is a masthead
  /// on a desktop and merely large on a phone; a page whose sections *are* its
  /// headline should pass [AppType.heroFor] instead.
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final ink = PosterSurface.inkOf(context);
    final width = MediaQuery.sizeOf(context).width;
    final style = this.style ?? AppType.displayFor(width);
    assert(
      counts == null || counts!.length == labels.length,
      'PosterTabs was given ${counts!.length} counts for ${labels.length} '
      'labels — the two lists are positional.',
    );

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      clipBehavior: Clip.none,
      child: Row(
        children: [
          for (var i = 0; i < labels.length; i++) ...[
            if (i > 0) const SizedBox(width: 20),
            Semantics(
              button: true,
              selected: i == index,
              label: labels[i],
              excludeSemantics: true,
              child: GestureDetector(
                onTap: () => onChanged(i),
                behavior: HitTestBehavior.opaque,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      labels[i],
                      style: style.copyWith(
                        // The unselected label is the same ink at low opacity,
                        // not a different colour. On a saturated field a grey
                        // would read as a third hue.
                        color: i == index ? ink : ink.withValues(alpha: 0.35),
                      ),
                      maxLines: 1,
                    ),
                    if (counts != null) ...[
                      const SizedBox(width: 4),
                      Padding(
                        // Raised to sit against the cap height rather than the
                        // baseline: a superscript, the way a magazine sets a
                        // footnote, not a number parked next to a word.
                        padding: EdgeInsets.only(
                          top: (style.fontSize ?? 32) * 0.16,
                        ),
                        child: Text(
                          '${counts![i]}',
                          style: AppType.utility.copyWith(
                            color: i == index
                                ? ink.withValues(alpha: 0.7)
                                : ink.withValues(alpha: 0.3),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
