import 'package:material_ui/material_ui.dart' show Scaffold;
import 'package:flutter/rendering.dart' show OverflowBoxFit;
import 'package:flutter/widgets.dart';

import '../theme/poster_palette.dart';
import '../theme/music_theme.dart';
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
    this.bounded = false,
    this.borderRadius = BorderRadius.zero,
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

  /// True when this field has a page around it instead of *being* the page.
  ///
  /// It buys one thing: a hairline round the field. That is a deliberate bend
  /// of the design system's sixth rule — separate with surface value, space and
  /// type, never with borders — and the reason it bends is that on the light
  /// ground there is no surface value left to spend.
  ///
  /// The arithmetic is the whole argument. A poster field is the record's
  /// colour at full saturation, walked until *its own ink* clears 4.6:1; what
  /// it measures against the page is not something [PosterPalette] has ever had
  /// an opinion about. Against `#090909` that never mattered, because a field
  /// bright enough to take black type is at least 3.1:1 on near-black. Against
  /// `#F4F4F5` it matters a great deal: a yellow, green or cyan record's field
  /// lands at roughly **1.3:1** on the light canvas, and the boundary between
  /// the card and the page it is sitting on simply is not there. The card stops
  /// reading as an object and starts reading as a stain.
  ///
  /// Full-bleed posters — Now Playing, an album, an artist, everything through
  /// [PosterScaffold] — are untouched by this, because the field covers the
  /// page and there is no boundary to lose. So the hairline is opt-in on the
  /// bounded case rather than a property of the palette.
  ///
  /// Two alternatives were rejected before this one:
  ///
  /// * **Make [PosterPalette] ground-dependent** — push a light-ground field
  ///   darker until it clears the canvas. That would make a yellow record two
  ///   different yellows depending on a setting that has nothing to do with the
  ///   record, and the palette's own documentation already refuses it in as
  ///   many words: a poster field is the record's colour taking over the page,
  ///   not a tint of the page.
  /// * **Draw the hairline in `context.music.divider`** — the ground's own
  ///   rule. It is invisible from the field's side of the line (a pale grey on
  ///   a saturated yellow) and nearly invisible from the page's (1.09:1 on the
  ///   light canvas). A rule that neither surface can see is not a rule.
  ///
  /// What is drawn instead is the field's *own ink*, stepped a long way back —
  /// and that choice self-corrects on both grounds, which is why it is the one
  /// worth keeping. The ink is by construction on the far side of the field
  /// from wherever the field is bright, so: a pale field close in value to the
  /// light page has dark ink, and the line moves away from the page; a dark
  /// field close in value to the dark page has white ink, and the line moves
  /// away from that page instead. The failing case always gets the line that
  /// separates it, and the case that never needed one gets a line that is
  /// invisible anyway because the field is already streets away from the page.
  /// Measured on the worst case — a yellow field on `#F4F4F5` — the edge goes
  /// from about 1.3:1 to about 2.5:1, which is a boundary rather than a border.
  final bool bounded;

  /// The corner this field is cut to when [bounded].
  ///
  /// Owned here rather than left to a `ClipRRect` outside, because the two have
  /// to agree: a border painted inside a square box and then clipped to a
  /// rounded one loses exactly the corners it was drawn for, which is the one
  /// part of a card edge the eye actually checks. Ignored when the field runs
  /// full-bleed, where there is no corner and no clip.
  final BorderRadius borderRadius;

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

  /// How far the hairline is stepped back from the ink it is made of.
  ///
  /// Low enough that nobody reads it as a drawn border — the poster register
  /// forbids controls and blocks that float on their own little outlined
  /// surface — and high enough that the worst case measures. At 0.16 a yellow
  /// field's edge lands near 2.5:1 against the light canvas; at the 0.08 this
  /// started on it was 1.8:1, which is a boundary you can only find once
  /// somebody has told you it is there.
  static const _edgeAlpha = 0.16;

  /// Paints the field, and — when it is [PosterField.bounded] — the one
  /// hairline that keeps it from dissolving into the page.
  ///
  /// The border goes on as a *foreground* decoration rather than as part of the
  /// fill. A `BoxDecoration` border is painted under the child, so a cover, a
  /// disc or a caption laid over the field's edge would erase the line in
  /// exactly the places a composition puts something interesting.
  ///
  /// The full-bleed path is left as the bare [ColoredBox] it has always been.
  /// It is the path Now Playing repaints on every accent change, and giving it
  /// a clip and a decoration it cannot use would be a cost paid by the screen
  /// that needs this least.
  Widget _paint(Color field, Widget child) {
    if (!widget.bounded) return ColoredBox(color: field, child: child);

    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: field,
        borderRadius: widget.borderRadius,
      ),
      foregroundDecoration: BoxDecoration(
        borderRadius: widget.borderRadius,
        border: Border.all(
          color: _palette.ink.withValues(alpha: _edgeAlpha),
        ),
      ),
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<Color?>(
      tween: ColorTween(end: _palette.field),
      duration: AppMotion.of(context, AppMotion.expressive),
      curve: AppMotion.curve,
      builder: (context, field, child) => _paint(field ?? _palette.field, child!),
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
/// `Scaffold(backgroundColor: the ground's canvas, body: PosterField(child:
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
      // Never seen — the field paints over all of it — but it keeps the frame
      // on the ground's own colour for the one frame between the route opening
      // and the field resolving. It used to be stated as a constant near-black,
      // which was right when there was one ground and is now the thing that
      // would flash: a black frame for one frame on a white page is exactly the
      // flicker this line exists to prevent, with the sign reversed.
      backgroundColor: context.music.canvas,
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
