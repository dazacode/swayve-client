import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../app/theme/responsive.dart';
import '../../app/theme/tokens.dart';
import '../../core/models/track.dart';
import '../../core/services/app_role.dart';
import '../../core/services/library_store.dart';
import '../../core/services/player_controller.dart';
import '../../core/utils/formatting.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/app_page.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/media_cards.dart';
import '../../core/widgets/track_tile.dart';
import '../../desktop/desktop_controller.dart';
import '../sync/sync_status_chip.dart';
import '../player/play_actions.dart';

/// The landing screen on both platforms.
///
/// It answers "what's new and what was I listening to?" — nothing more. No
/// recommendations, no discovery: this is a library the user already owns.
class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final role = context.read<AppRole>();
    final library = context.watch<LibraryStore>();

    if (library.isEmpty) {
      return AppPage(
        title: _greeting(),
        subtitle: role.isDesktop ? 'Your music library' : 'Your synced music',
        actions: role.isMobile ? const [SyncStatusChip(), _SettingsButton()] : const [],
        body: role.isDesktop
            ? const _DesktopEmptyState()
            : const _MobileEmptyState(),
      );
    }

    return AppPage(
      title: _greeting(),
      subtitle: role.isDesktop
          ? '${pluralize(library.trackCount, 'song')} · '
              '${pluralize(library.albums.length, 'album')}'
          : '${pluralize(library.downloadedCount, 'song')} on this device',
      actions: role.isMobile ? const [SyncStatusChip(), _SettingsButton()] : const [],
      padBody: false,
      body: _HomeContent(library: library, role: role),
    );
  }

  static String _greeting() {
    final hour = DateTime.now().hour;
    if (hour < 5) return 'Late night';
    if (hour < 12) return 'Good morning';
    if (hour < 18) return 'Good afternoon';
    return 'Good evening';
  }
}

/// The way into Settings on a phone.
///
/// The desktop has a sidebar with room for it; a phone has three tabs and none
/// to spare, so it lives in the one place every music app on the platform puts
/// it — the corner of the screen you land on.
class _SettingsButton extends StatelessWidget {
  const _SettingsButton();

  @override
  Widget build(BuildContext context) {
    return AppIconButton(
      icon: Icons.settings_rounded,
      tooltip: 'Settings',
      onPressed: () => AppNavigator.openSettings(context),
    );
  }
}

class _HomeContent extends StatelessWidget {
  const _HomeContent({required this.library, required this.role});

  final LibraryStore library;
  final AppRole role;

  @override
  Widget build(BuildContext context) {
    final size = Responsive.of(context);
    final gutter = Responsive.pagePadding(size);

    final recentAlbums = library.recentlyAddedAlbums;
    final recentlyPlayed = library.recentlyPlayed;
    final recentTracks = library.recentlyAdded.take(6).toList();

    return ListView(
      padding: listBottomPadding(context, extra: AppSizes.miniPlayerHeight),
      children: [
        if (recentAlbums.isNotEmpty) ...[
          SectionHeader(
            title: 'Recently added',
            subtitle: 'Newest arrivals in your folder',
            padding: EdgeInsets.symmetric(horizontal: gutter),
          ),
          const SizedBox(height: AppSpacing.lg),
          MediaShelf(
            padding: EdgeInsets.symmetric(horizontal: gutter),
            itemCount: recentAlbums.length,
            itemBuilder: (context, index) {
              final album = recentAlbums[index];
              return AlbumCard(
                album: album,
                onTap: () => AppNavigator.openAlbum(context, album),
                onPlay: () => playAndShow(
                  context,
                  album.tracks,
                  queueTitle: album.name,
                ),
              );
            },
          ),
          const SizedBox(height: AppSpacing.xxl),
        ],
        if (recentlyPlayed.isNotEmpty) ...[
          SectionHeader(
            title: 'Recently played',
            padding: EdgeInsets.symmetric(horizontal: gutter),
          ),
          const SizedBox(height: AppSpacing.sm),
          Padding(
            padding: EdgeInsets.symmetric(horizontal: gutter - AppSpacing.md),
            child: _TrackList(tracks: recentlyPlayed.take(5).toList()),
          ),
          const SizedBox(height: AppSpacing.xxl),
        ],
        if (recentTracks.isNotEmpty) ...[
          SectionHeader(
            title: 'New songs',
            padding: EdgeInsets.symmetric(horizontal: gutter),
          ),
          const SizedBox(height: AppSpacing.sm),
          Padding(
            padding: EdgeInsets.symmetric(horizontal: gutter - AppSpacing.md),
            child: _TrackList(tracks: recentTracks),
          ),
          const SizedBox(height: AppSpacing.xxl),
        ],
        if (library.artists.isNotEmpty) ...[
          SectionHeader(
            title: 'Artists',
            padding: EdgeInsets.symmetric(horizontal: gutter),
          ),
          const SizedBox(height: AppSpacing.lg),
          MediaShelf(
            maxItemWidth: 132,
            padding: EdgeInsets.symmetric(horizontal: gutter),
            itemCount: library.artists.length.clamp(0, 20),
            itemBuilder: (context, index) {
              final artist = library.artists[index];
              return ArtistCard(
                artist: artist,
                onTap: () => AppNavigator.openArtist(context, artist),
              );
            },
          ),
          const SizedBox(height: AppSpacing.xl),
        ],
      ],
    );
  }
}

