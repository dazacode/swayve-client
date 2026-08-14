import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../core/models/collections.dart';
import '../../core/services/app_role.dart';
import '../../core/services/library_store.dart';
import '../../core/widgets/app_page.dart';
import '../../design/design.dart';
import '../../desktop/desktop_controller.dart';
import '../library/track_list_view.dart';
import '../player/play_actions.dart';
import '../sync/sync_status_chip.dart';

/// The landing screen on both platforms.
///
/// It answers "what's new and what was I listening to?" — nothing more. No
/// recommendations, no discovery: this is a library the user already owns.
///
/// Editorial register, on the dark canvas. Home shows many records at once, so
/// no single one gets to own the page colour — but the *newest* one does get to
/// own the top of it. The composition is a masthead, one large feature, and
/// then shelves at a deliberately quieter scale. Nothing on this page is the
/// same size as anything else, which is the difference between a cover and a
/// feed.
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
      child: _HomeContent(library: library, role: role),
    );
  }
}

/// The greeting, stacked onto two lines.
///
/// Written with the break in it rather than wrapped, so the two words lock
/// together as one block at every width instead of breaking wherever the
/// column happens to end.
String _greeting() {
  final hour = DateTime.now().hour;
  if (hour < 5) return 'LATE\nNIGHT.';
  if (hour < 12) return 'GOOD\nMORNING.';
  if (hour < 18) return 'GOOD\nAFTERNOON.';
  return 'GOOD\nEVENING.';
}

/// Sync and settings, in the corner of the screen the phone lands on.
///
/// The desktop has a sidebar with room for both; a phone has three tabs and
/// none to spare.
class _HeaderActions extends StatelessWidget {
  const _HeaderActions();

  @override
  Widget build(BuildContext context) {
    final gutter = Layout.gutter(Layout.of(context));

    return Padding(
      padding: EdgeInsets.fromLTRB(gutter, AppSpace.xs, gutter - AppSpace.xs, 0),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          const SyncStatusChip(),
          const SizedBox(width: AppSpace.xs),
          TransportButton(
            icon: Icons.settings_rounded,
            semanticLabel: 'Settings',
            tooltip: 'Settings',
            onPressed: () => AppNavigator.openSettings(context),
          ),
        ],
      ),
    );
  }
}

class _HomeContent extends StatelessWidget {
  const _HomeContent({required this.library, required this.role});

  final LibraryStore library;
  final AppRole role;

  @override
  Widget build(BuildContext context) {
    final gutter = Layout.gutter(Layout.of(context));
    final shelfPadding = EdgeInsets.symmetric(horizontal: gutter);

    final recentAlbums = library.recentlyAddedAlbums;

    // The newest record is lifted out of the shelf and given the width of the
    // page to itself. A shelf of equal tiles says "here are twenty things";
    // one record at this size says "this one arrived", which is the question
    // Home is actually answering.
    final feature = recentAlbums.isEmpty ? null : recentAlbums.first;
    final shelfAlbums = recentAlbums.skip(1).toList();

    final recentlyPlayed = library.recentlyPlayed.take(5).toList();
    final newSongs = library.recentlyAdded.take(6).toList();
    final artists = library.artists;

    return CustomScrollView(
      slivers: [
        if (role.isMobile)
          const SliverToBoxAdapter(child: _HeaderActions()),
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              gutter,
              role.isMobile ? AppSpace.md : AppSpace.xl,
              // No right gutter. The masthead is set to the page rather than
              // to a column, so a long greeting is cropped by the edge instead
              // of shrunk to fit inside it.
              0,
              feature == null ? AppSpace.xl : AppSpace.md,
            ),
            child: _Masthead(library: library, role: role, gutter: gutter),
          ),
        ),

        if (feature != null) ...[
          SliverToBoxAdapter(
            child: _FeatureRelease(album: feature, gutter: gutter),
          ),
          const SliverToBoxAdapter(child: SizedBox(height: AppSpace.xl)),
        ],

