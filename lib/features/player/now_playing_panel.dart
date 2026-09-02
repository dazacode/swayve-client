import 'dart:async';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart'
    show SwayveLyrics, SwayveVisual, SwayveVisualKind;

import '../../app/router.dart';
import '../../core/lyrics/lyrics_service.dart';
import '../../core/models/collections.dart';
import '../../core/models/track.dart';
import '../../core/plugins/plugin_catalog.dart';
import '../../core/services/library_store.dart';
import '../../core/services/player_controller.dart';
import '../../core/utils/formatting.dart';
import '../../core/widgets/adaptive.dart' show AdaptiveSpinner;
import '../../design/design.dart';
import '../library/like_actions.dart';
import 'motion_backdrop.dart';
import 'play_actions.dart';
import 'queue_sheet.dart';

/// The panel down the right-hand side of the desktop window.
///
/// It answers one question — *what is this?* — about the song currently
/// playing, and it is the reason the transport strip can stay as small as it
/// is. The strip says what is playing and lets you stop it; everything you
/// might want to *know* lives here.
///
/// The composition is a run of cards under one large cover:
///
/// ```text
/// cover
/// title / artist
/// ABOUT THE ARTIST     ← photograph, name, what they have here, biography
/// DETAILS              ← album, year, genre, what the file actually is
/// NEXT IN QUEUE        ← the song after this one
/// ```
///
/// The cards are surfaces on the panel rather than the panel being one long
/// column, because each answers a different question and a reader should be
/// able to skip the two they did not ask.
///
/// This is not [NowPlayingScreen]. That screen is the record as an object,
/// full-bleed, in the record's own colour — a place you go to look at what you
/// are listening to. This is a reference panel that stays open beside whatever
/// else you are doing, and it is deliberately quiet.
class NowPlayingPanel extends StatelessWidget {
  const NowPlayingPanel({required this.onClose, super.key});

  final VoidCallback onClose;

  /// Wide enough for a cover worth looking at and a line of biography that
  /// doesn't break every four words.
  static const width = 320.0;

  @override
  Widget build(BuildContext context) {
    final track = context.select<PlayerController, Track?>((p) => p.current);
    final queueTitle = context.select<PlayerController, String?>(
      (p) => p.queueTitle,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _PanelHeader(
          title: track == null ? 'Now playing' : (queueTitle ?? 'Now playing'),
          onClose: onClose,
        ),
        Expanded(
          child: track == null
              ? const _Idle()
              : _Body(track: track, key: ValueKey(track.id)),
        ),
      ],
    );
  }
}

/// The panel's own title row, which is also the only way to close it from
/// inside the panel.
class _PanelHeader extends StatelessWidget {
  const _PanelHeader({required this.title, required this.onClose});

  final String title;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpace.md,
        AppSpace.sm,
        AppSpace.xs,
        AppSpace.xs,
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              // [AppType.title] whole. The 15 written over it was one point off
              // the token and existed nowhere else.
              style: AppType.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          TransportButton(
            icon: Icons.close_rounded,
            semanticLabel: 'Close now playing panel',
            tooltip: 'Close',
            size: 32,
            iconSize: 18,
            onPressed: onClose,
          ),
        ],
      ),
    );
  }
}

/// The panel with nothing playing.
///
/// Deliberately not an invitation to do anything. The panel is a companion to
/// playback, and a button here would be a second, worse Home.
class _Idle extends StatelessWidget {
  const _Idle();

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.lg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.album_outlined,
              size: 40,
              // The same grey the missing-artwork mark uses, because that is
              // what this is: the shape of a record with nothing in it.
              color: music.artworkPlaceholderMark,
            ),
            const SizedBox(height: AppSpace.md),
            Text(
              'Nothing playing.',
              style: AppType.body.copyWith(color: music.textSecondary),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}

class _Body extends StatelessWidget {
  const _Body({required this.track, super.key});

  final Track track;

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(
        AppSpace.md,
        AppSpace.xs,
        AppSpace.md,
        AppSpace.lg,
      ),
      children: [
        _Cover(track: track),
        const SizedBox(height: AppSpace.md),
        _Headline(track: track),
        const SizedBox(height: AppSpace.lg),
        _AboutTheArtist(track: track),
        const SizedBox(height: AppSpace.sm),
        _Details(track: track),
        const SizedBox(height: AppSpace.sm),
        _LyricsPreview(track: track),
        const SizedBox(height: AppSpace.sm),
        const _NextInQueue(),
      ],
    );
  }
}

