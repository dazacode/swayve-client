import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../app/theme/tokens.dart';
import '../../core/models/artist_profile.dart';
import '../../core/models/collections.dart';
import '../../core/services/app_role.dart';
import '../../core/services/library_store.dart';
import '../../core/utils/external_url.dart';
import '../../core/utils/formatting.dart';
import '../../core/widgets/ambient_backdrop.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/artwork.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/media_cards.dart';
import '../library/track_list_view.dart';
import '../player/play_actions.dart';

/// One artist: their albums first, then every song.
class ArtistDetailScreen extends StatelessWidget {
  const ArtistDetailScreen({required this.artistKey, super.key});

  final String artistKey;

  @override
  Widget build(BuildContext context) {
    final artist = context.watch<LibraryStore>().artistByKey(artistKey);

    if (artist == null) {
      return const Scaffold(
        backgroundColor: AppColors.canvas,
        body: EmptyState(
          icon: Icons.person_outline_rounded,
          title: 'Artist unavailable',
          message: 'They were removed from your library.',
        ),
      );
    }

    final albums = groupIntoAlbums(artist.tracks);

    return Scaffold(
      backgroundColor: AppColors.canvas,
      body: AmbientBackdrop(
        artworkPath: artist.artworkPath,
        seed: artist.key,
        intensity: 0.45,
        stop: 0.4,
        child: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.all(AppSpacing.sm),
                child: Row(
                  children: [
                    AppIconButton(
                      icon: AppIcons.back,
                      onPressed: () => Navigator.of(context).maybePop(),
                      tooltip: 'Back',
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: Text(
                        artist.name,
                        style: AppText.titleSm,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: TrackListView(
                  tracks: artist.tracks,
                  queueTitle: artist.name,
                  header: _ArtistHeader(artist: artist, albums: albums),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ArtistHeader extends StatelessWidget {
  const _ArtistHeader({required this.artist, required this.albums});

  final Artist artist;
  final List<Album> albums;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
          child: Column(
            children: [
              Artwork(
                size: 150,
                path: artist.artworkPath,
                seed: artist.key,
                radius: BorderRadius.circular(150),
              ),
              const SizedBox(height: AppSpacing.lg),
              Text(
                artist.name,
                style: AppText.headline,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: AppSpacing.xs),
              Text(
                '${pluralize(artist.albumCount, 'album')} · '
                '${pluralize(artist.tracks.length, 'song')}',
                style: AppText.caption,
              ),
              const SizedBox(height: AppSpacing.lg),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: AppSpacing.md,
                runSpacing: AppSpacing.sm,
                children: [
                  AppButton(
                    label: 'Play',
                    icon: Icons.play_arrow_rounded,
                    onPressed: () => playAndShow(
                      context,
                      artist.tracks,
                      queueTitle: artist.name,
                      shuffle: false,
                    ),
                  ),
                  AppButton(
                    label: 'Shuffle',
                    icon: Icons.shuffle_rounded,
                    variant: AppButtonVariant.secondary,
                    onPressed: () => playAndShow(
                      context,
                      artist.tracks,
                      queueTitle: artist.name,
                      shuffle: true,
                    ),
                  ),
                  // The computer owns the library, so it is the only side that
                  // can write to it. A phone showing this would be offering to
                  // edit something it only holds a copy of.
                  if (!context.read<AppRole>().isMobile)
                    AppButton(
                      label: 'Edit artist',
                      icon: Icons.edit_rounded,
                      variant: AppButtonVariant.secondary,
                      onPressed: () =>
                          AppNavigator.openArtistEditor(context, artist),
                    ),
                ],
              ),
              if (_hasDetails(artist.profile)) ...[
                const SizedBox(height: AppSpacing.xl),
                // Full width inside a column that centres everything else: the
                // name and the counts are captions under a portrait, but prose
                // that is centred is prose nobody finishes reading.
                SizedBox(
                  width: double.infinity,
                  child: _ProfileDetails(profile: artist.profile!),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.xxl),
        if (albums.length > 1) ...[
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: AppSpacing.md),
            child: SectionHeader(title: 'Albums'),
          ),
          const SizedBox(height: AppSpacing.lg),
          MediaShelf(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
            itemCount: albums.length,
            itemBuilder: (context, index) {
              final album = albums[index];
              return AlbumCard(
                album: album,
                onTap: () => AppNavigator.openAlbum(context, album),
                onPlay: () =>
                    playAndShow(context, album.tracks, queueTitle: album.name),
              );
            },
          ),
          const SizedBox(height: AppSpacing.xxl),
        ],
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: AppSpacing.md),
          child: SectionHeader(title: 'Songs'),
        ),
        const SizedBox(height: AppSpacing.sm),
      ],
    );
  }
}

/// True when there is anything below the buttons worth making room for.
///
/// A credit counts on its own. A photograph from Commons carries an obligation
/// to name whoever took it whether or not there is a biography beside it, so
/// this block appears for the credit alone rather than only as a footnote to
/// prose that may not exist.
bool _hasDetails(ArtistProfile? profile) =>
    profile != null &&
    (profile.hasBiography ||
        profile.textAttribution != null ||
        profile.imageAttribution != null);

/// The biography, folded down to a few lines until it is asked for, and the
/// credits that have to accompany what is shown.
///
/// Collapsed by default because it sits between the artist's name and their
/// records: four lines is enough to know whether it is worth reading, and a
/// wall of encyclopaedia prose above the album shelf would push the music off
/// the screen on a phone.
///
/// The attribution lines are not decoration and are not optional. Wikipedia's
/// text is CC BY-SA and a Commons picture carries whatever its photographer
/// asked for; both are here on the condition that the source is named and
/// reachable. They stay visible collapsed and expanded, and they stay visible
/// on the phone, which fetched nothing and is only showing what it was sent.
class _ProfileDetails extends StatefulWidget {
  const _ProfileDetails({required this.profile});

  final ArtistProfile profile;

  @override
  State<_ProfileDetails> createState() => _ProfileDetailsState();
}

class _ProfileDetailsState extends State<_ProfileDetails> {
  static const _collapsedLines = 4;

  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final profile = widget.profile;
    final text = profile.biography?.trim() ?? '';
    final style = AppText.bodySm.copyWith(color: AppColors.textSecondary);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (text.isNotEmpty)
          LayoutBuilder(
            builder: (context, constraints) {
              // Whether the button is offered at all is measured rather than
              // assumed. Two sentences about a local band fit inside the
              // collapsed height, and a "Read more" that expands to exactly
              // what is already on screen is a control that lies.
              final long = _exceedsLines(
                text: text,
                style: style,
                maxWidth: constraints.maxWidth,
                maxLines: _collapsedLines,
                context: context,
              );

              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  AnimatedSize(
                    duration: AppMotion.fast,
                    curve: AppMotion.curve,
                    alignment: Alignment.topCenter,
                    child: Text(
                      text,
                      style: style,
                      maxLines: _expanded || !long ? null : _collapsedLines,
                      overflow:
                          _expanded || !long ? null : TextOverflow.ellipsis,
                    ),
                  ),
                  if (long) ...[
                    const SizedBox(height: AppSpacing.xs),
                    Row(
                      children: [
                        AppButton(
                          label: _expanded ? 'Show less' : 'Read more',
                          variant: AppButtonVariant.ghost,
                          size: AppButtonSize.small,
                          onPressed: () =>
                              setState(() => _expanded = !_expanded),
                        ),
                      ],
                    ),
                  ],
                ],
              );
            },
          ),
        if (profile.textAttribution != null)
          _Credit(
            label: profile.textAttribution!,
            url: profile.sourceUrl,
          ),
        if (profile.imageAttribution != null) ...[
          const SizedBox(height: AppSpacing.xxs),
          _Credit(
            label: profile.imageAttribution!,
            url: profile.imageSourceUrl,
          ),
        ],
      ],
    );
  }
}

