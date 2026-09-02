import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../app/theme/platform.dart';
import '../../core/audio/audio_quality.dart';
import '../../core/models/track.dart';
import '../../core/services/library_store.dart';
import '../../core/services/player_controller.dart';
import '../../core/utils/formatting.dart';
import '../../design/design.dart';
import '../library/track_list_view.dart';
import 'queue_sheet.dart';
import 'seek_hold.dart';

/// The transport strip pinned to the bottom of the desktop window.
///
/// Three columns, and the shape is the one every desktop music player has
/// settled on because it is the one that works: what is playing on the left,
/// the controls in the middle of the *window* rather than the middle of what is
/// left over, and the things you reach for once a session on the right.
///
/// Solid, with a single hairline along its top edge and no shadow under it.
/// Nothing scrolls beneath this bar, so blurring here would cost a backdrop
/// pass to reveal a flat colour, and an elevation would be depth stated twice.
///
/// The middle column carries the one filled circle in the product, and it is
/// filled with the accent — which is the record's own colour. On this bar, more
/// than anywhere else, that is the point: the play button is the colour of the
/// thing it is playing.
class DesktopPlayerBar extends StatelessWidget {
  const DesktopPlayerBar({
    this.onOpenSound,
    this.onToggleNowPlaying,
    this.nowPlayingOpen = false,
    super.key,
  });

  /// Goes to the sound engineer. Supplied by the shell rather than pushed from
  /// here: this bar sits *outside* the destination navigators, so a push from
  /// its own context would cover the whole window, transport strip included.
  final VoidCallback? onOpenSound;

  /// Shows or hides the now playing panel down the right-hand side.
  final VoidCallback? onToggleNowPlaying;