/// The cover, at the width of the panel.
///
/// Tapping it opens the full Now Playing screen, which is the same gesture the
/// transport strip's own thumbnail carries — the cover is always the way
/// through to the record.
class _Cover extends StatelessWidget {
  const _Cover({required this.track});

  final Track track;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: 'Artwork, ${track.album}. Open the player.',
      // The node carries the tap itself. Excluding the children is what keeps
      // the panel from announcing the artwork's own image label a second time
      // — but exclusion is not "hide the labels and keep the behaviour":
      // `RenderSemanticsAnnotations.visitChildrenForSemantics` returns before
      // visiting the subtree at all, so the gesture detector's
      // `SemanticsAction.tap` never reaches the tree either. Without this
      // line the cover is a node flagged as a button, carrying a label, with
      // nothing a screen reader can press. The rejected alternative was to
      // drop `excludeSemantics` and let the child's action stand: that fixes
      // the press at the cost of splitting the label onto one node and the
      // action onto another, which reads as two controls. `_NavItem` in the
      // desktop sidebar settled this the same way.
      onTap: () => AppNavigator.openNowPlaying(context),
      excludeSemantics: true,
      // A cover fills its box, so there is nothing behind it a wash could be
      // seen on — it compresses instead. See [Pressable].
      child: Pressable(
        onTap: () => AppNavigator.openNowPlaying(context),
        overlay: false,
        pressedScale: Pressable.cardScale,
        child: _PanelMovingCover(track: track),
      ),
    );
  }
}

/// The panel's cover, with the record's moving cover over it when there is
/// one.
///
/// The same visual Now Playing hangs behind the record, resolved through the
/// same catalogue and gated on the same four answers ([wantsMotionVisuals]).
/// It is here because on desktop the panel is very often the only player
/// surface on screen: a canvas that only appears inside the full-screen route
/// reads as a feature that does not work, even when every lookup behind it
/// succeeded.
///
/// Sized rather than expanded, which is not a detail: this sits in a
/// scrolling column, so the box handed down has an unbounded height, and a
/// [Stack] told to expand into one is the "BoxConstraints forces an infinite
/// height" crash. [MusicArtwork] answers that question by being square at the
/// width it is given, and this says the same thing out loud so the layer over
/// it has somewhere to be.
class _PanelMovingCover extends StatefulWidget {
  const _PanelMovingCover({required this.track});

  final Track track;

  @override
  State<_PanelMovingCover> createState() => _PanelMovingCoverState();
}

class _PanelMovingCoverState extends State<_PanelMovingCover> {
  SwayveVisual? _visual;
  bool _dependenciesReady = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // [wantsMotionVisuals] reads [MediaQuery], so the first lookup must wait
    // until Flutter has finished establishing this element's inherited-widget
    // dependencies. Calling it from [initState] makes Flutter reject the
    // MediaQuery lookup before the first build has completed.
    if (_dependenciesReady) return;
    _dependenciesReady = true;
    unawaited(_resolve(widget.track));
  }

  @override
  void didUpdateWidget(_PanelMovingCover oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.track.id == widget.track.id) return;
    // Cleared in the same breath the next lookup starts, for the reason
    // `NowPlayingScreen._resolveAmbient` clears its own: the previous record's
    // scenery has to leave with the previous record rather than sit over a new
    // cover for the length of a round trip.
    setState(() => _visual = null);
    unawaited(_resolve(widget.track));
  }

  /// Asks for [track]'s moving cover and keeps it if what comes back is one.
  ///
  /// A [SwayveVisualKind.video] is dropped rather than drawn, exactly as Now
  /// Playing drops it: a music video is content somebody chooses to watch, not
  /// something to start silently under an album cover.
  ///
  /// `PluginCatalog.visualFor` caches per session, so the panel asking for the
  /// same track the full screen already asked about is a map lookup rather
  /// than a second round trip.
  Future<void> _resolve(Track track) async {
    if (!wantsMotionVisuals(context)) return;
    final visual = await context.read<PluginCatalog>().visualFor(track);
    // The queue moved while this was in flight, or the panel went away.
    if (!mounted || track.id != widget.track.id) return;
    if (visual == null || visual.kind != SwayveVisualKind.motionArtwork) return;
    setState(() => _visual = visual);
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final size = constraints.maxWidth;
      final visual = _visual;
      final artwork = MusicArtwork(
        size: size,
        shape: ArtworkShape.album,
        path: widget.track.artworkPath,
        label: widget.track.album,
      );
      if (visual == null) return artwork;

      return SizedBox.square(
        dimension: size,
        child: Stack(
          fit: StackFit.expand,
          children: [
            // Left underneath rather than replaced. It is what shows through
            // while the media loads, what comes back if the stream fails
            // mid-song, and — because the cover is what the panel's palette is
            // derived from — the thing that must not stop being on this page.
            artwork,
            // Clipped to the artwork's own corners: the layer over a record
            // has to end where the record does, and [MusicArtwork] rounds its
            // by a proportion of its edge rather than a fixed radius.
            ClipRRect(
              borderRadius: ArtworkShape.album.radius(size),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  // Softened and dimmed on the way past. At panel size a
                  // canvas is a few centimetres of moving picture directly
                  // beside body text, and left sharp it competes with the
                  // title it is supposed to be sitting behind. Full Now
                  // Playing does neither, because there it is the page.
                  ImageFiltered(
                    imageFilter: ui.ImageFilter.blur(sigmaX: 2, sigmaY: 2),
                    child: MotionBackdrop(visual: visual),
                  ),
                  const ColoredBox(color: Color(0x26000000)),
                ],
              ),
            ),
          ],
        ),
      );
    },
  );
}

