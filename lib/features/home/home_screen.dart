import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../app/shell/nav_destination.dart';
import '../../core/models/track.dart';
import '../../core/services/app_role.dart';
import '../../core/services/library_store.dart';
import '../../core/services/player_controller.dart';
import '../../core/utils/formatting.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/app_page.dart';
import '../../design/design.dart';
import '../../desktop/desktop_controller.dart';
import '../library/like_actions.dart';
import '../library/track_list_view.dart';
import '../player/play_actions.dart';
import '../setup/setup_screen.dart';
import '../sync/sync_status_chip.dart';

/// The landing screen on both platforms.
///
/// It answers "what's new and what was I listening to?" — nothing more. No
/// recommendations, no discovery: this is a library the user already owns.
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
      return SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (role.isMobile) const _HeaderActions(),
            Expanded(
              child: role.isDesktop
                  ? const _DesktopEmptyState()
                  : const _MobileEmptyState(),
            ),
          ],
        ),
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
            onTap: () => ShellNavigation.goToDestination(ShellDestination.songs),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(top: AppSpace.md),
              child: _RecentShelf(tracks: recentlyPlayed, padding: pad),
            ),
          ),
        ],

        if (newSongs.isNotEmpty) ...[
          _sliverHeader(
            padding: pad,
            title: 'New songs',
            onTap: () => ShellNavigation.goToDestination(ShellDestination.songs),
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
            onTap: () => ShellNavigation.goToDestination(ShellDestination.artists),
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
      padding: EdgeInsets.fromLTRB(
        padding.left,
        AppSpace.xl,
        padding.right,
        0,
      ),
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
          style: AppType.heading.copyWith(fontSize: 34, letterSpacing: -1.0),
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

/// A section heading with a chevron after it.
///
/// The chevron is part of the title rather than a "See all" at the other end of
/// the row: at this size the heading *is* the link, and a second affordance
/// eight hundred pixels away is a second thing to find.
class _ShelfTitle extends StatefulWidget {
  const _ShelfTitle({required this.title, required this.onTap});

  final String title;
  final VoidCallback onTap;

  @override
  State<_ShelfTitle> createState() => _ShelfTitleState();
}

class _ShelfTitleState extends State<_ShelfTitle> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.centerLeft,
      child: Semantics(
        button: true,
        header: true,
        label: widget.title,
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
        onTap: widget.onTap,
        excludeSemantics: true,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: GestureDetector(
            onTap: widget.onTap,
            behavior: HitTestBehavior.opaque,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  widget.title,
                  style: AppType.section.copyWith(fontSize: 22),
                ),
                AnimatedSlide(
                  offset: _hovered ? const Offset(0.18, 0) : Offset.zero,
                  duration: AppMotion.of(context, AppMotion.fast),
                  curve: AppMotion.curve,
                  child: Icon(
                    Icons.chevron_right_rounded,
                    size: 24,
                    color: _hovered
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
  const _RecentShelf({required this.tracks, required this.padding});

  final List<Track> tracks;
  final EdgeInsets padding;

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
                );
              }
              return SizedBox(
                width: tile,
                child: _CoverTile(
                  track: tracks[index],
                  queue: tracks,
                  index: index,
                  size: tile,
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
  });

  final Track track;
  final List<Track> queue;
  final double width;

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerController>();
    final isCurrent = player.current?.id == track.id;
    final isPlaying = isCurrent && player.isPlaying;

    return Semantics(
      button: true,
      label: '${track.title}, ${track.artist}',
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
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: () => AppNavigator.openNowPlaying(context),
          behavior: HitTestBehavior.opaque,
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
                      child: _Disc(
                        track: track,
                        size: width * 0.62,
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
                                Expanded(child: _FeatureCardCaption(track: track)),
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
                                      queueTitle: 'Recently played',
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

/// The record, as an object: an ink disc, three grooves, the cover clipped into
/// a circular label and the spindle punched through in the field's colour.
///
/// Turns while the song is playing and stops dead when it is paused — a paused
/// song over a spinning record is the interface lying about what the audio
/// engine is doing.
class _Disc extends StatefulWidget {
  const _Disc({
    required this.track,
    required this.size,
    required this.spinning,
  });

  final Track track;
  final double size;
  final bool spinning;

  @override
  State<_Disc> createState() => _DiscState();
}

class _DiscState extends State<_Disc> with SingleTickerProviderStateMixin {
  // Slow. A record turning at anything like a readable speed is a novelty; at
  // twelve seconds a revolution it is barely motion, which is what keeps it
  // from competing with the music underneath it.
  late final AnimationController _spin = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 12),
  );

  @override
  void initState() {
    super.initState();
    if (widget.spinning) _spin.repeat();
  }

  @override
  void didUpdateWidget(_Disc old) {
    super.didUpdateWidget(old);
    if (widget.spinning == old.spinning) return;
    if (widget.spinning) {
      _spin.repeat();
    } else {
      _spin.stop();
    }
  }

  @override
  void dispose() {
    _spin.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = PosterSurface.maybeOf(context);
    // Off a poster the disc is drawn in the page's own values, which is why the
    // fallbacks are theme lookups rather than the dark constants: on the light
    // ground a near-white record with a near-black spindle is the negative of
    // what this composition means.
    final ink = palette?.ink ?? context.music.textPrimary;
    final field = palette?.field ?? context.music.canvas;

    final size = widget.size;
    final label = size * 0.44;
    final hole = math.max(size * 0.035, 6.0);
    // The groove is the field showing through the ink, never a third hue
    // invented for the purpose.
    final groove = field.withValues(alpha: 0.16);

    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;

    final disc = SizedBox(
      width: size,
      height: size,
      child: Stack(
        alignment: Alignment.center,
        children: [
          DecoratedBox(
            decoration: BoxDecoration(shape: BoxShape.circle, color: ink),
            child: const SizedBox.expand(),
          ),
          _Groove(diameter: size * 0.93, color: groove),
          _Groove(diameter: size * 0.78, color: groove),
          _Groove(diameter: size * 0.60, color: groove),
          ClipOval(
            child: MusicArtwork(
              size: label,
              shape: ArtworkShape.album,
              path: widget.track.artworkPath,
              label: widget.track.album,
            ),
          ),
          Container(
            width: hole,
            height: hole,
            decoration: BoxDecoration(shape: BoxShape.circle, color: field),
          ),
        ],
      ),
    );

    if (reduceMotion) return disc;

    return RotationTransition(turns: _spin, child: disc);
  }
}

/// One hairline ring on the disc.
class _Groove extends StatelessWidget {
  const _Groove({required this.diameter, required this.color});

  final double diameter;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: diameter,
      height: diameter,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: color),
      ),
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
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: onPressed,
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
      ),
    );
  }
}