/// Compact track list shared by the home sections.
class _TrackList extends StatelessWidget {
  const _TrackList({required this.tracks});

  final List<Track> tracks;

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerController>();
    final current = player.current;

    return Column(
      children: [
        for (var i = 0; i < tracks.length; i++)
          TrackTile(
            track: tracks[i],
            isActive: current?.id == tracks[i].id,
            isPlaying: current?.id == tracks[i].id && player.isPlaying,
            onTap: () => playAndShow(context, tracks, startIndex: i),
          ),
      ],
    );
  }
}

class _DesktopEmptyState extends StatelessWidget {
  const _DesktopEmptyState();

  @override
  Widget build(BuildContext context) {
    final desktop = context.watch<DesktopController>();

    if (desktop.isScanning) {
      return _ScanningState(desktop: desktop);
    }

    if (!desktop.hasFolder) {
      return EmptyState(
        icon: Icons.folder_open_rounded,
        title: 'Point me at your music',
        message: 'Choose the folder where you keep your music. Everything '
            'inside it — including subfolders — becomes your library.',
        actionLabel: 'Choose folder',
        onAction: desktop.chooseFolder,
      );
    }

    return EmptyState(
      icon: Icons.music_off_rounded,
      title: 'No music found',
      message: 'Nothing playable was found in ${desktop.musicFolder}. '
          'Supported formats are MP3, M4A, AAC, FLAC and WAV.',
      actionLabel: 'Scan again',
      onAction: desktop.rescan,
    );
  }
}

class _ScanningState extends StatelessWidget {
  const _ScanningState({required this.desktop});

  final DesktopController desktop;

  @override
  Widget build(BuildContext context) {
    final progress = desktop.scanProgress;

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('Reading your music', style: AppText.titleMd),
            const SizedBox(height: AppSpacing.sm),
            Text(
              progress == null
                  ? 'Looking for audio files…'
                  : '${progress.processed} of ${progress.total} files',
              style: AppText.bodySm,
            ),
            const SizedBox(height: AppSpacing.lg),
            AppProgressBar(value: progress?.fraction),
            if (progress?.currentFile != null) ...[
              const SizedBox(height: AppSpacing.md),
              Text(
                progress!.currentFile!,
                style: AppText.caption,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _MobileEmptyState extends StatelessWidget {
  const _MobileEmptyState();

  @override
  Widget build(BuildContext context) {
    return EmptyState(
      icon: Icons.wifi_tethering_rounded,
      title: 'Connect to your computer',
      message: 'Open Music Sync on your PC, choose Pair Phone, and scan the '
          'code. Your music transfers over Wi‑Fi and stays on this phone.',
      actionLabel: 'Connect',
      onAction: () => AppNavigator.openSync(context),
    );
  }
}