/// Title over artist, with the artist as a way to their page.
class _Headline extends StatelessWidget {
  const _Headline({required this.track});

  final Track track;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          track.title,
          // [AppType.section], not `heading` cut down to 22. This panel is
          // 320 points wide, which is what the 28pt heading was being shrunk
          // to fit — and 20 is the step the scale already has for it.
          style: AppType.section,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: AppSpace.xxs),
        _ArtistLink(track: track),
      ],
    );
  }
}

class _ArtistLink extends StatelessWidget {
  const _ArtistLink({required this.track});

  final Track track;

  @override
  Widget build(BuildContext context) {
    final artist = _artistOf(context, track);
    final music = context.music;

    Widget label({required bool lifted}) => Text(
      track.artist,
      style: AppType.body.copyWith(
        color: lifted ? music.textPrimary : music.textSecondary,
        decoration: lifted ? TextDecoration.underline : null,
        decorationColor: music.textPrimary,
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );

    // Nothing to go to — a track whose artist has no other songs in the
    // library shouldn't offer a link that lands nowhere.
    if (artist == null) return label(lifted: false);

    return Semantics(
      button: true,
      label: joinParts(['Go to artist', track.artist], separator: ', '),
      // The node carries the tap itself — see [_Cover]. Excluding the child
      // text keeps the artist from being read once as a label and once as a
      // line of prose, and it also drops the gesture detector's action, so the
      // action has to be restated here.
      onTap: () => AppNavigator.openArtist(context, artist),
      excludeSemantics: true,
      // The underline used to arrive on hover alone, which on a touchscreen
      // meant it never arrived. [PressState.active] is the same appearance
      // under either input.
      child: Pressable.builder(
        onTap: () => AppNavigator.openArtist(context, artist),
        overlay: false,
        builder: (context, state) => label(lifted: state.active),
      ),
    );
  }
}

/// Who made this.
///
/// The photograph and the paragraph come from the artist profile when one has
/// been filled in; when it hasn't, the card still says something true — how
/// much of this artist the library holds — rather than disappearing. A panel
/// whose contents change shape depending on whether a lookup has been run is a
/// panel nobody learns the layout of.
class _AboutTheArtist extends StatelessWidget {
  const _AboutTheArtist({required this.track});

  final Track track;

