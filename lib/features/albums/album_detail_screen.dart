import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../core/localization/translatable_text.dart';
import '../../core/models/alternate_names.dart';
import '../../core/models/collections.dart';
import '../../core/models/track.dart';
import '../../core/plugins/plugin_catalog.dart';
import '../../core/services/app_role.dart';
import '../../core/services/library_store.dart';
import '../../core/services/source_grouping.dart';
import '../../core/utils/formatting.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_page.dart';
import '../../core/widgets/common.dart' hide SectionHeader;
import '../../design/design.dart';
import '../../mobile/mobile_controller.dart';
import '../library/like_actions.dart';
import '../library/track_list_view.dart';
import '../player/play_actions.dart';

/// One album, as a record introducing its own page.
///
/// The record art-directs the *header*: [PosterHeader] takes the sleeve's own
/// colour, blurs it into a backdrop, and hands down the ink that reads on it
/// — the cover, the title and the play/shuffle/like row all sit inside that
/// field, set large enough to feel like the record rather than a caption
/// under it. Nothing there is a card, and nothing there chooses a colour:
/// every value comes from [PosterSurface.inkOf].
///
/// The header then lets go. Its own foot fades into the ordinary ground
/// canvas — see [PosterHeader]'s doc for why that is a fixed gradient rather
/// than something tied to scroll position — and the track list below it is
/// an ordinary list on an ordinary page: [MusicTrackRow] reads ink the same
/// way it does in the library or a search result, because past the header
/// there is no [PosterSurface] telling it otherwise.
///
/// Every vertical gap in that header comes from [PosterRhythm], the scale this
/// page shares with an artist's — the two are the same composition (artwork,
/// identity, metadata, controls, content) told about two different objects,
/// and they are meant to feel it.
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
    } else if (key.startsWith(Track.soloAlbumKeyPrefix)) {
      // A single names no release, so the branch above never reaches it and
      // nothing else ever revisits this one track's row. That is invisible
      // for a track a plugin described correctly and it is how a row filed
      // with a blank artist — a fetch that landed partway, or one written
      // before the plugin published a name — would carry that gap forever.
      final tracks = context.read<LibraryStore>().albumByKey(key)?.tracks;
      if (tracks != null && tracks.isNotEmpty) {
        unawaited(
          context.read<PluginCatalog>().refreshIfBlankArtist(tracks.first),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final albumKey = widget.albumKey;
    // Selected rather than watched: the album object is rebuilt only when the
    // library reloads, so playing one of its songs no longer rebuilds the page
    // that started it.
    final album = context.select<LibraryStore, Album?>(
      (s) => s.albumByKey(albumKey),
    );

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

    // A [PosterHeader], not a [PosterScaffold]: the record introduces the
    // page and then lets go of it, rather than becoming the whole page the
    // way Now Playing does. Below the header this is an ordinary list on the
    // ordinary canvas — `MusicTrackRow`'s ink already resolves to the
    // ground's own tokens the moment nothing above it provides a
    // [PosterSurface], which is exactly what happens once the header's
    // subtree ends. No screen below has to be told the field went away.
    return Scaffold(
      backgroundColor: context.music.canvas,
      body: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: PosterHeader(
              artworkPath: album.artworkPath,
              seed: album.key,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // The header paints edge to edge, behind the status bar —
                  // the same effect [PosterScaffold] got from a `SafeArea`
                  // wrapping a full-bleed field. There is no field here to
                  // wrap; the inset is spent explicitly instead, so the
                  // gradient above it still reaches the top of the screen.
                  SizedBox(height: MediaQuery.paddingOf(context).top),
                  const PosterBackButton(),
                  Padding(
                    padding: EdgeInsets.fromLTRB(
                      gutter,
                      PosterRhythm.aboveArtwork,
                      gutter,
                      PosterRhythm.heroToList,
                    ),
                    child: _AlbumPoster(album: album),
                  ),
                ],
              ),
            ),
          ),
          SliverPadding(
            // No top inset. The header above has already spent
            // [PosterRhythm.heroToList] and then the whole of its fall-off,
            // and a track row carries the clearance below that itself — which
            // is what makes this optically the same hand-off the artist page
            // spells out explicitly for a heading, which carries none.
            // Anything more here is a fourth gap in a run meant to read as one.
            //
            // The rows are pulled back by [AppSpace.xs] so that their own
            // horizontal padding lands them on the gutter, which is where the
            // cover, the title and the controls above them all start.
            padding: EdgeInsets.fromLTRB(
              gutter - AppSpace.xs,
              AppSpace.none,
              gutter - AppSpace.xs,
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

/// The cover, the title and the controls.
///
/// On a phone the cover is centred on the page and the text below it is not:
/// the sleeve is the one object on the screen that has to sit on the screen's
/// own axis, because a square that is a little off-centre reads as a mistake
/// in a way that a left-aligned paragraph under it does not. It is still not
/// full-width — the air either side of it is what keeps it a record sleeve
/// rather than a header image.
///
/// Wide layouts are untouched: there the cover is one half of a row and the
/// text is the other, and centring it in its own half would only open a gap
/// down the middle of the composition.
class _AlbumPoster extends StatelessWidget {
  const _AlbumPoster({required this.album});

  final Album album;

  /// How much of the column a stacked cover takes.
  ///
  /// Nearly all of it: the air either side is what keeps the sleeve reading as
  /// a record rather than as a header image, and a tenth of the column is
  /// exactly as much air as that needs.
  static const _coverShareOfWidth = 0.9;

  /// …and how much of the *screen* it is allowed to take while doing it.
  ///
  /// A cover is square, so a size taken from the width alone is a height
  /// nobody chose. On a tall phone the two agree and this changes nothing; on
  /// a short one — a 4.7-inch phone, a landscape split view, an iPad in Slide
  /// Over — a cover at [_coverShareOfWidth] is most of the viewport, and the
  /// title, the credit, the figures and the transport row all land below the
  /// fold on a page whose entire job is to introduce a record.
  ///
  /// Tuned so the cover, the identity block and the controls fit above the
  /// fold on the shortest phone the app supports, which puts it a little over
  /// a third of the viewport. The floor in [HeroArtwork.cover] still has the
  /// last word, so this can never shrink the sleeve past legibility.
  static const _coverShareOfHeight = 0.36;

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
            : math
                  .min(
                    available * _coverShareOfWidth,
                    MediaQuery.sizeOf(context).height * _coverShareOfHeight,
                  )
                  .clamp(
                    HeroArtwork.cover.floor,
                    HeroArtwork.cover.ceiling,
                  );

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
            // Centred structurally rather than nudged: the box takes the whole
            // width the column has and the cover is centred inside it, so the
            // sleeve's own centre lands on the page's centre line at every
            // screen width, in either orientation, whatever the safe area
            // takes. A [Column] whose cross-axis alignment is `start` would
            // otherwise shrink-wrap this child to the cover's width and hang
            // it off the left gutter.
            SizedBox(
              width: double.infinity,
              child: Center(child: art),
            ),
            const SizedBox(height: PosterRhythm.artworkToTitle),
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
    // Only a phone has a `MobileController` to group by — see
    // `_AlbumActions`'s own read below for the same guard. A desktop release
    // still shows its songs fine without this; all it loses is the "this
    // computer / a plugin" breakdown, which needs a paired-computer picture
    // only `MobileController` composes.
    final isMobile = context.read<AppRole>().isMobile;
    final mobile = isMobile ? context.watch<MobileController>() : null;
    final sources = mobile == null
        ? const <SourceGroup>[]
        : groupTracksBySource(album.tracks, mobile, mobile.libraries);

    // A translation already in hand, taken off the first track that carries
    // one. An album has no row of its own — it is a grouping over tracks — so
    // its other names are wherever its songs keep theirs. First rather than
    // most-common: the tracks of one release come from one source and agree,
    // and counting them would be work to confirm something already known.
    String? published(String? Function(AlternateNames names) pick) {
      for (final track in album.tracks) {
        final value = pick(track.alternates);
        if (value != null && value.trim().isNotEmpty) return value;
      }
      return null;
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        TranslatableText(
          album.displayName,
          translation: published((names) => names.translatedAlbum),
          style: AppType.displayFor(width).copyWith(color: ink),
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
        ),
        // Drawn only when there is a credit to draw. An uncredited release —
        // a plugin that named nobody, a folder of untagged files — used to
        // render an empty line here, which is a gap in the layout that reads
        // as the app having lost the name rather than as a catalogue that
        // never carried one. This is the same reading `joinParts` gives every
        // other artist label in the app; the difference is only that a
        // headline has no separator to drop.
        if (album.artist.trim().isNotEmpty) ...[
          const SizedBox(height: PosterRhythm.titleToSubtitle),
          TranslatableText(
            album.artist,
            translation: published((names) => names.translatedArtist),
            style: AppType.section.copyWith(color: inkSoft),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
        // Only when this release's songs actually come from more than one
        // place — a plugin release fetched whole by `openAlbum` has exactly
        // one, and gets no clutter here.
        if (sources.length > 1) ...[
          const SizedBox(height: PosterRhythm.titleToSubtitle),
          Wrap(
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
        ],
        const SizedBox(height: PosterRhythm.subtitleToMetadata),
        Wrap(
          spacing: AppSpace.lg,
          runSpacing: AppSpace.xs,
          children: [
            // Null means the track count here cannot be trusted as the whole
            // release — see Album.releaseType — so the row is left out
            // rather than stating a type on evidence that does not support
            // one.
            if (album.releaseType case final type?)
              UtilityLabel('Type', trailing: type.label, color: ink),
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
        const SizedBox(height: PosterRhythm.metadataToControls),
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
          const SizedBox(height: PosterRhythm.controlsToActions),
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
          const SizedBox(height: PosterRhythm.controlsToActions),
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
          const SizedBox(height: PosterRhythm.controlsToActions),
          PosterTextAction(
            icon: Icons.delete_outline_rounded,
            label:
                'Remove album downloads '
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
        // something it only has a copy of — and a plugin's album is not ours
        // to correct on either side, since the service is the authority for
        // everything on it.
        if (!isMobile && !album.tracks.any((t) => t.isPluginTrack)) ...[
          const SizedBox(height: PosterRhythm.controlsToActions),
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
                    decoration: _hovered
                        ? TextDecoration.underline
                        : TextDecoration.none,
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
