import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart';

import '../../app/router.dart';
import '../../core/models/music_library.dart';
import '../../core/plugins/plugin_catalog.dart';
import '../../core/services/library_store.dart';
import '../../core/widgets/app_page.dart';
import '../../core/widgets/adaptive.dart' show AdaptiveSpinner, AppIcons;
import '../../core/widgets/app_button.dart' show AppIconButton;
import '../../design/design.dart';
import '../library/track_list_view.dart';
import '../player/play_actions.dart';
import 'unified_results_view.dart' show LoadMoreFooter;

/// The provider-owned contents of one read-only playlist.
class PlaylistDetailScreen extends StatefulWidget {
  const PlaylistDetailScreen({required this.playlist, super.key});

  final SwayvePlaylist playlist;

  @override
  State<PlaylistDetailScreen> createState() => _PlaylistDetailScreenState();
}

/// All playlists exposed by one plugin, with provider pagination.
class PlaylistBrowserScreen extends StatefulWidget {
  const PlaylistBrowserScreen({required this.library, super.key});

  final MusicLibrary library;

  @override
  State<PlaylistBrowserScreen> createState() => _PlaylistBrowserScreenState();
}

class _PlaylistBrowserScreenState extends State<PlaylistBrowserScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final pluginId = widget.library.pluginId;
      if (pluginId != null) {
        unawaited(context.read<PluginCatalog>().loadPlaylists(pluginId));
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final pluginId = widget.library.pluginId;
    final catalog = context.watch<PluginCatalog>();
    final playlists = pluginId == null
        ? const <SwayvePlaylist>[]
        : catalog.playlistsFor(pluginId);
    final loading = pluginId != null && catalog.isLoadingPlaylists(pluginId);
    final failure = pluginId == null
        ? null
        : catalog.playlistsFailure(pluginId);
    final hasMore = pluginId != null && catalog.hasMorePlaylists(pluginId);
    final gutter = Layout.gutter(Layout.of(context));

    return Scaffold(
      backgroundColor: context.music.canvas,
      body: AppPage(
        title: '${widget.library.name} playlists',
        leading: AppIconButton(
          icon: AppIcons.back,
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        padBody: false,
        slivers: [
          if (failure != null)
            SliverFillRemaining(
              hasScrollBody: false,
              child: _PlaylistMessage(
                title: 'PLAYLISTS UNAVAILABLE.',
                message: failure.message,
                actionLabel: 'Try again',
                onAction: pluginId == null
                    ? null
                    : () => unawaited(
                        context.read<PluginCatalog>().loadPlaylists(pluginId),
                      ),
              ),
            )
          else if (loading && playlists.isEmpty)
            const SliverFillRemaining(
              hasScrollBody: false,
              child: Center(child: AdaptiveSpinner(size: 24)),
            )
          else if (playlists.isEmpty)
            const SliverFillRemaining(
              hasScrollBody: false,
              child: _PlaylistMessage(
                title: 'NO PLAYLISTS YET.',
                message: 'This service has not published any playlists.',
              ),
            )
          else
            SliverPadding(
              padding: EdgeInsets.fromLTRB(gutter, 0, gutter, AppSpace.md),
              sliver: SliverGrid.builder(
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 180,
                  mainAxisSpacing: AppSpace.lg,
                  crossAxisSpacing: AppSpace.md,
                  childAspectRatio: 0.78,
                ),
                itemCount: playlists.length,
                itemBuilder: (context, index) {
                  final playlist = playlists[index];
                  return PlaylistTile(
                    playlist: playlist,
                    onTap: () => AppNavigator.openPlaylist(context, playlist),
                  );
                },
              ),
            ),
          if (pluginId != null && (loading || hasMore))
            SliverPadding(
              padding: EdgeInsets.fromLTRB(gutter, 0, gutter, 0),
              sliver: SliverToBoxAdapter(
                child: LoadMoreFooter(
                  busy: loading,
                  onPressed: () => unawaited(
                    context.read<PluginCatalog>().loadMorePlaylists(pluginId),
                  ),
                ),
              ),
            ),
          SliverToBoxAdapter(
            child: SizedBox(height: listBottomPadding(context).bottom),
          ),
        ],
      ),
    );
  }
}

