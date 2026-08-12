import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../app/theme/responsive.dart';
import '../../app/theme/tokens.dart';
import '../../core/models/collections.dart';
import '../../core/services/app_role.dart';
import '../../core/services/library_store.dart';
import '../../core/services/player_controller.dart';
import '../../core/utils/formatting.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/artwork.dart';
import '../../core/widgets/common.dart';
import '../../mobile/mobile_controller.dart';
import '../library/track_list_view.dart';

/// One album: artwork, the numbers that matter, and its songs in order.
class AlbumDetailScreen extends StatelessWidget {
  const AlbumDetailScreen({required this.albumKey, super.key});

  final String albumKey;

  @override
  Widget build(BuildContext context) {
    final album = context.watch<LibraryStore>().albumByKey(albumKey);

    if (album == null) {
      return Scaffold(
        backgroundColor: AppColors.canvas,
        appBar: _backBar(context),
        body: const EmptyState(
          icon: Icons.album_outlined,
          title: 'Album unavailable',
          message: 'It was removed from your library.',
        ),
      );
    }

    return Scaffold(
      backgroundColor: AppColors.canvas,
      body: Stack(
        children: [
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Color.alphaBlend(
                      artworkSeedColor(album.key).withValues(alpha: 0.5),
                      AppColors.canvas,
                    ),
                    AppColors.canvas,
                  ],
                  stops: const [0, 0.45],
                ),
              ),
            ),
          ),
          SafeArea(
            child: Column(
              children: [
                _DetailTopBar(title: album.name),
                Expanded(
                  child: TrackListView(
                    tracks: album.tracks,
                    queueTitle: album.name,
                    showTrackNumbers: true,
                    header: _AlbumHeader(album: album),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  static PreferredSizeWidget _backBar(BuildContext context) => AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        leading: const BackButton(color: AppColors.textPrimary),
      );
}

class _DetailTopBar extends StatelessWidget {
  const _DetailTopBar({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: AppSpacing.sm,
      ),
      child: Row(
        children: [
          AppIconButton(
            icon: Icons.arrow_back_rounded,
            onPressed: () => Navigator.of(context).maybePop(),
            tooltip: 'Back',
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              title,
              style: AppText.titleSm,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}

class _AlbumHeader extends StatelessWidget {
  const _AlbumHeader({required this.album});

  final Album album;

  @override
  Widget build(BuildContext context) {
    final size = Responsive.of(context);
    final wide = size.isAtLeastExpanded;
    final artSize = wide ? 208.0 : 168.0;

    final info = Column(
      crossAxisAlignment:
          wide ? CrossAxisAlignment.start : CrossAxisAlignment.center,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          album.name,
          style: wide ? AppText.display : AppText.headline,
          textAlign: wide ? TextAlign.left : TextAlign.center,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(
          album.artist,
          style: AppText.titleMd.copyWith(color: AppColors.textSecondary),
          textAlign: wide ? TextAlign.left : TextAlign.center,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(
          '${pluralize(album.tracks.length, 'song')} · '
          '${formatDurationLong(album.duration)}',
          style: AppText.caption,
        ),
        const SizedBox(height: AppSpacing.lg),
        _AlbumActions(album: album, centered: !wide),
      ],
    );

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.sm,
        AppSpacing.md,
        AppSpacing.xl,
      ),
      child: wide
          ? Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Artwork(
                  size: artSize,
                  path: album.artworkPath,
                  seed: album.key,
                  radius: AppRadius.allLg,
                ),
                const SizedBox(width: AppSpacing.xl),
                Expanded(child: info),
              ],
            )
          : Column(
              children: [
                Artwork(
                  size: artSize,
                  path: album.artworkPath,
                  seed: album.key,
                  radius: AppRadius.allLg,
                ),
                const SizedBox(height: AppSpacing.xl),
                info,
              ],
            ),
    );
  }
}

class _AlbumActions extends StatelessWidget {
  const _AlbumActions({required this.album, required this.centered});

  final Album album;
  final bool centered;

  @override
  Widget build(BuildContext context) {
    final player = context.read<PlayerController>();
    final isMobile = context.read<AppRole>().isMobile;
    final mobile = isMobile ? context.watch<MobileController>() : null;

    final pending = album.tracks.length - album.downloadedCount;

    return Wrap(
      alignment: centered ? WrapAlignment.center : WrapAlignment.start,
      spacing: AppSpacing.md,
      runSpacing: AppSpacing.sm,
      children: [
        AppButton(
          label: 'Play',
          icon: Icons.play_arrow_rounded,
          onPressed: () =>
              player.playAll(album.tracks, queueTitle: album.name),
        ),
        AppButton(
          label: 'Shuffle',
          icon: Icons.shuffle_rounded,
          variant: AppButtonVariant.secondary,
          onPressed: () => player.playAll(
            [...album.tracks]..shuffle(),
            queueTitle: album.name,
          ),
        ),
        if (mobile != null && pending > 0)
          AppButton(
            label: 'Download album',
            icon: Icons.download_rounded,
            variant: AppButtonVariant.secondary,
            busy: mobile.isBusy,
            onPressed: () {
              mobile.downloadTracks(mobile.undownloaded(album.tracks));
              showAppMessage(
                context,
                'Downloading ${pluralize(pending, 'song')} from "${album.name}"…',
              );
            },
          ),
        if (mobile != null && pending == 0)
          const StatusPill(
            label: 'Downloaded',
            icon: Icons.check_circle_rounded,
            color: AppColors.success,
          ),
      ],
    );
  }
}
