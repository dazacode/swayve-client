import 'package:cupertino_ui/cupertino_ui.dart' show showCupertinoModalPopup;
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../app/theme/platform.dart';
import '../../core/services/library_store.dart';
import '../../core/plugins/plugin_catalog.dart';
import '../../core/models/track.dart';
import '../../core/services/player_controller.dart';
import '../../core/utils/formatting.dart';
import '../../core/utils/haptics.dart';
import '../../core/utils/touch.dart';
import '../../core/widgets/common.dart' show SheetGrabber;
import '../../design/design.dart';
import '../library/like_actions.dart';

/// Shows what's playing and what's coming, and lets the queue be edited.
///
/// On Apple platforms this rises through [showCupertinoModalPopup] — the same
/// primitive [showAdaptiveMenu] already uses for an action sheet — rather
/// than Material's own bottom sheet, so the barrier, the dismiss-by-tapping-
/// outside behaviour and the transition are all genuinely Cupertino's rather
/// than a Material widget drawn on top of an iOS page. [QueueSheet] itself is
/// unchanged either way: it already sizes itself to its own content rather
/// than to the sheet, so nothing about the drag-to-reorder list has to know
/// which shell it is sitting in.
void showQueueSheet(BuildContext context, PlayerController player) {
  // Usually opens from inside Now Playing, which is already `immersive` — see
  // `ChromeBridge`'s own doc comment for why a nested `popover` on top of
  // that is harmless (the stricter entry keeps winning). Nothing has to say
  // so here: both branches present a `PopupRoute` and `ChromeRouteObserver`
  // classifies them itself.
  if (AppPlatform.isCupertino) {
    showCupertinoModalPopup<void>(
      context: context,
      builder: (popupContext) => QueueSheetSurface(
        ground: popupContext.music.surface,
        child: QueueSheet(player: player),
      ),
    );
  } else {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: context.music.surface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: AppRadii.topLarge),
      builder: (_) => QueueSheet(player: player),
    );
  }
}

/// The surface a Cupertino modal popup's body needs and does not get.
///
/// ## The bug this exists to make untestable-by-eye
///
/// `showCupertinoModalPopup` puts a route on screen with **no [Material]
/// anywhere above it**. A [Text] in that position resolves its style against
/// `WidgetsApp`'s own fallback, which is red with a yellow *double underline* —
/// the framework's way of saying "this text has no style". [AppType] then
/// merges over the top, and merging is exactly what hides the cause: it sets
/// colour, size, weight and letter-spacing, so all of those look right, but not
/// one of its styles sets `decoration`. So the underline came through on every
/// string in the sheet, and the red showed wherever [AppType] left the colour
/// alone. On a device it reads as a stylesheet that failed to load.
///
/// `showModalBottomSheet` — the Android branch — builds its contents inside a
/// [Material] of its own and never had it. That asymmetry is the whole
/// difficulty: the same body is correct in one shell and broken in the other,
/// and nothing in the widget tree says so.
///
/// ## Why this is a widget rather than three lines inline
///
/// Because it has already been got wrong twice. The search filter sheet hit
/// exactly this and fixed it in place; the queue sheet, presented through the
/// same primitive on the same platform, was left with a [ColoredBox] and
/// shipped underlined. Inline is not a form the next sheet can reuse, and the
/// failure is invisible on the machine the tests run on: [AppPlatform]
/// resolves from a compile-time define, so a Windows or Linux test run always
/// takes the Material branch and can never see this at all.
///
/// A named widget can be pumped on its own, on any platform — see
/// `test/sheet_surface_test.dart`, which asserts a [Text] under one does not
/// inherit the fallback's underline.
class QueueSheetSurface extends StatelessWidget {
  const QueueSheetSurface({
    required this.ground,
    required this.child,
    super.key,
  });

  /// The sheet's own background. Read from the presenting context rather than
  /// resolved here, matching how the filter sheet and [showAdaptiveMenu] both
  /// settle a sheet's ground when the route is created.
  final Color ground;

  final Widget child;

  @override
  Widget build(BuildContext context) {
    // [Material] clips its own corners, so there is no [ClipRRect] around this.
    // The rounding and the surface are the same object, which is also the shape
    // the filter sheet's Cupertino shell settled on.
    return Material(
      color: ground,
      borderRadius: AppRadii.topLarge,
      clipBehavior: Clip.antiAlias,
      child: child,
    );
  }
}

/// The queue as a working list rather than a read-only preview.
///
/// Songs can be reordered by dragging and dropped by swiping — the two things
/// people reach for when the next song isn't the one they wanted. Both work
/// whether or not shuffle is on, because the running order is the player's own
/// list rather than something the audio backend decides.
class QueueSheet extends StatefulWidget {
  const QueueSheet({required this.player, super.key});

  final PlayerController player;