  @override
  Widget build(BuildContext context) {
    final artist = _artistOf(context, track);
    if (artist == null) return const SizedBox.shrink();

    final biography = artist.profile?.biography?.trim();

    return _Card(
      label: 'About the artist',
      onTap: () => AppNavigator.openArtist(context, artist),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              MusicArtwork(
                size: 48,
                shape: ArtworkShape.artist,
                path: artist.artworkPath,
                label: artist.name,
              ),
              const SizedBox(width: AppSpace.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      artist.name,
                      style: AppType.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      _holdings(artist),
                      style: AppType.metadata.copyWith(
                        color: context.music.textSecondary,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (biography != null && biography.isNotEmpty) ...[
            const SizedBox(height: AppSpace.sm),
            Text(
              biography,
              style: AppType.metadata.copyWith(
                color: context.music.textSecondary,
                height: 1.5,
              ),
              // Three lines, then the artist's own page. The panel is a
              // summary; the page is where the writing lives.
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ],
      ),
    );
  }

  static String _holdings(Artist artist) {
    final songs = artist.tracks.length;
    final albums = artist.albumCount;
    final songLabel = '$songs ${songs == 1 ? 'song' : 'songs'}';
    if (albums <= 1) return songLabel;
    return '$albums albums · $songLabel';
  }
}

/// What this recording is.
///
/// Called Details rather than Credits, which is what a streaming service puts
/// here. Credits are people — performed by, written by, produced by — and this
/// library holds none of that: it holds tags. Naming the card after data it
/// does not have would be the interface claiming to know something it doesn't.
class _Details extends StatelessWidget {
  const _Details({required this.track});

  final Track track;

  @override
  Widget build(BuildContext context) {
    final album = context.select<LibraryStore, Album?>(
      (library) => library.albumByKey(track.albumKey),
    );
    final spec = track.heldSpec;

    return _Card(
      label: 'Details',
      onTap: album == null
          ? null
          : () => AppNavigator.openAlbum(context, album),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          _DetailRow(label: 'Album', value: track.album),
          if (track.year != null)
            _DetailRow(label: 'Released', value: '${track.year}'),
          if (track.genre != null && track.genre!.trim().isNotEmpty)
            _DetailRow(label: 'Genre', value: track.genre!),
          // The technical voice, because this is the one line on the panel
          // that is a measurement rather than a name.
          if (!spec.isEmpty)
            _DetailRow(label: 'File', value: spec.detailLine, mono: true),
        ],
      ),
    );
  }
}

class _DetailRow extends StatelessWidget {
  const _DetailRow({
    required this.label,
    required this.value,
    this.mono = false,
  });

  final String label;
  final String value;
  final bool mono;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 68,
            child: Text(
              label,
              style: AppType.metadata.copyWith(color: music.textDisabled),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: mono
                  ? AppType.monoSmall.copyWith(color: music.textPrimary)
                  : AppType.metadata.copyWith(color: music.textPrimary),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}

/// A first taste of the lyrics, with a way straight into the full lyrics
/// view.
///
/// Fetches independently of whatever the full-screen player is doing —
/// [_Body]'s `key: ValueKey(track.id)` throws this whole widget away and
/// rebuilds it fresh on every track change, so there is no stale-track guard
/// to write here.
class _LyricsPreview extends StatefulWidget {
  const _LyricsPreview({required this.track});

  final Track track;

  @override
  State<_LyricsPreview> createState() => _LyricsPreviewState();
}

class _LyricsPreviewState extends State<_LyricsPreview> {
  LyricsOutcome? _outcome;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final outcome = await context.read<LyricsService>().lyricsFor(widget.track);
    if (!mounted) return;
    setState(() {
      _outcome = outcome;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final lookupAllowed = context.read<LyricsService>().lookupAllowed;

    return _Card(
      label: 'Lyrics',
      action: 'Open',
      onTap: () => AppNavigator.openNowPlaying(context, openToLyrics: true),
      child: _body(lookupAllowed),
    );
  }

  Widget _body(bool lookupAllowed) {
    final music = context.music;

    if (_loading) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          AdaptiveSpinner(size: 16, color: music.textSecondary),
          const SizedBox(width: AppSpace.sm),
          Text(
            'Finding lyrics…',
            style: AppType.metadata.copyWith(color: music.textSecondary),
          ),
        ],
      );
    }

    final outcome = _outcome;
    if (!lookupAllowed && outcome?.kind != LyricsOutcomeKind.found) {
      return Text(
        'Turn on lyrics lookups in Settings for Genius annotations.',
        style: AppType.metadata.copyWith(color: music.textSecondary),
      );
    }

    if (outcome == null || outcome.kind != LyricsOutcomeKind.found) {
      return Text(
        'No lyrics found.',
        style: AppType.metadata.copyWith(color: music.textSecondary),
      );
    }