  final bool nowPlayingOpen;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    return DecoratedBox(
      decoration: BoxDecoration(
        color: music.playerSurface,
        border: Border(top: BorderSide(color: music.playerBorder)),
      ),
      child: SizedBox(
        height: AppSizes.playerBarHeight,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpace.md),
          child: Row(
            children: [
              const Expanded(flex: 3, child: _TrackLabel()),
              const Expanded(flex: 5, child: _CenterControls()),
              Expanded(
                flex: 3,
                child: _RightControls(
                  onOpenSound: onOpenSound,
                  onToggleNowPlaying: onToggleNowPlaying,
                  nowPlayingOpen: nowPlayingOpen,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Cover, title, artist, the like, and the song's own menu. Rebuilds only when
/// the song itself changes — or when it is hearted.
///
/// The cover and the two lines are one target and open [NowPlayingScreen] —
/// every other platform reaches that screen through the mini player's tap, and
/// this bar needs an equivalent. The overflow button beside them is a separate
/// target, because "tell me about this song" and "show me this song" are
/// different requests.
///
/// The heart is a third target, between them, and it is the one thing in this
/// cluster that has to shed. The arithmetic is [_RightControls]', run on this
/// side: the column is `(windowWidth - 32) * 3/11`, and its furniture is a 56pt
/// cover, 12pt, the two lines, 4pt and a 32pt overflow — 108pt before a
/// character of type is drawn. A heart is 36 more. At [Breakpoint.expanded] the
/// column is about 237pt and that leaves 93 for a title and an artist, which is
/// tight and real; one breakpoint down it is 155pt and leaves 11, which is a
/// title ellipsised to nothing so that a control can sit beside it. So the
/// heart goes below [Breakpoint.expanded] — the same threshold the queue button
/// and the panel toggle opposite it use — and nothing is lost by its going: the
/// overflow button 4pt to its right carries Like in its menu at every width.
class _TrackLabel extends StatelessWidget {
  const _TrackLabel();

  @override
  Widget build(BuildContext context) {
    final track = context.select<PlayerController, Track?>((p) => p.current);

    if (track == null) {
      return Align(
        alignment: Alignment.centerLeft,
        child: Text(
          'Nothing playing',
          style: AppType.metadata.copyWith(color: context.music.textSecondary),
        ),
      );
    }

    // Named once and used twice, deliberately: the gesture detector takes the
    // pointer and the semantics node above it takes the screen reader, and the
    // two must not be able to drift apart into meaning different things.
    void openPlayer() => AppNavigator.openNowPlaying(context);

    return Row(
      children: [
        Flexible(
          child: Semantics(
            button: true,
            label: joinParts([
              'Now playing',
              track.title,
              track.artist,
            ], separator: ', '),
            // The node carries the tap itself. Excluding the children is what
            // makes this read as one control — "Now playing, title, artist" —
            // rather than as an album cover, a line of title and a line of
            // artist sitting next to each other, but excluding them also stops
            // Flutter walking into the gesture detector, and with it goes the
            // only tap action in the subtree. Without this the control reads as
            // a button and cannot be pressed. `_NavItem` in the sidebar hit the
            // same trap and is fixed the same way.
            //
            // Dropping `excludeSemantics` instead was the alternative and is
            // worse: it hands back three nodes, and the composed label — which
            // is the whole reason a screen reader gets a useful sentence here
            // rather than an image and two fragments — stops being what is
            // read.
            onTap: openPlayer,
            excludeSemantics: true,
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                onTap: openPlayer,
                behavior: HitTestBehavior.opaque,
                child: Row(
                  // Hugs its contents, so the overflow button beside it sits
                  // against the artist's name rather than at the far end of the
                  // column — a control stranded two hundred points from the
                  // thing it acts on reads as belonging to nothing.
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    MusicArtwork(
                      size: _artwork,
                      shape: ArtworkShape.album,
                      path: track.artworkPath,
                      label: track.album,
                    ),
                    const SizedBox(width: AppSpace.sm),
                    Flexible(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            track.title,
                            style: AppType.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          Text(
                            track.artist,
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
              ),
            ),
          ),
        ),
        if (Layout.of(context).isAtLeastExpanded) ...[
          const SizedBox(width: AppSpace.xxs),
          _LikeButton(track: track),
        ],
        const SizedBox(width: AppSpace.xs),
        _Tip(
          message: 'More',
          child: TransportButton(
            icon: Icons.more_horiz_rounded,
            semanticLabel: 'More actions for ${track.title}',
            size: 32,
            iconSize: 19,
            onPressed: () => showTrackActions(context, track),
          ),
        ),
      ],
    );
  }

  /// Larger than the 48 this used to be. The cover is the only image in the
  /// chrome and the bar grew to make room for a proper play button; a 48pt
  /// thumbnail in a 96pt bar reads as a stamp rather than as the record.
  static const _artwork = 56.0;
}

/// The heart beside the playing song's name.
///
/// Drawn with [TransportButton] rather than a control of its own, and the piece
/// that makes that work is [TransportButton.ink]: handed one colour, the button
/// derives every state from it by strength instead of reaching for the accent.
/// That is exactly what a like wants here. The accent means "this is the live
/// thing" and is the playing record's own colour — a heart wearing it would
/// change hue with the music and claim to be part of playback — and red, the
/// obvious alternative and what the reference designs use, is this product's
/// [MusicTheme.negative] and means something failed. So: the ground's primary
/// ink, full strength when liked and stepped back when not, with the filled and
/// hollow glyphs carrying the state so that nothing depends on the colour.
///
/// Watches the store on its own rather than letting [_TrackLabel] do it, so a
/// like redraws a 32pt button instead of the cover, both lines and the menu.
class _LikeButton extends StatelessWidget {
  const _LikeButton({required this.track});

  final Track track;

  @override
  Widget build(BuildContext context) {
    // By hash: a like belongs to the recording rather than to the row it was
    // made on. Answered from the store's own index, so the selector is one
    // lookup and returns a bool — it rebuilds when this song's like moves and
    // on no other notification.
    final liked = context.select<LibraryStore, bool>(
      (s) => s.isLikedHash(track.hash),
    );

    return _Tip(
      message: liked ? 'Remove like' : 'Like',
      child: TransportButton(
        icon: liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
        semanticLabel: 'Like',
        active: liked,
        ink: context.music.textPrimary,
        size: 32,
        iconSize: 19,
        // Synchronous, and deliberately silent about everything that happens
        // afterwards. The store writes the like here before it tells anything
        // else about it.
        onPressed: () => context.read<LibraryStore>().toggleLiked(track.id),
      ),
    );
  }
}

/// Transport over the scrubber.
class _CenterControls extends StatelessWidget {
  const _CenterControls();

  @override
  Widget build(BuildContext context) {
    // Every glyph in this column reflects player state, so this is the one
    // piece of the bar that listens to all of it.
    final player = context.watch<PlayerController>();
    final enabled = player.hasTrack;

    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _Tip(
              message: player.shuffle ? 'Shuffle on' : 'Shuffle off',
              child: TransportButton(
                icon: Icons.shuffle_rounded,
                semanticLabel: player.shuffle ? 'Shuffle on' : 'Shuffle off',
                active: player.shuffle,
                badge: true,
                size: 32,
                iconSize: 18,
                onPressed: player.toggleShuffle,
              ),
            ),
            const SizedBox(width: AppSpace.xs),
            _Tip(
              message: 'Previous',
              child: TransportButton(
                icon: Icons.skip_previous_rounded,
                semanticLabel: 'Previous',
                size: 36,
                iconSize: 24,
                onPressed: enabled ? player.previous : null,
              ),
            ),
            const SizedBox(width: AppSpace.xs),
            _Tip(
              message: player.isPlaying ? 'Pause' : 'Play',
              child: PlayButton(
                isPlaying: player.isPlaying,
                loading: player.isBuffering,
                size: PlayButton.medium,
                onPressed: enabled ? player.togglePlayPause : null,
              ),
            ),
            const SizedBox(width: AppSpace.xs),
            _Tip(
              message: 'Next',
              child: TransportButton(
                icon: Icons.skip_next_rounded,
                semanticLabel: 'Next',
                size: 36,
                iconSize: 24,
                onPressed: enabled && player.hasNext ? player.next : null,
              ),
            ),
            const SizedBox(width: AppSpace.xs),
            _Tip(
              message: switch (player.repeat) {
                PlayerRepeat.off => 'Repeat off',
                PlayerRepeat.all => 'Repeating queue',
                PlayerRepeat.one => 'Repeating song',
              },
              child: TransportButton(
                icon: player.repeat == PlayerRepeat.one
                    ? Icons.repeat_one_rounded
                    : Icons.repeat_rounded,
                semanticLabel: switch (player.repeat) {
                  PlayerRepeat.off => 'Repeat off',
                  PlayerRepeat.all => 'Repeating queue',
                  PlayerRepeat.one => 'Repeating song',
                },
                active: player.repeat != PlayerRepeat.off,
                badge: true,
                size: 32,
                iconSize: 18,
                onPressed: player.cycleRepeat,
              ),
            ),
          ],
        ),
        _StripSeekBar(player: player),
      ],
    );
  }
}

/// The scrubber, with the elapsed time on its left and the song's *length* on
/// its right.
///
/// Not the shared [SeekBar]. That one prints the remaining time as a negative
/// number, which is the right answer on the full-screen player: somebody
/// looking at the record wants to know how long is left. This bar sits under
/// a page of other music and reads as a position in a track, where the pair of
/// figures people expect is `1:24 / 2:50`.
class _StripSeekBar extends StatefulWidget {
  const _StripSeekBar({required this.player});

  final PlayerController player;

  @override
  State<_StripSeekBar> createState() => _StripSeekBarState();
}

class _StripSeekBarState extends State<_StripSeekBar> {
  /// Non-null while a drag is in flight. The handle follows the pointer rather
  /// than the stream for as long as it is set, so the bar never fights the
  /// gesture it is being given.
  double? _dragging;

  /// And keeps following it after the pointer lifts, until the stream agrees.
  /// See [SeekHold] — without this the bar paints one frame back where the song
  /// used to be, which is what the flicker was.
  final _held = SeekHold();

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<Duration>(
      stream: widget.player.positionStream,
      builder: (context, snapshot) {
        // Read fresh on every tick: a track's real duration arrives from the
        // engine after the source loads, and the tagged value stands in
        // meanwhile.
        final duration = widget.player.duration;
        final position = snapshot.data ?? Duration.zero;
        final totalMs = duration.inMilliseconds.toDouble();
        final positionMs = position.inMilliseconds
            .clamp(0, duration.inMilliseconds)
            .toDouble();
        final settled = _held.resolve(positionMs);
        final value = _dragging ?? settled;

        return Row(
          children: [
            _Time(
              formatDuration(Duration(milliseconds: value.round())),
              align: TextAlign.right,
            ),
            const SizedBox(width: AppSpace.xs),
            Expanded(
              child: AppSlider(
                min: 0,
                max: totalMs <= 0 ? 1 : totalMs,
                value: totalMs <= 0 ? 0 : value.clamp(0, totalMs),
                trackHeight: 4,
                thumbRadius: 6,
                semanticLabel: 'Seek',
                onChanged: totalMs <= 0
                    ? null
                    : (next) => setState(() => _dragging = next),
                onChangeEnd: (next) {
                  widget.player.seek(Duration(milliseconds: next.round()));
                  setState(() {
                    _held.hold(next);
                    _dragging = null;
                  });
                },
              ),
            ),
            const SizedBox(width: AppSpace.xs),
            _Time(formatDuration(duration)),
          ],
        );
      },
    );
  }
}

/// A fixed-width timestamp, so the line either side of it doesn't shift as the
/// digits change.
class _Time extends StatelessWidget {
  const _Time(this.text, {this.align = TextAlign.left});

  final String text;
  final TextAlign align;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 42,
      child: Text(
        text,
        style: AppType.monoSmall.copyWith(color: context.music.textSecondary),
        textAlign: align,
      ),
    );
  }
}