  @override
  State<QueueSheet> createState() => _QueueSheetState();
}

class _QueueSheetState extends State<QueueSheet> {
  PlayerController get _player => widget.player;

  @override
  void initState() {
    super.initState();
    _player.addListener(_onPlayerChanged);
  }

  @override
  void dispose() {
    _player.removeListener(_onPlayerChanged);
    super.dispose();
  }

  void _onPlayerChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final current = _player.current;
    final upcoming = _player.upcomingIndices;

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.78,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SheetGrabber(),
            _Header(
              player: _player,
              onStartRadio:
                  _player.current?.canSeedRadio == true &&
                      context.read<PluginCatalog>().canStartRadio
                  ? () => _startRadio(context, _player.current!)
                  : null,
            ),
            // No "Now playing" label over it. [MusicTrackRow] marks a current
            // row itself — accent type and the equaliser glyph, which the
            // design suite pins as a rule — so a label above it was the same
            // fact stated a second time, and it made a three-deep stack of
            // small uppercase headings (QUEUE / NOW PLAYING / NEXT UP) out of
            // a sheet holding one row and a list. What separates this row
            // from the list below is that the list has a heading and this
            // does not.
            if (current != null)
              _QueueRow(
                index: _player.index,
                player: _player,
                isCurrent: true,
                onTap: null,
              ),
            _QueueLabel('Next up', count: upcoming.length),
            Flexible(
              child: upcoming.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.fromLTRB(
                        AppSpace.md,
                        AppSpace.xs,
                        AppSpace.md,
                        AppSpace.xl,
                      ),
                      child: Text(
                        'Nothing after this one.',
                        style: AppType.metadata.copyWith(
                          color: context.music.textSecondary,
                        ),
                      ),
                    )
                  : ReorderableListView.builder(
                      shrinkWrap: true,
                      padding: const EdgeInsets.only(bottom: AppSpace.lg),
                      buildDefaultDragHandles: false,
                      itemCount: upcoming.length,
                      // Picking a row up and putting it down are two separate
                      // events and both are worth confirming: the lift is the
                      // one the long-press has to acknowledge, because until
                      // the row detaches there is nothing on screen saying the
                      // press was long enough. [Haptics.press] is the pattern
                      // named for exactly that moment; the drop keeps the
                      // lighter tap [_reorder] already fires.
                      onReorderStart: (_) => Haptics.press(),
                      onReorderItem: _reorder,
                      itemBuilder: (context, position) {
                        final queueIndex = upcoming[position];
                        return _QueueRow(
                          key: ValueKey(_player.queue[queueIndex].id),
                          index: queueIndex,
                          player: _player,
                          isCurrent: false,
                          dragHandleIndex: position,
                          // No haptic written here any more: [MusicTrackRow]
                          // fires one on every row tap now, through
                          // [Pressable], and two impacts for one press read as
                          // a stutter rather than as confirmation.
                          onTap: () => _player.jumpTo(queueIndex),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }

  /// [from] and [to] index into "Next up"; the queue itself starts one earlier.
  void _reorder(int from, int to) {
    final offset = _player.index + 1;
    Haptics.tap();
    _player.reorderQueue(offset + from, offset + to);
  }

  Future<void> _startRadio(BuildContext context, Track seed) async {
    final catalog = context.read<PluginCatalog>();
    final library = context.read<LibraryStore>();
    final outcome = await catalog.startRadio(seed, context: seed.albumId);
    final radio = outcome.radio;
    if (radio == null || !context.mounted) return;
    final page = await catalog.radioTracks(radio);
    if (!context.mounted) return;
    final tracks = [
      seed,
      for (final id in page.trackIds) ?library.trackById(id),
    ];
    if (tracks.length < 2) return;
    await _player.playAll(
      tracks,
      queueTitle: radio.title ?? '${seed.title} Radio',
    );
    if (context.mounted) Navigator.of(context).pop();
  }
}

/// Where the queue came from, and the two modes that change what follows.
class _Header extends StatelessWidget {
  const _Header({required this.player, this.onStartRadio});

  final PlayerController player;
  final VoidCallback? onStartRadio;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpace.md,
        AppSpace.xs,
        AppSpace.xs,
        AppSpace.sm,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                // No figure beside it. There were two counts on this sheet —
                // the whole queue here, what is left of it under "Next up" —
                // and nothing distinguished them, so a person reading `12`
                // twice with two different meanings had to work out which was
                // which. Only one of them answers a question anybody asks of
                // a queue: how much is still coming. That one is kept where
                // it belongs, on the list it counts.
                const UtilityLabel('Queue'),
                const SizedBox(height: AppSpace.xxs),
                Text(
                  player.queueTitle ?? 'Your library',
                  style: AppType.section,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          const SizedBox(width: AppSpace.xs),
          TransportButton(
            icon: Icons.shuffle_rounded,
            semanticLabel: player.shuffle ? 'Shuffle on' : 'Shuffle off',
            active: player.shuffle,
            badge: true,
            size: AppSizes.minTouchTarget,
            iconSize: 20,
            onPressed: () {
              Haptics.toggle();
              player.toggleShuffle();
            },
          ),
          TransportButton(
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
            size: AppSizes.minTouchTarget,
            iconSize: 20,
            onPressed: () {
              Haptics.toggle();
              player.cycleRepeat();
            },
          ),
          if (onStartRadio != null)
            TransportButton(
              icon: Icons.radio_rounded,
              semanticLabel: 'Start radio',
              size: AppSizes.minTouchTarget,
              iconSize: 20,
              onPressed: onStartRadio,
            ),
        ],
      ),
    );
  }
}