/// True when [text] would not fit in [maxLines] at this width.
bool _exceedsLines({
  required String text,
  required TextStyle style,
  required double maxWidth,
  required int maxLines,
  required BuildContext context,
}) {
  if (!maxWidth.isFinite) return true;
  final painter = TextPainter(
    text: TextSpan(text: text, style: style),
    maxLines: maxLines,
    textDirection: Directionality.of(context),
    textScaler: MediaQuery.textScalerOf(context),
  )..layout(maxWidth: maxWidth);
  final exceeded = painter.didExceedMaxLines;
  painter.dispose();
  return exceeded;
}

/// A credit that opens the page it credits.
///
/// Naming a source without saying where it is credits nobody, so the line is
/// the link. It degrades to plain text rather than disappearing when there is
/// no address to open — a credit that cannot be followed is still a credit.
class _Credit extends StatelessWidget {
  const _Credit({required this.label, required this.url});

  final String label;
  final String? url;

  @override
  Widget build(BuildContext context) {
    final target = url == null ? null : Uri.tryParse(url!);
    final style = AppText.caption.copyWith(
      color: target == null ? AppColors.textTertiary : AppColors.accent,
    );

    if (target == null) return Text(label, style: style);

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        // With a context, so Android reads the biography and its licence
        // inside the app rather than handing the reader to Chrome.
        onTap: () => openExternalUrl(target, context: context),
        child: Text(label, style: style),
      ),
    );
  }
}