        if (shelfAlbums.isNotEmpty) ...[
          _header('Recently added', shelfAlbums.length, shelfPadding),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(top: AppSpace.md),
              child: MediaShelf(
                padding: shelfPadding,
                itemCount: shelfAlbums.length,
                itemBuilder: (context, index, width) {
                  final album = shelfAlbums[index];
                  return AlbumTile(
                    album: album,
                    width: width,
                    onTap: () => AppNavigator.openAlbum(context, album),
                    onPlay: () => playAndShow(
                      context,
                      album.tracks,
                      queueTitle: album.name,
                    ),
                  );
                },
              ),
            ),
          ),
          const SliverToBoxAdapter(child: SizedBox(height: AppSpace.xxl)),
        ],

        if (recentlyPlayed.isNotEmpty) ...[
          _header('Recently played', recentlyPlayed.length, shelfPadding),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              gutter - AppSpace.xs,
              AppSpace.md,
              gutter - AppSpace.xs,
              AppSpace.xxl,
            ),
            sliver: TrackListSliver(
              tracks: recentlyPlayed,
              queueTitle: 'Recently played',
            ),
          ),
        ],

        if (newSongs.isNotEmpty) ...[
          _header('New songs', newSongs.length, shelfPadding),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              gutter - AppSpace.xs,
              AppSpace.md,
              gutter - AppSpace.xs,
              AppSpace.xxl,
            ),
            sliver: TrackListSliver(
              tracks: newSongs,
              queueTitle: 'New songs',
            ),
          ),
        ],

        if (artists.isNotEmpty) ...[
          _header('Artists', artists.length, shelfPadding),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(top: AppSpace.md),
              child: MediaShelf(
                maxItemWidth: 132,
                centeredLabels: true,
                padding: shelfPadding,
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

  static Widget _header(String title, int count, EdgeInsets padding) {
    return SliverPadding(
      padding: padding,
      sliver: SliverToBoxAdapter(
        child: SectionHeader(title: title, count: count),
      ),
    );
  }
}

/// The greeting, set at page scale, and the two numbers underneath it.
class _Masthead extends StatelessWidget {
  const _Masthead({
    required this.library,
    required this.role,
    required this.gutter,
  });

  final LibraryStore library;
  final AppRole role;
  final double gutter;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        // [BleedHeadline] rather than a plain [Text]: at this scale "GOOD
        // AFTERNOON." is wider than a small phone, and the two ways out of that
        // are to make the type smaller or to let the word run off the page.
        // Only one of them still reads as a printed page.
        BleedHeadline(_greeting()),
        const SizedBox(height: AppSpace.md),
        Padding(
          // The labels are utility, not composition — they keep the gutter the
          // headline is allowed to ignore.
          padding: EdgeInsets.only(right: gutter),
          child: Wrap(
            spacing: AppSpace.lg,
            runSpacing: AppSpace.xs,
            children: role.isDesktop
                ? [
                    UtilityLabel('Songs', trailing: '${library.trackCount}'),
                    UtilityLabel('Albums', trailing: '${library.albums.length}'),
                    UtilityLabel(
                      'Artists',
                      trailing: '${library.artists.length}',
                    ),
                  ]
                : [
                    UtilityLabel(
                      'On device',
                      trailing: '${library.downloadedCount}',
                    ),
                    UtilityLabel(
                      'In library',
                      trailing: '${library.trackCount}',
                    ),
                  ],
          ),
        ),
      ],
    );
  }
}

/// The newest record, given the whole width of the page.
///
/// The one dominant idea on Home. The block takes its colour from the sleeve
/// through [PosterField], so the feature is the record's own colour rather than
/// a house style applied to it — and the cover runs edge to edge instead of
/// sitting in the page as a thumbnail with a caption.
class _FeatureRelease extends StatelessWidget {
  const _FeatureRelease({required this.album, required this.gutter});

  final Album album;
  final double gutter;