/// What the file is, how loud this machine is playing it, and as many of the
/// places the bar can take you as the window is wide enough to hold.
///
/// Every child here is a fixed width and none of them can shrink, so unlike
/// [_TrackLabel] this column cannot ellipsize its way out of a narrow window:
/// an item either fits or the row overflows. The arithmetic is worth writing
/// down, because it is what the thresholds below are derived from. The column
/// is `(windowWidth - 32) * 3/11` — the bar's two 16pt gutters, then three
/// columns flexed 3, 5 and 3 — and the pieces cost 32pt per [TransportButton],
/// 128pt for [_VolumeControl] at full size, and up to about 82pt for
/// [QualityBadge], whose widest label is `LOSSLESS`: eight mono characters plus
/// its padding and its border.
///
/// All six at once is 318pt with a short badge and 350pt with `LOSSLESS`, and
/// wants a window somewhere between 1190 and 1315pt wide, which is how this
/// came to overflow — it fit on the machine it was built on and very little
/// else. A 1152x864 window was about 13pt short, 1024x768 about
/// 48pt, and 900pt — a width the shell still deliberately runs at, having
/// dropped the now playing panel — about 81pt. Even 1280 only fit while the
/// badge said `HIGH`; a lossless file, which is most of the point of this
/// library, took it back over.
///
/// So the cluster sheds on the thresholds the shell itself sheds on rather than
/// inventing a mechanism of its own — the sidebar collapses below
/// [Breakpoint.wide] and the panel is dropped below [Breakpoint.expanded]. What
/// goes, in order, and why:
///
/// * **The sound engineer** goes first, below [Breakpoint.ultrawide]. It is the
///   only item here with an exact duplicate elsewhere in the chrome: Sound is a
///   sidebar destination, drawn at every width — labelled when the sidebar is
///   open, as a glyph when it is collapsed — and on Ctrl+6 besides. It is the
///   one thing that can go without anything being lost at all.
/// * **The quality badge** goes below [Breakpoint.wide]. It is information
///   rather than a control, and it is also the widest single item, so it buys
///   more room than anything else per thing removed.
/// * **The queue and the panel toggle** go below [Breakpoint.expanded]. The
///   toggle goes because at that width the panel it toggles is not drawn
///   either, so the button would be a switch with nothing on the other end of
///   it; it returns exactly when the panel does, which is the property that
///   stops the two disagreeing. The queue goes because [NowPlayingScreen] and
///   the panel both carry one, and the button that opens that screen is still
///   sitting here.
///
/// The order proposed for this fix had the badge going before the sound
/// engineer, on the grounds that a control outranks a caption. That is right in
/// general and wrong here. Dropping the badge at [Breakpoint.wide] instead
/// would leave an ordinary maximised 1600pt window showing a duplicate
/// navigation link while hiding the fact that what is playing is lossless, and
/// of those two that is plainly the wrong half to keep. Nothing shed here
/// becomes unreachable; each one only becomes a click further away.
///
/// Volume never goes. It is the only thing on this side of the bar with no
/// other route anywhere in the application, so it narrows instead — see
/// [_VolumeControl.sliderWidthFor]. What survives at the narrow end is volume
/// and the expand button, about 124pt, which holds down to a window of roughly
/// 490pt. The centre column's transport row is a fixed 216pt and gives out at
/// about 507pt, so this column is no longer the first thing in the bar to
/// break, which is the most this one can be responsible for.
class _RightControls extends StatelessWidget {
  const _RightControls({
    required this.onOpenSound,
    required this.onToggleNowPlaying,
    required this.nowPlayingOpen,
  });