class _PlaylistDetailScreenState extends State<PlaylistDetailScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(
        context.read<PluginCatalog>().openPlaylist(widget.playlist.id.uri),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final catalog = context.watch<PluginCatalog>();
    final store = context.watch<LibraryStore>();
    final playlistId = widget.playlist.id.uri;
    final tracks = [
      for (final id in catalog.playlistTrackIds(playlistId))
        ?store.trackById(id),
    ];
    final loading = catalog.isOpeningPlaylist(playlistId);
    final failure = catalog.playlistTracksFailure(playlistId);
    final needsAuth = catalog.playlistTracksNeedAuth(playlistId);
    final hasMore = catalog.hasMorePlaylistTracks(playlistId);
    final queueTitle = widget.playlist.title;

    final subtitle = [
      ?widget.playlist.ownerName,
      if (widget.playlist.trackCount case final count?) '$count songs',
    ].join(' · ');

    return Scaffold(
      backgroundColor: context.music.canvas,
      body: AppPage(
        title: widget.playlist.title,
        subtitle: subtitle.isEmpty ? null : subtitle,
        leading: AppIconButton(
          icon: AppIcons.back,
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        actions: [
          if (tracks.isNotEmpty)
            TransportButton(
              icon: Icons.shuffle_rounded,
              semanticLabel: 'Shuffle ${widget.playlist.title}',
              onPressed: () => playAndShow(
                context,
                tracks,
                queueTitle: queueTitle,
                shuffle: true,
              ),
            ),
          if (tracks.isNotEmpty)
            PlayButton(
              isPlaying: false,
              size: PlayButton.small,
              onPressed: () =>
                  playAndShow(context, tracks, queueTitle: queueTitle),
            ),
        ],
        padBody: false,
        slivers: [
          if (widget.playlist.description case final description?)
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                Layout.gutter(Layout.of(context)),
                0,
                Layout.gutter(Layout.of(context)),
                AppSpace.md,
              ),
              sliver: SliverToBoxAdapter(
                child: Text(
                  description,
                  style: AppType.metadata.copyWith(
                    color: context.music.textSecondary,
                  ),
                ),
              ),
            ),
          if (needsAuth)
            const SliverFillRemaining(
              hasScrollBody: false,
              child: _PlaylistMessage(
                title: 'SIGN IN TO SEE THIS PLAYLIST.',
                message: 'This playlist needs the service account connected.',
              ),
            )
          else if (failure != null)
            SliverFillRemaining(
              hasScrollBody: false,
              child: _PlaylistMessage(
                title: 'PLAYLIST UNAVAILABLE.',
                message: failure.message,
                actionLabel: 'Try again',
                onAction: () => unawaited(
                  context.read<PluginCatalog>().openPlaylist(playlistId),
                ),
              ),
            )
          else if (loading && tracks.isEmpty)
            const SliverFillRemaining(
              hasScrollBody: false,
              child: Center(child: AdaptiveSpinner(size: 24)),
            )
          else if (tracks.isEmpty)
            const SliverFillRemaining(
              hasScrollBody: false,
              child: _PlaylistMessage(
                title: 'THIS PLAYLIST IS EMPTY.',
                message: 'There are no playable songs to show here.',
              ),
            )
          else ...[
            SliverPadding(
              padding: EdgeInsets.symmetric(
                horizontal: Layout.gutter(Layout.of(context)) - AppSpace.xs,
              ),
              sliver: TrackListSliver(
                tracks: tracks,
                queueTitle: queueTitle,
                showSource: false,
              ),
            ),
            if (loading || hasMore)
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  Layout.gutter(Layout.of(context)),
                  AppSpace.md,
                  Layout.gutter(Layout.of(context)),
                  0,
                ),
                sliver: SliverToBoxAdapter(
                  child: LoadMoreFooter(
                    busy: loading,
                    onPressed: () => unawaited(
                      context.read<PluginCatalog>().loadMorePlaylistTracks(
                        playlistId,
                      ),
                    ),
                  ),
                ),
              ),
          ],
          SliverToBoxAdapter(
            child: SizedBox(height: listBottomPadding(context).bottom),
          ),
        ],
      ),
    );
  }
}

class _PlaylistMessage extends StatelessWidget {
  const _PlaylistMessage({
    required this.title,
    required this.message,
    this.actionLabel,
    this.onAction,
  });

  final String title;
  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) => EmptyState(
    headline: title,
    message: message,
    actionLabel: actionLabel,
    onAction: onAction,
  );
}

/// A provider-owned playlist, shown in Explore's horizontal shelves.
class PlaylistTile extends StatelessWidget {
  const PlaylistTile({
    required this.playlist,
    required this.onTap,
    this.width,
    super.key,
  });

  final SwayvePlaylist playlist;
  final VoidCallback onTap;
  final double? width;

  @override
  Widget build(BuildContext context) {
    final artwork = playlist.artwork;
    final size = width ?? AppSizes.gridMinTile;

    return Semantics(
      button: true,
      label: [playlist.title, ?playlist.ownerName].join(', '),
      excludeSemantics: true,
      child: Pressable(
        onTap: onTap,
        overlay: false,
        pressedScale: Pressable.cardScale,
        child: SizedBox(
          width: width,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: ArtworkShape.collection.radius(size),
                child: artwork == null
                    ? MusicArtwork(
                        size: size,
                        shape: ArtworkShape.collection,
                        label: playlist.title,
                      )
                    : Image.network(
                        artwork.uri.toString(),
                        width: size,
                        height: size,
                        fit: BoxFit.cover,
                        errorBuilder: (_, _, _) => MusicArtwork(
                          size: size,
                          shape: ArtworkShape.collection,
                          label: playlist.title,
                        ),
                      ),
              ),
              MediaTileLabel(
                title: playlist.title,
                subtitle: playlist.ownerName ?? 'Playlist',
                scrolling: MediaShelf.encloses(context),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
