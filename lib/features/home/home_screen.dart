import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart' show SwayveCapability;

import '../../app/router.dart';
import '../../app/shell/nav_destination.dart';
import '../../core/models/music_library.dart';
import '../../core/models/track.dart';
import '../../core/models/track_availability.dart';
import '../../core/plugins/plugin_catalog.dart';
import '../../core/plugins/plugin_manager.dart';
import '../../core/services/app_role.dart';
import '../../core/services/library_store.dart';
import '../../core/services/player_controller.dart';
import '../../core/utils/formatting.dart';
import '../../core/utils/haptics.dart';
import '../../core/utils/touch.dart';
import '../../core/widgets/app_page.dart';
import '../../design/design.dart';
import '../../desktop/desktop_controller.dart';
import '../../mobile/mobile_controller.dart';
import '../library/like_actions.dart';
import '../library/track_list_view.dart';
import '../player/play_actions.dart';
import '../setup/setup_screen.dart';
import 'dig_module.dart';
import 'discovery.dart';

void _ensureLazyArtwork(BuildContext context, Track track) {
  if (!track.isPluginTrack) return;
  unawaited(context.read<PluginCatalog>().ensureArtwork(track));
}

/// The landing screen on both platforms.
///
/// It answers "what was I part-way through, and what's new?" — and on the
/// phone, at the foot of the page and nowhere else, "is there something in
/// here I have forgotten about?".
///
/// That third question is new, and it is worth being exact about how far it
/// goes, because this comment used to say *no recommendations, no discovery:
/// this is a library the user already owns*. The second half of that sentence
/// is still the whole premise. Nothing on this page is fetched from a taste
/// graph, nothing is inferred about what anybody likes, and no line of it
/// claims the app understands what one record has to do with another. What the
/// phone has grown is a single album, drawn from music already within reach,
/// shown one at a time and carrying the name of the source it came from. A
/// suggestion that can say *where* it came from is a different object from a
/// recommendation that claims to know *why* you want it, and it was only ever
/// the second that was being refused — see [_DigModule], which argues this out
/// properly.
///
/// The desktop grows nothing. It has the room and still does not want it: a
/// window showing twelve records and forty songs at once has already put the
/// library in front of you, and forgetting what you own is a phone-sized
/// problem.
///
/// The two platforms compose it differently, and deliberately:
///
/// * **The phone** is editorial. A stacked greeting set at page scale, one
///   feature release running edge to edge in its own colour, then shelves. A
///   phone shows one thing at a time and the screen should be worth looking at.
/// * **The desktop** is a shelf and a table. There is room for twelve records
///   and forty songs at once, and a 72pt headline across the top of that is a
///   magazine cover stapled to a filing cabinet. The greeting stays, at a size
///   that reads as a greeting rather than as a poster, and the page gets on
///   with showing music.
class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final role = context.read<AppRole>();

    // Home is the one library screen that legitimately watches the whole
    // store: "recently played" is a function of every play, so a play *should*
    // rebuild it. Every other screen selects the one list it draws.
    final library = context.watch<LibraryStore>();

    if (library.isEmpty) {
      // Nothing sits over the top of this any more. The sync chip that used to
      // — see [_MobileHome], which holds the argument for why Home stopped
      // carrying one at all — has gone from both branches of this screen.
      //
      // What has deliberately *not* gone is the empty state's own single
      // action, and that is not the same offer wearing a different hat. A chip
      // on a page full of music is an errand set beside the thing somebody came
      // for; on a library holding nothing there is no music to set it beside,
      // so going and finding some is not an interruption of the content, it is
      // the content.
      //
      // The [Column] and its [Expanded] went with the chip. They existed only
      // to stack one row above a full-height state, and with nothing left to
      // stack the state is simply the child.
      return SafeArea(
        bottom: false,
        child: role.isDesktop
            ? const _DesktopEmptyState()
            : const _MobileEmptyState(),
      );
    }

    return SafeArea(
      bottom: false,
      child: role.isDesktop
          ? _DesktopHome(library: library)
          : _MobileHome(library: library),
    );
  }
}

/// The time of day, as a sentence.
///
/// One form now, and it used to be two. The phone set this as a stacked,
/// uppercased, full-stopped block — `GOOD\nAFTERNOON.` — because its masthead
/// was a magazine cover and that is how a magazine cover sets two words. The
/// phone's masthead is no longer that, so the second form had no caller left
/// and has gone rather than sitting here waiting for one.
String _greeting() {
  final hour = DateTime.now().hour;
  final (top, bottom) = switch (hour) {
    < 5 => ('Late', 'night'),
    < 12 => ('Good', 'morning'),
    < 18 => ('Good', 'afternoon'),
    _ => ('Good', 'evening'),
  };
  return '$top $bottom';
}

// ---------------------------------------------------------------------------
// Desktop
// ---------------------------------------------------------------------------

/// Home on a computer: a greeting, a shelf of what you were listening to, a
/// table of what has just arrived, and the artists behind both.
class _DesktopHome extends StatelessWidget {
  const _DesktopHome({required this.library});

  final LibraryStore library;

  @override
  Widget build(BuildContext context) {
    final gutter = Layout.gutter(Layout.of(context));
    final pad = EdgeInsets.symmetric(horizontal: gutter);

    final recentlyPlayed = library.recentlyPlayed.take(12).toList();
    final newSongs = library.recentlyAdded.take(8).toList();
    final artists = library.artists;

    return CustomScrollView(
      slivers: [
        const _PluginPersonalShelves(),
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.fromLTRB(gutter, AppSpace.lg, gutter, 0),
            child: _Greeting(library: library),
          ),
        ),

        if (recentlyPlayed.isNotEmpty) ...[
          _sliverHeader(
            padding: pad,
            title: 'Recently played',
            onTap: () =>
                ShellNavigation.goToDestination(ShellDestination.songs),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(top: AppSpace.md),
              child: _RecentShelf(
                tracks: recentlyPlayed,
                padding: pad,
                queueTitle: 'Recently played',
              ),
            ),
          ),
        ],

        if (newSongs.isNotEmpty) ...[
          _sliverHeader(
            padding: pad,
            title: 'New songs',
            onTap: () =>
                ShellNavigation.goToDestination(ShellDestination.songs),
          ),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(gutter, AppSpace.sm, gutter, 0),
            sliver: SliverToBoxAdapter(
              child: _TrackTable(tracks: newSongs, queueTitle: 'New songs'),
            ),
          ),
        ],

        if (artists.isNotEmpty) ...[
          _sliverHeader(
            padding: pad,
            title: 'Artists',
            onTap: () =>
                ShellNavigation.goToDestination(ShellDestination.artists),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(top: AppSpace.md),
              child: MediaShelf(
                maxItemWidth: 132,
                centeredLabels: true,
                padding: pad,
                itemCount: artists.length.clamp(0, 20),
                itemBuilder: (context, index, width) {
                  final artist = artists[index];
                  return ArtistTile(
                    artist: artist,
                    width: width,
                    onTap: () => AppNavigator.openArtist(context, artist),
                  );
                },
              ),
            ),
          ),
        ],

        const SliverToBoxAdapter(child: SizedBox(height: AppSpace.xxl)),
      ],
    );
  }

  static Widget _sliverHeader({
    required EdgeInsets padding,
    required String title,
    required VoidCallback onTap,
  }) {
    return SliverPadding(
      padding: EdgeInsets.fromLTRB(padding.left, AppSpace.xl, padding.right, 0),
      sliver: SliverToBoxAdapter(
        child: _ShelfTitle(title: title, onTap: onTap),
      ),
    );
  }
}

/// The greeting, and the shape of the library under it.
///
/// The counts are one quiet line rather than the three the phone spends on
/// them. They used to sit at the foot of the sidebar; that space is now the
/// album rail, and the top of Home is where "how much music is there" actually
/// belongs — it is the first question the page is answering.
class _Greeting extends StatelessWidget {
  const _Greeting({required this.library});

  final LibraryStore library;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          _greeting(),
          // The page-title step, not a size hand-tuned between it and
          // [AppType.display]. 34 with -1.0 tracking existed only here, which
          // meant the one screen everybody lands on first was the one screen
          // set off the scale.
          style: AppType.heading,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: AppSpace.xs),
        Wrap(
          spacing: AppSpace.lg,
          runSpacing: AppSpace.xxs,
          children: [
            UtilityLabel('Songs', trailing: '${library.trackCount}'),
            UtilityLabel('Albums', trailing: '${library.albums.length}'),
            UtilityLabel('Artists', trailing: '${library.artists.length}'),
          ],
        ),
      ],
    );
  }
}

/// Signed-in plugin libraries that have personal music to show.
///
/// The host does not know which service a plugin represents. A plugin is
/// eligible when it is active, declares `personal_library`, and the catalog
/// has received at least one track from its provider. That keeps an anonymous
/// or empty account from leaving a heading over a blank shelf while allowing
/// every plugin with the shared capability to appear here automatically.
class _PluginPersonalShelves extends StatelessWidget {
  const _PluginPersonalShelves();

  @override
  Widget build(BuildContext context) {
    final catalog = context.watch<PluginCatalog>();
    final manager = context.read<PluginManager>();
    final store = context.read<LibraryStore>();
    final role = context.read<AppRole>();
    final gutter = Layout.gutter(Layout.of(context));
    final padding = EdgeInsets.symmetric(horizontal: gutter);

    final shelves = <({MusicLibrary library, List<Track> tracks})>[];
    for (final library in catalog.libraries) {
      final pluginId = library.pluginId;
      if (pluginId == null ||
          !manager.declaresCapability(
            pluginId,
            SwayveCapability.personalLibrary,
          )) {
        continue;
      }

      final tracks = [
        for (final id in catalog.likedSongsTrackIds(pluginId))
          if (store.trackById(id) case final track?
              when store.tracks.any((visible) => visible.id == track.id))
            track,
      ];
      if (tracks.isNotEmpty) shelves.add((library: library, tracks: tracks));
    }

    if (shelves.isEmpty) return const SliverToBoxAdapter();

    return SliverMainAxisGroup(
      slivers: [
        for (final shelf in shelves) ...[
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              gutter,
              AppSpace.xl,
              gutter,
              role.isDesktop ? 0 : AppSpace.xs,
            ),
            sliver: SliverToBoxAdapter(
              child: SectionHeader(
                title: 'Your likes on ${shelf.library.name}',
                actionLabel: 'See all',
                onAction: () =>
                    AppNavigator.openLibraryDetail(context, shelf.library),
                expressive: false,
              ),
            ),
          ),
          SliverToBoxAdapter(
            child: role.isDesktop
                ? _RecentShelf(
                    tracks: shelf.tracks,
                    padding: padding,
                    queueTitle: 'Your likes on ${shelf.library.name}',
                  )
                : _RecordShelf(
                    tracks: shelf.tracks,
                    padding: padding,
                    queueTitle: 'Your likes on ${shelf.library.name}',
                  ),
          ),
        ],
      ],
    );
  }
}

