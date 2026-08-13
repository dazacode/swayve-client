import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../app/theme/tokens.dart';
import '../../core/models/track.dart';
import '../../core/services/app_role.dart';
import '../../core/services/player_controller.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_page.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/track_tile.dart';
import '../../mobile/mobile_controller.dart';
import '../player/play_actions.dart';

/// A scrollable list of songs with playback and (on the phone) per-song
/// download actions wired in.
///
/// Screens hand it a list and stay out of the details, so a song behaves the
/// same whether it's reached from Songs, an album, an artist or search.
class TrackListView extends StatelessWidget {
  const TrackListView({
    required this.tracks,
    this.queueTitle,
    this.showTrackNumbers = false,
    this.header,
    this.padding,
    this.shrinkWrap = false,
    this.physics,
    super.key,
  });

  final List<Track> tracks;
  final String? queueTitle;
  final bool showTrackNumbers;
  final Widget? header;
  final EdgeInsets? padding;
  final bool shrinkWrap;
  final ScrollPhysics? physics;

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerController>();
    final isMobile = context.read<AppRole>().isMobile;
    final mobile = isMobile ? context.watch<MobileController>() : null;
    final current = player.current;

    final headerCount = header == null ? 0 : 1;

    return ListView.builder(
      padding: padding ??
          listBottomPadding(context, extra: AppSizes.miniPlayerHeight),
      shrinkWrap: shrinkWrap,
      physics: physics,
      itemCount: tracks.length + headerCount,
      itemBuilder: (context, index) {
        if (header != null && index == 0) return header!;

        final track = tracks[index - headerCount];
        final isActive = current?.id == track.id;

        return TrackTile(
          track: track,
          isActive: isActive,
          isPlaying: isActive && player.isPlaying,
          showArtwork: !showTrackNumbers,
          trackNumber: showTrackNumbers ? (track.trackNumber ?? index) : null,
          onTap: () => playAndShow(
            context,
            tracks,
            startIndex: index - headerCount,
            queueTitle: queueTitle,
          ),
          onDownload: mobile == null
              ? null
              : () => _download(context, mobile, track),
          onMore: () => _showActions(context, track, mobile),
        );
      },
    );
  }

  void _download(BuildContext context, MobileController mobile, Track track) {
    mobile.downloadTracks([track]);
    showAppMessage(context, 'Downloading "${track.title}"…');
  }

  void _showActions(
    BuildContext context,
    Track track,
    MobileController? mobile,
  ) {
    final player = context.read<PlayerController>();

    showAdaptiveMenu(
      context,
      title: track.title,
      message: track.artist,
      actions: [
        AdaptiveAction(
          label: 'Play',
          icon: Icons.play_arrow_rounded,
          onPressed: () =>
              playTrackAndShow(context, track, queueTitle: queueTitle),
        ),
        AdaptiveAction(
          label: 'Play next',
          icon: Icons.queue_play_next_rounded,
          onPressed: () => player.playNext(track),
        ),
        if (mobile != null && track.syncState != SyncState.downloaded)
          AdaptiveAction(
            label: 'Download to phone',
            icon: Icons.download_rounded,
            onPressed: () => _download(context, mobile, track),
          ),
        if (mobile != null && track.syncState == SyncState.downloaded)
          AdaptiveAction(
            label: 'Remove download',
            subtitle: 'Frees space. It stays in your library and can be '
                'synced again.',
            icon: Icons.delete_outline_rounded,
            isDestructive: true,
            onPressed: () => mobile.removeDownload(track),
          ),
        // Only on the computer. It owns the library and the files, so it is the
        // only place a correction can be made — and the only place the change
        // has anywhere to travel from.
        if (mobile == null)
          AdaptiveAction(
            label: 'Edit details',
            subtitle: 'Fix the title, artist or year for this song alone.',
            icon: Icons.edit_outlined,
            onPressed: () => AppNavigator.openTrackEditor(context, track),
          ),
      ],
    );
  }
}
