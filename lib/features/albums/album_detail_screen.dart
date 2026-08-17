import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../core/models/collections.dart';
import '../../core/models/track.dart';
import '../../core/plugins/plugin_catalog.dart';
import '../../core/services/app_role.dart';
import '../../core/services/library_store.dart';
import '../../core/services/source_grouping.dart';
import '../../core/utils/formatting.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_page.dart';
import '../../core/widgets/common.dart' hide EmptyState, SectionHeader;
import '../../design/design.dart';
import '../../mobile/mobile_controller.dart';
import '../library/like_actions.dart';
import '../library/track_list_view.dart';
import '../player/play_actions.dart';

/// One album, as a poster.
///
/// The record art-directs the page. [PosterField] takes the sleeve's own colour
/// as the entire background — not a hero band with the songs on the ordinary
/// page below it, one field from the status bar to the last row — and hands
/// down the ink that actually reads on it.
///
/// The composition is the cover. It is set large enough to *be* the page rather
/// than to introduce it, the title runs at display scale beneath it, and the
/// controls are flat ink shapes on the field. Nothing here is a card, and
/// nothing here chooses a colour: every value comes from
/// [PosterSurface.inkOf], because a yellow sleeve makes a yellow screen and the
/// app's own text tokens vanish on one.
class AlbumDetailScreen extends StatefulWidget {
  const AlbumDetailScreen({required this.albumKey, super.key});

  final String albumKey;

  @override
  State<AlbumDetailScreen> createState() => _AlbumDetailScreenState();
}

/// Stateful for one reason: a release published by a source rather than found
/// on a disk has to be asked for. See [initState].
class _AlbumDetailScreenState extends State<AlbumDetailScreen> {
  @override
  void initState() {
    super.initState();
    // A release this app worked out from files it holds is complete by
    // definition — the files are the library. A release a *service* published
    // is not: this phone holds whatever a search happened to drag back, so the
    // page would show three songs of twelve and say nothing about the other
    // nine.
    //
    // The key carries the answer. A plugin release groups under its own id
    // (`Track.albumKeyForId`), so the page can ask for the real listing before
    // it has a single one of its songs — which is exactly the case that used
    // to draw an empty album.
    final key = widget.albumKey;
    if (key.startsWith(Track.albumKeyIdPrefix)) {
      unawaited(
        context.read<PluginCatalog>().openAlbum(
              key.substring(Track.albumKeyIdPrefix.length),
            ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final albumKey = widget.albumKey;
    // Selected rather than watched: the album object is rebuilt only when the
    // library reloads, so playing one of its songs no longer rebuilds the page
    // that started it.
    final album =
        context.select<LibraryStore, Album?>((s) => s.albumByKey(albumKey));

    if (album == null) {
      // No artwork to read a colour from, so the field is pinned to
      // [PosterPalette.neutral] rather than resolved — the same poster shell
      // as every other state of this screen, just with nothing to tint it.
      return PosterScaffold(
        artworkPath: null,
        seed: albumKey,
        fallback: PosterPalette.neutral,
        body: const Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            PosterBackButton(),
            Expanded(
              child: EmptyState(
                headline: 'ALBUM\nGONE.',
                message: 'It was removed from your library.',
              ),
            ),
          ],
        ),
      );
    }

    final gutter = Layout.gutter(Layout.of(context));

    return PosterScaffold(
      artworkPath: album.artworkPath,
      seed: album.key,
      safeAreaBottom: false,
      body: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: _AlbumHeaderRow(album: album, gutter: gutter),
          ),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              gutter,
              AppSpace.md,
              gutter,
              AppSpace.xl,
            ),
            sliver: SliverToBoxAdapter(child: _AlbumPoster(album: album)),
          ),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              gutter - AppSpace.xs,
              0,
              gutter - AppSpace.xs,
              // No mini-player height added on top, despite `safeAreaBottom:
              // false` above. This screen is pushed *inside* the tab's own
              // navigator, not over the shell — that is what keeps the player
              // and the tabs on screen while you read a record — so it sits in
              // the shell `Scaffold`'s body, which is already inset above the
              // whole block of chrome. The clearance the poster gave up by
              // switching its bottom `SafeArea` off is the home indicator's,
              // and that is what `listBottomPadding` reads from the
              // `MediaQuery` it is handed.
              listBottomPadding(context).bottom,
            ),
            // Inside one album every row would carry the same cover, so the
            // artwork goes and the track number takes its place (§4).
            sliver: TrackListSliver(
              tracks: album.tracks,
              queueTitle: album.displayName,
              showArtwork: false,
              numbered: true,
            ),
          ),
        ],
      ),
    );
  }
}