/// A section heading with a chevron after it.
///
/// The chevron is part of the title rather than a "See all" at the other end of
/// the row: at this size the heading *is* the link, and a second affordance
/// eight hundred pixels away is a second thing to find.
class _ShelfTitle extends StatelessWidget {
  const _ShelfTitle({required this.title, required this.onTap});

  final String title;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.centerLeft,
      child: Semantics(
        button: true,
        header: true,
        label: title,
        // The node carries the tap itself. Excluding the children is what
        // stops the heading reading as a word followed by a stray chevron —
        // but exclusion is not "hide the labels and keep the behaviour":
        // `RenderSemanticsAnnotations.visitChildrenForSemantics` returns
        // before visiting the subtree at all, so the gesture detector's
        // `SemanticsAction.tap` never reaches the tree either. Without this
        // line the heading is a node flagged as a button, carrying a label,
        // with nothing a screen reader can press. The rejected alternative was
        // to drop `excludeSemantics` and let the child's action stand: that
        // fixes the press at the cost of splitting the label onto one node and
        // the action onto another, which reads as two controls. `_NavItem` in
        // the desktop sidebar settled this the same way, and every other
        // annotated control on this page follows it.
        onTap: onTap,
        excludeSemantics: true,
        // A heading that is also the link to the whole shelf, so it answers a
        // press like everything else that can be pressed — see [Pressable].
        // No horizontal padding inside the wash: the heading's left edge lines
        // up with the first tile of the shelf underneath it, and eight points
        // of inset here would put the two out of register on every section of
        // the page.
        child: Pressable.builder(
          onTap: onTap,
          builder: (context, state) => ConstrainedBox(
            // The heading is about 26 points of type with nothing round it,
            // which is under the floor on every platform this runs on. Stated
            // through [AppTouch.minTarget] so the desktop keeps the 32 a cursor
            // needs and a touchscreen gets the 44 or 48 a thumb does.
            constraints: BoxConstraints(minHeight: AppTouch.minTarget),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                // [AppType.section] is the token for exactly this — "a run of
                // content: Recently added, Albums". The 22 written over it was
                // a size that exists nowhere else in the product.
                Text(title, style: AppType.section),
                AnimatedSlide(
                  offset: state.active ? const Offset(0.18, 0) : Offset.zero,
                  duration: AppMotion.of(context, AppMotion.fast),
                  curve: AppMotion.curve,
                  child: Icon(
                    Icons.chevron_right_rounded,
                    size: 24,
                    color: state.active
                        ? context.music.textPrimary
                        : context.music.textSecondary,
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

/// What was played most recently, with the newest one lifted out.
///
/// The first card is the feature: a field in that record's own colour with the
/// song set on it as a disc. Everything after it is an ordinary cover. A shelf
/// of equal tiles says "here are twelve things"; one of them enlarged says
/// "this is the one you were listening to", which is the question the top of
/// Home is answering.
class _RecentShelf extends StatelessWidget {
  const _RecentShelf({
    required this.tracks,
    required this.padding,
    required this.queueTitle,
  });

  final List<Track> tracks;
  final EdgeInsets padding;
  final String queueTitle;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final available = constraints.maxWidth - padding.horizontal;

        // Sized so roughly four and a half covers show at an ordinary window
        // width, which is what leaves a cut tile at the right edge saying the
        // row scrolls without an arrow or a dot indicator.
        final tile = (available / 4.6).clamp(132.0, 188.0);
        final caption = MediaTileLabel.heightFor(context);
        final height = tile + caption;

        return SizedBox(
          height: height,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: padding,
            clipBehavior: Clip.none,
            itemCount: tracks.length,
            separatorBuilder: (_, _) => const SizedBox(width: AppSpace.sm),
            itemBuilder: (context, index) {
              if (index == 0) {
                return _FeatureCard(
                  track: tracks.first,
                  queue: tracks,
                  width: height,
                  queueTitle: queueTitle,
                );
              }
              return SizedBox(
                width: tile,
                child: _CoverTile(
                  track: tracks[index],
                  queue: tracks,
                  index: index,
                  size: tile,
                  queueTitle: queueTitle,
                ),
              );
            },
          ),
        );
      },
    );
  }
}

/// The one enlarged card at the head of the shelf.
///
/// The disc is the same object Now Playing is built around — an ink circle with
/// the cover clipped into a label at its centre — at a size that fits in a
/// card. It sits off the top-right corner and is cropped by it, which is what
/// makes the card read as a record part-way out of its sleeve rather than as a
/// picture of a record.
class _FeatureCard extends StatelessWidget {
  const _FeatureCard({
    required this.track,
    required this.queue,
    required this.width,
    required this.queueTitle,
  });

  final Track track;
  final List<Track> queue;
  final double width;
  final String queueTitle;

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerController>();
    final isCurrent = player.current?.id == track.id;
    final isPlaying = isCurrent && player.isPlaying;

    return Semantics(
      button: true,
      label: joinParts([track.title, track.artist], separator: ', '),
      // The node carries the tap itself — see [_ShelfTitle] for why excluding
      // the children takes the action with it.
      //
      // Exclusion also folds away the [_FieldPlay] in the corner, which is a
      // real cost: it is a second destination, not a decoration. It is kept
      // anyway, because the alternative is a card that announces itself as one
      // control and then reads out a title, an artist and a play button as
      // loose siblings — and because pressing the card lands on Now Playing,
      // where the transport is the whole screen. [MusicTrackRow] made the same
      // trade for its own overflow button.
      onTap: () => AppNavigator.openNowPlaying(context),
      excludeSemantics: true,
      // Compression rather than a wash — a card is a filled poster field with
      // nothing behind it for one to be seen on. See [Pressable].
      child: Pressable(
        onTap: () => AppNavigator.openNowPlaying(context),
        overlay: false,
        pressedScale: Pressable.cardScale,
        child: SizedBox(
          width: width,
          child: ClipRRect(
            borderRadius: AppRadii.allMedium,
            child: PosterField(
              artworkPath: track.artworkPath,
              seed: track.albumKey,
              child: Stack(
                children: [
                  Positioned(
                    // Off the top-right corner, cropped by the card. Sized so
                    // the lower third stays clean field: the caption is set
                    // *on* the record's colour, and a title running over the
                    // black of the disc is the one place this composition can
                    // become unreadable.
                    top: -width * 0.06,
                    right: -width * 0.11,
                    child: VinylDisc(
                      size: width * 0.62,
                      label: track.album,
                      artworkPath: track.artworkPath,
                      spinning: isPlaying,
                    ),
                  ),
                  Positioned.fill(
                    child: Padding(
                      padding: const EdgeInsets.all(AppSpace.sm),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Expanded(
                                child: _FeatureCardCaption(track: track),
                              ),
                              const SizedBox(width: AppSpace.xs),
                              // Always present, unlike the cover tiles'
                              // hover control. This card is the one piece of
                              // emphasis on the shelf and the only thing on it
                              // set on a field of its own; a play button that
                              // has to be discovered by hovering would leave
                              // the composition with a hole in the corner
                              // where its one control belongs.
                              _FieldPlay(
                                isPlaying: isPlaying,
                                onPressed: () {
                                  if (isCurrent) {
                                    player.togglePlayPause();
                                    return;
                                  }
                                  playAndShow(
                                    context,
                                    queue,
                                    startIndex: 0,
                                    queueTitle: queueTitle,
                                  );
                                },
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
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

/// The feature card's two lines, set on the field.
///
/// A separate widget rather than two `Text`s inline, and the reason is the one
/// mistake this composition invites. [PosterSurface.inkOf] walks *up* the tree
/// looking for a poster, so calling it from [_FeatureCard]'s own `build` — which
/// is where these lines used to live — searches from above the [PosterField]
/// this card creates, finds nothing, and quietly falls back to the ground's
/// `textPrimary`. On the dark ground that was invisible: near-white type is what
/// most fields want anyway. It stopped being invisible the moment the product
/// grew a light ground, where the fallback is near-*black* and every field
/// wanting white ink got black type instead.
///
/// Pushing the lines into a child widget puts their context underneath the
/// field, which is the whole of the fix. [_FeatureCaption] further down this
/// file carries the same note for the same reason.
class _FeatureCardCaption extends StatelessWidget {
  const _FeatureCardCaption({required this.track});

  final Track track;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          track.title,
          style: AppType.section.copyWith(
            fontWeight: FontWeight.w700,
            color: PosterSurface.inkOf(context),
          ),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: 2),
        Text(
          track.artist,
          style: AppType.metadata.copyWith(
            color: PosterSurface.inkSoftOf(context),
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ],
    );
  }
}

/// The play control on a poster field.
///
/// Drawn in the field's ink rather than in the accent: the accent is a colour
/// taken from a record, and putting one record's colour on another record's
/// field is two hues arguing. The ink is already the colour this field proved
/// can be read on it.
class _FieldPlay extends StatelessWidget {
  const _FieldPlay({required this.isPlaying, required this.onPressed});

  final bool isPlaying;
  final VoidCallback onPressed;

  static const _size = 38.0;

  @override
  Widget build(BuildContext context) {
    final palette = PosterSurface.maybeOf(context);
    final ink = palette?.ink ?? context.music.textPrimary;
    final field = palette?.field ?? context.music.canvas;

    return Semantics(
      button: true,
      label: isPlaying ? 'Pause' : 'Play',
      // The node carries the tap itself — see [_ShelfTitle]. The glyph
      // underneath says nothing a reader needs, so exclusion is right here;
      // restating the action is what keeps it pressable. (Reachable only where
      // this control is not nested inside an excluded parent — on the feature
      // card it is, deliberately, and [_FeatureCard] explains why.)
      onTap: onPressed,
      excludeSemantics: true,
      // An ink-filled disc, so there is nothing behind it a wash could show
      // through. It compresses on press, which is what every other play control
      // in the product does — this one was the exception.
      child: Pressable(
        onTap: onPressed,
        overlay: false,
        pressedScale: Pressable.cardScale,
        child: Container(
          width: _size,
          height: _size,
          decoration: BoxDecoration(shape: BoxShape.circle, color: ink),
          child: Icon(
            isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
            size: 22,
            color: field,
          ),
        ),
      ),
    );
  }
}

/// One song on the shelf: its cover, its name, its artist.
class _CoverTile extends StatelessWidget {
  const _CoverTile({
    required this.track,
    required this.queue,
    required this.index,
    required this.size,
    required this.queueTitle,
  });

  final Track track;
  final List<Track> queue;
  final int index;
  final double size;
  final String queueTitle;

  /// The pointer target, a step up so a play glyph reads over artwork — the
  /// same figure [AlbumTile]'s own hover control is drawn at, and for the same
  /// reason: this affordance only ever exists under a mouse.
  static const double _hoverPlaySize = AppTouch.pointerTarget + AppSpace.xxs;

  @override
  Widget build(BuildContext context) {
    _ensureLazyArtwork(context, track);
    _ensureLazyArtwork(context, track);
    final music = context.music;

    void play() =>
        playAndShow(context, queue, startIndex: index, queueTitle: queueTitle);

    return Semantics(
      button: true,
      label: joinParts([track.title, track.artist], separator: ', '),
      // The node carries the tap itself — see [_ShelfTitle] for why excluding
      // the children takes the action with it.
      //
      // Nothing is lost to the exclusion here. The play circle that slides in
      // on hover looks like a nested control and is not one: it has no gesture
      // of its own, so the whole tile is a single target and a pointer landing
      // anywhere on it starts the song. The circle is the affordance drawn for
      // a mouse, and the label above already says what pressing does.
      onTap: play,
      excludeSemantics: true,
      // Compression, not a wash: the tile is a full-bleed cover. See
      // [Pressable], and [AlbumTile], which is the same object in the design
      // system and takes the same treatment.
      child: Pressable.builder(
        onTap: play,
        overlay: false,
        pressedScale: Pressable.cardScale,
        // [MediaTileLabel.heightFor] estimates its own height from font
        // metrics rather than measuring the actual title/artist text, so a
        // string that pulls in a fallback glyph can render a line a pixel or
        // two taller than the estimate. A `clipBehavior` on the Flex below
        // does not stop that from being reported: RenderFlex raises its
        // overflow assertion whenever it is genuinely too big for the
        // constraints it was given, independent of how it then paints — see
        // `RenderFlex.paint` in the framework. So the fix has to happen one
        // level up, before the overflow exists: loosen the height
        // constraint with [OverflowBox] so the Flex always fits itself, then
        // clip the sliver that spills past the tile's actual height.
        builder: (context, state) => ClipRect(
          child: OverflowBox(
            alignment: Alignment.topLeft,
            minHeight: 0,
            maxHeight: double.infinity,
            child: Flex(
              direction: Axis.vertical,
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Stack(
                  children: [
                    MusicArtwork(
                      size: size,
                      shape: ArtworkShape.album,
                      path: track.artworkPath,
                      label: track.album,
                    ),
                    Positioned(
                      right: AppSpace.xs,
                      bottom: AppSpace.xs,
                      child: AnimatedSlide(
                        offset: state.hovered
                            ? Offset.zero
                            : const Offset(0, 0.25),
                        duration: AppMotion.of(context, AppMotion.fast),
                        curve: AppMotion.curve,
                        child: AnimatedOpacity(
                          opacity: state.hovered ? 1 : 0,
                          duration: AppMotion.of(context, AppMotion.fast),
                          child: Container(
                            width: _hoverPlaySize,
                            height: _hoverPlaySize,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: music.accentField,
                            ),
                            child: Icon(
                              Icons.play_arrow_rounded,
                              size: 22,
                              color: music.onAccentField,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                MediaTileLabel(title: track.title, subtitle: track.artist),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// The track table
// ---------------------------------------------------------------------------

/// Songs as a table, with a column head over each field.
///
/// The desktop's answer to the same list the phone draws as two-line rows. At
/// this width there is room to set the artist and the album in columns of their
/// own, and doing so is the difference between a list you read and a list you
/// scan: the eye finds "which of these is on the album I mean" by running down
/// one column, not by reading forty subtitles.
///
/// Not [MusicTrackRow]. That row is the product's single two-line row and every
/// list on the phone uses it; this is a genuinely different composition rather
/// than a variant of it, and pretending otherwise would mean a `columns:` flag
/// that half the callers pass.
class _TrackTable extends StatelessWidget {
  const _TrackTable({required this.tracks, required this.queueTitle});

  final List<Track> tracks;
  final String queueTitle;

  @override
  Widget build(BuildContext context) {
    // Only what the table draws, so a play rebuilds this and nothing above it.
    final current = context.select<PlayerController, String?>(
      (p) => p.current?.id,
    );
    final playing = context.select<PlayerController, bool>((p) => p.isPlaying);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _TableHead(),
        const Divider(height: 1),
        for (var i = 0; i < tracks.length; i++)
          _TableRow(
            track: tracks[i],
            isCurrent: tracks[i].id == current,
            isPlaying: playing,
            onTap: () => playAndShow(
              context,
              tracks,
              startIndex: i,
              queueTitle: queueTitle,
            ),
          ),
      ],
    );
  }
}

/// Column widths, shared by the head and every row so the two can't drift.
const int _titleFlex = 5;
const int _artistFlex = 3;
const int _albumFlex = 3;
const double _durationWidth = 52;
const double _likeWidth = 32;
const double _moreWidth = 36;

class _TableHead extends StatelessWidget {
  const _TableHead();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpace.xs,
        AppSpace.xs,
        AppSpace.xs,
        AppSpace.sm,
      ),
      child: Row(
        children: [
          const Expanded(flex: _titleFlex, child: UtilityLabel('Song')),
          const Expanded(flex: _artistFlex, child: UtilityLabel('Artist')),
          const Expanded(flex: _albumFlex, child: UtilityLabel('Album')),
          SizedBox(
            width: _durationWidth,
            // A glyph rather than the word "length": it is the one column whose
            // meaning a clock states faster than any label could.
            child: Align(
              alignment: Alignment.centerRight,
              child: Icon(
                Icons.schedule_rounded,
                size: 15,
                color: context.music.textSecondary,
              ),
            ),
          ),
          // Both trailing controls are reserved in the head as bare space. A
          // column heading over a heart would be labelling a control rather
          // than a column, and the clock beside it is already the only glyph
          // this row can afford.
          const SizedBox(width: _likeWidth),
          const SizedBox(width: _moreWidth),
        ],
      ),
    );
  }
}

class _TableRow extends StatefulWidget {
  const _TableRow({
    required this.track,
    required this.isCurrent,
    required this.isPlaying,
    required this.onTap,
  });

  final Track track;
  final bool isCurrent;
  final bool isPlaying;
  final VoidCallback onTap;

  @override
  State<_TableRow> createState() => _TableRowState();
}

class _TableRowState extends State<_TableRow> {
  static const _artwork = 36.0;

  @override
  Widget build(BuildContext context) {
    final track = widget.track;
    _ensureLazyArtwork(context, track);
    final music = context.music;
    final titleColor = widget.isCurrent ? music.nowPlaying : music.textPrimary;

    final song = Semantics(
      button: true,
      selected: widget.isCurrent,
      label: joinParts([track.title, track.artist], separator: ', '),
      // The node carries the tap itself — see [_ShelfTitle] for why excluding
      // the children takes the action with it. Exclusion is what keeps the
      // table reading as forty songs instead of two hundred cells.
      //
      // It also folds away the row's "more actions" button. That is what
      // [MusicTrackRow] — the same shape, on the phone — already does with its
      // own overflow affordance, and a table whose rows are collapsed on the
      // desktop but expanded on the phone would be two different lists to
      // learn. The button is a pointer affordance in the first place: it is
      // invisible until the row is hovered, and the row's own right-click
      // reaches the same menu.
      onTap: widget.onTap,
      excludeSemantics: true,
      child: Row(
        children: [
          Expanded(
            flex: _titleFlex,
            child: Row(
              children: [
                MusicArtwork(
                  size: _artwork,
                  shape: ArtworkShape.album,
                  path: track.artworkPath,
                  label: track.album,
                ),
                const SizedBox(width: AppSpace.sm),
                Expanded(
                  child: Text(
                    track.title,
                    // [AppType.title] is the song-title token every other
                    // list in the product sets a song with. This was
                    // `body` with a size and a weight written over it,
                    // which is a fourth voice invented for one table.
                    style: AppType.title.copyWith(color: titleColor),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                // The current track is marked twice — accent type *and* a
                // moving equaliser. Colour alone fails for anyone who
                // can't distinguish it, and on a dense table it is
                // genuinely easy to miss.
                if (widget.isCurrent) ...[
                  const SizedBox(width: AppSpace.xs),
                  EqualizerGlyph(
                    animating: widget.isPlaying,
                    color: music.nowPlaying,
                  ),
                ],
                const SizedBox(width: AppSpace.sm),
              ],
            ),
          ),
          // The artist, album and duration columns are all support for
          // the title beside them, so all three take the secondary step
          // explicitly. A bare type token now inherits the ground's
          // primary ink, and a table whose four columns are the same
          // value is a table with no title column.
          Expanded(
            flex: _artistFlex,
            child: Text(
              track.artist,
              style: AppType.metadata.copyWith(color: music.textSecondary),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          Expanded(
            flex: _albumFlex,
            child: Text(
              track.album,
              style: AppType.metadata.copyWith(color: music.textSecondary),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          SizedBox(
            width: _durationWidth,
            child: Text(
              formatDuration(track.duration),
              style: AppType.monoSmall.copyWith(color: music.textSecondary),
              textAlign: TextAlign.right,
            ),
          ),
        ],
      ),
    );

    return Pressable.builder(
      onTap: widget.onTap,
      onSecondaryTap: () => showTrackActions(context, track),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpace.xs,
        vertical: AppSpace.xs,
      ),
      // The table's own hover is a surface step rather than the ground's white
      // film — a dense grid of rows reads better lifted onto a surface than
      // washed — so the press step is stated against the same ramp, one value
      // further from the canvas.
      hoverColor: music.surfaceRaised,
      pressColor: music.dividerStrong,
      builder: (context, state) => Row(
        children: [
          Expanded(child: song),
          // Always drawn, unlike the overflow beside it. The overflow is a
          // pointer affordance for a menu the row's own right-click already
          // reaches; the heart is the state itself, and state that only
          // appears under the pointer is state nobody can see.
          SizedBox(
            width: _likeWidth,
            child: Align(
              alignment: Alignment.centerRight,
              child: TrackLikeButton(track: track),
            ),
          ),
          SizedBox(
            width: _moreWidth,
            child: AnimatedOpacity(
              opacity: state.hovered ? 1 : 0,
              duration: AppMotion.of(context, AppMotion.instant),
              child: IgnorePointer(
                ignoring: !state.hovered,
                child: Align(
                  alignment: Alignment.centerRight,
                  child: TransportButton(
                    icon: Icons.more_horiz_rounded,
                    semanticLabel: 'More actions for ${track.title}',
                    size: 32,
                    iconSize: 18,
                    onPressed: () => showTrackActions(context, track),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Phone
// ---------------------------------------------------------------------------

/// Home on a phone: a greeting, the records you were part-way through, the
/// songs that have just arrived, and one album to dig up. Nothing else.
///
/// ## Why it stays this short
///
/// The question this page opens on — *what have I been listening to* — is
/// answered about music from everywhere at once. A card on the shelf may be a
/// file on this phone, a song streaming from a computer in the next room, or
/// something from a library belonging to somebody else; none of that is
/// written on the card, because none of it changes what the song is. Where
/// music lives only becomes worth saying when it affects whether it will play,
/// and the two screens that exist to say it — Library and Explore — are one
/// tap away.
///
/// The one place it *is* written down is the module at the foot of the page,
/// and for the opposite reason: a record being offered rather than remembered
/// has to account for itself, and "From Alex's Library" is the whole of that
/// account. See [_DigModule].
///
/// The temptation on a landing screen is to keep adding shelves to it, and this
/// page has already had that argument three times. The recently-added *albums*
/// shelf and the *artists* shelf were removed because a landing screen that
/// lists everything the app contains is a table of contents; the sound
/// engineer's promotional card was removed for a nearer reason still — it is a
/// settings feature advertising itself on the screen somebody opened to listen
/// to music, and the tuner has a tab of its own to be found on. The sync chip
/// in the top corner went last and is the clearest case of the three: it was a
/// piece of housekeeping status on the screen the app opens on, and a landing
/// page whose first pixel is an unfinished chore teaches somebody that their
/// app is incomplete. Connecting a source is an opportunity and is offered as
/// one — on Library, twice, and from Settings — never as homework set at the
/// top of Home.
///
/// The third module is not a fourth shelf, and the distinction is the reason it
/// was allowed. A shelf lists a category, so adding one adds a category to the
/// page; this shows exactly one album, so what it adds is a single record and a
/// button to see a different one. The page is still a greeting, what you were
/// playing, what has arrived, and one thing to try.
///
/// This is also a rebuild, and it gives up a register the phone used to have.
/// The
/// old page was a magazine cover — a stacked uppercase masthead at page scale,
/// then one album release running edge to edge in its own colour, then four
/// shelves under it. That composition was good at exactly one thing, saying
/// "look at this record", and it paid for it twice: the first screenful was a
/// headline and a cover with no song on it anywhere, and the four shelves
/// below meant the page answered five questions when Home is really asking
/// two. The new page keeps the poster language — every card on the shelf is
/// still a field in its record's own colour — and spends it on the songs
/// themselves rather than on one album and a greeting.
///
/// What went with it, honestly: the *Recently added albums* shelf and the
/// *Artists* shelf are no longer on Home at all. Both are one tap away on the
/// Library tab, both were the fourth and fifth thing on a page nobody scrolled
/// that far down, and a landing screen that lists everything the app contains
/// is a table of contents rather than a landing screen.
/// How many picks Home asks [digCandidates] for, so [DigModule]'s "Shuffle
/// another" has more than one window to walk into.
///
/// Three times [DigModule]'s own default `shelfSize` — enough for the three
/// distinct presses its class doc describes ("picks four through six", "seven
/// through nine") before the window wraps back to the start. Handing it a
/// pool exactly as long as one window — which is what asking for
/// `shelfSize: 3` here used to do — makes every step land back on
/// `0 % picks.length`, and the button redraws the same three cards forever.
const int _digWalkablePoolSize = 9;

class _MobileHome extends StatelessWidget {
  const _MobileHome({required this.library});

  final LibraryStore library;

  /// The air above a section heading, and the air between that heading and the
  /// thing it names.
  ///
  /// A ratio rather than two independent figures, and the ratio is what does
  /// the grouping now that nothing on this page is drawn inside a box. It used
  /// to be 32 above a heading and 16 below it — a two-to-one step, which is
  /// close enough to even that the eye has to work out for itself whether a
  /// heading belongs to the shelf under it or to the one above, and the page
  /// answered that question by wrapping one of its sections in a filled panel
  /// instead. With the panel gone the spacing has to carry it on its own, so
  /// the gap between two sections is four times the gap inside one: a heading
  /// sits on top of its own content and a long way from anybody else's.
  ///
  /// Both come off the scale rather than being hand-tuned between two of its
  /// steps. [AppSpace.xxl] is documented as the space above a major section on
  /// a page with room for it, and a landing screen with three sections on it is
  /// exactly that page.
  static const _sectionGap = AppSpace.xxl;
  static const _headingGap = AppSpace.sm;

  @override
  Widget build(BuildContext context) {
    final gutter = Layout.gutter(Layout.of(context));
    final pad = EdgeInsets.symmetric(horizontal: gutter);

    // The song playing right now leads the shelf, whether or not the library
    // has caught up with the fact that it is playing. `recentlyPlayed` is
    // ordered by `lastPlayed`, which is written when a track *starts*, so in
    // the ordinary case the current song is already first — but a queue built
    // from a search or a wire payload can be playing something the list has
    // never seen, and the feature card is supposed to be the record under the
    // needle rather than the last one the database happened to notice.
    //
    // `select` rather than `watch`: the player notifies on buffering, on queue
    // edits and on every skip, and only the identity of the current track
    // changes what this list contains.
    final current = context.select<PlayerController, Track?>((p) => p.current);

    // Under the current song, a song somebody walked out on beats a song they
    // sat through — which is the whole of what the heading above this shelf now
    // promises.
    //
    // `recentlyPlayed` is ordered by `lastPlayed` and that ordering answers
    // "what did I touch last", which is not the same question. A record played
    // to the end an hour ago has nothing left to continue; one abandoned four
    // minutes in yesterday is the thing a person opens the app to get back to,
    // and under a date sort it sits behind the finished one with no way to tell
    // them apart. `lastPosition` is exactly the distinction — see [Track], where
    // it is null both for songs never left part-way and for songs heard right
    // through — so the list is partitioned on it.
    //
    // A stable partition rather than lifting the single best candidate to the
    // front. Hoisting one would put a resumable record on the feature card and
    // then leave the rest of the shelf sorted by a rule the heading no longer
    // describes, so the second card could be a finished album and the third
    // another thing to continue. Partitioning keeps the recency order inside
    // each half and makes the shelf read the way it is named all the way along.
    final played = library.recentlyPlayed
        .where((t) => t.id != current?.id)
        .toList();
    final recent = <Track>[
      ?current,
      ...played.where((t) => t.lastPosition != null),
      ...played.where((t) => t.lastPosition == null),
    ].take(8).toList();

    // Four, because the card below draws exactly four rows and a card that
    // silently drops its fifth row is worse than a section that asks for what
    // it can show.
    final newSongs = library.recentlyAdded.take(4).toList();

    // Read, not watched, and computed here rather than inside the module.
    //
    // Watching [MobileController] from this build would rebuild the whole page
    // on every notification of a sync, which is several a second; the picks are
    // drawn from albums, and albums come from the store this screen already
    // watches whole. What a `read` costs is that a library waking up does not
    // re-rank the suggestion until something else rebuilds Home — which is the
    // better failure of the two. A record that quietly swapped itself out while
    // somebody was looking at it would be worse than one that waits, and
    // "Shuffle another" is the way to move it deliberately.
    //
    // Computed on every rebuild of this page rather than cached: the ranking is
    // a pass over the album list with a ceiling of twelve results, on a personal
    // library, and a cache keyed on album identity would be a second thing to
    // keep true for a saving nobody can perceive.
    //
    // `visibleLibraries` rather than `libraries`, and it is the pairing that
    // matters: [LibraryStore.applyVisibility] already keeps a hidden library's
    // songs out of the listings, so `library.albums` cannot offer one — and
    // handing the hidden ones in anyway would only put their names in the map
    // provenance is read from. The reverse mistake is the dangerous one. A
    // record whose library is not in that map is labelled as this phone's, so a
    // shorter list than the albums were derived from would have a suggestion
    // claiming to be on a device that has never held it.
    //
    // One call rather than two, and sized for three walks of the shelf rather
    // than for one screenful of it. [DigModule]'s own "Shuffle another" steps
    // `_step` forward by its window size and wraps on `picks.length` — so a
    // pool exactly as long as one window (three, or four with the fallback
    // card) makes every step land back on `0 % picks.length`, and the button
    // silently redraws the same three cards forever. [_digWalkablePoolSize]
    // is sized for three distinct windows — the same "four through six, seven
    // through nine" the module's own doc comment promises — and only one
    // extra when a fallback card is actually going to be drawn below.
    // [digCandidates] ranks its whole pool once and returns the best
    // `shelfSize` of it in order, and position zero of that ranking cannot
    // move for a different `shelfSize` — the diversify pass inside it only
    // ever swaps a *later* position for a same-tier alternative, never the
    // first. So asking for one extra pick exactly when `newSongs` is empty,
    // handing the first of them to the fallback card and the rest to the
    // shelf further down the page, is free: it costs a few more albums
    // already sitting inside `limit`'s pool, not a second ranking pass, and
    // it is what makes it structurally impossible for the fallback card and
    // the shelf to name the same record on the same render.
    final mobile = context.read<MobileController>();
    final needsFallbackDig = newSongs.isEmpty;
    final digPool = digCandidates(
      albums: library.albums,
      libraries: mobile.visibleLibraries,
      now: DateTime.now(),
      shelfSize: needsFallbackDig
          ? _digWalkablePoolSize + 1
          : _digWalkablePoolSize,
    );
    // Null once the pool itself is empty — a thin library clears neither
    // [minimumAlbumsToDig] nor [_baselineScore] — which is what keeps the
    // fallback section from drawing a heading over nothing. See the call site
    // below.
    final digFallbackPick = needsFallbackDig && digPool.isNotEmpty
        ? digPool.first
        : null;
    // The shelf's own picks: everything but the one already promised to the
    // fallback card, or the whole pool unchanged when there is no fallback
    // card to feed.
    final digPicks = needsFallbackDig ? digPool.skip(1).toList() : digPool;

    return CustomScrollView(
      slivers: [
        const _PluginPersonalShelves(),
        // Nothing above the masthead. A sync chip used to sit up here in the
        // corner, and it is gone for a product reason rather than a layout one:
        // connecting a source is an opportunity, and the screen the app opens
        // on must never leave somebody feeling their app is unfinished because
        // they have not done a piece of setup. A status pill in the top corner
        // of a landing page says exactly that, and it said it whether or not
        // anything actually needed doing.
        //
        // Nothing became unreachable when it went. Sync is on the Library
        // screen in two places — at the head of the screen and beside each
        // connected source — and the sync settings screen routes to it as well.
        // Those are where somebody stands when they are thinking about sources.
        // Home is where they are thinking about music.
        SliverPadding(
          padding: EdgeInsets.fromLTRB(gutter, AppSpace.xs, gutter, 0),
          sliver: const SliverToBoxAdapter(child: _MobileMasthead()),
        ),

        if (recent.isNotEmpty) ...[
          // No "See all", and deliberately none.
          //
          // It used to lead to the Library tab, on the reasoning that what you
          // have been playing is usually what you have kept. That stopped being
          // true of the destination: Library is Saved — On device and Liked —
          // and there is no recently-played list on it, or anywhere else in the
          // product. An affordance that promises the rest of this shelf and
          // lands somewhere unrelated is worse than a heading with nothing at
          // the other end of it, because the second one is honest about there
          // being no more to see. If a listening history ever gets a page, this
          // is where it points.
          //
          // "Continue listening" rather than "Recently played", and the shelf
          // was reordered to earn it — see the partition above. The old heading
          // was a log: it named a fact about the database and left the person
          // to work out which of eight cards was the one they had walked away
          // from. The new one is an offer, and an offer that turns out to
          // restart a record from the top would be the interface telling a
          // small lie, which is why [_RecordCard] resumes and why the feature
          // card's progress line is drawn at the abandoned position rather than
          // at zero.
          _header('Continue listening', pad, null),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(top: _headingGap),
              child: _RecordShelf(
                tracks: recent,
                padding: pad,
                queueTitle: 'Continue listening',
              ),
            ),
          ),
        ],

        if (newSongs.isNotEmpty) ...[
          // To Explore, not to Library. "See all" on a section of the four
          // newest songs means *the rest of the songs*, and the rest of the
          // songs is no longer what Library holds — Library is what this person
          // has saved, and the whole catalogue, across every source currently
          // within reach, is Explore's.
          _header(
            'Recently added',
            pad,
            () => ShellNavigation.goToTab(ShellNavigation.exploreTab),
          ),
          SliverPadding(
            // The rows carry 8pt of their own padding, so the list is inset by
            // that much less than the heading above it and every song title
            // lines up with the words naming the section — the same correction
            // the Library tab's own liked preview makes.
            padding: EdgeInsets.fromLTRB(
              gutter - AppSpace.xs,
              _headingGap,
              gutter - AppSpace.xs,
              0,
            ),
            sliver: SliverToBoxAdapter(child: _RecentlyAdded(tracks: newSongs)),
          ),
        ] else if (digFallbackPick != null) ...[
          // Nothing has arrived recently, so the section that would have said
          // so is replaced rather than left to vanish outright. A page that
          // drops straight from "Continue listening" to "Dig something up"
          // reads as thin in exactly the spot a newer library is most likely
          // to be thin, and a single offered record is a better answer to an
          // empty "what's new" than no answer at all.
          //
          // "Something to dig up" rather than the heading further down the
          // page, on purpose: both can be showing at once — see
          // `digFallbackPick`'s own comment for how the two are kept from
          // ever naming the same record — and two headings reading "Dig
          // something up" in one scroll would look like a mistake rather than
          // two honest, separate offers. It keeps the same vocabulary and the
          // same rule the module further down argues for at length: it asks,
          // it does not claim, and there is nothing behind it pretending to
          // be "recently added" in disguise — the caption on the card still
          // says exactly where the record came from.
          //
          // No "See all", for the same reason the module further down has
          // none: there is no list behind a single suggested record, only the
          // one album this render happened to surface.
          //
          // [_FallbackDigCard], not [DigModule]: this is one record standing
          // in for an empty shelf, not a shelf of its own, and a "Shuffle
          // another" button here would be a control for stepping a window of
          // one card, which has nothing to step to.
          _header('Something to dig up', pad, null),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(gutter, _headingGap, gutter, 0),
            sliver: SliverToBoxAdapter(
              child: _FallbackDigCard(pick: digFallbackPick),
            ),
          ),
        ],

        // Last on the page, and hidden outright when there is nothing to
        // suggest. No empty state and no "nothing to suggest yet": a module
        // that appears in order to say it has nothing is a module that has
        // taught somebody to scroll past it, and the two sections above are a
        // complete page without it.
        //
        // No "See all" either, and that one is not an omission. There is no
        // screen at the other end of this — the ranking is computed for this
        // page and lives nowhere else — and a heading promising a list of
        // suggestions would be promising the recommendation wall this module
        // exists in order not to be.
        if (digPicks.isNotEmpty) ...[
          _header('Dig something up', pad, null),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(gutter, _headingGap, gutter, 0),
            sliver: SliverToBoxAdapter(child: DigModule(picks: digPicks)),
          ),
        ],

        SliverToBoxAdapter(
          child: SizedBox(height: listBottomPadding(context).bottom),
        ),
      ],
    );
  }

  /// A section heading, with "See all" at the other end of the row when there
  /// is somewhere for it to go.
  ///
  /// No count beside the title, which every other [SectionHeader] on the phone
  /// carries. The number is honest on a section that shows everything it has —
  /// "Artists / 84" — and a lie on the first two here, which show eight of
  /// twenty and four of forty. "See all" is what says there is more, and it
  /// says it as a place to go rather than as a figure to interpret. On the
  /// third it would be worse than a lie: a figure over one deliberate
  /// suggestion is the module quietly admitting it is a list.
  ///
  /// [onAction] is nullable because two of the three sections have no
  /// destination: see the call sites, which each say why. Where there is one it
  /// is a *tab* rather than a pushed screen — a tab is a place in this app, not
  /// a page, and pushing one would leave two copies of it with two scroll
  /// positions (see [ShellNavigation.goToTab]).
  static Widget _header(
    String title,
    EdgeInsets padding,
    VoidCallback? onAction,
  ) {
    return SliverPadding(
      padding: EdgeInsets.fromLTRB(padding.left, _sectionGap, padding.right, 0),
      sliver: SliverToBoxAdapter(
        child: SectionHeader(
          title: title,
          actionLabel: onAction == null ? null : 'See all',
          onAction: onAction,
        ),
      ),
    );
  }
}

/// The greeting, and what it is being said across.
///
/// An inversion of the reference, and worth naming as one. The reference sets a
/// small grey line over a very large bold name — the account holder's. There is
/// no account in this product and never will be, so rather than leave the
/// largest type on the page saying nothing, the two lines swap jobs: the
/// greeting takes the display size, and the small quiet line underneath says
/// what the greeting is being said across.
///
/// What that costs is the register the phone used to open in. This was a
/// stacked, uppercased [BleedHeadline] — `GOOD` over `AFTERNOON.` at hero
/// scale, wide enough to run off the right edge of a small phone and be cropped
/// by it, which is the one typographic move that makes a screen read as a
/// printed page rather than as a form. It is gone. A greeting set on one line
/// in sentence case is a greeting; a greeting set in two lines of 44pt capitals
/// is a magazine cover, and the page under it is now a shelf of cards and a
/// list of songs rather than one record at page scale. Keeping the cover on
/// top of the shelf would have been the worst of both.
///
/// ## No counts, anywhere
///
/// This line used to be two figures — *ON DEVICE / 0* beside *AVAILABLE NOW /
/// 600* — and both have gone. Not moved somewhere cheaper, not folded into one:
/// gone, and nothing counts anything here now.
///
/// A count is an inventory, and an inventory is something a person is invited
/// to check. Six hundred is not the answer to any question somebody standing at
/// a bus stop is actually asking, and the question it looks like an answer to —
/// *is my music here?* — it answers badly, because a figure that moves as
/// machines wake and sleep reads as a figure that is wrong rather than as one
/// that changed. Worse on a phone holding nothing yet, where the honest number
/// is zero and the top of Home opens on it. What is worth saying up here is not
/// how much there is but where it is coming from: three sources means three
/// places this greeting is being said across, which describes the shape of
/// somebody's setup instead of scoring it.
///
/// Two things went with the figures, and both are correct losses.
///
/// The first is the *hidden libraries* sentence — "2 libraries hidden, and not
/// counted in these figures". It was never a fact worth stating on Home in its
/// own right; it was a reconciliation, there because "Available now" is counted
/// with hidden libraries left out and a number that visibly drops when somebody
/// hides something is read as a number that is broken. With no figure on this
/// page there is nothing left to reconcile, and a disclaimer with nothing to
/// disclaim is only a smaller, sadder line of type. What hiding does and does
/// not do still belongs where somebody does the hiding, which is Explore.
///
/// The second is the selector this widget used to open with: a per-device
/// signature of id, link, expiry and hidden flag for every paired machine,
/// joined into a string and thrown away. It was buying something real. `select`
/// re-runs its selector on *every* notification in order to compare the answer,
/// and the obvious thing to have selected — `availableTrackCount` — walks the
/// whole track table and asks the registry where each song stands, which is a
/// full pass several times a second while a sync runs. The signature was the
/// cheap stand-in for "has anything changed that could move that number". With
/// no number to keep fresh, the whole apparatus collapses to selecting the one
/// integer that is actually on screen, and keeping it would have been paying a
/// per-device cost per notification to watch fields nothing draws.
class _MobileMasthead extends StatelessWidget {
  const _MobileMasthead();

  @override
  Widget build(BuildContext context) {
    // Phone only, and this widget is only built on the phone — see
    // [HomeScreen], which chooses between the two compositions on the role.
    //
    // [MobileController.reachableLibraryCount] rather than a count assembled
    // here: it is the connected libraries that are answering plus this phone,
    // and whether the phone counts as one is a product question that was being
    // answered four different ways on four screens until that getter settled
    // it.
    final libraries = context.select<MobileController, int>(
      (mobile) => mobile.reachableLibraryCount,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          _greeting(),
          // The display ramp rather than a size written here: "Good afternoon"
          // is the longest of the four greetings and it has to hold one line on
          // a 320pt phone as well as on a 430pt one. `displayFor` is the same
          // ramp every other oversized string in the product is set on.
          style: AppType.displayFor(MediaQuery.sizeOf(context).width),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        // Only drawn when there is something to compare. One library is this
        // phone on its own, and "1 LIBRARY" under a greeting is not a
        // description, it is a reminder of something somebody has not done —
        // the same mistake the sync chip was making in the corner above, in
        // smaller type. Where there really is more than one, saying so is a
        // fact about their setup and the row has somewhere to go.
        if (libraries > 1) _LibrariesLine(count: libraries),
      ],
    );
  }
}

/// How many places the music is coming from, and the way in to them.
///
/// A widget of its own rather than a row built inline in the masthead, because
/// it is a control and every control on this page is an annotated node that
/// carries its own tap — see [_ShelfTitle], which sets out at length why the
/// gesture has to sit on the [Semantics] node itself rather than only on the
/// child underneath it: exclusion returns before visiting the subtree, so a
/// button annotated here with its action left below is a button no screen
/// reader can press.
class _LibrariesLine extends StatelessWidget {
  const _LibrariesLine({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    // The noun is *library*, from [LibraryWords], and not "source".
    //
    // This line counted "3 SOURCES" and opened a screen headed "Libraries" —
    // two names for one set of things, about two centimetres apart, and the
    // first pair of words a new person reads on this page. [pluralize] carries
    // both halves because English does not make this plural by adding an s.
    final label = pluralize(count, LibraryWords.noun, LibraryWords.nounPlural);

    return Semantics(
      button: true,
      label: label,
      // The node carries the tap itself, and the children are excluded — see
      // [_ShelfTitle]. Nothing is lost to the exclusion: underneath are a line
      // of type saying what the label already says and a chevron, which is the
      // drawn form of "this goes somewhere" and needs no second reading.
      onTap: () => AppNavigator.openLibraries(context),
      excludeSemantics: true,
      child: Pressable(
        onTap: () => AppNavigator.openLibraries(context),
        // Padding inside the target rather than a [SizedBox] above it. The
        // line is small uppercase type about ten points tall and a finger
        // is not, so the space between it and the greeting is part of what
        // can be pressed. A gap drawn as a sibling looks identical and
        // swallows every tap that lands in it — and now that the target is
        // washed on press, it is also the part that lights up.
        padding: const EdgeInsets.symmetric(vertical: AppSpace.xs),
        child: Row(
          children: [
            // The figure reads as part of the words rather than as
            // [UtilityLabel]'s slash-and-number. "3 / LIBRARIES" is an
            // inventory line, which is the register this masthead has just
            // spent two paragraphs getting out of; "3 LIBRARIES" is a
            // sentence about somebody's setup that happens to start with a
            // number.
            Expanded(child: UtilityLabel(label)),
            Icon(
              Icons.chevron_right_rounded,
              size: 18,
              color: context.music.textSecondary,
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// The record shelf
// ---------------------------------------------------------------------------

/// What you were part-way through, as a run of tall cards.
///
/// Every card is a [PosterField] in its own record's colour, which is the same
/// idea the desktop spends on one card and this spends on all of them. The
/// desktop can afford to single one out because it has room for twelve covers
/// in a row and an enlarged first tile still leaves eleven; a phone shows two
/// and a bit, and one enlarged card there is not a shelf with emphasis, it is a
/// card with a sliver of a second one behind it.
///
/// So the first card is marked out by *treatment* rather than by size — a disc
/// instead of a cover, and a progress line along its bottom edge — and every
/// card on the row stays the same width. Rule 5 of the poster register asks for
/// asymmetry over grids, and this is where that rule runs out: two cards is not
/// a grid, and a row of two things where one is 40% wider than the other reads
/// as a layout error rather than as emphasis.
class _RecordShelf extends StatelessWidget {
  const _RecordShelf({
    required this.tracks,
    required this.padding,
    required this.queueTitle,
  });

  final List<Track> tracks;
  final EdgeInsets padding;
  final String queueTitle;

  /// How many cards are visible at once. The fraction is what reveals the cut
  /// card at the right edge, which is how the row says it scrolls without an
  /// arrow or a row of dots under it.
  static const _visibleCards = 2.2;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final available = constraints.maxWidth - padding.horizontal;
        // The ceiling is the grid's own minimum tile. A card wider than the
        // narrowest thing the album grid is willing to draw would make Home's
        // shelf the largest artwork in the product outside a poster screen.
        final width = (available / _visibleCards).clamp(
          140.0,
          AppSizes.gridMinTile,
        );
        final height = _RecordCard.heightFor(context, width);

        return SizedBox(
          height: height,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: padding,
            clipBehavior: Clip.none,
            // One card beyond the viewport, built before it is needed.
            //
            // The default reserve is 250 logical pixels regardless of what is
            // in the list, which on a shelf of 140-to-168pt cards is somewhere
            // between one card and two — so whether the next record exists
            // before it is scrolled to depends on a number that has nothing to
            // do with this shelf. It matters here more than on a vertical list
            // because of what a card contains: a cover has to be read off disk
            // and decoded, and a card that is built at the moment it becomes
            // visible decodes its cover during the fling. Stated as the card
            // and the gap after it, so the reserve stays exactly one record
            // whatever width the clamp above settles on.
            scrollCacheExtent: ScrollCacheExtent.pixels(width + AppSpace.sm),
            itemCount: tracks.length,
            separatorBuilder: (_, _) => const SizedBox(width: AppSpace.sm),
            itemBuilder: (context, index) => _RecordCard(
              track: tracks[index],
              queue: tracks,
              index: index,
              width: width,
              feature: index == 0,
              queueTitle: queueTitle,
            ),
          ),
        );
      },
    );
  }
}

/// One record on the shelf: a field in its own colour, the cover inset into the
/// top of it, and the song set on the field below.
///
/// The caption is set *on* the record's colour rather than under the card on
/// the page, which is the whole reason these are poster fields and not tiles.
/// It also means the ink is the field's computed black or white and never a
/// value read off the ground — [PosterField] pushes it into `DefaultTextStyle`
/// and [PosterSurface.inkOf] answers for anything that needs it explicitly.
///
/// [feature] swaps the cover for a spinning disc and adds a progress line along
/// the bottom edge. Only the first card gets it, and that reasoning has had to
/// be rewritten: the line used to answer "how far through is this", which was a
/// question with one answer on the whole shelf, because only the playing song
/// had a position at all. Every card can answer it now — [Track.lastPosition]
/// is a fact about each song rather than about the player — and it is still
/// only drawn once. Eight rails under eight covers is a progress report on
/// somebody's listening habits; one under the lead card is the shelf saying
/// *here is the thing to pick back up*, which is what the heading over it
/// promises.
class _RecordCard extends StatelessWidget {
  const _RecordCard({
    required this.track,
    required this.queue,
    required this.index,
    required this.width,
    required this.feature,
    required this.queueTitle,
  });

  final Track track;
  final List<Track> queue;
  final int index;
  final double width;
  final bool feature;
  final String queueTitle;

  /// The inset the cover, the caption and the control all share.
  static const _inset = AppSpace.sm;

  /// How tall a card of this width has to be.
  ///
  /// Computed from its parts rather than pinned at the reference's 250, and
  /// that is not pedantry: the caption is two lines of title over one of
  /// artist, and at the largest accessibility text size those three lines are
  /// nearly twice as tall as they are at the default. A card with a constant
  /// height is a card with an overflow stripe across it for anybody who has
  /// turned type up. Each line is rounded up independently for the reason
  /// [MediaTileLabel.heightFor] gives — that is what the text painter does, and
  /// reserving the unrounded figure leaves the row a fraction of a pixel short.
  static double heightFor(BuildContext context, double width) {
    final scaler =
        MediaQuery.maybeTextScalerOf(context) ?? TextScaler.noScaling;
    final titleLine =
        (scaler.scale(AppType.title.fontSize!) * AppType.title.height!)
            .ceilToDouble();
    final artistLine =
        (scaler.scale(AppType.metadata.fontSize!) * AppType.metadata.height!)
            .ceilToDouble();
    final caption = titleLine * 2 + artistLine;

    return _inset +
        coverFor(width) +
        _inset +
        math.max(caption, _FieldPlay._size) +
        _inset;
  }

  /// The cover, and the disc, are both sized off the card's own width so the
  /// two treatments occupy the same block of the card.
  static double coverFor(double width) => width - _inset * 2;

  @override
  Widget build(BuildContext context) {
    // Two selectors rather than a watch. The position ticks ten times a second
    // while a song plays and the controller notifies on buffering as well; only
    // these two facts change what a card draws, and the progress line below
    // takes its own updates straight off the stream.
    final isCurrent = context.select<PlayerController, bool>(
      (p) => p.current?.id == track.id,
    );
    final isPlaying =
        isCurrent && context.select<PlayerController, bool>((p) => p.isPlaying);

    // Starting the song — from where it was left, when it was left somewhere.
    //
    // One path for both cases, which it did not used to be. This card once
    // spelled the resume out itself — play, seek, raise the player — because
    // neither [playAndShow] nor `playAll` could express *and begin at 2:14*,
    // and it copied two of `playAndShow`'s guards to do it. That copy is gone:
    // `startAt` now lives on `playAll`, where every caller in the product
    // inherits it and where the one hard question about it is answered once.
    //
    // The hard question is what a position means after the queue has been
    // filtered for unplayable songs and rolled for shuffle, because the song
    // at the opening index is then not always the one asked for. It is
    // answered in `_openingPosition` rather than here, which is why this call
    // site can pass a resume point without knowing whether shuffle is on.
    //
    // `lastPosition` is null for a song played to its end, so the ordinary
    // case passes null and starts at the top without a branch.
    void start() => unawaited(
      playAndShow(
        context,
        queue,
        startIndex: index,
        queueTitle: queueTitle,
        startAt: track.lastPosition,
      ),
    );

    // The card and its control answer the same tap differently once the song is
    // already on. Pressing the card is "take me to this record", which is Now
    // Playing; pressing the control is "stop", which is the transport. Both
    // start the song when it isn't playing, so nothing is unreachable either
    // way — the desktop's feature card splits it the same way.
    void open() {
      if (isCurrent) {
        AppNavigator.openNowPlaying(context);
        return;
      }
      start();
    }

    final cover = coverFor(width);

    return Semantics(
      button: true,
      selected: isCurrent,
      label: joinParts([track.title, track.artist], separator: ', '),
      // The node carries the tap itself — see [_ShelfTitle] for why excluding
      // the children takes the action with it, and [_FeatureCard] for what
      // folding away the play control costs and why it is paid.
      onTap: open,
      excludeSemantics: true,
      // A card is a filled poster field, so a wash drawn behind it would be
      // hidden by the record's own colour. It compresses instead — see
      // [Pressable.cardScale], which is the same three percent every button in
      // the product already takes.
      child: Pressable(
        onTap: open,
        overlay: false,
        pressedScale: Pressable.cardScale,
        child: SizedBox(
          width: width,
          child: PosterField(
            artworkPath: track.artworkPath,
            seed: track.albumKey,
            // The card is a bounded poster, so it takes the hairline. On the
            // light ground a yellow record's field meets the near-white page
            // at about 1.3:1 and the card has no edge at all without it; see
            // [PosterField.bounded] for the whole argument.
            bounded: true,
            borderRadius: AppRadii.allLarge,
            child: Stack(
              children: [
                if (feature)
                  Positioned(
                    // Off the top-right corner and cropped by the card, the
                    // way the desktop's feature card crops its disc: a record
                    // part-way out of its sleeve rather than a picture of a
                    // record. Sized so the lower third stays clean field —
                    // the caption is set on the record's colour, and a title
                    // running over the black of the disc is the one place
                    // this composition can become unreadable.
                    top: -width * 0.06,
                    right: -width * 0.14,
                    child: VinylDisc(
                      size: width * 0.80,
                      label: track.album,
                      artworkPath: track.artworkPath,
                      spinning: isPlaying,
                    ),
                  )
                else
                  Positioned(
                    top: _inset,
                    left: _inset,
                    child: MusicArtwork(
                      size: cover,
                      shape: ArtworkShape.album,
                      path: track.artworkPath,
                      label: track.album,
                    ),
                  ),
                Positioned(
                  left: _inset,
                  right: _inset,
                  bottom: _inset,
                  child: _RecordCaption(
                    track: track,
                    isPlaying: isPlaying,
                    onPressed: () {
                      if (isCurrent) {
                        context.read<PlayerController>().togglePlayPause();
                        return;
                      }
                      start();
                    },
                  ),
                ),
                if (feature)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: _FeatureProgress(
                      isCurrent: isCurrent,
                      resumeFrom: track.lastPosition,
                      // The track's own tagged length, not the player's. The
                      // player's `duration` belongs to whatever is loaded,
                      // which on a card that is *not* the live track is a
                      // different song — dividing this song's abandoned
                      // position by that one's length draws a fraction of
                      // nothing.
                      length: track.duration,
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

/// What the card says: the song, the artist, and the one control on the field.
///
/// A widget of its own rather than a method on [_RecordCard], and the reason is
/// not tidiness. [PosterSurface.inkOf] walks *up* from the context it is given,
/// and a method's context is the card's own — which sits above the
/// [PosterField] the card builds, not inside it. Called from there it finds no
/// poster, falls back to the ground's `textPrimary`, and paints near-white type
/// on a yellow record's field with no error and no test failure to show for it.
/// Pulling the caption into a widget puts its element inside the field, where
/// the lookup answers with the ink the field actually decided on.
///
/// The phone's old full-width feature release split its caption out for exactly
/// this reason and said so in as many words. That composition has gone and the
/// trap has not, so the note travels with the widget that still needs it.
class _RecordCaption extends StatelessWidget {
  const _RecordCaption({
    required this.track,
    required this.isPlaying,
    required this.onPressed,
  });

  final Track track;
  final bool isPlaying;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                track.title,
                style: AppType.title.copyWith(
                  color: PosterSurface.inkOf(context),
                ),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              Text(
                track.artist,
                style: AppType.metadata.copyWith(
                  color: PosterSurface.inkSoftOf(context),
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
        const SizedBox(width: AppSpace.xs),
        // Ink, not the accent. The accent is itself a record's colour, and
        // dropping one record's colour onto another record's field is two hues
        // arguing — the design system's poster-mode exception to "play is
        // always a filled accent circle" exists for exactly this card.
        _FieldPlay(isPlaying: isPlaying, onPressed: onPressed),
      ],
    );
  }
}

/// How far through the song you are, along the bottom edge of the first card
/// on the shelf.
///
/// Not [ProgressLine], which is the product's progress bar and paints its
/// unfilled half in `surfaceRaised` — a colour belonging to the *page*. On a
/// field taken from a record that reads as a grey smear laid across the bottom
/// of the card. Both halves are drawn here in the poster's own ink instead, the
/// filled part solid and the rest of it stepped a long way back, which is the
/// same relationship at whatever colour the record turns out to be.
///
/// ## Two positions, and which one this is
///
/// This doc used to record an ambiguity and settle it the safe way: when the
/// card was merely the most recent thing played rather than the thing playing,
/// the line drew at zero, because the only position anywhere in reach belonged
/// to some other song and painting that here would have been a lie about this
/// one. The rail was kept empty so a filled one would read as progress when it
/// arrived.
///
/// [Track.lastPosition] is the position that was missing. It is this song's
/// own — where it was left, cleared when it was heard to the end — so the card
/// can now show where somebody actually stopped instead of a rail that is
/// honest and useless. Zero is still what a song nobody abandoned draws, which
/// is the same empty rail as before and means the same thing.
///
/// The [StreamBuilder] is the innermost thing on the card that rebuilds, so ten
/// updates a second cost three pixels of line rather than a poster field, a disc
/// and a caption — and it is only subscribed to on the live card. A resume mark
/// does not move until somebody plays the song, at which point [isCurrent] is
/// true and the stream is there.
class _FeatureProgress extends StatelessWidget {
  const _FeatureProgress({
    required this.isCurrent,
    required this.resumeFrom,
    required this.length,
  });

  /// Whether this card is the track under the needle. The live position is only
  /// this song's position while it is.
  final bool isCurrent;

  /// Where this song was left part-way through, or null if it never was — see
  /// [Track.lastPosition], which is null both for a song nobody abandoned and
  /// for one heard right the way through.
  final Duration? resumeFrom;

  /// This track's own length, for turning [resumeFrom] into a fraction.
  final Duration length;

  static const _height = 3.0;

  @override
  Widget build(BuildContext context) {
    final ink = PosterSurface.inkOf(context);

    if (!isCurrent) {
      final total = length.inMilliseconds;
      final left = resumeFrom?.inMilliseconds ?? 0;
      return _rail(
        ink,
        total <= 0 ? 0.0 : (left / total).clamp(0.0, 1.0).toDouble(),
      );
    }

    final player = context.read<PlayerController>();

    return StreamBuilder<Duration>(
      stream: player.positionStream,
      builder: (context, snapshot) {
        // Read fresh on every tick: a track's real duration arrives from the
        // engine after the source loads, and the tagged value stands in
        // meanwhile.
        final total = player.duration.inMilliseconds;
        final position = snapshot.data?.inMilliseconds ?? 0;
        final fraction = total <= 0
            ? 0.0
            : (position / total).clamp(0.0, 1.0).toDouble();

        return _rail(ink, fraction);
      },
    );
  }

  /// The line itself, shared by both cases so the resumed mark and the playing
  /// one cannot drift into two different-looking things.
  Widget _rail(Color ink, double fraction) {
    return SizedBox(
      height: _height,
      child: Stack(
        fit: StackFit.expand,
        children: [
          ColoredBox(color: ink.withValues(alpha: 0.22)),
          FractionallySizedBox(
            widthFactor: fraction,
            alignment: Alignment.centerLeft,
            child: ColoredBox(color: ink),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Recently added
// ---------------------------------------------------------------------------

/// The four newest songs, set directly on the page.
///
/// The reference calls this section "For you" and fills it with
/// recommendations. This one is called "Recently added" and holds the four
/// files that arrived most recently, which is what it actually is.
///
/// The sentence this used to cite — *no recommendations, no discovery, this is
/// a library the user already owns* — has been rewritten at the top of the
/// file now that the phone has grown [_DigModule], so the argument is restated
/// here rather than quoted. It was never about keeping the page short. A
/// heading that promises a recommender over a list sorted by import date is the
/// interface telling a small lie about itself, and it is the kind that gets
/// believed: somebody who reads "For you" over a record they already own goes
/// away thinking the app knows something about their taste that it does not.
/// The module at the foot of the page is allowed to suggest precisely because
/// it never claims that — it says where its album came from and never why —
/// and this section suggests nothing at all, so it says nothing at all.
///
/// ## No card, and no rules between the rows
///
/// This was a filled panel: `surface`, a 14pt corner, and an inset hairline
/// between each pair of songs. Four rows in a box is the shape every
/// cross-platform template reaches for, and on a page whose other two sections
/// are shelves of records standing on the canvas it read as the one part of
/// Home that had been imported from somewhere else. It was also the heaviest
/// object on the screen while carrying the least: a panel is a claim that what
/// is inside it is a single thing set apart from the page, and four songs under
/// a heading that already names them are neither.
///
/// So the box is gone and nothing has replaced it. The heading groups the rows,
/// the space above the heading separates them from the shelf before, and the
/// rows separate from each other the way every other list of songs in the
/// product does — by row height and by the edge of a cover. That is the
/// design system's own rule, written on [SectionHeader]: sections are separated
/// by space.
///
/// A [Column] rather than a sliver list, and that does not break the rule about
/// lazy lists: the rule is about never building a `for` loop over *the library*,
/// and this is four rows with the number four written into the caller. The
/// desktop's track table makes the same trade for the same reason.
class _RecentlyAdded extends StatelessWidget {
  const _RecentlyAdded({required this.tracks});

  final List<Track> tracks;

  /// What the queue is called once one of these rows starts playing.
  static const queueTitle = 'Recently added';

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < tracks.length; i++)
          _RecentSongRow(
            key: ValueKey(tracks[i].id),
            track: tracks[i],
            queue: tracks,
            index: i,
          ),
      ],
    );
  }
}

/// One of the newest songs, as the product's own song row.
///
/// This used to be a bespoke composition — a cover, two lines, a heart and an
/// ellipsis, laid out here — and the reason given was that it was *a row inside
/// a card, with a heart where the duration goes*, which the shared row could
/// only have expressed with a `card:` flag. That reasoning went with the card.
/// What is left is a song sitting directly on the page under a heading, which
/// is precisely and only what [MusicTrackRow] is, so this is that row with the
/// facts it cannot look up for itself passed in.
///
/// What the phone gains by it is everything the shared row has grown and this
/// section never had: a swipe towards the reading direction to like, a swipe
/// away from it for the actions menu, a long press that reaches the same menu,
/// the row height every other list is set at, and the haptics that confirm all
/// three. The ellipsis this row used to draw is gone with them — on a phone the
/// shared row does not draw one, because a permanently lit overflow button is a
/// fourth target on a row that has three, and the gesture reaches the same
/// menu.
///
/// A widget of its own rather than a `MusicTrackRow` built inside
/// [_RecentlyAdded], for the reason [_SavedSongRow] on the Library tab gives at
/// length: the like and the playback state have to be *selected* per row, and a
/// selector registered in a parent's build watches on behalf of every row it
/// builds — one heart tapped would redraw all four.
///
/// Nothing is drawn at the trailing edge — no duration, and none of the sync
/// marks a full song list carries. Four rows introducing what has just arrived
/// is not the list itself, and Home has one rule about this that the marks
/// would break: where a song lives is not written on this page, because it does
/// not change what the song is. The one exception is the exception the rule
/// itself names — a song that cannot be played *now* is drawn a step back and
/// says so when pressed, because that is a fact about whether it will play
/// rather than about where it is kept.
class _RecentSongRow extends StatelessWidget {
  const _RecentSongRow({
    required this.track,
    required this.queue,
    required this.index,
    super.key,
  });

  final Track track;

  /// The whole section, which is what a tap starts playing.
  final List<Track> queue;

  final int index;

  @override
  Widget build(BuildContext context) {
    _ensureLazyArtwork(context, track);
    _ensureLazyArtwork(context, track);
    // By hash rather than by id, because that is what a like is keyed by: the
    // same recording filed twice under two names is one like, and both copies
    // of it wear a filled heart.
    final liked = context.select<LibraryStore, bool>(
      (s) => s.isLikedHash(track.hash),
    );

    final isCurrent = context.select<PlayerController, bool>(
      (p) => p.current?.id == track.id,
    );
    final isPlaying =
        isCurrent && context.select<PlayerController, bool>((p) => p.isPlaying);

    // Selected on the value rather than watched for the notification: a sync
    // moving some other song leaves this identical and rebuilds nothing.
    //
    // No role test around it, unlike every other reach for this controller.
    // [MobileController] is registered by the mobile half of the app alone, and
    // reading for one on the computer is the easiest way to bring the Windows
    // build down (§7) — but [HomeScreen] chooses between two whole compositions
    // on the role before either is built, so nothing on this branch can be
    // reached from a desktop. Asking again here would be a test with one
    // possible answer.
    final standing = context.select<MobileController, TrackStanding>(
      (m) => m.standingFor(track),
    );

    return MusicTrackRow(
      track: track,
      isCurrent: isCurrent,
      isPlaying: isPlaying,
      dimmed: standing.isUnavailable,
      // Said as a place, not as a failure (§11), and spoken rather than drawn:
      // the row's second line stays the artist, because on this page the artist
      // is the only thing that tells one arrival from another.
      dimmedLabel: standing.deviceName == null
          ? 'in a library that is not connected'
          : 'on ${standing.deviceName}, offline',
      liked: liked,
      onToggleLike: () {
        // Answered in the hand, and answered on screen, before anything is sent
        // anywhere. The store writes the like to this device first and tells the
        // computer afterwards, so there is nothing here to wait for.
        Haptics.toggle();
        context.read<LibraryStore>().toggleLiked(track.id);
      },
      // A song that cannot be played answers the tap by saying why, rather than
      // starting a queue that would silently skip it — the player *would* skip
      // it, and a tap that appears to do nothing looks like a bug in the app
      // rather than a computer being asleep.
      onTap: standing.isUnavailable
          ? () => showUnavailableTrack(context, track, standing)
          : () => playAndShow(
              context,
              queue,
              startIndex: index,
              queueTitle: _RecentlyAdded.queueTitle,
            ),
      onMore: () {
        // The press is answered in the hand before the sheet arrives.
        Haptics.press();
        showTrackActions(
          context,
          track,
          queueTitle: _RecentlyAdded.queueTitle,
          standing: standing,
        );
      },
      onContextMenu: () => showTrackActions(
        context,
        track,
        queueTitle: _RecentlyAdded.queueTitle,
        standing: standing,
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// The fallback dig card
// ---------------------------------------------------------------------------

/// The one record offered in place of "Recently added" when there is nothing
/// recently added to show.
///
/// A single [DigCard] rather than a [DigModule]. [DigModule] is a shelf: a row
/// of cards with a "Shuffle another" button that steps a whole window along a
/// ranking, and that apparatus exists to let several picks sit side by side
/// and be turned down together. A record standing in for one missing section
/// is not that — it is one album, in the one slot a list of new songs would
/// otherwise have occupied — and reaching for the shelf widget here would mean
/// explaining a shuffle control with a window of one card and nothing further
/// along the ranking for it to step to.
///
/// Sized the way [DigModule] sizes its own cards — clamped between 140 and
/// [AppSizes.gridMinTile] — so a record standing in for "Recently added" reads
/// as the same kind of object as one sitting in the row further down the page,
/// not a size invented for this one slot. Left-aligned rather than stretched
/// to the width of the phone: [DigCard] is a square cover with a caption under
/// it, and stretching that square edge to edge would make the cover the
/// largest piece of artwork on the page for no reason better than filling a
/// slot four rows of songs used to occupy.
class _FallbackDigCard extends StatelessWidget {
  const _FallbackDigCard({required this.pick});

  final DiscoveryPick pick;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth.clamp(140.0, AppSizes.gridMinTile);
        return Align(
          alignment: Alignment.centerLeft,
          child: DigCard(pick: pick, width: width),
        );
      },
    );
  }
}

// ---------------------------------------------------------------------------
// Empty states
// ---------------------------------------------------------------------------

/// What the computer shows before it has been pointed at any music.
class _DesktopEmptyState extends StatelessWidget {
  const _DesktopEmptyState();

  @override
  Widget build(BuildContext context) {
    final desktop = context.watch<DesktopController>();

    if (desktop.isScanning) return _ScanningState(desktop: desktop);

    if (!desktop.hasFolder) {
      // This used to ask which folder the music was in, which is the one
      // question a lot of people cannot answer — music arrives over years,
      // from a dozen places, and ends up in as many folders. Asked to name
      // one, the honest answer is "I store it in many places", and a folder
      // picker has nothing to offer that. So the first thing the app does is
      // go and look, and the picker is still here for anybody who does know.
      return EmptyState(
        headline: 'LET ME FIND\nYOUR MUSIC.',
        message:
            'Music has a way of ending up in several folders at once. '
            'Swayve can look around this computer, show you what it found, '
            'and bring it together into one library.',
        actionLabel: 'Find my music',
        onAction: () => unawaited(openSetup(context)),
      );
    }

    return EmptyState(
      headline: 'NOTHING\nPLAYABLE.',
      message:
          'Nothing playable was found in ${desktop.musicFolder}. '
          'Supported formats are MP3, M4A, AAC, FLAC and WAV.',
      actionLabel: 'Find my music',
      onAction: () => unawaited(openSetup(context)),
      tone: EmptyTone.warning,
    );
  }
}

/// The scan, while it runs.
class _ScanningState extends StatelessWidget {
  const _ScanningState({required this.desktop});

  final DesktopController desktop;

  @override
  Widget build(BuildContext context) {
    final progress = desktop.scanProgress;
    final width = MediaQuery.sizeOf(context).width;

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.lg),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('READING\nYOUR MUSIC.', style: AppType.heroFor(width)),
              const SizedBox(height: AppSpace.md),
              UtilityLabel(
                'Files',
                trailing: progress == null
                    ? 'Looking'
                    : '${progress.processed} of ${progress.total}',
              ),
              const SizedBox(height: AppSpace.lg),
              ProgressLine(value: progress?.fraction),
              if (progress?.currentFile != null) ...[
                const SizedBox(height: AppSpace.sm),
                Text(
                  progress!.currentFile!,
                  // A file path streaming past at ten updates a second is
                  // reassurance rather than something to read, so it takes the
                  // disabled step instead of inheriting the primary ink the
                  // headline above it is set in.
                  style: AppType.caption.copyWith(
                    color: context.music.textDisabled,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// What the phone shows before anything has reached it.
class _MobileEmptyState extends StatelessWidget {
  const _MobileEmptyState();

  @override
  Widget build(BuildContext context) {
    return EmptyState(
      headline: 'NOTHING\nHERE YET.',
      // Home is empty, not the app. Explore reaches every service this phone
      // has a plugin for and needs nothing paired to do it, so the first
      // sentence somebody reads should point at music rather than at setup.
      // Pairing a computer is one way to fill this page and no longer the only
      // one, and an empty Home that opens with a QR-code errand reads like a
      // player that cannot play a note until you go and find a PC.
      //
      // The pairing route is moved a tap out rather than buried: Explore's own
      // libraries row leads to it, which is where it belongs now that a paired
      // computer is one source among several rather than the precondition for
      // all of them.
      message:
          'Head to Explore to find something to play. Whatever you '
          'listen to turns up here.',
      actionLabel: 'Go to Explore',
      onAction: () => ShellNavigation.goToTab(ShellNavigation.exploreTab),
    );
  }
}