/// One song on the shelf: its cover, its name, its artist.
class _CoverTile extends StatefulWidget {
  const _CoverTile({
    required this.track,
    required this.queue,
    required this.index,
    required this.size,
  });

  final Track track;
  final List<Track> queue;
  final int index;
  final double size;

  @override
  State<_CoverTile> createState() => _CoverTileState();
}

class _CoverTileState extends State<_CoverTile> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final track = widget.track;
    final music = context.music;

    return Semantics(
      button: true,
      label: '${track.title}, ${track.artist}',
      // The node carries the tap itself — see [_ShelfTitle] for why excluding
      // the children takes the action with it.
      //
      // Nothing is lost to the exclusion here. The play circle that slides in
      // on hover looks like a nested control and is not one: it has no gesture
      // of its own, so the whole tile is a single target and a pointer landing
      // anywhere on it starts the song. The circle is the affordance drawn for
      // a mouse, and the label above already says what pressing does.
      onTap: () => playAndShow(
        context,
        widget.queue,
        startIndex: widget.index,
        queueTitle: 'Recently played',
      ),
      excludeSemantics: true,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onTap: () => playAndShow(
            context,
            widget.queue,
            startIndex: widget.index,
            queueTitle: 'Recently played',
          ),
          behavior: HitTestBehavior.opaque,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Stack(
                children: [
                  MusicArtwork(
                    size: widget.size,
                    shape: ArtworkShape.album,
                    path: track.artworkPath,
                    label: track.album,
                  ),
                  Positioned(
                    right: AppSpace.xs,
                    bottom: AppSpace.xs,
                    child: AnimatedSlide(
                      offset: _hovered ? Offset.zero : const Offset(0, 0.25),
                      duration: AppMotion.of(context, AppMotion.fast),
                      curve: AppMotion.curve,
                      child: AnimatedOpacity(
                        opacity: _hovered ? 1 : 0,
                        duration: AppMotion.of(context, AppMotion.fast),
                        child: Container(
                          width: 36,
                          height: 36,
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
  bool _hovered = false;

  static const _artwork = 36.0;

  @override
  Widget build(BuildContext context) {
    final track = widget.track;
    final music = context.music;
    final titleColor =
        widget.isCurrent ? music.nowPlaying : music.textPrimary;

    final song = Semantics(
      button: true,
      selected: widget.isCurrent,
      label: '${track.title}, ${track.artist}',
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
                          style: AppType.body.copyWith(
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                            color: titleColor,
                          ),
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
                    style: AppType.metadata.copyWith(
                      color: music.textSecondary,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Expanded(
                  flex: _albumFlex,
                  child: Text(
                    track.album,
                    style: AppType.metadata.copyWith(
                      color: music.textSecondary,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                SizedBox(
                  width: _durationWidth,
                  child: Text(
                    formatDuration(track.duration),
                    style: AppType.monoSmall.copyWith(
                      color: music.textSecondary,
                    ),
                    textAlign: TextAlign.right,
                  ),
                ),
        ],
      ),
    );

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        onSecondaryTap: () => showTrackActions(context, track),
        behavior: HitTestBehavior.opaque,
        // The row's semantics are [song]'s. Left in, this detector would add a
        // second tappable node with no label around the labelled one.
        excludeFromSemantics: true,
        child: AnimatedContainer(
          duration: AppMotion.of(context, AppMotion.instant),
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpace.xs,
            vertical: AppSpace.xs,
          ),
          decoration: BoxDecoration(
            color: _hovered ? music.surfaceRaised : const Color(0x00000000),
            borderRadius: AppRadii.allSmall,
          ),
          child: Row(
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
                  opacity: _hovered ? 1 : 0,
                  duration: AppMotion.of(context, AppMotion.instant),
                  child: IgnorePointer(
                    ignoring: !_hovered,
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
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Phone
// ---------------------------------------------------------------------------

/// Sync, in the corner of the screen the phone lands on.
///
/// It used to be sync *and* settings, because a phone with three tabs had
/// nowhere else to put a way into settings and the corner of the landing screen
/// was the least bad answer. Settings is a tab now, so the button has gone: a
/// destination that is permanently on the tab bar does not also need a shortcut
/// on one screen, and two ways in from two different registers is how a person
/// ends up unsure whether they are the same place.
///
/// The reference this screen was rebuilt against has a notification bell and an
/// avatar in this corner. Neither exists in this product — there is no account
/// and nothing notifies — so rather than invent them the corner keeps the one
/// piece of status a phone genuinely has, which is whether its library is
/// current with the computer.
class _HeaderActions extends StatelessWidget {
  const _HeaderActions();

  @override
  Widget build(BuildContext context) {
    final gutter = Layout.gutter(Layout.of(context));

    return Padding(
      padding: EdgeInsets.fromLTRB(gutter, AppSpace.xs, gutter - AppSpace.xs, 0),
      child: const Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [SyncStatusChip()],
      ),
    );
  }
}

/// Home on a phone: a greeting, the records you were just listening to, the
/// songs that have just arrived, and one way into the sound tuner.
///
/// This is a rebuild, and it gives up a register the phone used to have. The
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
class _MobileHome extends StatelessWidget {
  const _MobileHome({required this.library});

  final LibraryStore library;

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
    final recent = <Track>[
      ?current,
      ...library.recentlyPlayed.where((t) => t.id != current?.id),
    ].take(8).toList();

    // Four, because the card below draws exactly four rows and a card that
    // silently drops its fifth row is worse than a section that asks for what
    // it can show.
    final newSongs = library.recentlyAdded.take(4).toList();

    return CustomScrollView(
      slivers: [
        const SliverToBoxAdapter(child: _HeaderActions()),
        SliverPadding(
          padding: EdgeInsets.fromLTRB(gutter, AppSpace.xs, gutter, 0),
          sliver: SliverToBoxAdapter(child: _MobileMasthead(library: library)),
        ),

        if (recent.isNotEmpty) ...[
          _header('Recently played', pad),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(top: AppSpace.md),
              child: _RecordShelf(tracks: recent, padding: pad),
            ),
          ),
        ],

        if (newSongs.isNotEmpty) ...[
          _header('New songs', pad),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(gutter, AppSpace.md, gutter, 0),
            sliver: SliverToBoxAdapter(child: _SongCard(tracks: newSongs)),
          ),
        ],

        SliverPadding(
          padding: EdgeInsets.fromLTRB(gutter, AppSpace.xl, gutter, 0),
          sliver: const SliverToBoxAdapter(child: _SoundEngineerCard()),
        ),

        SliverToBoxAdapter(
          child: SizedBox(
            height: listBottomPadding(
              context,
              extra: AppSizes.miniPlayerHeight,
            ).bottom,
          ),
        ),
      ],
    );
  }

  /// A section heading with "See all" at the other end of the row.
  ///
  /// No count beside the title, which every other [SectionHeader] on the phone
  /// carries. The number is honest on a section that shows everything it has —
  /// "Artists / 84" — and a lie on these two, which show eight of twenty and
  /// four of forty. "See all" is what says there is more, and it says it as a
  /// place to go rather than as a figure to interpret.
  ///
  /// Both headings lead to the Library tab rather than pushing a screen: the
  /// library is a place in this app, not a page, and pushing it would leave two
  /// libraries with two scroll positions (see [ShellNavigation.goToTab]).
  static Widget _header(String title, EdgeInsets padding) {
    return SliverPadding(
      padding: EdgeInsets.fromLTRB(
        padding.left,
        AppSpace.xl,
        padding.right,
        0,
      ),
      sliver: SliverToBoxAdapter(
        child: SectionHeader(
          title: title,
          actionLabel: 'See all',
          onAction: () => ShellNavigation.goToTab(ShellNavigation.libraryTab),
        ),
      ),
    );
  }
}

/// The greeting, and the shape of the library under it.
///
/// An inversion of the reference, and worth naming as one. The reference sets a
/// small grey line over a very large bold name — the account holder's. There is
/// no account in this product and never will be, so rather than leave the
/// largest type on the page saying nothing, the two lines swap jobs: the
/// greeting takes the display size and the counts become the small quiet line
/// underneath it.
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
/// Two counts rather than the desktop's three. Songs and albums are what a
/// library *is*; "on device" is what a phone specifically has to answer, and it
/// is the one of the pair somebody actually checks before going out.
class _MobileMasthead extends StatelessWidget {
  const _MobileMasthead({required this.library});

  final LibraryStore library;

  @override
  Widget build(BuildContext context) {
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
        const SizedBox(height: AppSpace.xs),
        Wrap(
          spacing: AppSpace.lg,
          runSpacing: AppSpace.xxs,
          children: [
            UtilityLabel('Songs', trailing: '${library.trackCount}'),
            UtilityLabel('On device', trailing: '${library.downloadedCount}'),
          ],
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// The record shelf
// ---------------------------------------------------------------------------

/// What you were just listening to, as a run of tall cards.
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
  const _RecordShelf({required this.tracks, required this.padding});

  final List<Track> tracks;
  final EdgeInsets padding;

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
        final width =
            (available / _visibleCards).clamp(140.0, AppSizes.gridMinTile);
        final height = _RecordCard.heightFor(context, width);

        return SizedBox(
          height: height,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: padding,
            clipBehavior: Clip.none,
            itemCount: tracks.length,
            separatorBuilder: (_, _) => const SizedBox(width: AppSpace.sm),
            itemBuilder: (context, index) => _RecordCard(
              track: tracks[index],
              queue: tracks,
              index: index,
              width: width,
              feature: index == 0,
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
/// the bottom edge. Only the first card gets it, and only the first card should:
/// the line answers "how far through is this", which is a question with one
/// answer on the whole shelf.
class _RecordCard extends StatelessWidget {
  const _RecordCard({
    required this.track,
    required this.queue,
    required this.index,
    required this.width,
    required this.feature,
  });

  final Track track;
  final List<Track> queue;
  final int index;
  final double width;
  final bool feature;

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
    final scaler = MediaQuery.maybeTextScalerOf(context) ?? TextScaler.noScaling;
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
    final isCurrent =
        context.select<PlayerController, bool>((p) => p.current?.id == track.id);
    final isPlaying =
        isCurrent && context.select<PlayerController, bool>((p) => p.isPlaying);

    void start() => playAndShow(
          context,
          queue,
          startIndex: index,
          queueTitle: 'Recently played',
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
      label: '${track.title}, ${track.artist}',
      // The node carries the tap itself — see [_ShelfTitle] for why excluding
      // the children takes the action with it, and [_FeatureCard] for what
      // folding away the play control costs and why it is paid.
      onTap: open,
      excludeSemantics: true,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: open,
          behavior: HitTestBehavior.opaque,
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
                      child: _Disc(
                        track: track,
                        size: width * 0.80,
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
                      child: _FeatureProgress(isCurrent: isCurrent),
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

/// How far through the song you are, along the bottom edge of the one card
/// that is playing.
///
/// Not [ProgressLine], which is the product's progress bar and paints its
/// unfilled half in `surfaceRaised` — a colour belonging to the *page*. On a
/// field taken from a record that reads as a grey smear laid across the bottom
/// of the card. Both halves are drawn here in the poster's own ink instead, the
/// filled part solid and the rest of it stepped a long way back, which is the
/// same relationship at whatever colour the record turns out to be.
///
/// The [StreamBuilder] is the innermost thing on the card that rebuilds, so ten
/// updates a second cost three pixels of line rather than a poster field, a disc
/// and a caption.
class _FeatureProgress extends StatelessWidget {
  const _FeatureProgress({required this.isCurrent});

  /// False while the shelf's first card is merely the most recent thing played
  /// rather than the thing playing. The line still draws — an empty rail at the
  /// foot of the feature card is what makes the filled one legible as progress
  /// when it arrives — but it draws at zero rather than at whatever position
  /// some other song happens to be at.
  final bool isCurrent;

  static const _height = 3.0;

  @override
  Widget build(BuildContext context) {
    final player = context.read<PlayerController>();
    final ink = PosterSurface.inkOf(context);

    return StreamBuilder<Duration>(
      stream: player.positionStream,
      builder: (context, snapshot) {
        // Read fresh on every tick: a track's real duration arrives from the
        // engine after the source loads, and the tagged value stands in
        // meanwhile.
        final total = player.duration.inMilliseconds;
        final position = snapshot.data?.inMilliseconds ?? 0;
        final fraction = (!isCurrent || total <= 0)
            ? 0.0
            : (position / total).clamp(0.0, 1.0).toDouble();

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
      },
    );
  }
}

// ---------------------------------------------------------------------------
// New songs
// ---------------------------------------------------------------------------

/// The four newest songs, as one card of rows.
///
/// The reference calls this section "For you" and fills it with
/// recommendations. This product does not have any and is not going to: the
/// sentence at the top of this file — *no recommendations, no discovery, this
/// is a library the user already owns* — is a product decision, not a note
/// about what has been built so far. A heading that promises a recommender over
/// a list of the four most recently imported files is the interface telling a
/// small lie about itself, and it is the kind that gets believed. So the
/// composition is the reference's and the heading is honest: these are the
/// songs that have just arrived, which together with the shelf above it is
/// exactly the two questions Home says it answers.
///
/// A [Column] rather than a sliver list, and that does not break the rule about
/// lazy lists: the rule is about never building a `for` loop over *the library*,
/// and this is four rows with the number four written into the caller. The
/// desktop's track table makes the same trade for the same reason.
class _SongCard extends StatelessWidget {
  const _SongCard({required this.tracks});

  final List<Track> tracks;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    return DecoratedBox(
      decoration: BoxDecoration(
        color: music.surface,
        borderRadius: AppRadii.allLarge,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < tracks.length; i++) ...[
            if (i > 0)
              Divider(
                height: 1,
                thickness: 1,
                // Inset to the row's own padding rather than run to the card's
                // edge, so the hairline never has to meet a corner radius —
                // a rule that stops short of the curve reads as deliberate,
                // one that runs into it reads as a clipping bug.
                indent: AppSpace.md,
                endIndent: AppSpace.md,
                color: music.divider,
              ),
            _SongCardRow(track: tracks[i], queue: tracks, index: i),
          ],
        ],
      ),
    );
  }
}

/// One song inside that card: cover, title, artist, a heart and an overflow.
///
/// Deliberately not [MusicTrackRow]. That widget is the product's *two-line
/// list row* — the thing every list of songs in the app is made of, sitting
/// directly on the page with its own hover, selection and sync affordances —
/// and this is a row inside a card, with a heart where the duration goes. Bending
/// the shared row into both shapes would mean a `card:` flag that half the
/// callers pass, and the two would then drift apart one flag at a time.
///
/// The reference puts an "E" explicit badge on some of these rows. There is no
/// explicit flag anywhere in this data model — not on [Track], not in the tags
/// the scanner reads, not in the wire payload — so there is nothing to draw and
/// it is left out rather than approximated. Inventing a badge that is right by
/// accident on some songs is worse than not having one.
class _SongCardRow extends StatelessWidget {
  const _SongCardRow({
    required this.track,
    required this.queue,
    required this.index,
  });

  final Track track;
  final List<Track> queue;
  final int index;

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    final isCurrent =
        context.select<PlayerController, bool>((p) => p.current?.id == track.id);

    void play() => playAndShow(
          context,
          queue,
          startIndex: index,
          queueTitle: 'New songs',
        );

    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpace.md,
        vertical: AppSpace.sm,
      ),
      child: Row(
        children: [
          // Three semantic nodes, not one. Every other row in the product
          // collapses to a single node and folds its overflow button away with
          // it, because that menu is also reachable by long-press. The heart is
          // not: liking a song has no other route from this screen, and a
          // control that only exists for people who can see it is not a
          // control. So the song is one button, the heart is a second and the
          // overflow is a third, and the exclusion stops at the song's own half
          // of the row rather than swallowing the two beside it.
          Expanded(
            child: Semantics(
              button: true,
              selected: isCurrent,
              label: '${track.title}, ${track.artist}',
              onTap: play,
              excludeSemantics: true,
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  onTap: play,
                  onSecondaryTap: () => showTrackActions(context, track),
                  behavior: HitTestBehavior.opaque,
                  child: Row(
                    children: [
                      MusicArtwork(
                        size: AppSizes.rowArtwork,
                        shape: ArtworkShape.album,
                        path: track.artworkPath,
                        label: track.album,
                      ),
                      const SizedBox(width: AppSpace.sm),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              track.title,
                              style: AppType.title.copyWith(
                                color: isCurrent
                                    ? music.nowPlaying
                                    : music.textPrimary,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            Text(
                              track.artist,
                              style: AppType.metadata.copyWith(
                                color: music.textSecondary,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          // The shared heart, at the transport's size rather than a row's: this
          // one stands beside an overflow button in a card, not at the end of
          // a dense list.
          TrackLikeButton(
            track: track,
            iconSize: 20,
            target: AppSizes.minTouchTarget,
          ),
          TransportButton(
            icon: Icons.more_horiz_rounded,
            semanticLabel: 'More actions for ${track.title}',
            size: AppSizes.minTouchTarget,
            iconSize: 20,
            onPressed: () => showTrackActions(context, track),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Sound Engineer
// ---------------------------------------------------------------------------

/// The one promotion on the page: the listening test that tunes the equaliser
/// to the ears using it.
///
/// It earns a card rather than a settings row because it is the only thing in
/// the product that a person would never find by looking for it — nobody opens
/// Settings hoping to be given a hearing test — and because what it changes is
/// how every song afterwards sounds. It goes to [AppNavigator.openSoundTuner],
/// which is the test itself, and not to `openSound`, which is the equaliser's
/// settings page: "tune now" promises the thing that does the tuning for you.
///
/// **The gradient.** The reference paints this card with a two-stop
/// lavender-to-pink gradient, and it is not used here. The design system names
/// a 24pt radius on a full-height column as "the single most reliable way to
/// make an application look like a template" and then bans gradient backgrounds
/// outright in rule 6 — no `BackdropFilter`, no glass, no gradient backgrounds,
/// no big shadows, separate with surface value, space and type. That rule is
/// load-bearing in a product whose entire colour language is *flat fields taken
/// from records*: a lavender-to-pink ramp is the one thing on the page that
/// came from neither the artwork nor the ground, and it would be the first
/// thing anybody's eye lands on. The weight is bought instead from
/// `accentWash`, which is a flat 14% of the live accent — so the card is tinted
/// by whatever is playing, the way everything else that is tinted at all is,
/// and it is still unmistakably the loudest block on the page.
///
/// The accent appears twice on this card, in the wash and in the button, which
/// is the most any single card in the product spends. It is the whole of the
/// page's accent budget and nothing else on Home takes any: the shelf's play
/// controls are drawn in their own poster's ink, and the heart is drawn in the
/// page's.
class _SoundEngineerCard extends StatelessWidget {
  const _SoundEngineerCard();

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    return DecoratedBox(
      decoration: BoxDecoration(
        color: music.accentWash,
        borderRadius: AppRadii.allLarge,
      ),
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.md),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // A flat ink tile with the glyph knocked out of it, not a pastel
            // rounded square with a tinted icon inside. The second is the stock
            // template mark, and on a card that is already accent-tinted it
            // would be a tint on a tint.
            Container(
              width: AppSizes.minTouchTarget,
              height: AppSizes.minTouchTarget,
              decoration: BoxDecoration(
                color: music.textPrimary,
                borderRadius: AppRadii.allMedium,
              ),
              child: Icon(
                Icons.graphic_eq_rounded,
                size: 22,
                color: music.canvas,
              ),
            ),
            const SizedBox(width: AppSpace.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('Sound Engineer', style: AppType.title),
                  const SizedBox(height: AppSpace.xxs),
                  Text(
                    'Personalize how your music sounds to your ears.',
                    style: AppType.metadata.copyWith(
                      color: music.textSecondary,
                    ),
                  ),
                  const SizedBox(height: AppSpace.sm),
                  // [AppButton] rather than a shape built here. The reference's
                  // button is a full pill; this one is the product's 6pt corner,
                  // because pill rounding in this design system is reserved for
                  // shapes where it carries meaning — a transport control, a
                  // selected filter chip, a progress track — and a promotional
                  // call to action is none of those. Drawing a bespoke pill in
                  // this file would also be the one thing "the app's only
                  // button" exists to prevent.
                  AppButton(
                    label: 'Tune now',
                    size: AppButtonSize.small,
                    onPressed: () => AppNavigator.openSoundTuner(context),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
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
        message: 'Music has a way of ending up in several folders at once. '
            'Swayve can look around this computer, show you what it found, '
            'and bring it together into one library.',
        actionLabel: 'Find my music',
        onAction: () => unawaited(openSetup(context)),
      );
    }

    return EmptyState(
      headline: 'NOTHING\nPLAYABLE.',
      message: 'Nothing playable was found in ${desktop.musicFolder}. '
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

/// What the phone shows before it has met a computer.
class _MobileEmptyState extends StatelessWidget {
  const _MobileEmptyState();

  @override
  Widget build(BuildContext context) {
    return EmptyState(
      headline: 'NOTHING\nHERE YET.',
      message: 'Open Swayve on your PC, choose Pair Phone, and scan the '
          'code. Your music transfers over Wi‑Fi and stays on this phone.',
      actionLabel: 'Connect',
      onAction: () => AppNavigator.openSync(context),
    );
  }
}