/// The back control and, when there is a link to offer, the overflow menu —
/// on the same line, at the top of the page.
class _AlbumHeaderRow extends StatelessWidget {
  const _AlbumHeaderRow({required this.album, required this.gutter});

  final Album album;
  final double gutter;

  @override
  Widget build(BuildContext context) {
    return Padding(
      // Only the right inset: [PosterBackButton] already carries its own left
      // one, and doubling it here would pull the back glyph in from the edge
      // every other poster starts it at.
      padding: EdgeInsets.only(right: gutter - AppSpace.xs),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          const PosterBackButton(),
          PosterMoreButton(
            title: album.displayName,
            actions: [
              if (album.sourceUrl case final String url)
                AdaptiveAction(
                  label: 'Copy link',
                  subtitle:
                      "Copies the album's page on the service it came from",
                  icon: Icons.link_rounded,
                  onPressed: () => copyLinkToClipboard(context, url),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// The cover, the title and the controls.
///
/// The cover is deliberately not centred and not full-width: it stops short of
/// the right gutter, which leaves the column of white space that makes the
/// block read as a printed page rather than a header image.
class _AlbumPoster extends StatelessWidget {
  const _AlbumPoster({required this.album});

  final Album album;

  @override
  Widget build(BuildContext context) {
    final wide = Layout.of(context).isAtLeastExpanded;

    return LayoutBuilder(
      builder: (context, constraints) {
        // Measured, not taken from the window: on the desktop this column sits
        // inside a sidebar and a max-width clamp, and the window's width is not
        // the width the cover has.
        //
        // The ceiling — past which the cover stops being a record sleeve and
        // starts being a wall — comes from [HeroArtwork.cover], shared with
        // every other screen's hero image. The floor is raised above the
        // shared default in wide mode: paired with a whole info column beside
        // it, a cover shrinking to the ordinary floor reads as an
        // afterthought next to the text rather than the half of the
        // composition it is.
        final available = constraints.maxWidth;
        final cover = wide
            ? (available * 0.42).clamp(240.0, HeroArtwork.cover.ceiling)
            : (available * 0.9)
                .clamp(HeroArtwork.cover.floor, HeroArtwork.cover.ceiling);

        final art = MusicArtwork(
          size: cover,
          shape: ArtworkShape.album,
          path: album.artworkPath,
          label: album.displayName,
        );

        final info = _AlbumInfo(album: album);

        if (wide) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              art,
              const SizedBox(width: AppSpace.xl),
              Expanded(child: info),
            ],
          );
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            art,
            const SizedBox(height: AppSpace.lg),
            info,
          ],
        );
      },
    );
  }
}

class _AlbumInfo extends StatelessWidget {
  const _AlbumInfo({required this.album});

  final Album album;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final ink = PosterSurface.inkOf(context);
    final inkSoft = PosterSurface.inkSoftOf(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          album.displayName,
          style: AppType.displayFor(width).copyWith(color: ink),
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: AppSpace.xs),
        Text(
          album.artist,
          style: AppType.section.copyWith(color: inkSoft),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        PosterSourceBadges(tracks: album.tracks, ink: ink),
        const SizedBox(height: AppSpace.md),
        Wrap(
          spacing: AppSpace.lg,
          runSpacing: AppSpace.xs,
          children: [
            UtilityLabel(
              'Type',
              trailing: album.releaseType.label,
              color: ink,
            ),
            UtilityLabel(
              'Tracks',
              trailing: '${album.tracks.length}',
              color: ink,
            ),
            UtilityLabel(
              'Duration',
              trailing: formatDurationLong(album.duration),
              color: ink,
            ),
          ],
        ),
        const SizedBox(height: AppSpace.lg),
        _AlbumActions(album: album),
      ],
    );
  }
}

class _AlbumActions extends StatelessWidget {
  const _AlbumActions({required this.album});

  final Album album;