    final lyrics = outcome.document!.lyrics;
    final preview = _previewLines(lyrics);
    return Text(
      preview,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: AppType.metadata.copyWith(color: music.textSecondary),
    );
  }

  static String _previewLines(SwayveLyrics lyrics) {
    if (lyrics.isSynced) {
      final lines = [
        for (final line in lyrics.synced!)
          if (line.text.trim().isNotEmpty) line.text,
      ].take(2);
      return lines.join('\n');
    }

    final plain = lyrics.plain;
    if (plain != null && plain.isNotEmpty) {
      final lines = [
        for (final line in plain.split('\n'))
          if (line.trim().isNotEmpty) line,
      ].take(2);
      return lines.join('\n');
    }

    return '';
  }
}

/// The song after this one.
///
/// One row, not a list. The whole queue is a click away through the label, and
/// a scrolling queue inside a scrolling panel is two scroll views arguing.
class _NextInQueue extends StatelessWidget {
  const _NextInQueue();

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerController>();
    final upcoming = player.upcomingIndices;
    if (upcoming.isEmpty) return const SizedBox.shrink();

    final next = player.queue[upcoming.first];

    return _Card(
      label: 'Next in queue',
      action: 'Open queue',
      onTap: () => showQueueSheet(context, player),
      child: MusicTrackRow(
        track: next,
        onTap: () => playAndShow(
          context,
          player.queue,
          startIndex: upcoming.first,
          queueTitle: player.queueTitle,
        ),
        trailing: TrackLikeButton(track: next),
      ),
    );
  }
}

/// One card on the panel: a label, an optional way through, and a body.
class _Card extends StatefulWidget {
  const _Card({
    required this.label,
    required this.child,
    this.action,
    this.onTap,
  });

  final String label;
  final Widget child;

  /// The words on the trailing affordance. Defaults to nothing, in which case
  /// the whole card is the target and the label carries no verb.
  final String? action;

  final VoidCallback? onTap;

  @override
  State<_Card> createState() => _CardState();
}

class _CardState extends State<_Card> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final tappable = widget.onTap != null;
    final music = context.music;

    final card = AnimatedContainer(
      duration: AppMotion.of(context, AppMotion.instant),
      padding: const EdgeInsets.all(AppSpace.sm),
      decoration: BoxDecoration(
        color: _hovered && tappable ? music.surfaceRaised : music.surface,
        borderRadius: AppRadii.allMedium,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpace.xs),
            child: Row(
              children: [
                Expanded(child: UtilityLabel(widget.label)),
                if (widget.action != null)
                  Text(
                    widget.action!.toUpperCase(),
                    style: AppType.utility.copyWith(
                      color: _hovered ? music.textPrimary : music.textSecondary,
                    ),
                  ),
              ],
            ),
          ),
          widget.child,
        ],
      ),
    );

    if (!tappable) return card;

    return Semantics(
      button: true,
      label: widget.action ?? widget.label,
      // A card is not a control, and this is the one place on the panel where
      // the `excludeSemantics` pattern the rest of the file uses would be
      // actively wrong. The leaf sites — [_Cover], [_ArtistLink] — exclude
      // because their children are one image or one word that the label
      // already says better. A card's children are the answer the panel
      // exists to give: the biography under About the artist, the album, year,
      // genre and file line under Details, the whole next song under Next in
      // queue. Excluding them would leave a screen reader with "Details,
      // button" and no details, and would additionally swallow the queue row's
      // own play action, which is a different destination from the card's.
      //
      // So the annotation is inverted rather than copied. The tap moves up
      // here so that the label and the action sit on one node — which is the
      // real complaint about the old code, where the card announced itself as
      // a button and the pressable node was somewhere underneath — and the
      // children stay visible beneath it. `excludeFromSemantics` on the
      // detector is what stops that arrangement producing two pressable nodes
      // for one card.
      onTap: widget.onTap,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onTap: widget.onTap,
          excludeFromSemantics: true,
          behavior: HitTestBehavior.opaque,
          child: card,
        ),
      ),
    );
  }
}

/// The artist this track belongs to, or null when the library has no grouping
/// for it — which happens for a track whose tags name somebody the rest of the
/// library has never heard of.
Artist? _artistOf(BuildContext context, Track track) =>
    context.read<LibraryStore>().artistByKey(track.artistKey);