class _QueueLabel extends StatelessWidget {
  const _QueueLabel(this.text, {this.count});

  final String text;
  final int? count;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpace.md,
        AppSpace.sm,
        AppSpace.md,
        AppSpace.xxs,
      ),
      child: UtilityLabel(text, trailing: count?.toString()),
    );
  }
}

/// One song in the queue: the product's single track row, plus the two things
/// only a queue needs — a drag handle and a swipe that removes it.
class _QueueRow extends StatelessWidget {
  const _QueueRow({
    required this.index,
    required this.player,
    required this.isCurrent,
    required this.onTap,
    this.dragHandleIndex,
    super.key,
  });

  final int index;
  final PlayerController player;
  final bool isCurrent;
  final VoidCallback? onTap;

  /// Position within the reorderable list. Null for the pinned "Now playing"
  /// row, which sits outside that list and so can't be dragged.
  final int? dragHandleIndex;

  @override
  Widget build(BuildContext context) {
    final track = player.queue[index];

    final row = Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpace.xs),
      child: MusicTrackRow(
        track: track,
        onTap: onTap,
        isCurrent: isCurrent,
        isPlaying: isCurrent && player.isPlaying,
        // Closed first, matching every other menu action in the app: a queue
        // sheet left open behind an album page reads as two navigations
        // fighting over the screen rather than one.
        onArtworkTap: () {
          final album = context.read<LibraryStore>().albumByKey(track.albumKey);
          if (album == null) return;
          Navigator.of(context).pop();
          AppNavigator.openAlbum(context, album);
        },
        onArtistTap: () {
          final artist = context.read<LibraryStore>().artistByKey(
            track.artistKey,
          );
          if (artist == null) return;
          Navigator.of(context).pop();
          AppNavigator.openArtist(context, artist);
        },
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Inside the trailing slot rather than through the row's own
            // `onToggleLike`, so the drag handle keeps the trailing edge. A
            // reorderable list whose grab target is not the last thing in the
            // row is a list people grab the wrong thing in.
            TrackLikeButton(track: track),
            const SizedBox(width: AppSpace.xxs),
            Text(
              formatDuration(track.duration),
              style: AppType.monoSmall.copyWith(
                color: context.music.textSecondary,
              ),
            ),
            if (dragHandleIndex != null) ...[
              const SizedBox(width: AppSpace.xxs),
              ReorderableDragStartListener(
                index: dragHandleIndex!,
                // A 20pt glyph with 4pt of padding round it is a 28pt target,
                // and this one is the *only* way to reorder a queue: the row
                // beside it answers a tap by jumping to the song and a swipe by
                // removing it, so a finger that misses the handle does one of
                // those two instead. Grown to the platform floor, drawn at the
                // same 20 — [AppTouch.minTarget] keeps the desktop at the 32 a
                // cursor needs.
                child: SizedBox(
                  width: AppTouch.minTarget,
                  height: AppTouch.minTarget,
                  child: Icon(
                    Icons.drag_handle_rounded,
                    size: 20,
                    color: context.music.textDisabled,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );

    if (isCurrent) return row;

    return Dismissible(
      key: ValueKey('dismiss-${track.id}'),
      direction: DismissDirection.endToStart,
      background: const _RemoveBackground(),
      onDismissed: (_) {
        Haptics.tap();
        player.removeFromQueue(index);
      },
      child: row,
    );
  }
}

/// What sits behind a row being swiped away.
///
/// A surface value and a word, not a block of red. The colour is on the glyph
/// and the label, where it reinforces something already stated in text.
class _RemoveBackground extends StatelessWidget {
  const _RemoveBackground();

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    return Container(
      alignment: Alignment.centerRight,
      padding: const EdgeInsets.only(right: AppSpace.lg),
      color: music.surfaceRaised,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.remove_circle_outline_rounded,
            size: 18,
            color: music.negative,
          ),
          const SizedBox(width: AppSpace.xs),
          Text(
            'Remove',
            style: AppType.control.copyWith(color: music.negative),
          ),
        ],
      ),
    );
  }
}