  @override
  Widget build(BuildContext context) {
    final isMobile = context.read<AppRole>().isMobile;
    final mobile = isMobile ? context.watch<MobileController>() : null;
    final pending = album.tracks.length - album.downloadedCount;
    final ink = PosterSurface.inkOf(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            PosterPlayDisc(
              label: 'Play this album',
              onPressed: () => playAndShow(
                context,
                album.tracks,
                queueTitle: album.displayName,
                shuffle: false,
              ),
            ),
            const SizedBox(width: AppSpace.sm),
            PosterGlyphButton(
              icon: Icons.shuffle_rounded,
              label: 'Shuffle this album',
              onPressed: () => playAndShow(
                context,
                album.tracks,
                queueTitle: album.displayName,
                shuffle: true,
              ),
            ),
            const SizedBox(width: AppSpace.xs),
            // Last in the row, after the two transport controls, which is the
            // same order a track row uses: what the thing *is* and what plays
            // it come first, and the one thing you say *about* it comes after.
            //
            // Drawn in the record's own ink at full and stepped-back weight,
            // because this heart sits on the album's colour rather than on the
            // page — the ground's greys are invisible on a saturated field.
            AlbumLikeButton(
              album: album,
              color: ink,
              dimColor: PosterSurface.inkSoftOf(context),
              iconSize: 22,
              target: AppSizes.minTouchTarget,
            ),
          ],
        ),
        if (mobile != null && pending > 0) ...[
          const SizedBox(height: AppSpace.sm),
          PosterTextAction(
            icon: Icons.download_rounded,
            label: 'Download album (${pluralize(pending, 'song')})',
            busy: mobile.isBusy,
            onPressed: mobile.isBusy
                ? null
                : () {
                    mobile.downloadTracks(mobile.undownloaded(album.tracks));
                    showAppMessage(
                      context,
                      'Downloading ${pluralize(pending, 'song')} from '
                      '"${album.displayName}"…',
                    );
                  },
          ),
        ],
        if (mobile != null && pending == 0) ...[
          const SizedBox(height: AppSpace.md),
          // A [StatusLabel] here would state the good news in the sync green,
          // which is a third hue on a field that already has two and is not
          // guaranteed to be readable on it. The word is what carries the
          // state (§9); on a poster it is set in the ink.
          UtilityLabel(Availability.onDevice, color: ink),
        ],
        // The mirror of the download above, in the same object and the same
        // place, because an album that can be brought here and not sent back is
        // a one-way door dressed as a button. Offered whenever *any* of the
        // record is held rather than only when all of it is: a half-downloaded
        // album is the ordinary state of one somebody stopped listening to, and
        // it is exactly the case where both offers want to be on screen at once
        // — "finish this" above, "let it go" below.
        //
        // Drawn as [PosterTextAction] rather than as something redder. Removing
        // a download is a deliberate act on a file, not a failure and not an
        // error state; the record's own ink is what every other secondary
        // action on this page is set in, and the confirmation is where the
        // weight of it belongs.
        if (mobile != null && album.downloadedCount > 0) ...[
          const SizedBox(height: AppSpace.sm),
          PosterTextAction(
            icon: Icons.delete_outline_rounded,
            label: 'Remove album downloads '
                '(${pluralize(album.downloadedCount, 'song')})',
            onPressed: mobile.isBusy
                ? null
                : () => confirmRemoveDownloads(
                      context,
                      mobile: mobile,
                      tracks: album.tracks,
                      title: 'Remove downloads from "${album.displayName}"?',
                      confirmLabel: 'Remove downloads',
                    ),
          ),
        ],
        // The computer owns the library, so it is the only side that can
        // correct it. A phone showing this button would be offering to edit
        // something it only has a copy of.
        //
        // Withheld again when every track here is a plugin's. An edit here
        // is written to the `track_edits` overlay and read back over the top
        // of the row forever after, so it would outlast and override
        // whatever the service next says about its own release — and a
        // service's catalogue is not this app's to correct. A mixed album
        // — a plugin single sharing a bucket with a ripped record, the two
        // only ever landing together because `Track.albumKey` fell back to
        // artist-and-title — still offers the edit, because the local rows
        // in it are genuinely ours; only the plugin ones inside it decline
        // the write.
        if (!isMobile && album.tracks.any((t) => !t.isPluginTrack)) ...[
          const SizedBox(height: AppSpace.sm),
          PosterTextAction(
            icon: Icons.edit_outlined,
            label: 'Edit details',
            onPressed: () => AppNavigator.openAlbumEditor(context, album),
          ),
        ],
      ],
    );
  }
}

// ---------------------------------------------------------------- poster controls
//
// The transport components in the design system are built for the ordinary page
// and take their colours from the ground — the accent on the canvas, secondary
// glyphs that step up to the primary ink on hover. All of those disappear on a
// saturated field, and the light ground does not rescue them: a record that
// resolves to pale yellow swallows a near-black glyph exactly as a navy one
// swallows a near-white one. These are the same controls with one difference:
// every colour is read from the poster's ink, which is chosen against the field
// rather than against the page. They live here because the album is the fuller
// of the two posters; the artist page imports them.