  final VoidCallback? onOpenSound;
  final VoidCallback? onToggleNowPlaying;
  final bool nowPlayingOpen;

  @override
  Widget build(BuildContext context) {
    final player = context.read<PlayerController>();
    final hasTrack = context.select<PlayerController, bool>((p) => p.hasTrack);
    final spec = context.select<PlayerController, AudioSpec?>(
      (p) => p.current?.heldSpec,
    );

    // Read from the window, not from this column's own constraints. The shell
    // decides what to draw from exactly this value, and asking it the same
    // question the same way is what keeps the panel and the button that toggles
    // it in step. A LayoutBuilder here was the alternative and is subtly wrong:
    // it would measure a width the shell has never heard of, and the two could
    // then disagree about whether the panel exists at all.
    final breakpoint = Layout.of(context);
    final roomForSecondary = breakpoint.isAtLeastExpanded;

    return Row(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        // Collapses itself when there's nothing worth saying — an unmeasured
        // spec, nothing playing, or no room for it — so no spacer is added on
        // its behalf.
        if (breakpoint.isAtLeastWide &&
            spec != null &&
            spec.tier.shortLabel.isNotEmpty) ...[
          QualityBadge(spec),
          const SizedBox(width: AppSpace.xs),
        ],
        _VolumeControl(sliderWidth: _VolumeControl.sliderWidthFor(breakpoint)),
        const SizedBox(width: AppSpace.xxs),
        if (onOpenSound != null && breakpoint.isUltrawide)
          _Tip(
            message: 'Sound engineer',
            child: TransportButton(
              icon: Icons.tune_rounded,
              semanticLabel: 'Sound engineer',
              size: 32,
              iconSize: 19,
              onPressed: onOpenSound,
            ),
          ),
        if (roomForSecondary)
          _Tip(
            message: 'Up next',
            child: TransportButton(
              icon: Icons.queue_music_rounded,
              semanticLabel: 'Up next',
              size: 32,
              iconSize: 19,
              onPressed: hasTrack
                  ? () => showQueueSheet(context, player)
                  : null,
            ),
          ),
        if (onToggleNowPlaying != null && roomForSecondary)
          _Tip(
            message: nowPlayingOpen
                ? 'Hide now playing panel'
                : 'Show now playing panel',
            child: TransportButton(
              icon: Icons.art_track_rounded,
              semanticLabel: nowPlayingOpen
                  ? 'Hide now playing panel'
                  : 'Show now playing panel',
              active: nowPlayingOpen,
              badge: true,
              size: 32,
              iconSize: 19,
              onPressed: onToggleNowPlaying,
            ),
          ),
        _Tip(
          message: 'Open the player',
          child: TransportButton(
            icon: Icons.open_in_full_rounded,
            semanticLabel: 'Open the player',
            size: 32,
            iconSize: 17,
            onPressed: hasTrack
                ? () => AppNavigator.openNowPlaying(context)
                : null,
          ),
        ),
      ],
    );
  }
}