  @override
  Widget build(BuildContext context) {
    // The constraint rather than the window: on the desktop this sits beside a
    // sidebar, and a cover sized to `MediaQuery` would run underneath it.
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;

        // Above phone width the cover stops growing and moves beside the block
        // instead. A 900pt square is not a feature, it is a wall — and even
        // beside the caption, a cover sized to the old 0.42 ran the whole
        // block past the fold on an ordinary desktop window before a single
        // shelf came into view. This is one row of emphasis, not a landing
        // page — the floor and ceiling come from [HeroArtwork.feature],
        // shared with every other screen's hero image.
        final beside = Layout.fromWidth(width).isAtLeastMedium;
        final coverSize = beside
            ? (width * 0.24).clamp(HeroArtwork.feature.floor, HeroArtwork.feature.ceiling)
            : width;

        return PosterField(
          artworkPath: album.artworkPath,
          seed: album.key,
          child: beside
              ? Row(
                  children: [
                    _FeatureCover(album: album, size: coverSize),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(
                          AppSpace.lg,
                          AppSpace.lg,
                          0,
                          AppSpace.lg,
                        ),
                        child: _FeatureCaption(
                          album: album,
                          gutter: gutter,
                          width: width - coverSize - AppSpace.lg,
                        ),
                      ),
                    ),
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _FeatureCover(album: album, size: coverSize),
                    Padding(
                      padding: EdgeInsets.fromLTRB(
                        gutter,
                        AppSpace.md,
                        0,
                        AppSpace.lg,
                      ),
                      child: _FeatureCaption(
                        album: album,
                        gutter: gutter,
                        width: width,
                      ),
                    ),
                  ],
                ),
        );
      },
    );
  }
}

/// The feature's cover: square, hard-edged, and the size of the composition.
class _FeatureCover extends StatelessWidget {
  const _FeatureCover({required this.album, required this.size});

  final Album album;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: '${album.name}, ${album.artist}',
      excludeSemantics: true,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: () => AppNavigator.openAlbum(context, album),
          behavior: HitTestBehavior.opaque,
          child: MusicArtwork(
            size: size,
            shape: ArtworkShape.album,
            path: album.artworkPath,
            label: album.name,
          ),
        ),
      ),
    );
  }
}

/// What the colour block says: the release, set large, on its own field.
///
/// A separate widget rather than a method so that its context sits *inside*
/// [PosterField] — which is what lets it read the ink the field decided on
/// instead of guessing at a colour that suits a yellow sleeve and a navy one.
class _FeatureCaption extends StatelessWidget {
  const _FeatureCaption({
    required this.album,
    required this.gutter,
    required this.width,
  });

  final Album album;
  final double gutter;

  /// The width the title is set to. Not the screen's — on a wide window the
  /// block is only part of it.
  final double width;

  @override
  Widget build(BuildContext context) {
    final ink = PosterSurface.inkOf(context);
    final inkSoft = PosterSurface.inkSoftOf(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: EdgeInsets.only(right: gutter),
          child: UtilityLabel(
            'Newest release',
            trailing: '${album.tracks.length}',
            color: inkSoft,
          ),
        ),
        const SizedBox(height: AppSpace.sm),
        BleedHeadline(
          album.name,
          maxLines: 1,
          style: AppType.displayFor(width).copyWith(color: ink),
        ),
        const SizedBox(height: AppSpace.xs),
        Padding(
          padding: EdgeInsets.only(right: gutter),
          child: Text(
            album.artist,
            style: AppType.title.copyWith(color: inkSoft),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        const SizedBox(height: AppSpace.lg),
        // The one filled circle in the product, and the only control on the
        // field: a row of glyphs here would be chrome laid over a poster.
        PlayButton(
          isPlaying: false,
          size: PlayButton.medium,
          onPressed: () => playAndShow(
            context,
            album.tracks,
            queueTitle: album.name,
          ),
        ),
      ],
    );
  }
}

/// What the computer shows before it has been pointed at any music.
class _DesktopEmptyState extends StatelessWidget {
  const _DesktopEmptyState();

  @override
  Widget build(BuildContext context) {
    final desktop = context.watch<DesktopController>();

    if (desktop.isScanning) return _ScanningState(desktop: desktop);

    if (!desktop.hasFolder) {
      return EmptyState(
        headline: 'POINT ME AT\nYOUR MUSIC.',
        message: 'Choose the folder where you keep your music. Everything '
            'inside it — including subfolders — becomes your library.',
        actionLabel: 'Choose folder',
        onAction: desktop.chooseFolder,
      );
    }

    return EmptyState(
      headline: 'NOTHING\nPLAYABLE.',
      message: 'Nothing playable was found in ${desktop.musicFolder}. '
          'Supported formats are MP3, M4A, AAC, FLAC and WAV.',
      actionLabel: 'Scan again',
      onAction: desktop.rescan,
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
                  style: AppType.caption,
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
      message: 'Open Music Sync on your PC, choose Pair Phone, and scan the '
          'code. Your music transfers over Wi‑Fi and stays on this phone.',
      actionLabel: 'Connect',
      onAction: () => AppNavigator.openSync(context),
    );
  }
}