/// The "whose music is this" badges under a record or artist's byline.
///
/// Split out of the info column it sits in and given its own [context.watch]
/// on purpose. [MobileController] notifies several times a second during a
/// sync (see the doc on `MobileController.canDownload`), and
/// [groupTracksBySource] composes a fresh [MusicLibrary] per device on every
/// one of those — a walk of the whole track table for any device that has
/// not yet said how big it is. Watching from here means only this small
/// `Wrap` pays for that on each notification, rather than the title, the
/// Type/Tracks/Duration row and the play/shuffle/like buttons beside it. Same
/// fix, same reasoning, as `NowPlayingScreen`'s `_Headline._sourceLabel`.
class PosterSourceBadges extends StatelessWidget {
  const PosterSourceBadges({required this.tracks, required this.ink, super.key});

  final List<Track> tracks;
  final Color ink;

  @override
  Widget build(BuildContext context) {
    final mobile = context.watch<MobileController>();
    final sources = groupTracksBySource(tracks, mobile, mobile.libraries);

    // Only when these songs actually come from more than one place — a
    // plugin release or artist fetched whole has exactly one, and gets no
    // clutter here.
    if (sources.length <= 1) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.only(top: AppSpace.xs),
      child: Wrap(
        spacing: AppSpace.sm,
        runSpacing: AppSpace.xxs,
        children: [
          for (final source in sources)
            UtilityLabel(
              source.label,
              trailing: '${source.tracks.length}',
              color: ink,
            ),
        ],
      ),
    );
  }
}

/// The way back off a poster.
class PosterBackButton extends StatelessWidget {
  const PosterBackButton({super.key});

  @override
  Widget build(BuildContext context) {
    final gutter = Layout.gutter(Layout.of(context));

    return Padding(
      padding: EdgeInsets.fromLTRB(gutter - AppSpace.xs, AppSpace.xs, 0, 0),
      child: Align(
        alignment: Alignment.centerLeft,
        child: PosterGlyphButton(
          icon: AppIcons.back,
          label: 'Back',
          onPressed: () => Navigator.of(context).maybePop(),
        ),
      ),
    );
  }
}

/// The overflow control on a poster: whatever can be said about the whole
/// record or the whole artist rather than one of its songs, one glyph away.
///
/// Draws nothing at all when [actions] is empty — a plugin-less local album
/// or an artist with no fetched details has nothing to offer here, and a
/// button that opens onto an empty sheet is worse than no button.
class PosterMoreButton extends StatelessWidget {
  const PosterMoreButton({required this.actions, this.title, super.key});

  /// What the menu offers. Empty means "draw nothing".
  final List<AdaptiveAction> actions;

  /// The sheet's own title — the record's name, or the artist's.
  final String? title;

  @override
  Widget build(BuildContext context) {
    if (actions.isEmpty) return const SizedBox.shrink();
    return Padding(
      // Matches [PosterBackButton]'s own top inset, so the two glyphs land on
      // the same line rather than the back button sitting lower than this one.
      padding: const EdgeInsets.only(top: AppSpace.xs),
      child: PosterGlyphButton(
        icon: AppIcons.more,
        label: 'More',
        onPressed: () =>
            showAdaptiveMenu(context, title: title, actions: actions),
      ),
    );
  }
}

/// A flat glyph in the poster's ink — back, shuffle, and anything else that is
/// an icon rather than the main action.
///
/// Never filled and never circled, exactly as [TransportButton] is not: on this
/// page the filled circle is spoken for by [PosterPlayDisc]. Hover is a wash of
/// the ink rather than a brighter glyph, because the ink is already black or
/// white and has nowhere brighter to go.
class PosterGlyphButton extends StatefulWidget {
  const PosterGlyphButton({
    required this.icon,
    required this.label,
    required this.onPressed,
    this.size = AppSizes.minTouchTarget,
    super.key,
  });

  final IconData icon;

  /// Required rather than optional: a glyph with no label is invisible to a
  /// screen reader.
  final String label;

  final VoidCallback? onPressed;
  final double size;

  @override
  State<PosterGlyphButton> createState() => _PosterGlyphButtonState();
}

class _PosterGlyphButtonState extends State<PosterGlyphButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onPressed != null;
    final ink = PosterSurface.inkOf(context);
    final inkSoft = PosterSurface.inkSoftOf(context);

    return Semantics(
      button: true,
      enabled: enabled,
      label: widget.label,
      excludeSemantics: true,
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onTap: widget.onPressed,
          behavior: HitTestBehavior.opaque,
          child: AnimatedContainer(
            duration: AppMotion.of(context, AppMotion.instant),
            curve: AppMotion.curve,
            width: widget.size,
            height: widget.size,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: _hovered && enabled
                  ? ink.withValues(alpha: 0.12)
                  : const Color(0x00000000),
            ),
            alignment: Alignment.center,
            child: Icon(
              widget.icon,
              size: widget.size * 0.52,
              // Full ink, not the soft step: a control has to clear the
              // contrast line on its own, and the soft ink is a text colour.
              color: enabled ? ink : inkSoft,
            ),
          ),
        ),
      ),
    );
  }
}