/// Output volume.
///
/// Deliberately local state rather than something the controller carries: this
/// is how loud *this machine* is playing, it is not part of what is playing,
/// and it is never restored on the phone.
class _VolumeControl extends StatefulWidget {
  const _VolumeControl({required this.sliderWidth});

  /// How wide the track is, from [sliderWidthFor].
  ///
  /// Only the track narrows. The speaker glyph beside it keeps its 32pt target
  /// at every width, because shrinking a control to keep it on screen is a
  /// trade that stops being worth making the moment the thing left behind is
  /// too small to hit — and mute is a single press with no travel in it, so
  /// there is nothing to reclaim there anyway.
  final double sliderWidth;

  /// The one control on the right of the bar that narrows rather than leaves.
  ///
  /// Volume has no other route: it is not in Settings, not on the Now Playing
  /// screen, and not in the sidebar, so unlike everything else in
  /// [_RightControls] removing it would take the function away rather than move
  /// it. A shorter track is a worse control — 56pt of travel is coarse, and at
  /// the narrow end a press of the arrow keys, which move in Material's 5%
  /// steps, is the accurate way to set it — but a coarse volume slider is still
  /// a volume slider, and no volume slider is no volume.
  ///
  /// Stepped per breakpoint rather than shed at the two thresholds the rest of
  /// the cluster uses, because this is only a number, and the responsive
  /// vocabulary already says that a difference of only a number should be a
  /// number rather than a second subtree — [Layout.gutter] is the same shape.
  /// Holding the full 96pt all the way down to 900pt and then dropping straight
  /// to 56 was the alternative, and it spends a visibly stingy slider on the
  /// 600-to-900pt range, which has ample room for a middle size.
  static double sliderWidthFor(Breakpoint breakpoint) => switch (breakpoint) {
    Breakpoint.ultrawide || Breakpoint.wide || Breakpoint.expanded => 96.0,
    Breakpoint.medium => 72.0,
    Breakpoint.compact => 56.0,
  };

  @override
  State<_VolumeControl> createState() => _VolumeControlState();
}

class _VolumeControlState extends State<_VolumeControl> {
  double _volume = 1;

  /// What the slider returns to when the speaker glyph is used to unmute.
  double _restore = 1;

  void _setVolume(double next) {
    setState(() => _volume = next);
    context.read<PlayerController>().raw.setVolume(next);
  }

  @override
  Widget build(BuildContext context) {
    final muted = _volume == 0;

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _Tip(
          message: muted ? 'Unmute' : 'Mute',
          child: TransportButton(
            icon: muted
                ? Icons.volume_off_rounded
                : (_volume < 0.5
                      ? Icons.volume_down_rounded
                      : Icons.volume_up_rounded),
            semanticLabel: muted ? 'Unmute' : 'Mute',
            size: 32,
            iconSize: 19,
            onPressed: () {
              if (!muted) _restore = _volume;
              _setVolume(muted ? (_restore == 0 ? 1 : _restore) : 0);
            },
          ),
        ),
        SizedBox(
          width: widget.sliderWidth,
          child: AppSlider(
            value: _volume,
            trackHeight: 3,
            thumbRadius: 5,
            // Not the accent. The accent means "this is the live thing", and a
            // volume slider is a setting rather than playback. The secondary
            // ink comes from the ground rather than from [AppColors] so the
            // filled half of the track stays a step down from the type beside
            // it on a white page as well as on a black one.
            activeColor: context.music.textSecondary,
            semanticLabel: 'Volume',
            onChanged: _setVolume,
          ),
        ),
      ],
    );
  }
}

/// Hover text, except on real Windows.
///
/// Material's `Tooltip` builds an overlay entry with its own semantics node,
/// and that structural change is what corrupts the Windows accessibility tree
/// until the process crashes — the same reason the shell routes its WinUI
/// tooltips around it. Narrator still gets the description; the popup is what
/// has to go.
class _Tip extends StatelessWidget {
  const _Tip({required this.message, required this.child});

  final String message;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (AppPlatform.isWindowsDevice) {
      return Semantics(tooltip: message, child: child);
    }
    return Tooltip(message: message, child: child);
  }
}