/// Play, on a poster.
///
/// Still the only filled circle in the product (§1) — but filled with the ink
/// rather than with Signal Blue, and the glyph inside it is cut out in the
/// field's own colour. Accent blue on a yellow field is the one combination
/// this design must never produce, and a disc of flat black with the yellow
/// showing through the triangle is the same object said in the poster's voice.
class PosterPlayDisc extends StatefulWidget {
  const PosterPlayDisc({
    required this.onPressed,
    required this.label,
    this.size = PlayButton.large,
    super.key,
  });

  final VoidCallback? onPressed;
  final String label;
  final double size;

  @override
  State<PosterPlayDisc> createState() => _PosterPlayDiscState();
}

class _PosterPlayDiscState extends State<PosterPlayDisc> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onPressed != null;
    final palette = PosterSurface.maybeOf(context);
    final ink = palette?.ink ?? context.music.textPrimary;
    // The glyph is a hole in the disc. Off a poster there is no field to show
    // through, so it falls back to the canvas — which is what a hole punched
    // through a disc of the page's own ink would show anyway, on either ground.
    // Both halves are theme lookups rather than the dark constants for that
    // reason: pinned, they would draw a near-white disc with a near-black hole
    // on a light page, which is the negative of the object.
    final field = palette?.field ?? context.music.canvas;

    return Semantics(
      button: true,
      enabled: enabled,
      label: widget.label,
      excludeSemantics: true,
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        child: GestureDetector(
          onTap: widget.onPressed,
          onTapDown: enabled ? (_) => setState(() => _pressed = true) : null,
          onTapUp: enabled ? (_) => setState(() => _pressed = false) : null,
          onTapCancel: enabled ? () => setState(() => _pressed = false) : null,
          behavior: HitTestBehavior.opaque,
          child: AnimatedScale(
            // The one piece of feedback that makes playback feel like it
            // answers the finger rather than the audio engine.
            scale: _pressed ? 0.92 : 1.0,
            duration: AppMotion.of(context, AppMotion.instant),
            curve: AppMotion.curve,
            child: Container(
              width: widget.size,
              height: widget.size,
              decoration: BoxDecoration(shape: BoxShape.circle, color: ink),
              alignment: Alignment.center,
              child: Icon(
                Icons.play_arrow_rounded,
                size: widget.size * 0.5,
                color: field,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A secondary action on a poster: an icon, a word, and no container.
///
/// [TextButton] would take its foreground from the Material theme, which is
/// Signal Blue — invisible on half the fields this page can produce.
class PosterTextAction extends StatefulWidget {
  const PosterTextAction({
    required this.label,
    required this.onPressed,
    this.icon,
    this.busy = false,
    super.key,
  });

  /// Optional: a disclosure like "Read more" is a word and nothing else.
  final IconData? icon;

  final String label;
  final VoidCallback? onPressed;

  /// Swaps the icon for a spinner. Used while a download is being handed to the
  /// computer, where nothing else on screen has changed yet.
  final bool busy;

  @override
  State<PosterTextAction> createState() => _PosterTextActionState();
}

class _PosterTextActionState extends State<PosterTextAction> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onPressed != null;
    final ink = PosterSurface.inkOf(context);
    final inkSoft = PosterSurface.inkSoftOf(context);
    final color = enabled ? ink : inkSoft;

    return Semantics(
      button: true,
      enabled: enabled,
      label: widget.label,
      excludeSemantics: true,
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onTap: widget.onPressed,
          behavior: HitTestBehavior.opaque,
          child: Padding(
            // Vertical only: the label starts on the same left edge as the type
            // above it, which is what keeps the block reading as one column.
            padding: const EdgeInsets.symmetric(vertical: AppSpace.xs),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (widget.busy) ...[
                  AdaptiveSpinner(size: 16, color: color),
                  const SizedBox(width: AppSpace.xs),
                ] else if (widget.icon != null) ...[
                  Icon(widget.icon, size: 18, color: color),
                  const SizedBox(width: AppSpace.xs),
                ],
                Text(
                  widget.label,
                  style: AppType.control.copyWith(
                    color: color,
                    decoration:
                        _hovered ? TextDecoration.underline : TextDecoration.none,
                    decorationColor: color,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
